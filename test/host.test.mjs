/** Host-half checks: option normalization and the intake queue. */

import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { normalizeConfig } from '../lib/config.js'
import { decodeQueuePath, drainQueue } from '../lib/intake.js'

const NO_LOG = { info: () => {}, warn: () => {} }

function tempDir(t) {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-workspace-drop-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return dir
}

test('config defaults are stable', () => {
  assert.deepEqual(normalizeConfig(undefined), {
    explorerMenu: 'auto',
    backgroundMenu: false,
    menuLabel: '',
    intakeDirectory: '',
    pollMs: 500,
    drag: true,
    appExe: '',
  })
})

test('config accepts booleans, strings and clamps pollMs', () => {
  assert.equal(normalizeConfig({ explorerMenu: true }).explorerMenu, true)
  assert.equal(normalizeConfig({ explorerMenu: 'off' }).explorerMenu, false)
  assert.equal(normalizeConfig({ explorerMenu: 'yes' }).explorerMenu, true)
  assert.equal(normalizeConfig({ explorerMenu: 'nonsense' }).explorerMenu, 'auto')
  assert.equal(normalizeConfig({ pollMs: 1 }).pollMs, 100)
  assert.equal(normalizeConfig({ pollMs: 999999 }).pollMs, 10000)
  assert.equal(normalizeConfig({ pollMs: 250.6 }).pollMs, 251)
  assert.equal(normalizeConfig({ pollMs: '750' }).pollMs, 500)
  assert.equal(normalizeConfig({ menuLabel: '  Open in DSH  ' }).menuLabel, 'Open in DSH')
  assert.equal(normalizeConfig({ drag: false }).drag, false)
  assert.equal(normalizeConfig({ appExe: '  C:\\Tools\\DSH.exe  ' }).appExe, 'C:\\Tools\\DSH.exe')
})

test('queue paths decode from UTF-16LE, UTF-16BE and UTF-8', () => {
  const text = 'E:\\work\\\u4e2d\u6587\u76ee\u5f55'
  const le = Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(text, 'utf16le')])
  assert.equal(decodeQueuePath(le), text)
  const be = Buffer.concat([Buffer.from([0xfe, 0xff]), Buffer.from(text, 'utf16le').swap16()])
  assert.equal(decodeQueuePath(be), text)
  assert.equal(decodeQueuePath(Buffer.from(text, 'utf8')), text)
  assert.equal(decodeQueuePath(Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from(text, 'utf8')])), text)
  assert.equal(decodeQueuePath(Buffer.from(text, 'utf16le')), text)
})

function queueFixture(t) {
  const home = tempDir(t)
  const intake = join(home, 'workspace-intake')
  const queue = join(intake, 'queue')
  mkdirSync(queue, { recursive: true })
  return { home, intake, queue }
}

test('drainQueue registers valid folders and archives failures', async (t) => {
  const { intake, queue } = queueFixture(t)
  const valid = join(intake, 'valid')
  mkdirSync(valid)
  const added = []
  const registry = { create: async (path) => { added.push(path) } }
  const utf16 = (text) => Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(text, 'utf16le')])
  writeFileSync(join(queue, '1.path'), utf16(valid))
  writeFileSync(join(queue, '2.path'), utf16(join(intake, 'missing')))
  writeFileSync(join(queue, '3.path'), utf16('relative\\folder'))
  writeFileSync(join(queue, '4.path'), utf16(''))
  writeFileSync(join(queue, 'ignored.txt'), utf16(valid))
  const summary = await drainQueue({ dir: queue, registry, log: NO_LOG })
  assert.deepEqual(added, [valid])
  assert.deepEqual(summary, { processed: 4, registered: 1, failed: 3 })
  const failed = readFileSync(join(intake, 'failed', '2.path'))
  assert.match(decodeQueuePath(failed), /missing/u)
  assert.ok(!existsSync(queue, '1.path'))
  assert.ok(existsSync(queue, 'ignored.txt'))
})

function existsSync(dir, name) {
  try {
    readFileSync(join(dir, name))
    return true
  } catch {
    return false
  }
}
