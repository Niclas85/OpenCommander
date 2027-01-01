import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { once } from 'node:events'

async function prepare(t, web = false) {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'oc-mcp-'))
  t.after(() => fs.rm(dir, { force: true, recursive: true }))
  const root = path.join(dir, 'local'),
    remote = path.join(dir, 'remote')
  await fs.mkdir(root)
  await fs.mkdir(remote)
  const options = {
    roots: [
      { name: 'A', path: root, write: true, move: true },
      { name: 'B', path: remote },
    ],
  }
  if (web) {
    const rclone = (options.rclone = process.env.OC_TEST_RCLONE)
    const cfg = (options.config = path.join(dir, 'rclone.conf'))
    const pass = randomUUID()
    await fs.writeFile(cfg, '', { mode: 0o600 })
    const server = spawn(
      rclone,
      [
        'serve',
        'webdav',
        remote,
        '--config',
        cfg,
        '--addr',
        '127.0.0.1:0',
        '--user',
        'demo',
        '--pass',
        pass,
      ],
      {
        env: {
          HOME: dir,
          PATH: process.env.PATH,
          SystemRoot: process.env.SystemRoot,
        },
      },
    )
    t.after(async () => {
      if (server.exitCode === null) {
        const done = once(server, 'exit')
        server.kill()
        await done
      }
    })
    const url = await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(Error('WebDAV timeout')), 5000)
      server.stderr.on('data', (s) => {
        const m = String(s).match(/http:\/\/127\.0\.0\.1:\d+/)
        if (m) {
          clearTimeout(timeout)
          resolve(m[0])
        }
      })
    })
    const obscure = spawn(rclone, ['obscure', '-'])
    obscure.stdin.end(pass)
    let pw = ''
    for await (const buf of obscure.stdout) pw += buf
    await fs.writeFile(
      cfg,
      '[QA]\ntype = webdav\nvendor = other\nurl = ' +
        url +
        '\nuser = demo\npass = ' +
        pw.trim() +
        '\n',
    )
    options.roots[1] = { name: 'B', remote: 'QA', write: true, move: true }
  }
  const file = path.join(dir, 'test.json')
  await fs.writeFile(file, JSON.stringify(options))
  const client = new Client({ name: 'oc-test', version: '1' })
  await client.connect(
    new StdioClientTransport({
      command: process.execPath,
      args: [path.resolve('server.mjs'), file],
      env: process.env.OC_DRAW_HELPER
        ? { OC_DRAW_HELPER: process.env.OC_DRAW_HELPER }
        : undefined,
    }),
  )
  t.after(() => client.close())
  const call = async (name, args = {}, fail = false) => {
    const r = await client.callTool({ name: 'oc_' + name, arguments: args })
    assert.equal(
      Boolean(r.isError),
      fail,
      name + ' ' + r.content[0].text.slice(0, 140),
    )
    if (!fail) return JSON.parse(r.content[0].text)
  }
  return { call, client, root, remote }
}
const a = { location: 'A', path: 'Übung.txt' }
test('stdio: discovery, create, list, read, search, copy, move, hash', async (t) => {
  const { call, client } = await prepare(t)
  const tools = (await client.listTools()).tools.map(({ name }) => name)
  const drawing = process.platform === 'darwin' || Boolean(process.env.OC_DRAW_HELPER)
  assert.equal(tools.length, drawing ? 15 : 13)
  assert.equal(tools.includes('oc_compare_drawings'), drawing)
  assert.equal(tools.includes('oc_drawing_report'), drawing)
  assert.equal((await call('locations')).length, 2)
  const { sha256 } = await call('create', { ...a, data: 'Hallo' })
  assert.equal((await call('stat', a)).size, 5)
  assert.equal(
    (await call('search_text', { location: 'A', query: 'hAllO' })).items[0]
      .line,
    1,
  )
  assert.equal((await call('read', { ...a, maxBytes: 2 })).data, 'Ha')
  assert.equal((await call('list', { location: 'A' })).total, 1)
  await call('mkdir', { location: 'A', path: 'Demo' })
  await call(
    'copy',
    {
      location: 'A',
      path: 'Demo',
      targetLocation: 'A',
      targetPath: 'Demo/Sub',
    },
    true,
  )
  await call('copy', { ...a, targetLocation: 'A', targetPath: 'Demo/Foto.txt' })
  await call('copy', {
    location: 'A',
    path: 'Demo',
    targetLocation: 'A',
    targetPath: 'Neu',
  })
  assert.equal((await call('search', { query: 'FOTO' })).items.length, 2)
  assert.equal(
    (await call('search', { query: 'FOTO', caseSensitive: true })).items.length,
    0,
  )
  await call('move', { ...a, targetLocation: 'A', targetPath: 'Ziel' })
  assert.equal(
    (await call('sha256', { location: 'A', path: 'Ziel' })).sha256,
    sha256,
  )
  await call('stat', a, true)
})
test('traversal, links, overwrite, readonly, source retention', async (t) => {
  const { call, root, remote } = await prepare(t)
  await fs.symlink(remote, path.join(root, 'link'), 'junction')
  for (const p of [
    '../secret',
    '/etc/foo',
    'link/file',
    '..\\test',
    'C:/temp',
    'foo:bar',
    './x',
    'a//b',
    'CON',
  ]) {
    await call('create', { location: 'A', path: p, data: 'test' }, true)
  }
  await call('create', { ...a, data: 'original' })
  await call('create', { ...a, data: 'changed' }, true)
  await call('move', { ...a, targetLocation: 'B', targetPath: 'new' }, true)
  await call('move', { ...a, targetLocation: 'A', targetPath: a.path }, true)
  assert.equal((await call('read', a)).data, 'original')
  assert.deepEqual(await fs.readdir(remote), [])
})
test(
  'rclone WebDAV on loopback: roundtrip and conflict',
  { skip: !process.env.OC_TEST_RCLONE },
  async (t) => {
    const { call, remote } = await prepare(t, true)
    const b = { location: 'B', path: 'Test/Datei.bin' }
    await call('mkdir', { location: 'B', path: 'Test' })
    const data = 'AAEC/w=='
    await call('create', { ...a, data, encoding: 'base64' })
    const args = { ...a, targetLocation: 'B', targetPath: b.path }
    await call('copy', args)
    assert.equal(
      (await call('compare_files', { left: a, right: b })).identical,
      true,
    )
    assert.equal(
      (await fs.readFile(path.join(remote, b.path))).toString('base64'),
      data,
    )
    await call('copy', args, true)
    assert.equal((await call('search', { query: 'DATEI' })).items.length, 1)
    assert.equal((await call('read', { ...b, encoding: 'base64' })).data, data)
    await call('move', { ...b, targetLocation: 'A', targetPath: 'zurück.bin' })
    assert.equal(
      (
        await call('read', {
          location: 'A',
          path: 'zurück.bin',
          encoding: 'base64',
        })
      ).data,
      data,
    )
    assert.deepEqual(await fs.readdir(path.join(remote, 'Test')), [])
  },
)

import { storage } from './storage.mjs'
test('changed source is retained after verification', async (t) => {
  const { root } = await prepare(t)
  const db = await storage({
    roots: [{ name: 'Test', path: root, write: true, move: true }],
  })
  const api = db.connect('Test', new AbortController().signal)
  const { sha256 } = await api.writeNew('src', [Buffer.from('old')])
  const before = await api.stat('src')
  await api.writeNew('target', api.read('src'))
  await fs.writeFile(path.join(root, 'src'), 'new')
  await assert.rejects(api.removeAfterCopy('src', before, sha256), /Quelle/)
  assert.equal(await fs.readFile(path.join(root, 'src'), 'utf8'), 'new')
})
test('abort during stream never reports success and never overwrites partial file', async (t) => {
  const { root } = await prepare(t)
  const db = await storage({
    roots: [{ name: 'Test', path: root, write: true }],
  })
  const ac = new AbortController()
  const api = db.connect('Test', ac.signal)
  async function* data() {
    yield Buffer.from('start')
    ac.abort()
    yield Buffer.from('end')
  }
  await assert.rejects(api.writeNew('partial', data()))
  await assert.rejects(
    db.connect('Test', new AbortController().signal).writeNew('partial', []),
    /existiert/,
  )
})

test(
  'Swift mailbox with real MCP transport: grant, write, read, revoke',
  { skip: process.platform !== 'darwin' || !process.env.OC_TEST_MAILBOX },
  async (t) => {
    const root = await fs.mkdtemp(path.join(os.tmpdir(), 'oc-bridge-'))
    t.after(() => fs.rm(root, { force: true, recursive: true }))
    const file = path.join(root, 'config.json')
    const local = path.join(root, 'Test')
    await fs.mkdir(local)
    await fs.writeFile(
      file,
      JSON.stringify({ roots: [{ name: 'Test', path: local, write: true }] }),
    )
    const c = new Client({ name: 'session', version: '1' })
    await c.connect(
      new StdioClientTransport({
        command: process.execPath,
        args: [path.resolve('server.mjs'), file, '--app-session'],
      }),
    )
    t.after(() => c.close())
    const call = async (name, args = {}) =>
      c.callTool({ name: 'oc_' + name, arguments: args })
    const get = async () =>
      JSON.parse((await call('locations')).content[0].text)
    assert.equal((await get()).length, 1)
    const proc = spawn(process.env.OC_TEST_MAILBOX, [root])
    t.after(() => {
      if (proc.exitCode === null) proc.kill()
    })
    await Promise.race([
      once(proc.stdout, 'data'),
      once(proc, 'exit').then(() => {
        throw Error('Fixture exited')
      }),
    ])
    assert.equal((await get()).length, 4)
    const localGrant = { location: 'Mac', path: 'test.txt' }
    assert.ok(
      !(await call('create', { ...localGrant, data: 'content' })).isError,
    )
    assert.ok(
      !(
        await call('move', {
          ...localGrant,
          targetLocation: 'Mac',
          targetPath: 'moved.txt',
        })
      ).isError,
    )
    await fs.rename(path.join(root, 'Local'), path.join(root, 'Old'))
    await fs.mkdir(path.join(root, 'Local'))
    assert.equal((await get()).length, 3)
    assert.ok(
      (await call('create', { ...localGrant, data: 'blocked' })).isError,
    )
    const item = { location: 'Online', path: 'Test.txt' }
    const result = await call('create', { ...item, data: 'Übung' })
    assert.ok(!result.isError, result.content[0].text)
    assert.equal(
      JSON.parse((await call('read', item)).content[0].text).data,
      'Übung',
    )
    assert.equal(
      (
        await call('create', {
          location: 'ReadOnly',
          path: 'Other',
          data: 'no',
        })
      ).isError,
      true,
    )
    assert.ok(
      !(
        await call('copy', {
          ...item,
          targetLocation: 'Test',
          targetPath: 'Roundtrip.txt',
        })
      ).isError,
    )
    assert.equal(
      await fs.readFile(path.join(local, 'Roundtrip.txt'), 'utf8'),
      'Übung',
    )
    const exited = once(proc, 'exit')
    await fs.writeFile(path.join(root, 'stop'), '')
    await exited
    assert.equal((await get()).length, 1)
    assert.equal((await call('read', item)).isError, true)
  },
)
test('compare files and recursive folders without false positives', async (t) => {
  const { root, remote, call } = await prepare(t)
  for (const dir of [root, remote]) {
    await fs.mkdir(path.join(dir, 'deep'))
    await fs.writeFile(path.join(dir, 'deep', 'A'), 'same')
    await fs.writeFile(path.join(dir, 'B'), dir === root ? 'abc' : 'xyz')
  }
  await fs.writeFile(path.join(root, '.hidden'), 'x')
  await fs.writeFile(path.join(root, 'only-left'), 'x')
  await fs.writeFile(path.join(remote, 'only-right'), 'y')
  const pair = { left: { location: 'A' }, right: { location: 'B' } }
  const files = (p) => ({
    left: { location: 'A', path: p },
    right: { location: 'B', path: p },
  })
  assert.equal((await call('compare_files', files('deep/A'))).identical, true)
  assert.equal((await call('compare_files', files('B'))).identical, false)
  assert.deepEqual((await call('compare_folders', pair)).counts, {
    equal: 1,
    different: 1,
    leftOnly: 1,
    rightOnly: 1,
    blocked: 0,
  })
  assert.equal(
    (
      await call('compare_folders', {
        ...pair,
        hidden: true,
        recursive: false,
        limit: 1,
      })
    ).total,
    4,
  )
  await call('compare_files', files('../B'), true)
})
test(
  'native drawing comparison and PDF safety',
  { skip: !process.env.OC_DRAW_HELPER },
  async (t) => {
    const { root, remote, call } = await prepare(t)
    const svg = (x) =>
      '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="140"><rect width="200" height="140" fill="white"/><rect x="' +
      x +
      '" y="35" width="30" height="40" fill="black"/></svg>'
    await fs.writeFile(path.join(root, 'old.svg'), svg(25))
    await fs.writeFile(path.join(remote, 'new.svg'), svg(125))
    const pair = {
      left: { location: 'A', path: 'old.svg' },
      right: { location: 'B', path: 'new.svg' },
    }
    const result = await call('compare_drawings', pair)
    assert.ok(result.changedPixels > 0 && result.regionCount >= 2)
    assert.ok(result.moves.some((m) => m.dx > 0))
    assert.equal(
      (await call('compare_drawings', { ...pair, right: pair.left }))
        .changedPixels,
      0,
    )
    const report = { location: 'A', path: 'diff.pdf' }
    await call('drawing_report', { ...pair, report })
    assert.equal(
      (await call('compare_drawings', { left: report, right: report }))
        .changedPixels,
      0,
    )
    await call('drawing_report', { ...pair, report }, true)
    await call(
      'drawing_report',
      { ...pair, report: { ...report, location: 'B' } },
      true,
    )
    await call('compare_drawings', { ...pair, page: 2 }, true)
  },
)
