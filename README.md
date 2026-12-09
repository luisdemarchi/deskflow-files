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
 ┌──────────────────────────┐  HTTPS, mutual TLS ┌──────────────────────────────┐
 │ deskflow-files-mac       │ ◄───────────────── │ deskflow-files.exe           │
 │ • watches the pasteboard │   /status          │ • hooks Ctrl+V in Explorer   │
 │ • serves the copied      │   /manifest        │ • asks the Mac what changed  │
 │   files on request       │   /file            │ • downloads, sets clipboard, │
 └──────────────────────────┘                    │   lets the paste through     │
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

## Security: only paired computers get in

Access is tied to each computer's **certificate**, not to its IP address.

- **The Mac** has its own certificate, created by `install.sh`. Windows pins its
  SHA-256 fingerprint, so it never talks to an impostor.
- **Each Windows PC** has its own certificate, created by `install.ps1` in the
  current user's Windows certificate store with a **non-exportable** private key.
- The Mac accepts a connection only if the PC's certificate fingerprint is in its
  `trusted-clients` list. Unknown certificates, connections without a certificate
  and plain HTTP are refused during the TLS handshake, before any request is read.
- A new PC is added only during a **pairing window** that you open on the Mac
  with `./pair.sh` (5 minutes, closes after the first new PC pairs).
- All traffic is encrypted (TLS 1.2+). Symbolic links inside copied folders are
  skipped, and the Mac serves only what is on its clipboard at that moment,
  addressed by index (no paths are accepted from the network).

Because the certificate decides who gets in, a firewall or antivirus prompt on the
Mac (macOS firewall, Norton, …) can safely be answered with "allow incoming
connections" for `deskflow-files-mac`.

## Install

### 1. Mac

Requires the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/luisdemarchi/deskflow-files.git
cd deskflow-files/mac
./install.sh
```

It builds the agent, creates the Mac's certificate, installs a LaunchAgent
(starts at login) and prints the Mac's **fingerprint** and IP addresses.
If macOS or your antivirus asks whether `deskflow-files-mac` may accept incoming
connections, allow it. macOS may also ask once to let it read the clipboard: allow it.

### 2. Pair a Windows PC

On the Mac, open a pairing window:

```bash
./pair.sh
```

Then, within 5 minutes, on Windows (PowerShell, no admin needed; it builds with the
C# compiler that ships with Windows):

```powershell
git clone https://github.com/luisdemarchi/deskflow-files.git
cd deskflow-files\windows
powershell -ExecutionPolicy Bypass -File install.ps1 -Server <MAC_IP>:24801 -ServerFingerprint <MAC_FINGERPRINT>
```

Without git, download only the installer (it fetches the source itself):

```powershell
Invoke-WebRequest -UseBasicParsing https://raw.githubusercontent.com/luisdemarchi/deskflow-files/main/windows/install.ps1 -OutFile install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1 -Server <MAC_IP>:24801 -ServerFingerprint <MAC_FINGERPRINT>
```

`install.ps1` ends with `Paired and connected to the Mac agent.` when everything is
right. Options: `-MaxTotalMB 4096` (largest paste allowed), `-AllApps` (intercept
`Ctrl+V` in every app instead of only Explorer and the desktop).

## Use

Copy in Finder with `Cmd+C`, paste in Windows Explorer with `Ctrl+V`. That's it.

- Pastes above 50 MB show a tray notification while downloading.
- The receiver runs in the Windows tray (menu: *Abrir log*, *Sair*).
- Logs: Mac `~/Library/Logs/deskflow-files.log`, Windows `%APPDATA%\deskflow-files\receiver.log`.

## Disable, revoke, uninstall

| What                              | Mac                                    | Windows                                                       |
|-----------------------------------|----------------------------------------|---------------------------------------------------------------|
| Pause until next login/restart    | `./disable.sh` then `./enable.sh`      | Tray icon → *Sair* (restart: `enable.ps1`)                    |
| Turn off (no autostart), keep config | `./disable.sh`                      | `powershell -ExecutionPolicy Bypass -File disable.ps1`        |
| Turn back on                      | `./enable.sh`                          | `powershell -ExecutionPolicy Bypass -File enable.ps1`         |
| See / revoke paired PCs           | `./pair.sh --list`, delete the PC's line in `trusted-clients` | —                                   |
| Close an open pairing window      | `./pair.sh --close`                    | —                                                             |
| Uninstall completely              | `./uninstall.sh`                       | `powershell -ExecutionPolicy Bypass -File uninstall.ps1`      |

`disable.sh` stops the Mac agent, so nothing listens on the network until `enable.sh`.
Revoking takes effect on the next connection; no restart needed.

## Configuration

| Side    | File                                                       | Keys                                                                    |
|---------|------------------------------------------------------------|-------------------------------------------------------------------------|
| Mac     | `~/Library/Application Support/deskflow-files/config.json` | `port`, `maxTotalMB`, `identityPassword` (of `server.p12`)              |
| Mac     | `~/Library/Application Support/deskflow-files/trusted-clients` | one paired PC fingerprint per line (`#` starts a comment)           |
| Windows | `%APPDATA%\deskflow-files\config.ini`                      | `server`, `serverFingerprint`, `clientThumbprint`, `maxTotalMB`, `allApps` |

After editing, restart: `./install.sh` again on the Mac; *Sair* in the tray and
`enable.ps1` on Windows.

## Upgrading from the token version

Versions before mutual TLS used a shared token. Run `./install.sh` on the Mac (it
creates the certificate and drops the token), then `./pair.sh`, then `install.ps1`
on Windows with `-ServerFingerprint` instead of `-Token`.

## Limitations

- Mac → Windows only.
- Pasting large files over Wi-Fi takes a while; Explorer receives the files only after
  the download finishes.
- Downloaded copies stay in `%TEMP%\deskflow-files` for a day, then are deleted.

## License

MIT
