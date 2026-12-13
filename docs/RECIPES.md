# Portable recipes

A version 2 recipe contains a name, an entry node, a node map and optional typed variables. All nodes must be reachable from the entry. The same node can be referenced more than once. Times are integer milliseconds and coordinates are normalized top-left positions in the selected canvas. Each coordinate must be between 0.001 and 0.999.

| Operation | Required fields | Behavior |
| --- | --- | --- |
| sequence | steps | Ordered array of referenced node names |
| repeat | step, count | Repeat one reference 1 to 60,000 times |
| wait | ms | Advance the planned clock |
| wait-ready | timeoutMs | Wait for the canvas Ready checkbox for up to 10 seconds |
| wait-pixel | color, timeoutMs | Sample the macOS canvas signal swatch until it matches amber or teal |
| click, double | at | Press and release once or twice |
| down, up | at | Begin or finish ownership of one button |
| drag | from, to, ms, segments | Press, interpolate 1 to 120 positions, release |
| scroll | at, lines | Scroll 1 to 12 lines in either direction |

Use optional `button` on click, double, down, up and drag. Its values are `left` and `right`. Each variable has `type` and `value`. Types are `point`, `milliseconds` and `count`. Use a dollar-prefixed name as an operand, such as `"$origin"`. Coordinates may also appear inline.

The parser accepts UTF-8 JSON up to 256 KiB. It rejects duplicate keys, unknown fields, invalid numeric values, unreachable nodes, graph cycles, incompatible variables and unsafe button chains. The graph can have at most 256 nodes, 16 levels, 240,001 visits and 120,000 expanded instructions. Individual pointer requests are at least 5 ms apart. Planned button holds are capped at 2,000 ms. Worst-case planned duration is 3,700,000 ms.

Version 1 is a flat `steps` array. Import or run it directly. Save and export emit version 2. The CLI can write an upgraded copy.

## Walkthroughs

1. [Click, drag and repeat](../examples/first-run.json). Inspect the path, then run it in the canvas. The [planner](../Sources/CraftCore/Planner.swift) expands 27 pointer events. The ready condition is one additional non-pointer instruction.
2. [Legacy right-button double click](../examples/legacy.json). Upgrade with the CLI and compare each `instructions` array. [The test executable](../Tests/CraftCoreTests/CoreTests.swift) checks that migration preserves timings and click-state values.
3. [Wait for Ready](../examples/wait-ready.json). During the opening delay, uncheck **Ready for recipes** in the foreground canvas. Toggle it before the timeout to allow the last click. [The canvas](../Sources/CraftDesktop/Canvas.swift) publishes the boolean and [the runner](../Sources/CraftCore/Runner.swift) maintains the timeout.
4. [Recover a held press](../examples/guard-hold.json). Switch focus during the hold. The old run ends and the canvas clears the latch. Return to the editor, validate the recipe, and arm a fresh run. Inspect the [focus and cleanup logic](../Sources/CraftDesktop/QuartzSink.swift) and the [independent replay](../tools/verify.py).


Use [wait-pixel.json](../examples/wait-pixel.json) or the **Wait for the signal swatch** preset on macOS. Arm the recipe and choose **Show Teal** inside the canvas. It samples a two-point square in the center of its own swatch with an sRGB backing context. The receipt records the RGB value used to resolve the condition. Windows rejects the pixel operation before it starts a native session. Offline simulation assumes modeled conditions match immediately.
