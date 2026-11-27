# Workspace drop

A DeepSeek Harness bundle that adds a workspace without opening the directory
picker:

- **Drag a folder from File Explorer onto the DeepSeek Harness window** and it
  joins the workspace list. In the Desktop app, dropping a folder on the chat
  composer still becomes a file reference; drop it anywhere else to register
  it as a workspace.
- **Right-click a folder in Explorer and choose Open in DSH** (on Chinese
  Windows: 在 DSH 中打开). This registers that folder even when the window is
  in the background; if the app is not running it is launched first and the
  folder is waiting for it after startup.

![The drop overlay](docs/preview.svg)

## Install

The package is `@xiaozou-wine/workspace-drop`.

From the Web GUI: **Plugins -> Add plugin**, enter
`@xiaozou-wine/workspace-drop`, then enable the plugin.

From a terminal:

```bash
dsh plugin --profile desktop add @xiaozou-wine/workspace-drop
```

It needs DeepSeek Harness `>=0.2.2-rc.5` and Node.js `>=24.9.0`. Drag-to-add
works only inside the Desktop application, because only the Electron preload
exposes a dropped file's absolute path; a Web page in a normal browser refuses
folder drops and tells you why. The Explorer entry appears on Windows only.

## What it does

**Drop to add.** While a folder from Explorer is over the window, a full-size
overlay invites the drop. Releasing registers one workspace per dropped
folder through the same Host API the workspace picker uses, and a toast names
the result; dropping a folder that is already registered reports it instead of
creating a duplicate. Dropping *files* is untouched: the composer keeps its
attachment and file-reference behaviour, and a mixed drop (files and folders
together) is left to it as well. Dropping onto the chat composer is also left
to the composer, so a folder can still become a file reference there.

**Open in DSH.** On the Desktop app the Host half installs one per-user
Explorer verb (`HKCU`, no administrator rights). Clicking it writes the folder
path to a small intake queue under
`%USERPROFILE%\.dsh\workspace-intake\queue` and starts or focuses DeepSeek
Harness. The Host drains that queue within half a second and registers each
folder, so a right click while the app runs adds the workspace almost
immediately, and a right click with the app closed adds it as the app starts.

The Explorer menu is installed and refreshed on every Desktop start (it is
idempotent), and removed when the plugin is disabled. The plugin never moves,
renames, writes, or deletes a folder: it only records the directory as a
workspace. Nothing leaves the machine; no network request is made.

## Options

Override the row by id in the profile's `cordis.patch.yml`; a patch replaces
the whole config, so restate every key you keep:

```yaml
- id: workspace-drop
  name: '@xiaozou-wine/workspace-drop'
  config:
    explorerMenu: auto
    backgroundMenu: false
    menuLabel: ''
    intakeDirectory: ''
    pollMs: 500
    drag: true
    appExe: ''
```

| Key | Default | Meaning |
| --- | --- | --- |
| `explorerMenu` | `auto` | `auto` installs the Explorer verb only inside the Desktop app; `true` forces it (also from a custom Web or CLI host); `false` removes it. |
| `backgroundMenu` | `false` | Also add the verb to a folder's empty background context menu. |
| `menuLabel` | `''` | Explorer verb text. Empty picks 在 DSH 中打开 on Chinese systems and `Open in DSH` otherwise. |
| `intakeDirectory` | `''` | Helper and queue root; empty means `<DSH_HOME>/workspace-intake`. A relative path resolves against the Harness home. |
| `pollMs` | `500` | Queue drain interval in milliseconds (clamped to 100..10000). |
| `drag` | `true` | Set to `false` to keep the Explorer verb but leave drag-and-drop to the composer. |
| `appExe` | `''` | Absolute GUI executable the Explorer helper launches; empty uses the Desktop executable this Host runs in. Set it only for a custom install. |

## Places in the UI

The workspace list updates through the normal Host stream, so the new row is
visible as soon as the drop or queue entry is processed; the plugin adds no
settings page and no tool. The Explorer menu is per Windows user and is
independent of the DSH profile: removing it needs either disabling the plugin
(which runs the uninstall script) or, if the plugin is already gone, running
`tools/remove-menu.ps1` manually with the helper directory:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools/remove-menu.ps1 -HelperDir "$env:USERPROFILE\.dsh\workspace-intake\bin"
```

## Limits

- Windows 11 shows the entry under **Show more options** (the classic menu),
  because that is the per-user registry form a plugin can install without a
  packaged COM handler or administrator rights.
- The menu is installed by the Host for the current Windows user only. It is
  refreshed two seconds after the Desktop app starts; a manual registry edit
  is overwritten on the next start unless the plugin is disabled first.
- Folder drops are read from the Electron preload bridge
  (`__DSH_HOST_PATHS__.pathFor`). A normal browser tab, a remote Web client,
  or a non-Desktop host cannot resolve the path and therefore does not
  intercept folder drops.
- One drag registers every folder in it. A queue entry whose path disappeared
  before it is drained is moved to `<intakeDirectory>/failed` instead of
  being retried forever.
- The helper launches the app the plugin's own Host runs in. When the plugin
  runs in a custom host, set `explorerMenu: true` only if that host is the
  Desktop installation.
- If a file-drop overlay is ever left behind, press **Esc** (the plugin clears
  the stale drag state) or reload the page; dragging outside the composer on
  the Desktop app registers workspaces without leaving the attachment overlay.

## Files

| Path | Role |
| --- | --- |
| `index.js` | Host half: Explorer menu reconciliation and queue drain. |
| `lib/config.js` | Option normalization. |
| `lib/intake.js` | Queue decoding and folder registration. |
| `lib/shell-menu.js` | Invokes the PowerShell menu tooling at startup. |
| `client.js` | Browser half: drop overlay, folder detection, toasts. |
| `tools/install-menu.ps1` | Writes the helper and the per-user Explorer verb. |
| `tools/remove-menu.ps1` | Removes them. |
| `tools/open-in-dsh.vbs.tpl` | Hidden helper: appends one folder to the queue. |
| `cordis.patch.yml` | The Loader row the bundle inserts, with defaults. |
| `locale/en.json`, `locale/zh.json` | Plugin title, description and detail page. |

## Development

```bash
npm test
```

`test/host.test.mjs` runs the option and queue checks with Node's test runner.
The interactive halves are verified in an isolated DSH Web instance: the queue
is drained into the workspace registry, and a synthetic folder drop exercises
the browser half against the real workspace Remote API.

## License

MIT.