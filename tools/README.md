# workspace-drop Windows shell integration

Windows-only helper tooling for the `workspace-drop` DSH plugin. The Host half
(`lib/shell-menu.js`) calls these scripts at plugin startup to install or remove
a **per-user** Explorer context-menu verb. Clicking the verb writes the folder
into a queue directory; the Host drains that queue and registers the folder as a
workspace, optionally launching the Desktop app first.

No administrator rights are needed. Only `HKCU` is written, nothing in `HKLM`,
no scheduled tasks, no downloads. Windows PowerShell 5.1 syntax only.

---

## Files

| File | Purpose |
| --- | --- |
| `open-in-dsh.vbs.tpl` | VBScript template rendered per install. Tokens: `@@QUEUE_DIR@@` and `@@APP_EXE@@` (documented at the top of the file). |
| `install-menu.ps1` | Creates the helper directory/queue, renders the VBS, writes `helper.json`, creates/refreshes the HKCU verb keys. Idempotent; cleans stale keys recorded by a previous marker. |
| `remove-menu.ps1` | Removes the recorded verb keys and the helper files; leaves the queue directory (and queued `*.path` files) alone. Idempotent. |
| `test-menu.ps1` | Disposable self-test (disposable `HKCU\...\DSH.WorkspaceDropSelfTest*` keys, temp directories, `-NoLaunch`). Prints PASS/FAIL and exits non-zero on failure. |

---

## Host invocation (exact)

The Host must spawn `powershell.exe` with an argument array (no shell), e.g.
Node `child_process.spawn` with `windowsHide: true`:

```text
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
  -File "<pluginDir>\tools\install-menu.ps1" \
  -HelperDir "<helperDir>" \
  -QueueDir "<queueDir>" \
  -AppExe "<absolute app exe or empty string>" \
  -Label "<menu label>" \
  -KeyName "DSH.OpenInDsh" \
  [-Background] [-NoLaunch]
```

```text
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
  -File "<pluginDir>\tools\remove-menu.ps1" \
  -HelperDir "<helperDir>" \
  -KeyName "DSH.OpenInDsh"
```

- Pass each value as its own argument (no manual quoting in JavaScript); Node
  quotes and passes Unicode paths correctly through `CreateProcessW`.
- `-AppExe ""` is valid: no launch, enqueue only.
- `-NoLaunch` forces an empty `@@APP_EXE@@` (test mode) even if `-AppExe` is set.
- Use `-ExecutionPolicy Bypass`; the user's policy may otherwise block local
  scripts (the machine may be locked down).
- Read **stdout** as UTF-8. Both scripts print exactly one JSON line. Ignore
  stderr; on failure the JSON `error` field carries the message.
- A 30 s process timeout is enough (typical runtime is ~0.5 s).
- The self-test can be run with exactly:
  `powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-menu.ps1`

### Stdout contract

`install-menu.ps1` exit 0:

```json
{"installed":true,"helper":"C:\\Users\\x\\.dsh\\workspace-intake\\bin\\open-in-dsh.vbs","queue":"C:\\Users\\x\\.dsh\\workspace-intake\\queue","keys":["HKCU:\\Software\\Classes\\Directory\\shell\\DSH.OpenInDsh"]}
```

`install-menu.ps1` failure (exit 1):

```json
{"installed":false,"error":"..."}
```

`remove-menu.ps1` (exit 0; missing keys/files are still success):

```json
{"removed":true,"keys":["HKCU:\\Software\\Classes\\Directory\\shell\\DSH.OpenInDsh","HKCU:\\Software\\Classes\\Directory\\Background\\shell\\DSH.OpenInDsh"]}
```

---

## Installed layout

```text
<intakeDir>\
  bin\
    open-in-dsh.vbs     UTF-16LE with BOM, rendered from the template
    helper.json         install marker, UTF-8 without BOM
  queue\               watched by the Host (config pollMs, default 500 ms)
    <name>.path         UTF-16LE with BOM, content = exact folder path
  failed\              created by the Host for unusable queue files
```

`helper.json` schema:

```json
{"version":1,"appExe":"C:\\...\\DSH.exe","queueDir":"C:\\...\\queue","keyName":"DSH.OpenInDsh","label":"Open in DSH","background":false}
```

- `appExe` is the effective launch target (`""` with `-NoLaunch` or when the
  Host cannot name an executable).
- `keyName` + `background` are authoritative for removal: `remove-menu.ps1`
  removes both `Directory` and `Directory\Background` scopes for the recorded
  name, so a changed `-Background` setting can never leave an orphan verb.
- The marker is written **last**; treat missing marker as "nothing installed".

## Registry layout (HKCU only)

```text
HKCU\Software\Classes\Directory\shell\DSH.OpenInDsh
    (Default)         REG_SZ  "Open in DSH"      <- verb label
    Icon              REG_SZ  "C:\...\DSH.exe",0 [only when AppExe non-empty]
    MultiSelectModel  REG_SZ  "Single"
    command
        (Default)     REG_SZ  wscript.exe //B "C:\...\bin\open-in-dsh.vbs" "%1"

HKCU\Software\Classes\Directory\Background\shell\DSH.OpenInDsh   (-Background only)
    (Default)         REG_SZ  "Open in DSH"
    Icon              REG_SZ  ...
    command
        (Default)     REG_SZ  wscript.exe //B "C:\...\bin\open-in-dsh.vbs" "%V"
```

`%1` is the selected folder, `%V` is the currently open folder for the
background verb. `MultiSelectModel=Single` keeps Explorer from passing several
paths to the helper.

## Helper behavior (`wscript.exe //B "<helper>" "<folder>"`)

- Missing/blank argument: silent no-op.
- Creates the queue directory recursively if it was deleted.
- Writes **one** unique `dsh-<timer>-<random>-<n>.path` file: content is exactly
  the folder path, **UTF-16LE with BOM, no trailing newline**. It first writes a
  `.tmp` file and renames it, so the Host cannot read a half-written file.
- When `@@APP_EXE@@` is non-empty **and exists**, launches it with window style 1
  and no wait (`WScript.Shell.Run`). Empty or missing exe: no launch.
- Never shows a console, message box or error popup; errors are swallowed and
  the process exits 0.

---

## Windows Explorer caveats

- **Windows 10**: the verb appears directly in the folder context menu (and in
  the folder-background menu with `-Background`).
- **Windows 11**: legacy verbs registered under `HKCU\Software\Classes\Directory\shell`
  are shown by Explorer, but in the **"Show more options"** (classic) menu, not in
  the new top-level menu. There is no supported HKCU-only way to add an item to
  the Windows 11 compact menu without a packaged shell extension.
- Explorer caches verbs. A changed label/icon usually appears after the next
  Explorer window opens; if not, restart Explorer or sign out/in. `SHChangeNotify`
  is not invoked (avoid writing outside the plugin's scope) - acceptable because
  install happens at app startup, before the user's next Explorer interaction.
- **VBScript availability**: the helper needs Windows Script Host
  (`wscript.exe`) with VBScript enabled. Windows 10 and current Windows 11 ship
  it enabled. On recent Windows 11 builds VBScript is a deprecated on-demand
  feature (24H2: enabled by default, can be removed/disabled by policy or by the
  user). If it is missing/disabled, the queue file is never written and a click
  silently does nothing. The Host should surface `helper.json`/`wscript.exe`
  checks in diagnostics rather than assuming clicks work.
- Rare stale-VBS failure mode: if antivirus blocks writing `open-in-dsh.vbs`,
  `install-menu.ps1` still returns `installed:false` with the error; the Host
  should log a warning and keep running (the rest of the plugin works).

## What the Host must handle

- **PowerShell availability / execution policy**: invoke
  `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe` (fall back to
  `powershell.exe`) with `-NoProfile -NonInteractive -ExecutionPolicy Bypass`.
- **App executable**: pass the real GUI executable (packaged Desktop app exe;
  bare `node.exe` would start nothing useful). Empty string is valid and means
  "enqueue only". The helper itself re-checks `FileExists` before launching.
- **Helper directory locked**: if another process holds `open-in-dsh.vbs`
  (rare: an Explorer click in flight), the install returns
  `installed:false`; a later retry succeeds. `remove-menu.ps1` tolerates locked
  files and still removes keys.
- **Marker lost**: without `helper.json`, `remove-menu.ps1` removes the
  `-KeyName` passed by the Host from both scopes, but cannot know a previous
  custom `KeyName`. Keep the key name stable or pass the old one explicitly.
- **Queue ownership**: the Host should create the queue directory (the installer
  does it) and must only read `*.path` files; `.tmp` files can appear while a
  helper process is writing and must be ignored.
- **Idempotency**: call install on every startup; it refreshes the marker/VBS
  and removes stale scopes. Call remove when the feature is disabled.
