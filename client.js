/**
 * Browser half of workspace-drop: drop a folder anywhere in the Desktop window
 * (outside the chat composer) to register it as a workspace.
 *
 * The Desktop preload exposes window.__DSH_HOST_PATHS__.pathFor(file). A
 * served Web page has no such bridge, so those listeners stay dormant there
 * and the composer keeps its own file-drop behaviour.
 */
window.__ModuleLoader__.load({
  id: '@xiaozou-wine/workspace-drop',
  factory() {
    const NS = 'workspace-drop'
    const LAYER_CLASS = 'dsh-workspace-drop-layer'
    const TOAST_CLASS = 'dsh-workspace-drop-toast'
    const STYLE_ATTR = 'data-workspace-drop-style'
    const COMPOSER_SELECTOR = '[data-composer-card]'
    const TOAST_MS = 4200
    const ERROR_MS = 6400

    const en = {
      overlayTitle: 'Add this folder as a workspace',
      overlayHint: 'Drop anywhere except the chat composer',
      overlayMulti: 'Add {count} folders as workspaces',
      added: 'Workspace added: {title}',
      addedMany: 'Added {count} workspaces',
      exists: 'Already in the workspace list: {title}',
      existsMany: 'All {count} folders are already workspaces',
      partial: 'Added {added}, could not add {failed}',
      failed: 'Could not add the workspace',
      unavailable: 'This window cannot read the folder path; use the Desktop app',
    }
    const zh = {
      overlayTitle: '松开以添加工作区',
      overlayHint: '拖到窗口任意位置即可（聊天输入框除外）',
      overlayMulti: '松开以添加 {count} 个工作区',
      added: '已添加工作区：{title}',
      addedMany: '已添加 {count} 个工作区',
      exists: '工作区已在列表中：{title}',
      existsMany: '这 {count} 个文件夹都已经在工作区列表中',
      partial: '已添加 {added} 个，{failed} 个失败',
      failed: '无法添加工作区',
      unavailable: '当前窗口无法读取文件夹路径，请使用桌面版',
    }

    const FOLDER_SVG = '<svg class="dsh-workspace-drop-illustration" width="115" height="84" viewBox="0 0 115 84" fill="none" aria-hidden="true">'
      + '<path d="M13 27a8 8 0 0 1 8-8h20l8 9h45a8 8 0 0 1 8 8v3H13v-12Z" fill="#679EFE"/>'
      + '<rect x="13" y="34" width="89" height="42" rx="10" fill="#3964FE"/>'
      + '<rect x="13" y="34" width="89" height="42" rx="10" fill="white" fill-opacity=".06"/>'
      + '<path d="M57.5 45v20M47.5 55h20" stroke="white" stroke-width="4" stroke-linecap="round"/>'
      + '</svg>'

    const CSS = [
      '.dsh-workspace-drop-layer {',
      '  position: fixed;',
      '  inset: 0;',
      '  z-index: 1002;',
      '  display: flex;',
      '  align-items: center;',
      '  justify-content: center;',
      '  pointer-events: none;',
      '  background-color: var(--dsw-alias-bg-mask-drop, rgba(20, 22, 28, 0.32));',
      '  backdrop-filter: blur(10px);',
      '  animation: dsh-workspace-drop-fade 160ms ease-out;',
      '}',
      '.dsh-workspace-drop-layer[data-open="false"] { display: none; }',
      '@keyframes dsh-workspace-drop-fade { from { opacity: 0; } to { opacity: 1; } }',
      '@media (prefers-reduced-motion: reduce) { .dsh-workspace-drop-layer { animation: none; } }',
      '.dsh-workspace-drop-card {',
      '  display: flex;',
      '  flex-direction: column;',
      '  align-items: center;',
      '  margin-top: -3%;',
      '  padding: 0 40px;',
      '  color: var(--dsw-alias-label-primary, #1f2329);',
      '  text-align: center;',
      '  font-family: var(--dsw-font-family, inherit);',
      '}',
      '.dsh-workspace-drop-illustration { width: 115px; height: 84px; }',
      '.dsh-workspace-drop-title { margin-top: 16px; font: var(--dsw-font-l-20, 600 20px/28px sans-serif); }',
      '.dsh-workspace-drop-hint { margin-top: 10px; font: var(--dsw-font-s-14, 400 14px/20px sans-serif); color: var(--dsw-alias-label-tertiary, #6b7688); }',
      '.dsh-workspace-drop-toast {',
      '  position: fixed;',
      '  left: 50%;',
      '  bottom: 28px;',
      '  z-index: 2900;',
      '  box-sizing: border-box;',
      '  max-width: min(520px, calc(100vw - 48px));',
      '  padding: 9px 14px;',
      '  border-radius: var(--dsw-radius-md, 10px);',
      '  background: var(--dsw-alias-tooltip-bg, #212123);',
      '  box-shadow: var(--dsw-elevation-prominent, 0 8px 24px rgba(0, 0, 0, 0.15));',
      '  color: var(--dsw-alias-toast-label, #fff);',
      '  font-family: var(--dsw-font-family, inherit);',
      '  font-size: 13px;',
      '  line-height: 19px;',
      '  transform: translateX(-50%);',
      '  pointer-events: none;',
      '  opacity: 0;',
      '  transition: opacity 120ms ease-out;',
      '}',
      '.dsh-workspace-drop-toast[data-open="true"] { opacity: 1; }',
      '.dsh-workspace-drop-toast[data-tone="success"] { border-left: 3px solid var(--dsw-alias-state-business-primary, #22a06b); }',
      '.dsh-workspace-drop-toast[data-tone="error"] { border-left: 3px solid var(--dsw-alias-state-error-primary, #e5484d); }',
      '.dsh-workspace-drop-toast[data-tone="info"] { border-left: 3px solid var(--dsw-alias-brand-primary, #4d6bfe); }',
    ].join('\n')

    const readConfig = () => {
      const value = globalThis.__DSH_WORKSPACE_DROP__
      return value !== null && typeof value === 'object' ? value : {}
    }
    const pathBridge = () => {
      const bridge = globalThis.__DSH_HOST_PATHS__
      return bridge !== null && typeof bridge === 'object' && typeof bridge.pathFor === 'function' ? bridge : undefined
    }
    const composerTarget = (node) => node !== null && node !== undefined
      && typeof node.closest === 'function' && node.closest(COMPOSER_SELECTOR) !== null

    /**
     * Directory entries of a folder-only external drop, with their index into
     * dataTransfer.files; undefined for anything else (files, text, links,
     * mixed selections, browsers without the entry API).
     */
    const inspectTransfer = (transfer) => {
      if (transfer === null || transfer === undefined) return undefined
      let items
      try { items = Array.from(transfer.items || []) } catch { return undefined }
      if (items.length === 0) return undefined
      const directories = []
      let fileIndex = 0
      let files = 0
      for (const item of items) {
        if (item === null || typeof item !== 'object' || item.kind !== 'file') return undefined
        let entry
        try { entry = typeof item.webkitGetAsEntry === 'function' ? item.webkitGetAsEntry() : undefined } catch { entry = undefined }
        if (entry !== null && entry !== undefined && entry.isDirectory === true) directories.push({ fileIndex })
        else files += 1
        fileIndex += 1
      }
      if (directories.length === 0 || files > 0) return undefined
      return directories
    }

    const normalizePath = (value) => String(value).replace(/[\\/]+$/, '').replace(/\\/g, '/').toLowerCase()
    const samePath = (left, right) => normalizePath(left) === normalizePath(right)

    /**
     * Install the overlay, toast and document-level drop listeners.
     * @param context - resolved workspace service, translator and owning ctx.
     * @returns disposer for every node and listener.
     */
    function install(context) {
      if (typeof document === 'undefined' || document.body === null) return () => {}
      const { workspaces, t } = context

      // An HMR reload leaves no stale copy on screen.
      for (const stale of document.querySelectorAll('.' + LAYER_CLASS + ', .' + TOAST_CLASS + ', style[' + STYLE_ATTR + ']')) stale.remove()

      const style = document.createElement('style')
      style.setAttribute(STYLE_ATTR, '')
      style.textContent = CSS
      document.head.appendChild(style)

      const layer = document.createElement('div')
      layer.className = LAYER_CLASS
      layer.setAttribute('data-open', 'false')
      layer.setAttribute('aria-hidden', 'true')
      layer.innerHTML = '<div class="dsh-workspace-drop-card">' + FOLDER_SVG
        + '<div class="dsh-workspace-drop-title" data-role="title"></div>'
        + '<div class="dsh-workspace-drop-hint" data-role="hint"></div></div>'
      document.body.appendChild(layer)
      const titleNode = layer.querySelector('[data-role="title"]')
      const hintNode = layer.querySelector('[data-role="hint"]')

      const toast = document.createElement('div')
      toast.className = TOAST_CLASS
      toast.setAttribute('role', 'status')
      toast.setAttribute('aria-live', 'polite')
      toast.setAttribute('data-open', 'false')
      document.body.appendChild(toast)

      let depth = 0
      let active = false
      let busy = false
      let toastTimer = 0

      const hideOverlay = () => {
        active = false
        depth = 0
        layer.setAttribute('data-open', 'false')
        layer.setAttribute('aria-hidden', 'true')
      }
      const showOverlay = (count) => {
        titleNode.textContent = count > 1 ? t('overlayMulti', { count }) : t('overlayTitle')
        hintNode.textContent = t('overlayHint')
        layer.setAttribute('data-open', 'true')
        layer.setAttribute('aria-hidden', 'false')
      }
      const hideToast = () => { toast.setAttribute('data-open', 'false') }
      const showToast = (tone, text, ms) => {
        window.clearTimeout(toastTimer)
        toast.textContent = text
        toast.setAttribute('data-tone', tone)
        toast.setAttribute('data-open', 'true')
        toastTimer = window.setTimeout(hideToast, ms === undefined ? TOAST_MS : ms)
      }

      /**
       * Register every dropped folder, reporting one combined result.
       * @param folders - directory entries from inspectTransfer.
       * @param transfer - the drop DataTransfer carrying the File objects.
       */
      const addFolders = async (folders, transfer) => {
        if (busy) return
        const bridge = pathBridge()
        if (bridge === undefined) {
          showToast('error', t('unavailable'), ERROR_MS)
          return
        }
        const paths = []
        for (const folder of folders) {
          const file = transfer.files === undefined ? undefined : transfer.files[folder.fileIndex]
          if (file === undefined) continue
          let path = ''
          try { path = bridge.pathFor(file) } catch { path = '' }
          if (typeof path === 'string' && path !== '') paths.push(path)
        }
        if (paths.length === 0) {
          showToast('error', t('unavailable'), ERROR_MS)
          return
        }
        busy = true
        const added = []
        const existing = []
        let failed = 0
        try {
          for (const path of paths) {
            const snapshot = workspaces.list.getSnapshot()
            const known = (snapshot.items === undefined ? [] : snapshot.items).some((item) => samePath(item.path, path))
            try {
              const workspace = await workspaces.create({ path })
              if (known) existing.push(workspace.title)
              else added.push(workspace.title)
            } catch (error) {
              failed += 1
              console.warn('[workspace-drop] could not add ' + path, error)
            }
          }
        } finally {
          busy = false
        }
        if (failed > 0) {
          showToast('error', t('partial', { added: added.length + existing.length, failed }), ERROR_MS)
          return
        }
        if (added.length === 1) showToast('success', t('added', { title: added[0] }))
        else if (added.length > 1) showToast('success', t('addedMany', { count: added.length }))
        else if (existing.length === 1) showToast('info', t('exists', { title: existing[0] }))
        else if (existing.length > 1) showToast('info', t('existsMany', { count: existing.length }))
      }

      const onDragEnter = (event) => {
        if (pathBridge() === undefined || composerTarget(event.target)) return
        const folders = inspectTransfer(event.dataTransfer)
        if (folders === undefined) return
        event.preventDefault()
        event.stopImmediatePropagation()
        depth += 1
        if (active) return
        active = true
        showOverlay(folders.length)
      }
      const onDragOver = (event) => {
        if (!active) return
        event.preventDefault()
        event.stopImmediatePropagation()
        if (event.dataTransfer !== null && event.dataTransfer !== undefined) event.dataTransfer.dropEffect = 'copy'
      }
      const onDragLeave = (event) => {
        if (!active) return
        depth = Math.max(0, depth - 1)
        const outside = event.clientX <= 0 || event.clientY <= 0
          || event.clientX >= window.innerWidth || event.clientY >= window.innerHeight
        if (depth === 0 || (event.target === document.documentElement && outside)) hideOverlay()
      }
      const onDrop = (event) => {
        const transfer = event.dataTransfer
        if (!active) {
          // Some Chromium builds hide directory entries from dataTransfer until
          // the drop itself; claim a folder-only drop here even without an
          // overlay, so the feature never silently degrades to a file drop.
          if (transfer === null || transfer === undefined || pathBridge() === undefined || composerTarget(event.target)) return
          const lateFolders = inspectTransfer(transfer)
          if (lateFolders === undefined) return
          event.preventDefault()
          event.stopImmediatePropagation()
          hideOverlay()
          releaseForeignDrop()
          void addFolders(lateFolders, transfer)
          return
        }
        event.preventDefault()
        event.stopImmediatePropagation()
        const folders = inspectTransfer(transfer)
        hideOverlay()
        releaseForeignDrop()
        if (folders === undefined || transfer === null || transfer === undefined) return
        void addFolders(folders, transfer)
      }
      /**
       * Clear the page's own file-drop owner after we consume its drop. It can
       * have counted this drag as active from a dragenter whose directory
       * entries were not readable yet; without this synthetic dragend its
       * full-page "drag files here" overlay would stay up with no way to close.
       */
      const releaseForeignDrop = () => {
        try {
          window.dispatchEvent(new DragEvent('dragend', { bubbles: true }))
        } catch {
          try { window.dispatchEvent(new Event('dragend')) } catch { /* no drag events */ }
        }
      }
      const onDragEnd = () => { if (active) hideOverlay() }
      /** Escape also dismisses a foreign drop overlay left behind by a lost drop. */
      const onKeyDown = (event) => {
        if (event.key !== 'Escape' && event.key !== 'Esc') return
        if (active) hideOverlay()
        releaseForeignDrop()
      }

      const listeners = [
        ['dragenter', onDragEnter],
        ['dragover', onDragOver],
        ['dragleave', onDragLeave],
        ['drop', onDrop],
        ['keydown', onKeyDown],
      ]
      for (const pair of listeners) window.addEventListener(pair[0], pair[1], true)
      window.addEventListener('dragend', onDragEnd, true)
      window.addEventListener('blur', onDragEnd)

      return () => {
        for (const pair of listeners) window.removeEventListener(pair[0], pair[1], true)
        window.removeEventListener('dragend', onDragEnd, true)
        window.removeEventListener('blur', onDragEnd)
        window.clearTimeout(toastTimer)
        style.remove()
        layer.remove()
        toast.remove()
      }
    }

    return {
      inject: ['workspaces', 'locale'],
      apply(ctx) {
        if (readConfig().drag === false) return
        ctx.effect(() => ctx.locale.register(NS, { en, zh }), 'workspace-drop: dictionaries')
        const t = ctx.locale.bind(NS)
        ctx.effect(() => install({ workspaces: ctx.workspaces, t }), 'workspace-drop: folder drop')
      },
    }
  },
})
