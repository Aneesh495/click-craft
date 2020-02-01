# Build status

Click Craft is a preview. The macOS editor and Windows fixture target their own foreground test canvases. Ubuntu ships the offline CLI.

| Requirement | Outcome | Evidence |
| --- | --- | --- |
| Action, schema, timing, rate, coordinate and ownership checks | Passed on macOS, Ubuntu and Windows | [Core checks](../Tests/CraftCoreTests/CoreTests.swift) and [CI](https://github.com/Aneesh495/click-craft/actions) |
| macOS live click, drag, repeat, right double click and wheel | Passed on Apple Silicon macOS 26.7.2 | [Native campaign](../tools/matrix.py), [independent verifier](../tools/verify.py), and release evidence |
| macOS focus, resize, modal, emergency stop and controller crash | Passed on the same local Mac | Separate canvas and controller traces in the release evidence |
| macOS Ready timeout and Ready release | Passed through native canvas controls | The timeout emitted zero input. The release emitted two events after Ready |
| Native editor keyboard, profile save and invalid-input handling | Passed on macOS 26.7.2 | Starter example and native accessibility smoke in the first preview's evidence |
| Event permission denied | Passed on macOS 26.7.2 | A normal macOS launch showed permission required and disabled Arm |
| Windows Win32 click, drag, repeat, focus loss and emergency stop | Passed on a Windows Server 2025 runner | [Native validation](https://github.com/Aneesh495/click-craft/actions/runs/49081224978), [Windows verifier](../tools/verify_windows.py) |
| Semantic evidence rejection | Passed | [Eleven negative controls](../tools/negative.py) |
| Full 100,000-event and one-hour workload | Open | A 1,200-event pilot passed. Local endurance attempts stopped when foreground focus changed. Hosted Macs failed to receive the first submitted event |
| Physical device hotplug, screen sleep, mixed DPI and permission withdrawal | Unverified on representative hardware | [Measurement protocol](MEASUREMENTS.md), [fault assumptions](ARCHITECTURE.md) |
| Wayland live input, external app targeting and optional recording | Open | [Platform scope](ARCHITECTURE.md) |
| macOS pixel condition | Targeted native profile | The swatch audit records the sampled sRGB value. [Recipe](../examples/wait-pixel.json) |
| Win32 Ready and controller crash | Targeted Windows cases | The native window records the Ready transition and controller-exit reset. [Windows fixture](../tools/windows-fixture.ps1) |
| Hosted build provenance | Preview 3 packages | [Attestation verification](PROVENANCE.md) |
| Developer ID signing and notarization | Open | Apple Silicon bundles use an ad hoc signature |
| Full project size and history gates | Open | The releases deliver preview scope |

See [GitHub Releases](https://github.com/Aneesh495/click-craft/releases) for artifacts, raw traces and checksums.
