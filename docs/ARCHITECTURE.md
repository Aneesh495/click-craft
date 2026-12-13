# Architecture

![Run boundaries](diagrams/01-run.svg)

The Swift package has a portable parser, planner and scheduler. The native editor and CLI call the same parser. A profile becomes live only through a validated preview and explicit arm action. The preview source bytes are copied into the session directory. The editor disallows draft changes while a run is active.

The editor spawns a second process of the app in canvas mode. The controller checks its PID, per-run marker, focus, live generation, canvas bounds and display topology before submitting. Quartz routes marked pointer events to that process. The child receives the events through a process-local AppKit monitor. It validates the marker, canvas geometry and owned button before drawing the result. Unmarked input follows normal AppKit routing.

The controller sends at most one request without a receipt. The canvas appends its observation before returning the request marker over a pipe. Requests and observations use the same host monotonically increasing nanosecond clock. A stall, mismatch, focus change, geometry change, permission loss or hard timeout ends the run. Acknowledgments carry event indices and a terminal receipt provides independently counted totals. One matched OS replay of the most recent action is consumed and logged as a duplicate, without applying it again. Future replays with an older index are faults.

The canvas owns an inert visual press state. It independently clears that state on focus, geometry, modal and lease loss. The controller may send a marked release when the same canvas still has focus. A private Quartz event source and process-only shipping mode isolate this model from physical HID state and OS-wide input.

## Fault assumptions

- Local operator, one graphical session, and one run per editor. Same-user software can read or spoof local files and events if it has equivalent privileges. Evidence is reproducible audit data with checksums. It provides no attestation against a malicious same-user host.
- Window focus checks and OS event submission are separate operations. The process target and canvas-side generation check bound this race to the app's inert view.
- macOS decides whether Quartz events, activation and shortcuts work. The preview performs a preflight and reports failures. It does not ask for Input Monitoring for ambient keys. Registered hotkeys are dedicated chords.
- Deadline retention is monotonic. Late work fails after 250 ms and pending receipt failure after 180 ms. Minimum wall spacing is 5 ms and timed waits never emit input.
- The arm and crash lease use private session files. The canvas expires the lease after 700 ms of the latest heartbeat. A canvas or controller may be delayed under host scheduling or system sleep.
- On disk failure, the controller stops and the canvas clears its local latch. Missing or incomplete evidence cannot pass independent verification.
- Display coordinates are logical Quartz points. Physical-pixel offsets use per-display scale for diagnostics. A topology or viewport change invalidates the generation. Current native measurements cover the hardware listed in the evidence.

## Platform decisions

| Platform | Offline | Live input |
| --- | --- | --- |
| Apple Silicon macOS | Swift CLI and native recipe editor | Quartz process-targeted Canvas |
| Linux | Swift CLI | Wayland backend disabled |
| Windows x86-64 | Swift CLI | Separate foreground Win32 Canvas with per-window messages |

The [Windows fixture](WINDOWS.md) uses the documented window-message API and honors the owning process, foreground window and client generation. Its input goes to an inert native test surface. The Windows integrity-level matrix remains open. Wayland needs user-approved desktop portal negotiation plus a verifiable focus and lease design. Both adapters have live targets restricted to their own canvases. [Quartz events](https://developer.apple.com/documentation/coregraphics/cgevent), [SendInput](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendinput), [XDG RemoteDesktop portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.RemoteDesktop.html).

See [decisions](DECISIONS.md), the [diagram index](diagrams/README.md), and the [registry](REGISTRY.md).
