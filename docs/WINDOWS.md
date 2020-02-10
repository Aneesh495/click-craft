# Windows canvas

The Windows fixture runs the same bounded recipe planner in a separate process from its inert Win32 canvas. Install the Swift Windows 6.3.3 toolchain and its documented dependencies to supply the Swift runtime. Open a terminal in a logged-in Windows desktop to run the fixture.

```powershell
winget install --id Swift.Toolchain -e --version 6.3.3
.\click-craft.exe dry-run examples/first-run.json
.\click-craft-win.exe --fixture examples/first-run.json first-run complete
```

The fixture checks the foreground HWND, owning process, per-run token, client geometry, and window DPI. A bounded acknowledgement comes from the Win32 window procedure and a separate observation log. Click states, drags and wheel deltas use Win32 messages scoped to the companion window. Desktop-wide `SendInput` and other app windows are outside this capability. The app does not raise process integrity or change system activation policy. Windows can deny message delivery across integrity boundaries. [SendMessageTimeoutW](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendmessagetimeoutw), [SendInput](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendinput), [Swift for Windows](https://www.swift.org/install/windows/).

The fixture accepts `complete`, `focus`, `stop`, `ready-timeout`, `ready-release`, and `crash` scenarios. Use `examples/guard-hold.json` for focus, stop and crash. Use `examples/wait-ready.json` for both Ready checks. During an ordinary run, press **R** in the focused canvas to toggle Ready or **Escape** to close it. The crash fixture terminates only its own controller and leaves the canvas to observe the process handle and clear its held state. Process death can also trigger native focus loss before the owner monitor closes the window. The verifier requires the observed crash exit, one cleared press, and the owner monitor's closing record within 500 ms. Both live fixtures require logged-in desktops.

From a source checkout:

```powershell
python tools/verify_windows.py first-run
```
