# Click Craft

Click Craft is a macOS desktop editor and foreground test canvas for bounded pointer recipes. It provides an offline preview, validates timing and ownership, and records what the native canvas receives independently of what the scheduler submits.

The macOS editor and Windows fixture target their own inert canvas windows. The portable CLI supports offline validation and simulation. See [build status](docs/BUILD-STATUS.md) for platform and acceptance coverage.

## Run

Download the macOS archive from [GitHub Releases](https://github.com/Aneesh495/click-craft/releases). Unpack it, open **Click Craft**, and choose **Check Permission** if macOS blocks event posting. Use **Validate and Preview**, then **Arm and Run**. A separate window displays the canvas and received event count. **Escape** in the canvas stops the recipe. The editor shows the registered global stop shortcut.

On Windows, see the [native fixture guide](docs/WINDOWS.md). The Linux package provides the offline CLI.

In the included CLI:

```sh
./click-craft dry-run examples/first-run.json
./click-craft simulate examples/legacy.json
./click-craft upgrade examples/legacy.json upgraded.json
```

Build from source using Swift 5.9 or later and Python 3.10 or later.

```sh
make bootstrap
make test
make package
make demo EVIDENCE=.evidence/demo-01
make verify EVIDENCE=.evidence/demo-01
```

The native demo briefly brings the tool's own windows to the foreground. It requires an interactive macOS session and event-posting permission. Offline commands work without either.

See the [package provenance instructions](docs/PROVENANCE.md), [recipe reference](docs/RECIPES.md), [architecture](docs/ARCHITECTURE.md), [runbook](docs/RUNBOOK.md), and [measurement protocol](docs/MEASUREMENTS.md).

Click Craft is released under the [MIT License](LICENSE).
