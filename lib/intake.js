/** Host intake queue: folder paths written by the Explorer helper. */

import { mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, unlinkSync } from 'node:fs'
import { basename, dirname, isAbsolute, join } from 'node:path'

const SUFFIX = '.path'

/**
 * Decode one queue file: the helper writes UTF-16LE, but UTF-8 (with or
 * without BOM) and UTF-16BE are accepted as well.
 * @param {Buffer} buffer - raw file bytes.
 * @returns decoded text without a leading BOM.
 */
export function decodeQueuePath(buffer) {
  if (buffer.length >= 2 && buffer[0] === 0xff && buffer[1] === 0xfe) {
    return buffer.toString('utf16le', 2)
  }
  if (buffer.length >= 2 && buffer[0] === 0xfe && buffer[1] === 0xff) {
    const swapped = Buffer.from(buffer)
    swapped.swap16()
    return swapped.toString('utf16le', 2)
  }
  // UTF-16LE without a BOM still has a NUL in every other byte for its ASCII
  // half; a UTF-8 path cannot contain one.
  const limit = Math.min(buffer.length, 128)
  for (let index = 1; index < limit; index += 2) {
    if (buffer[index] === 0) return buffer.toString('utf16le')
  }
  return buffer.toString('utf8').replace(/^\uFEFF/, '')
}

function isQueueFile(name) {
  return name.toLowerCase().endsWith(SUFFIX)
}

/** Canonical-enough comparison key for duplicate paths in one batch. */
function pathKey(value) {
  return value.replace(/[\\/]+$/, '').toLowerCase()
}

/**
 * Move an unusable queue file into the sibling failed directory.
 * @param {string} file - queue file.
 * @param {string} failedDir - destination directory.
 */
function archiveFailed(file, failedDir) {
  try {
    mkdirSync(failedDir, { recursive: true })
    renameSync(file, join(failedDir, basename(file)))
  } catch {
    try { unlinkSync(file) } catch { /* already gone */ }
  }
}

/**
 * Read one queue file, or undefined when it vanished.
 * @param {string} file - queue file.
 * @returns trimmed path text, or undefined.
 */
function readClaimed(file) {
  let buffer
  try {
    buffer = readFileSync(file)
  } catch {
    return undefined
  }
  return decodeQueuePath(buffer).trim()
}

/**
 * Remove one handled queue file; already gone is success.
 * @param {string} file - queue file.
 */
function dropFile(file) {
  try { unlinkSync(file) } catch { /* another drain won */ }
}

/**
 * Drain every queued folder into the workspace registry.
 *
 * One pass claims queue files before awaiting the registry, so overlapping
 * calls cannot register the same path twice. Invalid paths are archived under
 * ../failed rather than retried forever.
 * @param {object} options - drain options.
 * @param {string} options.dir - queue directory.
 * @param {{ create: (path: string) => Promise<unknown> }} options.registry - workspace registry.
 * @param {{ info?: Function, warn?: Function }} [options.log] - Host logger.
 * @returns {{ processed: number, registered: number, failed: number }} pass summary.
 */
export async function drainQueue(options) {
  const { dir, registry, log } = options
  let names
  try {
    names = readdirSync(dir).sort()
  } catch {
    return { processed: 0, registered: 0, failed: 0 }
  }
  const failedDir = join(dirname(dir), 'failed')
  const seen = new Set()
  const summary = { processed: 0, registered: 0, failed: 0 }
  for (const name of names) {
    if (!isQueueFile(name)) continue
    const file = join(dir, name)
    try {
      if (!statSync(file).isFile()) continue
    } catch {
      continue
    }
    const path = readClaimed(file)
    if (path === undefined) continue
    summary.processed += 1
    if (path === '') {
      summary.failed += 1
      log?.warn?.('ignored an empty intake file')
      dropFile(file)
      continue
    }
    if (!isAbsolute(path)) {
      summary.failed += 1
      log?.warn?.('ignored a non-absolute intake path: ' + path)
      archiveFailed(file, failedDir)
      continue
    }
    const key = pathKey(path)
    if (seen.has(key)) {
      dropFile(file)
      continue
    }
    seen.add(key)
    try {
      const stat = statSync(path)
      if (!stat.isDirectory()) throw new Error('not a directory')
    } catch {
      summary.failed += 1
      log?.warn?.('ignored a missing intake directory: ' + path)
      archiveFailed(file, failedDir)
      continue
    }
    try {
      await registry.create(path)
      summary.registered += 1
      dropFile(file)
      log?.info?.('added workspace from the Explorer queue: ' + path)
    } catch (error) {
      summary.failed += 1
      log?.warn?.('could not add a queued workspace: ' + String(error && error.message || error))
      archiveFailed(file, failedDir)
    }
  }
  return summary
}
