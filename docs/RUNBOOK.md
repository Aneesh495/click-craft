# Runbook

## Event permission is denied

Open the editor, choose **Check Permission**, and allow Click Craft in **System Settings → Privacy & Security → Accessibility**. If macOS asks to quit and reopen the app, do so. Recheck permission before arming. The offline CLI requires neither Accessibility nor a desktop session. A Developer ID or notarization status is separate from Accessibility.

## Operate by keyboard

- **Command R** validates the text and updates the path and timeline.
- **Command Return** arms the preview. macOS may require Full Keyboard Access to tab through all controls.
- **Escape** stops from the active canvas. The editor shows the registered global stop and pause hotkeys when available.
- **Tab** and **Shift Tab** move between focused controls. The timeline and recipe text have accessibility labels.
- Select right or left in a recipe's `button` field. Both use the same ownership guard.
- The editor has no animated transitions. The path shows a static preview. The native canvas refreshes its visible activity while a recipe runs.

## Recover from an interruption

Focus loss, a resize, a new modal and system session interruptions end the active run. The old generation is never resumed. The editor displays its stop reason. Review the previous audit folder using **Open Run Log**. Reopen or move the canvas fully onto the active display and use **Arm and Run** for a new audit. A pause uses the same safe-stop contract and preserves the recipe draft.

A run log has the recipe, plan, requested trace, observed trace, controller result and canvas terminal receipt. A crash can lack a controller result. The independent crash case checks for lease expiration and clearing the held button using the surviving canvas receipt.

## Address invalid imports and storage

Imports leave the current draft in place if validation fails. The status shows the validation error. Profile writes use atomic file replacement. Another profile with the same display name updates that profile. The run archive has a fixed capacity. Move complete old run folders out using Finder before arming more runs.

## Package smoke checks

Verify SHA-256 for the archive, extract into an empty directory, then run `./click-craft simulate examples/first-run.json`. A valid result reports 27 simulated requests and a complete schedule. `codesign --verify --strict "Click Craft.app"` checks the ad hoc signature on macOS. Gatekeeper may require user approval for an unsigned-distribution preview.
