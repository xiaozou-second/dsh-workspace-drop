/** Per-user Windows Explorer menu for handing a folder to the running app. */

import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { join } from 'node:path'

const KEY_NAME = 'DSH.OpenInDsh'

function powershellPath() {
  const root = process.env.SystemRoot || 'C:\\Windows'
  const candidate = join(root, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
  return existsSync(candidate) ? candidate : 'powershell.exe'
}

/**
 * Whether this Host is the child of the packaged Desktop application.
 * A CLI or plain Web host has no parent IPC channel.
 * @returns true inside DeepSeek Harness Desktop.
 */
export function isDesktopHost() {
  return process.platform === 'win32'
    && process.connected === true
    && typeof process.send === 'function'
}

/**
 * Menu text for the operating system language, unless configured.
 * @returns a localized Explorer verb label.
 */
export function defaultMenuLabel() {
  let locale = 'en'
  try {
    locale = Intl.DateTimeFormat().resolvedOptions().locale || 'en'
  } catch { /* no ICU locale */ }
  return String(locale).toLowerCase().startsWith('zh') ? '\u5728 DSH \u4e2d\u6253\u5f00' : 'Open in DSH'
}

/**
 * Absolute paths of the installed helper and its marker.
 * @param {string} helperDir - helper directory under the intake directory.
 * @returns helper artifact paths.
 */
export function menuArtifacts(helperDir) {
  return {
    helper: join(helperDir, 'open-in-dsh.vbs'),
    marker: join(helperDir, 'helper.json'),
    helperDir,
  }
}

/**
 * Whether an Explorer menu install is present on disk.
 * @param {string} helperDir - helper directory under the intake directory.
 * @returns true when either artifact exists.
 */
export function hasMenuArtifacts(helperDir) {
  const artifacts = menuArtifacts(helperDir)
  return existsSync(artifacts.helper) || existsSync(artifacts.marker)
}

function runPowerShell(script, args, timeoutMs) {
  return new Promise((resolve) => {
    let child
    try {
      child = spawn(powershellPath(), [
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script, ...args,
      ], { windowsHide: true })
    } catch (error) {
      resolve({ ok: false, error: String(error && error.message || error) })
      return
    }
    let stdout = ''
    let stderr = ''
    let settled = false
    const finish = (result) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      resolve(result)
    }
    const timer = setTimeout(() => {
      try { child.kill() } catch { /* already gone */ }
      finish({ ok: false, error: 'timeout' })
    }, timeoutMs)
    child.stdout?.on('data', (chunk) => { stdout += chunk })
    child.stderr?.on('data', (chunk) => { stderr += chunk })
    child.on('error', (error) => finish({ ok: false, error: String(error && error.message || error) }))
    child.on('close', (code) => finish({ ok: code === 0, code, stdout, stderr }))
  })
}

function lastJsonLine(text) {
  if (typeof text !== 'string') return undefined
  const lines = text.split(/\r?\n/u).map((line) => line.trim()).filter((line) => line !== '')
  for (let index = lines.length - 1; index >= 0; index -= 1) {
    try { return JSON.parse(lines[index]) } catch { /* keep looking */ }
  }
  return undefined
}

/**
 * Install or refresh the Explorer verb for one user.
 * @param {object} options - install options.
 * @param {string} options.pluginDir - package directory holding tools/.
 * @param {string} options.helperDir - helper directory under the intake directory.
 * @param {string} options.queueDir - queue directory written by the helper.
 * @param {string} options.appExe - Desktop executable to launch, or empty.
 * @param {string} options.label - Explorer verb label.
 * @param {boolean} options.background - add the folder-background verb.
 * @param {{ info?: Function, warn?: Function }} [options.log] - Host logger.
 * @returns {Promise<boolean>} whether the menu is installed.
 */
export async function installMenu(options) {
  const script = join(options.pluginDir, 'tools', 'install-menu.ps1')
  const args = [
    '-HelperDir', options.helperDir,
    '-QueueDir', options.queueDir,
    '-AppExe', options.appExe ?? '',
    '-Label', options.label,
    '-KeyName', KEY_NAME,
  ]
  if (options.background) args.push('-Background')
  const result = await runPowerShell(script, args, 30000)
  const report = lastJsonLine(result.stdout)
  if (result.ok && report?.installed === true) {
    options.log?.info?.('Explorer menu installed (' + report.keys.join(', ') + ')')
    return true
  }
  options.log?.warn?.('Explorer menu install failed: ' + (report?.error ?? result.error ?? result.stderr ?? ('exit ' + String(result.code))))
  return false
}

/**
 * Remove the Explorer verb and helper files for one user.
 * @param {object} options - remove options.
 * @param {string} options.pluginDir - package directory holding tools/.
 * @param {string} options.helperDir - helper directory under the intake directory.
 * @param {{ info?: Function, warn?: Function }} [options.log] - Host logger.
 * @returns {Promise<boolean>} whether the menu is absent afterwards.
 */
export async function removeMenu(options) {
  const script = join(options.pluginDir, 'tools', 'remove-menu.ps1')
  const result = await runPowerShell(script, ['-HelperDir', options.helperDir, '-KeyName', KEY_NAME], 30000)
  const report = lastJsonLine(result.stdout)
  if (result.ok && report?.removed === true) {
    options.log?.info?.('Explorer menu removed')
    return true
  }
  options.log?.warn?.('Explorer menu removal failed: ' + (report?.error ?? result.error ?? result.stderr ?? ('exit ' + String(result.code))))
  return false
}
