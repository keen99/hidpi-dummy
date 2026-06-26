// hidpi-dummy — user-space HiDPI via virtual display + hardware mirror. No root, no SIP.
//
// RE'd from BetterDisplay v4. Verified working macOS 14.8 (arm64).
// Stack:
//   CGVirtualDisplay + Descriptor + Mode + Settings   (CoreGraphics, real ObjC classes)
//   CGConfigureDisplayMirrorOfDisplay                  (CoreGraphics, PUBLIC since ~12.x)
//   CGDisplayRegisterReconfigurationCallback           (CoreGraphics)
// No entitlements. No private framework. No admin.
//
// err=1 from applySettings = benign red-herring on macOS 14+. Display still registers
// in WindowServer (verified via system_profiler + CGGetActiveDisplayList).
//
// Usage:
//   hidpi-dummy                       # default: pick first external display, mirror it
//   hidpi-dummy --list                # list active displays
//   hidpi-dummy --mirror 0x12345      # mirror specific display id (hex/dec ok)
//   hidpi-dummy --width 2560 --height 1440  # force dummy logical size (else = target)
//   hidpi-dummy --scale 2             # backing scale (default 2 = HiDPI)
//   hidpi-dummy --nomirror            # dummy only, no mirror
//   hidpi-dummy --uninstall          # kill running, remove .app + LaunchAgent + log
//   (no args) -> runloop daemon, recreate on display reconfig

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// ---- CGVirtualDisplay classes: real ObjC classes in CoreGraphics, not in public SDK headers. ----
// Verified at runtime via objc introspection on macOS 12.1+.

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)rate;
@property (readonly) NSUInteger width;
@property (readonly) NSUInteger height;
@property (readonly) double refreshRate;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property (copy) NSString *name;
@property NSUInteger maxPixelsWide;
@property NSUInteger maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property NSUInteger productID;
@property NSUInteger vendorID;
@property NSUInteger serialNumber;
@property CGPoint redPrimary;
@property CGPoint greenPrimary;
@property CGPoint bluePrimary;
@property CGPoint whitePoint;
@property (strong) id queue;
@property (copy) NSDictionary *displayInfo;
- (void)setDisplayInfoValue:(id)v forKey:(NSString*)k;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (copy) NSArray<CGVirtualDisplayMode *> *modes;
@property NSUInteger hiDPI;          // THE HiDPI flag lives here
@property NSUInteger rotation;
@property double refreshDeadline;
@property BOOL isReference;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor*)descriptor;
- (CGError)applySettings:(CGVirtualDisplaySettings*)settings;
@property (readonly) CGDirectDisplayID displayID;
@property (readonly) NSUInteger hiDPI;
@property (readonly) NSArray<CGVirtualDisplayMode*> *modes;
@end

// Mirror API is PUBLIC in CoreGraphics: CGConfigureDisplayMirrorOfDisplay(config, display, master)
// used via CGBeginDisplayConfig / CGCompleteDisplayConfiguration flow.

// ---- state ----
static id g_virtual = nil;            // strong ref keeps virtual display alive
static CGDirectDisplayID g_targetID = kCGNullDirectDisplay;
static CGDirectDisplayID g_dummyID = kCGNullDirectDisplay;
static NSUInteger g_w = 0, g_h = 0, g_scale = 2;
static BOOL g_nomirror = NO;
static BOOL g_building = NO;          // reentrancy guard

// Generate full resolution ladder preserving aspect ratio of target.
// macOS auto-expands to HiDPI variants + scaled slider when given multiple logical modes.
// Returns list from small (1920) up to native, macOS adds [H] twin at top.
static NSArray<CGVirtualDisplayMode*>* build_modes(NSUInteger nativeW, NSUInteger nativeH, double rate) {
    NSMutableArray *a = [NSMutableArray array];
    // common 16:9 ladder (also fine for 16:10 — macOS filters by aspect close-match)
    struct { NSUInteger w, h; } rungs[] = {
        {1920,1080}, {2560,1440}, {3008,1692}, {3200,1800},
        {3360,1890}, {3840,2160}, {5120,2880}, {6720,3780},
        {7680,4320}, { nativeW, nativeH }
    };
    NSUInteger nrungs = sizeof(rungs)/sizeof(rungs[0]);
    for (NSUInteger i=0;i<nrungs;i++) {
        NSUInteger w=rungs[i].w, h=rungs[i].h;
        // skip rungs bigger than native (no headroom) but always include native
        if ((w>nativeW || h>nativeH) && !(w==nativeW && h==nativeH)) continue;
        CGVirtualDisplayMode *m = [[CGVirtualDisplayMode alloc] initWithWidth:w height:h refreshRate:rate];
        if (m) [a addObject:m];
    }
    // ensure at least one mode
    if (a.count == 0) {
        CGVirtualDisplayMode *m = [[CGVirtualDisplayMode alloc] initWithWidth:nativeW height:nativeH refreshRate:rate];
        if (m) [a addObject:m];
    }
    return a;
}

static CGVirtualDisplay* create_dummy(NSUInteger logicalW, NSUInteger logicalH, NSUInteger scale, CGSize physMM) {
    @try {
        NSUInteger backingW = logicalW * scale;
        NSUInteger backingH = logicalH * scale;
        double rate = 60.0;
        if (g_targetID != kCGNullDirectDisplay) {
            CGDisplayModeRef m = CGDisplayCopyDisplayMode(g_targetID);
            if (m) { rate = CGDisplayModeGetRefreshRate(m); if (rate<=0) rate=60.0; CGDisplayModeRelease(m); }
        }

        CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
        d.name = @"HiDPI Dummy";
        d.maxPixelsWide = backingW * 2;   // headroom for larger modes
        d.maxPixelsHigh = backingH * 2;
        d.sizeInMillimeters = physMM.width>0 ? physMM : CGSizeMake((double)logicalW/4.0, (double)logicalH/4.0);
        d.vendorID = 0x1111;
        d.productID = 0x2222;
        d.serialNumber = arc4random();
        d.queue = dispatch_get_main_queue();
        // Rec.709 / D65 — backend rejects zero primaries
        d.redPrimary = CGPointMake(0.640, 0.330);
        d.greenPrimary = CGPointMake(0.300, 0.600);
        d.bluePrimary = CGPointMake(0.150, 0.060);
        d.whitePoint = CGPointMake(0.3127, 0.3290);

        CGVirtualDisplay *vd = [[CGVirtualDisplay alloc] initWithDescriptor:d];
        if (!vd) { fprintf(stderr, "hidpi-dummy: initWithDescriptor returned nil\n"); return nil; }

        CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
        s.modes = build_modes(backingW, backingH, rate);
        s.hiDPI = 1;   // forces HiDPI variants
        s.rotation = 0;
        CGError err = [vd applySettings:s];
        // NOTE: err==1 (kCGErrorFailure) is a benign red-herring on macOS 14+.
        // Backend returns failure retval but still registers the display in WindowServer.
        // Verify success via non-zero displayID instead.
        fprintf(stderr, "hidpi-dummy: applySettings err=%d  modes=%lu hiDPI=%lu  displayID=0x%x\n",
                err, (unsigned long)s.modes.count, (unsigned long)s.hiDPI, [vd displayID]);
        if ([vd displayID] == kCGNullDirectDisplay) return nil;
        return vd;
    } @catch (NSException *e) {
        fprintf(stderr, "hidpi-dummy: create failed: %s\n", [[e description] UTF8String]);
        return nil;
    }
}

static void apply_mirror(CGDirectDisplayID realID, CGDirectDisplayID dummyID) {
    // mirror REAL display off DUMMY (dummy = master), so dummy's HiDPI scale wins.
    CGDisplayConfigRef cfg = NULL;
    CGError e1 = CGBeginDisplayConfiguration(&cfg);
    if (e1 != kCGErrorSuccess || !cfg) { fprintf(stderr, "hidpi-dummy: CGBeginDisplayConfiguration err=%d\n", e1); return; }
    CGError e2 = CGConfigureDisplayMirrorOfDisplay(cfg, realID, dummyID);
    CGError e3 = CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
    fprintf(stderr, "hidpi-dummy: mirror real %u <- dummy %u  (begin=%d mirror=%d complete=%d)\n", realID, dummyID, e1, e2, e3);
}

static CGDirectDisplayID pick_external(void) {
    CGDirectDisplayID ids[16]; uint32_t n=0;
    CGGetActiveDisplayList(16, ids, &n);
    for (uint32_t i=0;i<n;i++) if (!CGDisplayIsBuiltin(ids[i]) && CGDisplayIsActive(ids[i])) return ids[i];
    return kCGNullDirectDisplay;
}

static void list_displays(void) {
    CGDirectDisplayID ids[16]; uint32_t n=0;
    CGGetActiveDisplayList(16, ids, &n);
    printf("Active displays: %u\n", n);
    for (uint32_t i=0;i<n;i++) {
        CGDirectDisplayID id = ids[i];
        CGSize phys = CGDisplayScreenSize(id);
        CGRect b = CGDisplayBounds(id);
        CGDisplayModeRef m = CGDisplayCopyDisplayMode(id);
        double r = m ? CGDisplayModeGetRefreshRate(m) : 0;
        printf("  id=0x%x  builtin=%d  active=%d  phys=%.0fx%.0fmm  logical=%.0fx%.0f  rate=%.1f\n",
               id, CGDisplayIsBuiltin(id), CGDisplayIsActive(id), phys.width, phys.height,
               b.size.width, b.size.height, r);
        if (m) CGDisplayModeRelease(m);
    }
}

static void rebuild(void) {
    if (g_building) return;
    g_building = YES;
    @try {
        g_virtual = nil; // drop -> virtual display removed
        g_dummyID = kCGNullDirectDisplay;
        // re-pick target only if current one gone
        CGDirectDisplayID ids[16]; uint32_t n=0; CGGetActiveDisplayList(16, ids, &n);
        BOOL targetAlive = NO;
        for (uint32_t i=0;i<n;i++) if (ids[i]==g_targetID) { targetAlive=YES; break; }
        if (!targetAlive) g_targetID = pick_external();
        if (g_w == 0 || g_h == 0) {
            if (g_targetID == kCGNullDirectDisplay) { fprintf(stderr, "hidpi-dummy: no external display, waiting...\n"); return; }
            CGRect b = CGDisplayBounds(g_targetID);
            g_w = (NSUInteger)b.size.width; g_h = (NSUInteger)b.size.height;
        }
        CGSize physMM = (g_targetID != kCGNullDirectDisplay) ? CGDisplayScreenSize(g_targetID) : CGSizeZero;
        CGVirtualDisplay *vd = create_dummy(g_w, g_h, g_scale, physMM);
        if (!vd) return;
        g_virtual = vd;
        g_dummyID = [vd displayID];
        fprintf(stderr, "hidpi-dummy: created dummy id=0x%x logical=%lux%lu backing=%lux%lu\n",
                g_dummyID, (unsigned long)g_w, (unsigned long)g_h, (unsigned long)(g_w*g_scale), (unsigned long)(g_h*g_scale));
        if (!g_nomirror && g_targetID != kCGNullDirectDisplay) {
            apply_mirror(g_targetID, g_dummyID);
        }
    } @finally { g_building = NO; }
}

// reconfig callback: rebuild only when our dummy dies or target added/removed
static void reconfig(CGDirectDisplayID id, CGDisplayChangeSummaryFlags flags, void *info) {
    if (id == g_dummyID) return;  // ignore our own dummy's events
    if (flags & kCGDisplayAddFlag) { fprintf(stderr, "hidpi-dummy: display added 0x%x\n", id); }
    if ((flags & kCGDisplayRemoveFlag) || (flags & kCGDisplayAddFlag)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ rebuild(); });
    }
}

// remove all traces: kill running instances, unload agent, delete app + plist + log
static void do_uninstall(void) {
    NSString *home = NSHomeDirectory();
    NSString *label = @"local.hidpi-dummy";
    NSString *app = [home stringByAppendingPathComponent:@"Applications/HiDPIDummy.app"];
    NSString *plistPath = [NSString stringWithFormat:@"%@/Library/LaunchAgents/%@.plist", home, label];
    NSString *logPath = [home stringByAppendingPathComponent:@"Library/Logs/hidpi-dummy.log"];
    NSString *binName = @"HiDPIDummy";

    NSLog(@"hidpi-dummy: uninstalling...");

    // 1. unload launchagent (best effort)
    [[NSTask launchedTaskWithLaunchPath:@"/bin/launchctl" arguments:@[@"unload", plistPath]] waitUntilExit];

    // 2. kill any running instances by name
    [[NSTask launchedTaskWithLaunchPath:@"/usr/bin/pkill" arguments:@[@"-f", binName]] waitUntilExit];
    // also kill bare hidpi-dummy binary if running
    [[NSTask launchedTaskWithLaunchPath:@"/usr/bin/pkill" arguments:@[@"-f", @"hidpi-dummy"]] waitUntilExit];

    // 3. delete files
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in @[app, plistPath, logPath]) {
        NSError *e = nil;
        if ([fm fileExistsAtPath:p]) {
            [fm removeItemAtPath:p error:&e];
            if (e) NSLog(@"  failed to remove %@: %@", p, e.localizedDescription);
            else   NSLog(@"  removed %@", p);
        } else {
            NSLog(@"  not present: %@", p);
        }
    }

    NSLog(@"hidpi-dummy: uninstall done. Screen will revert to native (mirror off).");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW);
        // NSApplication = proper Aqua/WindowServer session (proxy RPC needs it)
        [NSApplication sharedApplication];

        BOOL list=NO, once=NO, uninstall=NO;
        for (int i=1;i<argc;i++) {
            NSString *a = [NSString stringWithUTF8String:argv[i]];
            if ([a isEqualToString:@"--list"]) list=YES;
            else if ([a isEqualToString:@"--once"]) once=YES;
            else if ([a isEqualToString:@"--uninstall"]) uninstall=YES;
            else if ([a isEqualToString:@"--nomirror"]) g_nomirror=YES;
            else if ([a isEqualToString:@"--mirror"] && i+1<argc) g_targetID=(CGDirectDisplayID)strtoul(argv[++i],NULL,0);
            else if ([a isEqualToString:@"--width"]  && i+1<argc) g_w=(NSUInteger)strtoul(argv[++i],NULL,0);
            else if ([a isEqualToString:@"--height"] && i+1<argc) g_h=(NSUInteger)strtoul(argv[++i],NULL,0);
            else if ([a isEqualToString:@"--scale"]  && i+1<argc) g_scale=(NSUInteger)strtoul(argv[++i],NULL,0);
            else { fprintf(stderr,"hidpi-dummy: unknown arg %s\n", argv[i]); }
        }

        if (list) { list_displays(); return 0; }
        if (uninstall) { do_uninstall(); return 0; }

        CGDisplayRegisterReconfigurationCallback(reconfig, NULL);
        // MUST run after runloop has spun: VirtualDisplay proxy RPC handshake is async.
        // Calling applySettings before the loop spins returns err=1 (real failure).
        dispatch_async(dispatch_get_main_queue(), ^{
            rebuild();
            if (once) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
        });

        fprintf(stderr, "hidpi-dummy: running. Ctrl-C or kill to stop.\n");
        [[NSRunLoop mainRunLoop] run];
    }
    return 0;
}
