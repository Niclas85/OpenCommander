// A grant is scoped to the running app, never a copy of the provider config.
import fs from 'node:fs/promises'
import path from 'node:path'
import { randomUUID } from 'node:crypto'
import { setTimeout as wait } from 'node:timers/promises'
import { check, parts } from './storage.mjs'

export async function grants(folder) {
  if (!folder) return []
  const file = path.join(folder, 'active.json')
  try {
    const st = await fs.lstat(folder)
    check(
      st.isDirectory() && st.uid === process.getuid() && !(st.mode & 0o077),
      'Unsicherer MCP-Ordner',
    )
    if (Date.now() - (await fs.stat(file)).mtimeMs > 15000) return []
    const { session, locations } = JSON.parse(await fs.readFile(file, 'utf8'))
    check(/^[a-f0-9-]{36}$/i.test(session), 'Ungültige Sitzung')
    return Promise.all(
      locations.map(
        async ({
          name,
          provider,
          write,
          id,
          folder: local,
          device,
          inode,
          move,
        }) => {
          check(/^[a-f0-9-]{36}$/i.test(id), 'Ungültige Freigabe')
          if (provider === 'filesystem') {
            check(
              path.isAbsolute(local) && path.dirname(local) !== local,
              'Ungültiger Ordner',
            )
            const canonical = await fs.realpath(local).catch(()=>null)
            if(!canonical || path.dirname(canonical)===canonical)return null
            const st = await fs.lstat(canonical, { bigint: true }).catch(() => null)
            if (
              !st?.isDirectory() ||
              st.dev.toString() !== device ||
              st.ino.toString() !== inode
            )
              return null
            return {
              name,
              provider,
              path: canonical,
              write: write === true,
              move: write === true && move === true,
              dev: Number(st.dev),
              ino: Number(st.ino),
            }
          }
          return {
            name,
            provider,
            write,
            move: false,
            bridge: async (op, p, signal, data) => {
              parts(p)
              const nonce = randomUUID(),
                base = path.join(folder, session, nonce)
              const tmp = base + '.tmp',
                req = base + '.req',
                res = base + '.res'
              try {
                signal.throwIfAborted()
                await fs.writeFile(
                  tmp,
                  JSON.stringify({
                    id,
                    op,
                    path: p,
                    data,
                    expires: Date.now() + 120000,
                  }),
                  { flag: 'wx', mode: 0o600 },
                )
                await fs.rename(tmp, req)
                for (let n = 0; n < 1200; n++) {
                  await wait(100, undefined, { signal })
                  if (n % 20 === 0) {
                    const now = JSON.parse(await fs.readFile(file, 'utf8'))
                    check(
                      now.session === session &&
                        now.locations.some((x) => x.id === id),
                      'Freigabe beendet',
                    )
                  }
                  const raw = await fs.readFile(res, 'utf8').catch((e) => {
                    if (e.code !== 'ENOENT') throw e
                  })
                  if (!raw) continue
                  const result = JSON.parse(raw)
                  check(
                    result.ok === true,
                    'App-Zugriff abgelehnt. Verbindung, Ordner, Grösse und Rechte prüfen.',
                  )
                  return result
                }
                check(
                  false,
                  'Keine Antwort von OpenCommander. Ziel vor Wiederholung prüfen.',
                )
              } finally {
                await Promise.all(
                  [tmp, req, res].map((f) =>
                    fs.rm(f, { force: true }).catch(() => {}),
                  ),
                )
              }
            },
          }
        },
      ),
    ).then((items) => items.filter(Boolean))
  } catch (e) {
    if (e.code === 'ENOENT') return []
    throw e
  }
}
