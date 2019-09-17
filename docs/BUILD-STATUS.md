# Build status

The initial release is a preview. The macOS process-targeted input backend accepts Click Craft Canvas as its live target. Release assets and raw diagnostic evidence are published as their checks complete.

| Gate | Outcome | Evidence |
| --- | --- | --- |
| Portable action, schema, timing and ownership checks | Covered by tests | [Core checks](../Tests/CraftCoreTests/CoreTests.swift) |
| Canvas and foreground separation | Pilot observed | [Campaign definition](../tools/matrix.py), [verifier](../tools/verify.py) |
| Full native timing and endurance | Unverified until a frozen full bundle passes | [Protocol](MEASUREMENTS.md) |
| Stop, modal, focus and crash cleanup | Covered by campaign | [Live run](../Sources/CraftDesktop/LiveRun.swift), [verifier](../tools/verify.py) |
| Semantic evidence rejection | Covered by actual verifier invocations | [Negative controls](../tools/negative.py) |
| Real Windows and Linux live input | Blocked on adapters and operating-system acceptance | [Platform decisions](ARCHITECTURE.md) |
| Live device hotplug, screen sleep, mixed DPI and permission withdrawal | Unverified on representative hardware | [Fault assumptions](ARCHITECTURE.md) |
| Arbitrary app targeting, pixel waits and optional bounded recording | Open | [Scope](ARCHITECTURE.md) |
| Developer ID signing and notarization | Open | Apple Silicon preview uses an ad hoc signature |
| Full project size and history gates | Open | Preview released as scoped coverage |
