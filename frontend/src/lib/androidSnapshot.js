// WebView Android с собственной оболочкой. Снимок и очередь принадлежат конкретному подключению.
import { reactive } from 'vue'
import { applyPending } from './androidPending'
import { overlaps } from './dates'

const bridge = globalThis.window?.HomeHubApp
export const unifiedAndroid = typeof bridge?.unifiedScope === 'function'
function currentScope() {
  try { return bridge?.unifiedScope?.() || '' } catch { return '' }
}
const scope = currentScope()
export const scopedKey = (name) => unifiedAndroid ? name + '.' + scope : name
const lockKey = scopedKey('homecal.sessionLocked')
export const net = reactive({ offline: false, since: null, lastOk: null, server: false })
export const saved = reactive({ generated: '', start: '', end: '', commands: 0, events: 0 })

export function coveredDay(day) {
  if (!unifiedAndroid || !net.offline) return true
  const start = new Date(day)
  start.setHours(0, 0, 0, 0)
  const end = new Date(start)
  end.setDate(end.getDate() + 1)
  return start >= new Date(saved.start) && end <= new Date(saved.end)
}

let locked = false
if (unifiedAndroid) {
  try { locked = !!bridge.isSessionLocked?.() || localStorage.getItem(lockKey) === '1' } catch { /* нативная проверка также обязательна */ }
}
let generation = 0
let snapshot = null
export const sessionGeneration = () => generation
export const sessionLocked = () => unifiedAndroid && (locked || !scope || currentScope() !== scope)

export function lockSession(value) {
  if (!unifiedAndroid || !scope || scope !== currentScope()) return
  locked = value
  if (value) {
    generation++
    snapshot = null
    Object.assign(saved, { generated: '', start: '', end: '', commands: 0, events: 0 })
  }
  try { bridge.setSessionLocked(value) } catch { /* переход между версиями */ }
  try { localStorage.setItem(lockKey, value ? '1' : '0') } catch { /* доступ к хранилищу закрыт */ }
}

function read(method, fallback) {
  try { return JSON.parse(bridge[method]()) ?? fallback } catch { return fallback }
}

export function readSnapshot() {
  if (!unifiedAndroid || sessionLocked()) return
  const raw = read('getSnapshot', null)
  const pending = read('getPending', [])
  const active = Array.isArray(pending) ? pending.filter((op) => op?.id && !raw?.applied?.includes(op.id)) : []
  let events = 0
  try { events = Number(bridge.eventQueueCount?.()) || 0 } catch { /* очередь недоступна */ }
  if (sessionLocked()) return
  const valid = Array.isArray(raw?.events) && Array.isArray(raw.people)
  snapshot = valid ? applyPending(raw, active) : null
  Object.assign(saved, {
    generated: snapshot?.generated || '',
    start: snapshot?.range_start || '',
    end: snapshot?.range_end || '',
    commands: active.length, events,
  })
}

export function snapshotConfig() {
  if (!snapshot || sessionLocked()) return null
  const people = [...snapshot.people]
  if (snapshot.events.some((e) => e.people?.includes('_unassigned'))) {
    people.push({ id: '_unassigned', name: 'Без владельца', color: '#8a94a6' })
  }
  const calendars = (snapshot.calendars || []).map((c) => ({ ...c, people: [] }))
  return { people, calendars, title: 'Домашний календарь', accounts: [], escort: {}, weather: {} }
}

export function snapshotEvents(start, end, cached = []) {
  if (!snapshot || sessionLocked()) return null
  const byId = new Map(snapshot.events.map((e) => [e.id, { ...e, _snapshot: true }]))
  const fresh = [...byId.values()].filter((e) => overlaps(e, start, end)).map((e) => {
    // В снимке поездка указывает на родительское событие по id.
    if (!e.duty) return e
    const parent = byId.get(e.duty.parent)
    if (parent) return { ...e, duty: { ...e.duty, parent } }
    return { ...e, duty: null, private: true }
  })
  // Снимок короче месяца. Обновляем только покрытые им дни, оставляем прочие данные диапазона.
  if (!cached.length || !saved.start || !saved.end) return fresh
  const from = new Date(snapshot.range_start), to = new Date(snapshot.range_end)
  const older = cached.filter((e) => !byId.has(e.id) && !overlaps(e, from, to))
  return older.length ? fresh.concat(older).sort((a, b) => a.start.localeCompare(b.start)) : fresh
}

// Только явно поддержанные операции чтения. Отсутствие данных для «Свободно» — не свободный день.
export function offlineRead(url) {
  if (!snapshot || sessionLocked()) return
  const [path, query] = url.split('?')
  if (path === '/api/config') return snapshotConfig()
  if (path === '/api/lists') return snapshot.lists
  if (path === '/api/events') {
    const params = new URLSearchParams(query)
    return snapshotEvents(new Date(params.get('start')), new Date(params.get('end')))
  }
  if (path === '/api/status') return { sources: [] }
  if (path === '/api/holidays' || path === '/api/countdowns' || path === '/api/shops') return []
  if (path === '/api/birthdays') return { all: [], upcoming: [] }
}
readSnapshot()
