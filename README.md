# deskflow-files

Copy files on your Mac, paste them on Windows: a small add-on for
[Deskflow](https://github.com/deskflow/deskflow) users.

Deskflow shares the mouse, keyboard and text clipboard between computers, but it
cannot copy **files**. `deskflow-files` fills that gap without touching Deskflow:

1. In Finder, select files or folders and press `Cmd+C`, as usual.
2. Move the cursor to the Windows screen, open a folder in Explorer and press `Ctrl+V`.
3. The files are copied from the Mac at that moment and pasted.

Nothing crosses the network when you copy. The files are transferred only when
you paste in Windows Explorer, so copying and pasting locally on the Mac costs nothing.

Direction: **Mac → Windows** only.

## How it works

```
 Mac                                              Windows
 ┌──────────────────────────┐   HTTP (LAN)      ┌──────────────────────────────┐
 │ deskflow-files-mac       │ ◄──────────────── │ deskflow-files.exe           │
 │ • watches the pasteboard │   /status         │ • hooks Ctrl+V in Explorer   │
 │ • serves the copied      │   /manifest       │ • asks the Mac what changed  │
 │   files on request       │   /file           │ • downloads, sets clipboard, │
 └──────────────────────────┘                   │   lets the paste through     │
                                                └──────────────────────────────┘
```

When you press `Ctrl+V` in Explorer (or on the desktop), the receiver asks the Mac
agent how long ago its clipboard changed and whether it holds files. If the Mac copy
is more recent than the last thing copied on the PC, the files are downloaded to
`%TEMP%\deskflow-files`, placed on the Windows clipboard and the paste goes through.
Otherwise the keystroke passes untouched, so your normal Windows clipboard keeps working.

Clipboard updates that Deskflow itself makes on Windows (it mirrors the file names
as text) are ignored when deciding which copy is newer.

`Ctrl+V` inside text boxes (renaming a file, the address bar) is never intercepted.

## Install

### Mac (Deskflow server or client, any side)

Requires the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/luisdemarchi/deskflow-files.git
cd deskflow-files/mac
./install.sh
```

It builds the agent, generates a random token, installs a LaunchAgent (starts at
login) and prints the command to run on Windows, with the token.
If macOS asks whether `deskflow-files-mac` may accept incoming connections, click **Allow**.
macOS may also ask once to allow it to read the clipboard ("paste from other apps"): allow it.

### Windows

No SDK needed: it builds with the C# compiler that ships with Windows.

```powershell
git clone https://github.com/luisdemarchi/deskflow-files.git
cd deskflow-files\windows
powershell -ExecutionPolicy Bypass -File install.ps1 -Server <MAC_IP>:24801 -Token <TOKEN>
```

Without git, download only the installer (it fetches the source itself):

```powershell
Invoke-WebRequest -UseBasicParsing https://raw.githubusercontent.com/luisdemarchi/deskflow-files/main/windows/install.ps1 -OutFile install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1 -Server <MAC_IP>:24801 -Token <TOKEN>
```

The receiver runs in the tray, starts with Windows and logs to
`%APPDATA%\deskflow-files\receiver.log`.

Options: `-MaxTotalMB 4096` (largest paste allowed), `-AllApps` (intercept `Ctrl+V`
in every app instead of only Explorer and the desktop).

## Configuration

| Side    | File                                                   | Keys                                         |
|---------|--------------------------------------------------------|----------------------------------------------|
| Mac     | `~/Library/Application Support/deskflow-files/config.json` | `port`, `token`, `maxTotalMB`            |
| Windows | `%APPDATA%\deskflow-files\config.ini`                  | `server`, `token`, `maxTotalMB`, `allApps`   |

Restart after editing: `mac/install.sh` again on the Mac; *Sair* in the tray menu and
start `%LOCALAPPDATA%\deskflow-files\deskflow-files.exe` on Windows.

## Security

- Every request needs the shared token; the Mac only serves files that are on its
  clipboard at that moment, addressed by index (no paths are accepted from the network).
  Symbolic links inside copied folders are skipped.
- Traffic is plain HTTP on your local network. Use it on a network you trust, as
  you already do with Deskflow without TLS.
- Downloaded copies are kept in `%TEMP%\deskflow-files` and deleted after a day.

## Uninstall

```bash
mac/uninstall.sh
```

```powershell
powershell -ExecutionPolicy Bypass -File windows\uninstall.ps1
```

## Limitations

- Mac → Windows only.
- Pasting large files over Wi-Fi takes a while; Explorer receives the files only after
  the download finishes (a tray notification appears above 50 MB).

## License

MIT
