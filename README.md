# Audio Widget

It's an audio widget for Windows, faster to open and use than the built-in Bluetooth settings. It connects headphones and speakers in about 3 seconds and keeps the output you choose as the default.
(you must have been connected to the device before, there is no scan for new device feature)
## Features

- **Instant connect / disconnect** for paired Bluetooth audio devices. It sends the driver's own reconnect command, the same one the "Connect" button in Sound settings sends. It doesn't remove and re-add Bluetooth services, so Windows doesn't reinstall drivers each time.
- **Use**: makes an output the default for all roles (media, communications, console).
- **Lock**: keeps an output as the default whenever it's connected.
- **Pin**: star the outputs you care about and switch between the Pinned and All views.
- **Mic toggle**: turns the hands-free profile on or off for each device. With it off, connecting is much faster, but the headset mic isn't available. This needs `btcom`.
- **Auto-detect**: the command-line scripts find your headphones without any configuration.

## Requirements

- Windows 10 or 11. .NET Framework 4 is built in, so there's nothing to install.
- Optional: [Bluetooth Command Line Tools](https://bluetoothinstaller.com/bluetooth-command-line-tools) (`btcom` on PATH) for the mic toggle. Without it, the mic button is hidden.

## Usage

**Widget (recommended):** run `build.bat` once. It builds `Audio Widget.exe`, which starts instantly, and puts a copy on your Desktop. Run it again after you change `AudioWidget.ps1`.

To try the widget without building anything, use `widget.bat`. It's slower to start because it goes through PowerShell.

**Command line:** these work without the widget.

| Script | What it does |
|---|---|
| `connect.bat` | Connects your headphones and makes them the default output |
| `disconnect.bat` | Disconnects them |
| `mic-on.bat` / `mic-off.bat` | Turns the hands-free (mic) profile on or off |

Every script accepts part of a device name to pick a specific one, for example `connect.bat "JBL"`.

With no name given, the scripts pick the device you connected last. If there isn't one, they pick the first paired headphones or headset, and otherwise the first paired Bluetooth audio device. To see what Windows reports, run:

```
powershell -ExecutionPolicy Bypass -File AudioWidget.ps1 -Action list
```

## Notes

- Settings (position, pins, lock) are saved for each user in `%APPDATA%\AudioWidget`.
- The widget only uses the Windows audio and Bluetooth APIs. It doesn't interact with other programs.
- The exe isn't code-signed, so Windows SmartScreen may warn the first time you run a downloaded copy. Click **More info** and then **Run anyway**, or right-click the file and choose **Properties**, then **Unblock**.
- To use your own icon for local builds, save it as `icon-local.ico`. Git ignores that file.

## License

MIT. See [LICENSE](LICENSE).
