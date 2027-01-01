import fs from 'node:fs/promises'
import { constants } from 'node:fs'
import path from 'node:path'
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { z } from 'zod'

export class Failure extends Error {}
export function check(ok, message) {
  if (!ok) throw new Failure(message)
}
const name = z.string().regex(/^[a-zA-Z0-9_][a-zA-Z0-9 _.-]{0,63}$/)
const options = {
  name,
  write: z.boolean().default(false),
  move: z.boolean().default(false),
}
const absolute = z.string().refine((p) => path.isAbsolute(p))
const config = z.strictObject({
  rclone: absolute.optional(),
  config: absolute.optional(),
  roots: z
    .array(
      z.union([
        z.strictObject({ ...options, path: absolute }),
        z.strictObject({
          ...options,
          remote: name,
          folder: z.string().default(''),
        }),
      ]),
    )
    .min(1),
})
export function parts(p) {
  if (!p) return []
  const items = p.split('/')
  for (const s of items) {
    check(
      s &&
        !/[\\:\x00-\x1f\x7f]/u.test(s) &&
        !/[. ]$/u.test(s) &&
        !/^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i.test(s),
      'Ungültiger relativer Pfad',
    )
  }
  return items
}
const join = (a, b) => (a ? a + '/' + b : b)
const safeEnv = Object.fromEntries(
  [
    'HOME',
    'USERPROFILE',
    'SystemRoot',
    'TEMP',
    'TMP',
    'PATH',
    'LANG',
    'SSL_CERT_FILE',
  ]
    .filter((k) => process.env[k])
    .map((k) => [k, process.env[k]]),
)

// No shell, user flags, config dumps or provider diagnostics on the MCP channel.
function child(cfg, args, signal, input = false) {
  const proc = spawn(
    cfg.rclone,
    [
      ...args,
      '--config',
      cfg.config,
      '--retries',
      '1',
      '--low-level-retries',
      '2',
      '--timeout',
      '45s',
      '--contimeout',
      '10s',
    ],
    {
      env: safeEnv,
      windowsHide: true,
      signal,
      stdio: [input ? 'pipe' : 'ignore', 'pipe', 'ignore'],
    },
  )
  const done = new Promise((resolve, reject) => {
    proc.on('error', () =>
      reject(new Failure('Cloud-Prozess nicht verfügbar oder abgebrochen')),
    )
    proc.on('close', (code) =>
      code === 0
        ? resolve()
        : reject(
            new Failure(
              'Cloud-Operation fehlgeschlagen. Verbindung, Rechte und Ziel prüfen.',
            ),
          ),
    )
  })
  done.catch(() => {})
  return { proc, done }
}
async function command(cfg, args, signal) {
  const { proc, done } = child(cfg, args, signal)
  const chunks = []
  let size = 0
  try {
    for await (const chunk of proc.stdout) {
      size += chunk.length
      check(
        size <= 16 * 1024 * 1024,
        'Cloud-Verzeichnis zu gross. Unterordner wählen.',
      )
      chunks.push(chunk)
    }
    await done
    return Buffer.concat(chunks).toString()
  } finally {
    if (proc.exitCode === null) proc.kill()
  }
}
const kind = (s) =>
  s.isDirectory() ? 'directory' : s.isFile() ? 'file' : 'blocked'
const info = (p, s) => ({
  path: p,
  type: kind(s),
  size: s.isFile() ? s.size : null,
  modified: s.mtime.toISOString(),
})
async function local(root, p, create = false) {
  const chunks = parts(p)
  let file = root.path
  const base = await fs.lstat(file)
  check(
    base.dev === root.dev && base.ino === root.ino && base.isDirectory(),
    'Ort geändert oder getrennt',
  )
  let stat = base
  for (const [i, s] of chunks.entries()) {
    file = path.join(file, s)
    stat = await fs.lstat(file).catch((e) => {
      if (e.code !== 'ENOENT') throw e
    })
    if (!stat && create && i === chunks.length - 1) return { file }
    check(stat, 'Pfad nicht gefunden')
    check(
      kind(stat) !== 'blocked' && stat.dev === base.dev,
      'Links, andere Volumes und Spezialdateien sind gesperrt',
    )
  }
  return { file, stat }
}
export async function storage(input) {
  const cfg = config.parse(input)
  const roots = new Map()
  let remotes
  for (const r of cfg.roots) {
    check(
      !roots.has(r.name) && (!r.move || r.write),
      'Doppelter Ort oder move ohne write',
    )
    if (r.path) {
      r.path = await fs.realpath(r.path)
      const st = await fs.stat(r.path)
      check(
        st.isDirectory() && path.dirname(r.path) !== r.path,
        'Bitte einen Unterordner freigeben',
      )
      r.dev = st.dev
      r.ino = st.ino
    } else {
      parts(r.folder)
      check(cfg.config && cfg.rclone, 'Cloud-Konfiguration fehlt')
      remotes ??= JSON.parse(
        await command(
          cfg,
          ['listremotes', '--json'],
          AbortSignal.timeout(15000),
        ),
      )
      const remote = remotes.find(
        (x) => x.name === r.remote && x.source === 'file',
      )
      check(
        remote &&
          [
            'drive',
            'onedrive',
            'dropbox',
            'iclouddrive',
            'pcloud',
            'webdav',
            'sftp',
            's3',
          ].includes(remote.type),
        'Cloud-Profil fehlt oder Typ nicht unterstützt',
      )
      r.provider = remote.type
    }
    roots.set(r.name, r)
  }
  const fixed = new Map(roots)
  return {
    setSessions(sessions) {
      roots.clear()
      for (const [key, r] of fixed) roots.set(key, r)
      for (const r of sessions) {
        check(!roots.has(r.name), 'Doppelter Ort')
        roots.set(r.name, r)
      }
    },
    locations: () =>
      Array.from(roots.values(), (r) => ({
        name: r.name,
        provider: r.provider || 'filesystem',
        write: r.write,
        move: r.move,
      })),
    connect(key, signal) {
      const r = roots.get(key)
      check(r, 'Unbekannter Ort')
      const url = (p) => r.remote + ':' + join(r.folder, p)
      const run = (...args) => command(cfg, args, signal)
      const api = {
        ...r,
        async list(p) {
          signal.throwIfAborted()
          parts(p)
          if (r.bridge) {
            const { items } = await r.bridge('list', p, signal)
            return items.map((entry) => {
              check(parts(entry.name).length === 1, 'Ungültiger Name')
              return {
                path: join(p, entry.name),
                type: entry.type,
                size: entry.size ?? null,
                modified: entry.modified ?? null,
              }
            })
          }
          if (r.path) {
            const { file, stat } = await local(r, p)
            check(stat.isDirectory(), 'Kein Ordner')
            const result = []
            const dir = await fs.opendir(file)
            for await (const entry of dir) {
              signal.throwIfAborted()
              check(
                result.length < 50000,
                'Mehr als 50000 Einträge in einem Ordner',
              )
              const st = await fs.lstat(path.join(file, entry.name))
              result.push({
                ...info(join(p, entry.name), st),
                ...(st.dev !== r.dev ? { type: 'blocked' } : {}),
              })
            }
            return result
          }
          return JSON.parse(await run('lsjson', url(p))).map((x) => {
            check(parts(x.Name).length === 1, 'Ungültiger Cloud-Dateiname')
            return {
              path: join(p, x.Name),
              type: x.IsDir ? 'directory' : 'file',
              size: x.IsDir ? null : x.Size,
              modified: x.ModTime,
            }
          })
        },
        async stat(p, create = false) {
          const items = parts(p)
          check(items.length, 'Pfad fehlt')
          if (r.path) {
            const { stat } = await local(r, p, create)
            return stat && info(p, stat)
          }
          let parent = '',
            entry
          for (const [i, s] of items.entries()) {
            const wanted = join(parent, s)
            const matches = (await api.list(parent)).filter(
              (x) =>
                x.path.normalize().toLowerCase() ===
                wanted.normalize().toLowerCase(),
            )
            if (!matches.length && create && i === items.length - 1) return
            check(
              matches.length === 1 &&
                matches[0].path.normalize() === wanted.normalize(),
              'Cloud-Pfad fehlt oder ist mehrdeutig',
            )
            entry = matches[0]
            parent = entry.path
            if (i < items.length - 1)
              check(entry.type === 'directory', 'Kein Ordner')
          }
          return entry
        },
        async newPath(p) {
          check(r.write, 'Nur Lesezugriff')
          check(!(await api.stat(p, true)), 'Ziel existiert bereits')
        },
        async mkdir(p) {
          await api.newPath(p)
          if (r.bridge) {
            await r.bridge('mkdir', p, signal)
            return
          }
          if (r.path)
            await fs.mkdir((await local(r, p, true)).file, { mode: 0o700 })
          else await run('mkdir', url(p))
        },
        async *read(p, limit) {
          if (r.bridge) {
            const result = await r.bridge('read', p, signal)
            yield Buffer.from(result.data, 'base64').subarray(0, limit)
            return
          }
          if (r.path) {
            const { file, stat } = await local(r, p)
            check(stat.isFile(), 'Keine normale Datei')
            const fd = await fs.open(
              file,
              constants.O_RDONLY | (constants.O_NOFOLLOW || 0),
            )
            try {
              const current = await fd.stat()
              check(
                current.ino === stat.ino && current.dev === stat.dev,
                'Quelle geändert',
              )
              yield* fd.createReadStream(limit ? { end: limit - 1 } : {})
            } finally {
              await fd.close()
            }
          } else {
            const { proc, done } = child(
              cfg,
              ['cat', url(p), ...(limit ? ['--count', String(limit)] : [])],
              signal,
            )
            try {
              yield* proc.stdout
              await done
            } finally {
              if (proc.exitCode === null) proc.kill()
            }
          }
        },
        async writeNew(p, bytes) {
          await api.newPath(p)
          const hash = createHash('sha256')
          let size = 0
          async function* meter() {
            for await (const chunk of bytes) {
              size += chunk.length
              hash.update(chunk)
              yield chunk
            }
          }
          if (r.bridge) {
            const buf = []
            for await (const chunk of meter()) {
              check(size <= 8 * 1024 * 1024, 'App-Transfer auf 8 MiB begrenzt')
              buf.push(chunk)
            }
            await r.bridge(
              'create',
              p,
              signal,
              Buffer.concat(buf).toString('base64'),
            )
          } else if (r.path) {
            const fd = await fs.open(
              (await local(r, p, true)).file,
              'wx',
              0o600,
            )
            try {
              await pipeline(Readable.from(meter()), fd.createWriteStream(), {
                signal,
              })
            } finally {
              await fd.close()
            }
          } else {
            const { proc, done } = child(
              cfg,
              ['rcat', url(p), '--immutable'],
              signal,
              true,
            )
            proc.stdout.resume()
            try {
              await Promise.all([
                pipeline(Readable.from(meter()), proc.stdin, { signal }),
                done,
              ])
            } finally {
              if (proc.exitCode === null) proc.kill()
            }
          }
          const sha256 = hash.digest('hex')
          check(
            (await api.stat(p)).type === 'file' &&
              (await api.hash(p)) === sha256,
            'Zielprüfung fehlgeschlagen',
          )
          return { size, sha256 }
        },
        async hash(p) {
          const hash = createHash('sha256')
          for await (const buf of api.read(p)) {
            signal.throwIfAborted()
            hash.update(buf)
          }
          return hash.digest('hex')
        },
        async relocate(p, dst, target) {
          check(r.move && dst.write, 'Verschieben gesperrt')
          await dst.newPath(target)
          const source = await local(r, p),
            dest = await local(dst, target, true)
          check(source.stat.isFile(), 'Keine Datei')
          // A hard link preserves metadata and fails atomically on name conflicts.
          await fs.link(source.file, dest.file)
          const digest = await api.hash(p)
          for (const file of [source.file, dest.file]) {
            const st = await fs.lstat(file)
            check(
              st.dev === source.stat.dev && st.ino === source.stat.ino,
              'Datei wurde ausgetauscht',
            )
          }
          await fs.unlink(source.file)
          return { size: source.stat.size, sha256: digest, moved: true }
        },
        async removeAfterCopy(p, original, digest) {
          check(r.move && original.type === 'file', 'Verschieben gesperrt')
          check(
            (await api.hash(p)) === digest &&
              JSON.stringify(original) === JSON.stringify(await api.stat(p)),
            'Quelle hat sich geändert und bleibt erhalten',
          )
          if (r.path) await fs.unlink((await local(r, p)).file)
          else
            await run(
              'deletefile',
              url(p),
              '--drive-use-trash=true',
              '--onedrive-hard-delete=false',
            )
        },
      }
      return api
    },
  }
}
