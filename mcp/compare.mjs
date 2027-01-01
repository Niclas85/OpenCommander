import { z } from 'zod'
import fs from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { check, parts, Failure } from './storage.mjs'

const file = z
  .object({ location: z.string().min(1), path: z.string().min(1).max(4096) })
  .strict()
const pair = { left: file, right: file }
async function snapshot(root, p) {
  const entry = await root.stat(p)
  check(entry.type === 'file', 'Normale Datei erforderlich')
  return entry
}
async function stable(root, p, before) {
  check(
    JSON.stringify(before) === JSON.stringify(await snapshot(root, p)),
    'Datei während des Vergleichs geändert',
  )
}
async function digest(ref, get) {
  const r = get(ref.location),
    p = ref.path,
    before = await snapshot(r, p)
  const sha256 = await r.hash(p)
  await stable(r, p, before)
  return { size: before.size, sha256 }
}
async function scan(ref, get, a) {
  const r = get(ref.location),
    map = new Map(),
    todo = [ref.path]
  for (const dir of todo) {
    for (const entry of await r.list(dir)) {
      parts(entry.path)
      const rel = entry.path.slice(ref.path ? ref.path.length + 1 : 0)
      if (!a.hidden && rel.split('/').at(-1).startsWith('.')) continue
      const key = rel.normalize()
      check(!map.has(key), 'Mehrdeutige Namen im Ordner')
      check(map.size < 5000, 'Mehr als 5000 Einträge. Unterordner auswählen.')
      map.set(key, entry)
      if (a.recursive && entry.type === 'directory') todo.push(entry.path)
    }
  }
  return map
}
async function folders(a, get) {
  const l = await scan(a.left, get, a),
    r = await scan(a.right, get, a)
  const keys = [...new Set([...l.keys(), ...r.keys()])].sort()
  const counts = {
    leftOnly: 0,
    rightOnly: 0,
    equal: 0,
    different: 0,
    blocked: 0,
  }
  const rows = []
  let total = 0
  for (const key of keys) {
    const x = l.get(key),
      y = r.get(key)
    let state
    if (x?.type === 'blocked' || y?.type === 'blocked') state = 'blocked'
    else if (!x || !y) state = x ? 'leftOnly' : 'rightOnly'
    else if (x.type !== y.type) state = 'different'
    else if (x.type === 'directory') continue
    else if (
      x.size >= 0 &&
      y.size >= 0 &&
      x.size != null &&
      y.size != null &&
      x.size !== y.size
    )
      state = 'different'
    else {
      const left = await digest({ ...a.left, path: x.path }, get)
      const right = await digest({ ...a.right, path: y.path }, get)
      state = left.sha256 === right.sha256 ? 'equal' : 'different'
    }
    counts[state]++
    if (state !== 'equal' || a.showEqual) {
      if (total++ >= a.offset && rows.length < a.limit)
        rows.push({ path: key, state })
    }
  }
  return {
    counts,
    total,
    rows,
    identical:
      counts.leftOnly + counts.rightOnly + counts.different + counts.blocked ===
      0,
  }
}
async function stage(ref, get, dir, id) {
  const root = get(ref.location),
    p = ref.path,
    ext = path.extname(p).toLowerCase()
  check(
    /^\.(pdf|png|jpe?g|tiff?|dxf|svg)$/.test(ext),
    'Dateiformat nicht unterstützt',
  )
  const before = await snapshot(root, p)
  const cap = (['.dxf', '.svg'].includes(ext) ? 16 : 128) * 1024 * 1024
  const dst = path.join(dir, id + ext)
  let bytes = 0
  async function* chunks() {
    for await (const buf of root.read(p)) {
      bytes += buf.length
      check(bytes <= cap, 'Datei zu gross')
      yield buf
    }
  }
  await fs.writeFile(dst, chunks(), { flag: 'wx', mode: 0o600 })
  await stable(root, p, before)
  return dst
}
async function drawing(a, get, signal) {
  const target = a.report && get(a.report.location)
  if (target) {
    check(a.report.path.toLowerCase().endsWith('.pdf'), 'Bericht benötigt .pdf')
    await target.newPath(a.report.path)
  }
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'oc-draw-'))
  try {
    const l = await stage(a.left, get, dir, 'left'),
      r = await stage(a.right, get, dir, 'right')
    const helper =
      process.env.OC_DRAW_HELPER ||
      '/Applications/OpenCommander.app/Contents/MacOS/OpenCommanderDrawingCompare'
    const { stdout } = await promisify(execFile)(
      helper,
      [
        l,
        r,
        String(a.page),
        String({ fine: 0, normal: 24, coarse: 72 }[a.tolerance]),
        a.align ? '1' : '0',
        target ? 'pdf' : 'json',
      ],
      {
        cwd: dir,
        signal,
        timeout: 90000,
        maxBuffer: 1048576,
        env: { HOME: os.homedir(), TMPDIR: dir },
      },
    ).catch((e) => {
      throw new Failure(
        e.code === 'ENOENT'
          ? 'DrawCompare benötigt die Mac-App ab Build 738'
          : 'Zeichnung oder Seite nicht lesbar',
      )
    })
    const result = JSON.parse(stdout)
    if (target) {
      const data = await fs.readFile(path.join(dir, 'diff.pdf'))
      check(data.subarray(0, 5).toString() === '%PDF-', 'Ungültiger Bericht')
      result.report = {
        ...a.report,
        ...(await target.writeNew(a.report.path, [data])),
      }
    }
    return result
  } finally {
    await fs.rm(dir, { force: true, recursive: true })
  }
}
export function registerComparisons(tool) {
  tool(
    'compare_files',
    'Zwei Dateien vollständig per SHA-256 vergleichen.',
    pair,
    async (a, get) => {
      const left = await digest(a.left, get),
        right = await digest(a.right, get)
      return { left, right, identical: left.sha256 === right.sha256 }
    },
  )
  const folder = file.extend({ path: z.string().max(4096).default('') })
  tool(
    'compare_folders',
    'Ordner nach relativen Pfaden und Dateiinhalt vergleichen. Liest auch Online-Dateien.',
    {
      left: folder,
      right: folder,
      recursive: z.boolean().default(true),
      hidden: z.boolean().default(false),
      showEqual: z.boolean().default(false),
      offset: z.number().int().nonnegative().default(0),
      limit: z.number().int().min(1).max(500).default(100),
    },
    folders,
  )
  // Only register tools that have a renderer on this installation.
  if (process.platform !== 'darwin' && !process.env.OC_DRAW_HELPER) return
  const options = {
    ...pair,
    page: z.number().int().min(1).max(100000).default(1),
    tolerance: z.enum(['fine', 'normal', 'coarse']).default('normal'),
    align: z.boolean().default(false),
  }
  tool(
    'compare_drawings',
    'DrawCompare für PDF, TIFF, PNG, JPEG, SVG, DXF. Links alt, rechts neu. Regionen [x,y,Breite,Höhe] und Verschiebungen in Vergleichspixeln.',
    options,
    drawing,
  )
  tool(
    'drawing_report',
    'DrawCompare ausführen und neue farbige PDF-Seite unter report speichern.',
    { ...options, report: file },
    drawing,
    true,
  )
}
