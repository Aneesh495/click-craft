# Windows canvas

The Windows fixture runs the same bounded recipe planner in a separate process from its inert Win32 canvas. Install the Swift Windows 6.3.3 toolchain and its documented dependencies to supply the Swift runtime. Open a terminal in a logged-in Windows desktop to run the fixture.

```powershell
winget install --id Swift.Toolchain -e --version 6.3.3
.\click-craft.exe dry-run examples/first-run.json
.\click-craft-win.exe --fixture examples/first-run.json first-run complete
```

The fixture checks the foreground HWND, owning process, per-run token, client geometry, and window DPI. A bounded acknowledgement comes from the Win32 window procedure and a separate observation log. Click states, drags and wheel deltas use Win32 messages scoped to the companion window. Desktop-wide `SendInput` and other app windows are outside this capability. The app does not raise process integrity or change system activation policy. Windows can deny message delivery across integrity boundaries. [SendMessageTimeoutW](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendmessagetimeoutw), [SendInput](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendinput), [Swift for Windows](https://www.swift.org/install/windows/).

The fixture accepts `complete`, `focus`, and `stop` scenarios. Use `examples/guard-hold.json` for focus and stop. Press **Escape** in the canvas to close it during a manual run. An active Ready checkbox and a profile editor are currently macOS capabilities. Both live fixtures require logged-in desktops.

From a source checkout:

```powershell
python tools/verify_windows.py first-run
```
