/** Option normalization for the workspace-drop Host half. */

export const DEFAULTS = Object.freeze({
  explorerMenu: 'auto',
  backgroundMenu: false,
  menuLabel: '',
  intakeDirectory: '',
  pollMs: 500,
  drag: true,
  appExe: '',
})

const POLL_MIN = 100
const POLL_MAX = 10000

function boolean(value, fallback) {
  return typeof value === 'boolean' ? value : fallback
}

/** 'auto' installs only inside the Desktop app; true forces; false removes. */
function menu(value) {
  if (value === true || value === false) return value
  if (typeof value !== 'string') return 'auto'
  const normalized = value.trim().toLowerCase()
  if (normalized === 'true' || normalized === 'on' || normalized === 'yes') return true
  if (normalized === 'false' || normalized === 'off' || normalized === 'no') return false
  return 'auto'
}

/**
 * Keep only known options, falling back to defaults.
 * @param {unknown} raw - row config from cordis.patch.yml.
 * @returns normalized options.
 */
export function normalizeConfig(raw) {
  const source = raw !== null && typeof raw === 'object' ? raw : {}
  const pollMs = typeof source.pollMs === 'number' && Number.isFinite(source.pollMs)
    ? Math.min(POLL_MAX, Math.max(POLL_MIN, Math.round(source.pollMs)))
    : DEFAULTS.pollMs
  return {
    explorerMenu: menu(source.explorerMenu),
    backgroundMenu: boolean(source.backgroundMenu, DEFAULTS.backgroundMenu),
    menuLabel: typeof source.menuLabel === 'string' ? source.menuLabel.trim() : '',
    intakeDirectory: typeof source.intakeDirectory === 'string' ? source.intakeDirectory.trim() : '',
    pollMs,
    drag: boolean(source.drag, DEFAULTS.drag),
    appExe: typeof source.appExe === 'string' ? source.appExe.trim() : '',
  }
}
