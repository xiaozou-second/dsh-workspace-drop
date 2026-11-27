# How workspace-drop works

![The drop overlay](preview.svg)

## Two entry points, one registry

Both paths end in `ctx.workspaceRegistry.create(path)` on the Host, which is
the same durable registration the workspace picker uses: it canonicalizes the
path, returns an existing workspace unchanged for the same directory, and
never touches the folder itself. The Client learns about the row through the
normal workspace follow stream, so no refresh or navigation is needed.

## Drag and drop (browser half)

`client.js` registers capture-phase `dragenter` / `dragover` / `dragleave` /
`drop` listeners on `window`. A drag is claimed only when:

1. the Desktop preload exposes `window.__DSH_HOST_PATHS__.pathFor(file)`;
2. every item in the drag has `webkitGetAsEntry().isDirectory === true`;
3. the pointer is not over the chat composer (`[data-composer-card]`).

Claiming stops propagation before the attachment plugin's document-level
listeners see the drag, replaces the attachment overlay with the workspace
overlay, and resolves each dropped `File` through the preload bridge. The
browser half then calls `ctx.workspaces.create({ path })`, compares the path
against the current snapshot to distinguish new and already-registered rows,
and reports one toast. Files, mixed drags, text drags and composer drops are
left entirely to the existing UI.

The overlay and toast are plain DOM nodes with a plugin-owned stylesheet;
theme tokens (`--dsw-alias-*`) keep them correct in both themes. Every node
and listener is disposed with the plugin fiber, and a stale copy from an HMR
reload is removed before the new instance installs.

## Open in DSH (Host half)

On a Desktop Host (`process.connected` is true, i.e. the app forked this
process) the Host calls `tools/install-menu.ps1` two seconds after startup:

- the helper directory `<DSH_HOME>/workspace-intake/bin` receives a rendered
  `open-in-dsh.vbs` and a `helper.json` marker;
- the queue directory `<DSH_HOME>/workspace-intake/queue` is created;
- the per-user verb `HKCU\Software\Classes\Directory\shell\DSH.OpenInDsh`
  gets the localized label, the app icon, and a command that runs
  `wscript.exe //B <helper> "%1"`; optionally the same verb under
  `Directory\Background\shell` passes `%V`.

The helper runs hidden, writes the clicked folder path into the queue as a
UTF-16LE `.path` file, and starts the executable if it is not running. The
Host polls the queue (500 ms by default), decodes each file (UTF-16LE with or
without BOM, UTF-16BE, UTF-8), validates that the path is an absolute existing
directory, registers it, and deletes the file. Invalid entries move to
`<intakeDirectory>/failed` so they are not retried forever, and the failure is
logged through `ctx.logger("workspace-drop")`.

Menu reconciliation is idempotent: the installer overwrites the same keys on
every Desktop start, so a changed label or executable repairs itself. Setting
`explorerMenu: false` runs `tools/remove-menu.ps1`, which reads the marker and
deletes exactly the keys it recorded plus the helper files. The queue and its
pending paths are kept.

## Hosts and platforms

- Desktop, Windows: both halves active; the Explorer verb is installed.
- Web profile, Windows/macOS/Linux: the queue drain runs (so a helper can feed
  it), but `explorerMenu: auto` skips the Windows-only install.
- Browser tab: the Host still runs; only the preload-less browser half stays
  dormant for folder drops.
- `explorerMenu: true` forces installation from a non-Desktop host; use it only
  when `process.execPath` is the Desktop installation.

## Failure surface

- A missing or locked `install-menu.ps1`, an execution policy refusal, or a
  failed registry write logs one warning and leaves the queue working; the
  menu can be installed manually with the same script.
- A queue path that is no longer a directory is archived as failed, not
  silently dropped.
- A registry failure inside `create` is logged and the queue file is archived;
  the user can retry the menu click.
- Workspace creation is idempotent, so repeated clicks and repeated drops of
  the same folder produce one workspace, not duplicates.
- A drag whose directory entries only become readable at the drop consumes the
  drop after the page's own file-drop owner counted the drag; a synthetic
  dragend then clears that owner's full-page overlay. Escape also dismisses a
  drop overlay left behind by a lost or cancelled drop.
