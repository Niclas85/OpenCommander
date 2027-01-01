// Explicitly named QA grants only, never enumerate files outside the granted test folders.
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import assert from 'node:assert/strict'
const { command, args } = JSON.parse(
  execFileSync('codex', ['mcp', 'get', 'opencommander', '--json']),
).transport
const client = new Client({ name: 'opencommander-qa', version: '1' })
await client.connect(new StdioClientTransport({ command, args }))
async function call(tool, input = {}) {
  const r = await client.callTool(
    { name: 'oc_' + tool, arguments: input },
    undefined,
    { timeout: 180000 },
  )
  if (r.isError) throw Error(tool + ': ' + r.content[0].text)
  return JSON.parse(r.content[0].text)
}
try {
  const locations = await call('locations')
  const names = process.argv.slice(2)
  if (!names.length)
    console.log(
      locations
        .filter((x) => x.name.startsWith('App-'))
        .map((x) => [x.name, x.write]),
    )
  const sample = (x) =>
    '<svg width="200" height="140" xmlns="http://www.w3.org/2000/svg"><rect width="200" height="140" fill="white"/><rect x="' +
    x +
    '" y="24" width="22" height="50" fill="black"/></svg>'
  for (const location of names) {
    try {
      assert.ok(
        /^App-[a-z]+-[0-9A-F]{6}$/.test(location) &&
          locations.some((x) => x.name === location && x.write),
      )
      const id = 'OC-QA-' + randomUUID().slice(0, 8)
      const left = { location, path: id + '.svg' }
      const a = await call('create', { ...left, data: sample(10) })
      console.log(location, 'created', left.path, a.size)
      const info = await call('stat', left)
      assert.equal(info.size, a.size)
      const bytes = await call('read', left)
      assert.equal(bytes.data, sample(10))
      const b = { location: 'Test', path: id + '-copy.svg' }
      await call('copy', {
        ...left,
        targetLocation: b.location,
        targetPath: b.path,
      })
      assert.equal(
        (await call('compare_files', { left, right: b })).identical,
        true,
      )
      const right = { location: 'Test', path: id + '-new.svg' }
      await call('create', { ...right, data: sample(125) })
      const report = { location: 'Test', path: id + '.pdf' }
      const result = await call('drawing_report', { left, right, report })
      assert.ok(result.changedPixels > 0 && result.report.size > 0)
      console.log(location, 'PASS cloud write/read, download, compare and PDF')
    } catch (e) {
      process.exitCode = 1
      console.log(location, String(e.message).slice(0, 145))
    }
  }
} finally {
  await client.close()
}
