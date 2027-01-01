// Opt-in only. Each supplied sync location gets a fresh empty private test folder.
import fs from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { randomUUID } from 'node:crypto'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
const server = process.env.OC_TEST_SERVER || path.resolve('server.mjs')
const work = await fs.mkdtemp(path.join(os.tmpdir(), 'oc-mcp-live-'))
try {
  for (const [i, folder] of process.argv.slice(2).entries()) {
    const c = new Client({ name: 'oc-test', version: '1' })
    const name = 'Check-' + randomUUID() + '.txt'
    const data = 'OpenCommander MCP ' + randomUUID()
    let test
    try {
      test = await fs.mkdtemp(path.join(folder, 'OpenCommander-MCP-QA-'))
      const config = path.join(work, 'test.json')
      await fs.writeFile(
        config,
        JSON.stringify({
          roots: [
            { name: 'Cloud', path: test, write: true },
            { name: 'Local', path: work, write: true },
          ],
        }),
      )
      await c.connect(
        new StdioClientTransport({
          command: process.execPath,
          args: [server, config],
        }),
      )
      const call = async (tool, args) => {
        const result = await c.callTool({ name: 'oc_' + tool, arguments: args })
        if (result.isError) throw Error('MCP ' + tool)
        return JSON.parse(result.content[0].text)
      }
      const item = { location: 'Cloud', path: name }
      const a = await call('create', { ...item, data })
      const found = await call('search_text', {
        location: 'Cloud',
        query: data,
      })
      const b = await call('copy', {
        ...item,
        targetLocation: 'Local',
        targetPath: name,
      })
      if (
        found.items.length !== 1 ||
        a.sha256 !== b.sha256 ||
        (await fs.readFile(path.join(work, name), 'utf8')) !== data
      )
        throw Error('Mismatch')
      console.log(i, 'PASS write/search/copy/read/hash')
    } catch (e) {
      console.log(i, 'FAILED', e.code ?? 'MCP')
      process.exitCode = 1
    } finally {
      await c.close().catch(() => {})
      if (test) {
        try {
          const file = path.join(test, name)
          if ((await fs.readFile(file, 'utf8').catch(() => null)) === data)
            await fs.unlink(file)
          await fs.rmdir(test)
        } catch {
          console.log(i, 'cleanup incomplete')
          process.exitCode = 1
        }
      }
    }
  }
} finally {
  await fs.rm(work, { recursive: true, force: true })
}
