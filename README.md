# hidpi-dummy

Force HiDPI scaling on any external display **without root, without admin, without SIP changes.**

Uses the same technique BetterDisplay uses for its free "dummy screen + mirror" feature: a software (virtual) display that is HiDPI-capable by construction, with the real monitor set to mirror it. Because the dummy is the mirror master, the real panel inherits the dummy's HiDPI scaling.

This is **not** the same as a native EDID override (which permanently edits the real panel's HiDPI eligibility and requires admin + reboot). This is a live, user-space workaround. The real display's EDID is never touched.

---

## What it does

1. Creates a `CGVirtualDisplay` (Apple's virtual display API in CoreGraphics).
2. Marks it `hiDPI = 1`, sized to match your external monitor.
3. Hardware-mirrors the real display off the dummy (`CGConfigureDisplayMirrorOfDisplay`).
4. Result: the real panel now renders content at HiDPI resolution.

Runs as a normal user process. No privileges of any kind.

---

## Requirements

- macOS 12.0 or newer (Monterey and up)
- Apple Silicon (arm64) **or** Intel (x86_64) — the binary is universal
- An external display (the internal MacBook screen is already HiDPI)
- No compiler needed if you use the prebuilt binary (see below)

**Tested:** macOS 14.8 (arm64), Apple Studio Display.
**Likely works:** macOS 13, 15.
**macOS 26 (Tahoe):** untested. The tool relies on private Objective-C classes (`CGVirtualDisplay*`) that Apple can change between major releases. Verify with `hidpi-dummy --list` after install. If the dummy does not appear, this path is broken on that OS — same fragility BetterDisplay faces.

---

## Two ways to run it

### A. Run manually (human starts it)

Double-click `HiDPIDummy.app` in the Finder, or:
```sh
open ~/Applications/HiDPIDummy.app
```
Quits when you close/kill the process. The dummy disappears immediately.

### B. Run at login (LaunchAgent — recommended)

Installed automatically by `install.sh`. Survives logout, restarts on crash, starts at every login. This is the "login item" mode. No sudo.

---

## Install (for someone who can compile)

```sh
./install.sh
```
This will:
1. Build a universal binary (`build/hidpi-dummy`)
2. Create `~/Applications/HiDPIDummy.app`
3. Ad-hoc sign it (local only)
4. Install `~/Library/LaunchAgents/local.hidpi-dummy.plist`
5. Load and start it immediately

Verify:
```sh
hidpi-dummy --list          # should show the dummy display
system_profiler SPDisplaysDataType | grep -i mirror   # Mirror: On
```

Logs: `~/Library/Logs/hidpi-dummy.log`

---

## Distribute to someone without a compiler

You build it once, they just run it. Steps:

1. On your machine:
   ```sh
   ./install.sh                # builds + bundles (or just build + bundle manually)
   ```
   The app bundle lives at `~/Applications/HiDPIDummy.app`.

2. Zip and send it:
   ```sh
   cd ~/Applications
   zip -r ~/Desktop/HiDPIDummy.zip HiDPIDummy.app
   ```
   Send `HiDPIDummy.zip` (and the `install.sh` script) to your friend.

3. Friend unpacks and runs `install.sh`. Because it is ad-hoc signed (not Apple-notarized), Gatekeeper will quarantine it on first launch. They clear the quarantine **once**:
   ```sh
   xattr -dr com.apple.quarantine HiDPIDummy.app
   ```
   …or: right-click the app → Open → confirm "Open Anyway" in System Settings → Privacy & Security.

After that one clearance, it is trusted permanently. No admin password, no compiler.

> If you want zero friction (no quarantine at all), you need an Apple Developer ID ($99/yr) to notarize the build. That is the only fully silent path. Ad-hoc + one-time `xattr` is the free path.

---

## Command-line options

| Flag | Effect |
|---|---|
| (none) | Auto-pick first external display, mirror it, run as daemon |
| `--list` | Print active displays and exit |
| `--mirror 0xID` | Mirror a specific display id (hex or decimal) |
| `--width W --height H` | Force the dummy's logical size (defaults to the target's size) |
| `--scale N` | Backing scale multiplier (default `2` = HiDPI) |
| `--nomirror` | Create the dummy only, do not mirror |
| `--once` | Create, hold 3 seconds, exit (for testing) |
| `--uninstall` | Stop running instances, remove app + LaunchAgent + log |

The `--uninstall` flag is the clean way to revert your screen to normal:
```sh
hidpi-dummy --uninstall
```
It unloads the LaunchAgent, kills any running instances, and deletes the `.app`, the plist, and the log. The real display reverts to its native (non-HiDPI-mirror) state immediately — no reboot.

---

## Uninstall

Any one of these works:
```sh
hidpi-dummy --uninstall              # self-uninstall
./install.sh  # (there is no uninstall subcommand; use the flag or the rm below)
rm -rf ~/Applications/HiDPIDummy.app ~/Library/LaunchAgents/local.hidpi-dummy.plist ~/Library/Logs/hidpi-dummy.log
launchctl unload ~/Library/LaunchAgents/local.hidpi-dummy.plist
```

No reboot required. The mirror drops the instant the process exits.

---

## Honest limitations (read these)

- **Mirror, not native.** The real panel renders HiDPI content via a mirror. It is not the same as a true EDID override that makes the panel itself HiDPI-eligible. There may be slight latency or tearing versus a native HiDPI mode.
- **Single shared scaling.** When mirrored, both the dummy and the real display share one scaling factor. Fine for a single external monitor. Awkward if you also use the built-in MacBook screen at the same time.
- **Fragile across OS versions.** `CGVirtualDisplay` and friends are real Objective-C classes but **not** in the public SDK headers. Apple can change them between major macOS releases. If it stops working on a new OS, this approach is broken until updated (BetterDisplay ships updates for the same reason).
- **`err=1` from `applySettings` is expected on macOS 14+.** It is a benign return-value quirk — the display still registers in WindowServer. The tool verifies success by checking the display id rather than the return code.
- **Does not help the built-in Retina display.** Those are already HiDPI. This is for external monitors that macOS refuses to offer HiDPI modes on.

---

## How it works (technical)

Reverse-engineered from BetterDisplay v4's binary (symbol map + disassembly). The stack:

| Purpose | API | Framework | Public? |
|---|---|---|---|
| Virtual display | `CGVirtualDisplay` + `Descriptor` + `Mode` + `Settings` | CoreGraphics | Real classes, **not in public headers** |
| Mirror setup | `CGConfigureDisplayMirrorOfDisplay` | CoreGraphics | Public (since ~12.x) |
| Enumerate displays | `CGGetActiveDisplayList`, `CGDisplayIsBuiltin`, `CGDisplayBounds`, `CGDisplayScreenSize` | CoreGraphics | Public |
| Reconnect guard | `CGDisplayRegisterReconfigurationCallback` | CoreGraphics | Public |

Key findings during development:
- The `hiDPI` flag lives on `CGVirtualDisplaySettings`, **not** the descriptor.
- `applySettings` must be called **after** the run loop has spun once. The VirtualDisplay proxy RPC handshake is asynchronous; calling it synchronously from `main()` fails. Dispatch it to the main queue.
- An `NSApplication` session plus non-zero Rec.709/D65 color primaries are required, or the backend rejects the descriptor.
- Zero entitlements are needed (no `com.apple.security.*`, no JIT, no special provisioning).

---

## Files

| Path | Purpose |
|---|---|
| `hidpi-dummy/main.m` | Source (Objective-C, ~250 lines) |
| `build.sh` | Compiles a universal binary → `build/hidpi-dummy` |
| `install.sh` | Builds, bundles `.app`, installs LaunchAgent, starts it |
| `build/hidpi-dummy` | The compiled universal binary |

---

## Quick sanity check

After install, you should see something like:
```
$ hidpi-dummy --list
Active displays: 1
  id=0x37  builtin=0  active=1  phys=938x528mm  logical=6720x3780  rate=60.0
```
and:
```
$ system_profiler SPDisplaysDataType | grep -i mirror
          Mirror: On
          Mirror Status: Master Mirror      ← the dummy
          Mirror Status: Hardware Mirror    ← your real panel
```
