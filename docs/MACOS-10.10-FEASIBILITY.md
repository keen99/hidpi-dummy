# macOS 10.10 (Yosemite) Feasibility

## TL;DR

A no-root, no-reboot, login-item-style HiDPI tool is **not achievable on macOS 10.10**.
The technique used by `hidpi-dummy` depends on a private API that did not exist in 10.10.
Any 10.10 solution requires a fundamentally different approach that needs root + reboot.

## Why the current approach cannot work on 10.10

`hidpi-dummy` forces HiDPI by creating a virtual display (`CGVirtualDisplay`) and mirroring
it onto the real external display. This is the same technique BetterDisplay uses.

- **`CGVirtualDisplay` was introduced in macOS 10.14 (Mojave).** It is marked
  `API_AVAILABLE(macos(10.14))` in CoreGraphics and simply does not exist on 10.10.
- There is no user-space, no-root alternative for virtual displays on 10.10.

The virtual display + mirror path is therefore physically impossible on 10.10. This is a
hard platform limitation, not a bug to work around.

## What actually forces HiDPI on 10.10 (the SwitchResX method)

SwitchResX and SetResX force HiDPI on 10.10 using **EDID override files**, a completely
different mechanism that does not involve virtual displays:

1. Write an override plist to:
   ```
   /System/Library/Displays/Overrides/DisplayVendorID-XXXX/DisplayProductID-YYYY
   ```
2. The plist contains:
   - `scale-resolutions` — an array of 16-byte packed entries
     (`width×2` + `height×2` + flags) describing the HiDPI modes to expose
   - `DisplayProductID`, `DisplayVendorID`, `IODisplayEDID`
3. Enable custom resolutions system-wide:
   ```
   sudo defaults write /Library/Preferences/com.apple.windowserver \
       DisplayResolutionEnabled -bool true
   ```
4. **Reboot.**

After reboot, macOS reads the override plist, treats the panel as HiDPI-capable, and
exposes the retina scaling slider in System Preferences → Displays.

## Why EDID override cannot be made no-root on 10.10

- Writing to `/System/Library/Displays/Overrides` requires **root**.
- On 10.11+, that directory is also locked behind **SIP** (requires
  `csrutil disable` in Recovery Mode). 10.10 predates SIP, so the directory is
  writable once root is obtained, but root is still required.
- The change requires a **reboot** to take effect — there is no live-apply mechanism.
- There is no user-space equivalent of the `CGVirtualDisplay` trick that sidesteps
  root, SIP, or the reboot.

## Minimum macOS version for this tool

| macOS           | `CGVirtualDisplay` available | `hidpi-dummy` works |
|-----------------|------------------------------|---------------------|
| 10.10 Yosemite  | No                           | No                  |
| 10.11–10.13     | No                           | No                  |
| 10.14 Mojave+   | Yes                          | Yes                 |

Officially tested: macOS 14.8 (arm64, Apple Studio Display).
Unofficially likely: 10.14–13.x and macOS 26 (same private-API fragility as BetterDisplay).

## Alternative: an EDID override plist generator

If 10.10 support is still wanted, the viable path is a script that:

- Reads the connected display's vendor/product IDs and EDID (via `ioreg` / `system_profiler`)
- Generates the override plist with the desired HiDPI `scale-resolutions`
- Installs it under `/System/Library/Displays/Overrides/` (requires a `sudo` prompt)
- Enables `DisplayResolutionEnabled` and instructs the user to reboot

This is essentially a simplified, scriptable version of the SwitchResX workflow. It still
requires **root once** and a **reboot**, and on 10.11+ also requires disabling SIP. It is
therefore not a drop-in replacement for `hidpi-dummy`'s no-root behavior, but it is the only
mechanism available for forcing HiDPI on real displays under 10.10.

## References

- SwitchResX documentation (Stéphane Madrau) — custom resolutions via EDID overrides
- `CGVirtualDisplay` class dump (`w0lfschild/macOS_headers`) — private CoreGraphics class,
  `hiDPI` and related properties confirmed present on Mojave+
- BetterDisplay — same `CGVirtualDisplay` + mirror technique, requires macOS 12+
- `crazyathlete220-stack/oldmac-display` — uses `CGVirtualDisplay`, recommends macOS 13+ host
