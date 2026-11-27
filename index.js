/**
 * Host half of workspace-drop.
 *
 * Two jobs, both local and silent:
 * - drain the intake queue that the Explorer helper writes, registering each
 *   dropped or right-clicked folder through ctx.workspaceRegistry;
 * - keep the per-user Explorer verb in sync with the plugin configuration
 *   (Windows / Desktop only unless config forces it).
 */

import { existsSync, mkdirSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { normalizeConfig } from './lib/config.js'
import { drainQueue } from './lib/intake.js'
import {
  defaultMenuLabel, hasMenuArtifacts, installMenu, isDesktopHost, removeMenu,
} from './lib/shell-menu.js'

export const name = 'workspace-drop'

/** The registry must be ready before the first queued folder can be added. */
export const inject = ['workspaceRegistry']

const PLUGIN_DIR = dirname(fileURLToPath(import.meta.url))

/** Global the browser half reads the drag option from. */
const CONFIG_GLOBAL = '__DSH_WORKSPACE_DROP__'

/**
 * Build the Host logger from the composition, falling back to the console.
 * @param {import('@deepseek-ai/cordis').Context} ctx - Host context.
 * @returns {{ info: Function, warn: Function }} logger sink.
 */
function makeLog(ctx) {
  const write = (level, message) => {
    try {
      const logger = typeof ctx.logger === 'function' ? ctx.logger('workspace-drop') : undefined
      const sink = logger?.[level]
      if (typeof sink === 'function') {
        sink.call(logger, message)
        return
      }
    } catch { /* a missing logger must not break the plugin */ }
    const consoleSink = level === 'warn' ? console.warn : console.log
    consoleSink('[workspace-drop] ' + message)
  }
  return {
    info: (message) => write('info', message),
    warn: (message) => write('warn', message),
  }
}

/**
 * Resolve the Harness home directory.
 * @returns absolute DSH home path.
 */
function resolveHome() {
  const configured = typeof process.env.DSH_HOME === 'string' ? process.env.DSH_HOME.trim() : ''
  return configured === '' ? join(homedir(), '.dsh') : configured
}

/**
 * Resolve the configured intake directory against the Harness home.
 * @param {string} value - configured path, possibly empty or relative.
 * @param {string} home - Harness home.
 * @returns absolute intake directory.
 */
function resolveIntake(value, home) {
  if (value === '') return join(home, 'workspace-intake')
  return isAbsolute(value) ? value : resolve(home, value)
}

/** Executables that are runtimes rather than the Desktop GUI. */
const NON_GUI_EXECUTABLE = /^(?:node|electron|npx|pnpm|python|pythonw|pwsh|powershell|wscript|cscript|mshta)(?:\.exe)?$/iu

/** Whether a path names a plausible Desktop GUI executable. */
function isGuiExecutable(value) {
  if (typeof value !== 'string' || value === '' || !/\.exe$/iu.test(value)) return false
  if (NON_GUI_EXECUTABLE.test(value.split(/[\\/]/u).pop() ?? '')) return false
  return existsSync(value)
}

/**
 * The GUI executable the Explorer helper should launch, or empty when this
 * Host cannot name one (a plain Web host outside Desktop). The helper only
 * enqueues when this is empty; the menu still works for a running app.
 * @param {string} configured - explicit appExe option.
 * @returns absolute executable path or ''.
 */
function launchExecutable(configured) {
  if (configured !== '') return isGuiExecutable(configured) ? configured : ''
  if (isDesktopHost() && isGuiExecutable(process.execPath)) return process.execPath
  const environment = process.env.DSH_DESKTOP_NODE_EXECUTABLE
  return isGuiExecutable(environment) ? environment : ''
}

/**
 * Install the browser half's queue drain and the Explorer menu for this Host.
 * @param {import('@deepseek-ai/cordis').Context} ctx - Host context.
 * @param {unknown} config - row config from cordis.patch.yml.
 */
export function apply(ctx, config) {
  const options = normalizeConfig(config)
  const log = makeLog(ctx)
  const home = resolveHome()
  const intakeDir = resolveIntake(options.intakeDirectory, home)
  const queueDir = join(intakeDir, 'queue')
  const helperDir = join(intakeDir, 'bin')

  // A feeder can write before the Explorer menu is ever installed.
  try {
    mkdirSync(queueDir, { recursive: true })
  } catch (error) {
    log.warn('intake directory unavailable: ' + String(error && error.message || error))
  }

  // The browser half only needs to know whether drop-to-add is enabled.
  ctx.on('webserver/index-inject', (table) => {
    table.push({ kind: 'global', name: CONFIG_GLOBAL, value: { drag: options.drag } })
  })

  /**
   * Reconcile the Explorer verb with configuration and host kind. Deferred
   * after startup: the menu is not needed to serve the page.
   */
  const syncMenu = async () => {
    if (process.platform !== 'win32') return
    const desktop = isDesktopHost()
    if (options.explorerMenu === false) {
      if (hasMenuArtifacts(helperDir)) await removeMenu({ pluginDir: PLUGIN_DIR, helperDir, log })
      return
    }
    if (options.explorerMenu === 'auto' && !desktop) {
      log.info('Explorer menu skipped: this Host is not the Desktop app')
      return
    }
    const label = options.menuLabel === '' ? defaultMenuLabel() : options.menuLabel
    await installMenu({
      pluginDir: PLUGIN_DIR,
      helperDir,
      queueDir,
      appExe: launchExecutable(options.appExe),
      label,
      background: options.backgroundMenu,
      log,
    })
  }

  ctx.effect(() => {
    const timer = setTimeout(() => { void syncMenu() }, 2000)
    if (typeof timer.unref === 'function') timer.unref()
    return () => clearTimeout(timer)
  }, 'workspace-drop: Explorer menu')

  ctx.effect(() => {
    let stopped = false
    let draining = false
    const drain = async () => {
      if (stopped || draining) return
      draining = true
      try {
        await drainQueue({ dir: queueDir, registry: ctx.workspaceRegistry, log })
      } catch (error) {
        log.warn('intake drain failed: ' + String(error && error.message || error))
      } finally {
        draining = false
      }
    }
    void drain()
    const timer = setInterval(() => { void drain() }, options.pollMs)
    if (typeof timer.unref === 'function') timer.unref()
    return () => {
      stopped = true
      clearInterval(timer)
    }
  }, 'workspace-drop: intake queue')
}
