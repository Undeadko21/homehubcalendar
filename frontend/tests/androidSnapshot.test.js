import { afterEach, expect, it, vi } from 'vitest'

const day = '2026-12-23T00:00:00'
const end = '2026-12-24T00:00:00'
const snapshot = {
  range_start: day, range_end: end, generated: '2026-12-23T09:30:00',
  people: [{ id: 'a', name: 'Тест' }], calendars: [{ key: 'main', writable: true }],
  events: [
    { id: 'trip', title: 'Отвезти', start: day, end, people: ['a'], duty: { parent: 'school' } },
    { id: 'school', title: 'Школа', start: '2026-12-23', end: '2026-12-24', all_day: true, people: ['a'] },
    { id: 'before', title: 'Вчера', start: '2026-12-22T23:00:00', end: day, people: ['a'] },
  ],
  lists: [{ id: 1, items: [] }], applied: ['ok'],
}
async function open(overrides = {}) {
  vi.resetModules()
  vi.stubGlobal('HomeHubApp', {
    unifiedScope: () => 'demo', setSessionLocked: vi.fn(),
    getSnapshot: () => JSON.stringify(snapshot),
    getPending: () => JSON.stringify(['ok', 'next'].map((id) => ({ id, type: 'item_add', list_id: 1, text: id }))),
    eventQueueCount: () => 2, openOfflineEvents: vi.fn(),
    ...overrides,
  })
  vi.stubGlobal('fetch', vi.fn().mockRejectedValue(new Error('offline')))
  const store = await import('../src/lib/store')
  const lib = await import('../src/lib/androidSnapshot')
  const { api } = await import('../src/lib/api')
  return { ...lib, ...store, api }
}
afterEach(() => {
  localStorage.clear()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

it('сразу открывает сохранённый день, показывает только неподтверждённые команды', async () => {
  localStorage.setItem('homecal.config', JSON.stringify({ title: 'Старый сервер' }))
  const { state, net, api, saved, coveredDay, newEvent, fetchRange, loadConfig } = await open()
  expect(state.config.people).toEqual(snapshot.people)
  const { cached, events } = fetchRange(new Date(day), new Date(end))
  expect(cached.map((e) => e.id)).toEqual(['trip', 'school'])
  expect((await events)[0].duty.parent.title).toBe('Школа')
  await loadConfig()
  expect(net.offline).toBe(true)
  expect(coveredDay(new Date(day))).toBe(true)
  expect(coveredDay(new Date(end))).toBe(false)
  expect(saved).toMatchObject({ generated: snapshot.generated, commands: 1, events: 2 })
  expect((await api.lists())[0].items.map((i) => i.text)).toEqual(['next'])
  await expect(api.free({})).rejects.toMatchObject({ offline: true })
  newEvent()
  expect(window.HomeHubApp.openOfflineEvents).toHaveBeenCalledOnce()
})

it('при 401 очищает кэш и блокирует снимок до успешного ответа сервера', async () => {
  const { state, loadConfig, api, snapshotConfig } = await open()
  localStorage.setItem('homecal.events.demo', '{}')
  fetch.mockResolvedValueOnce(new Response('{}', { status: 401 }))
  await loadConfig()
  expect(state.needLogin).toBe(true)
  expect(localStorage.getItem('homecal.events.demo')).toBeNull()
  expect(window.HomeHubApp.setSessionLocked).toHaveBeenCalledWith(true)
  expect(snapshotConfig()).toBeNull()
  await expect(api.events(day, end)).rejects.toMatchObject({ offline: true })
  const restart = await open()
  expect(restart.state.config).toBeNull()
  expect(restart.state.needLogin).toBe(true)
  fetch.mockResolvedValueOnce(new Response(JSON.stringify({ people: [], calendars: [] })))
  await restart.loadConfig()
  expect(window.HomeHubApp.setSessionLocked).toHaveBeenCalledWith(false)
  expect(restart.state.needLogin).toBe(false)
  expect(restart.net.offline).toBe(false)
})

it('поздний ответ config не отменяет выход', async () => {
  const { state, loadConfig, api } = await open()
  let respond
  fetch.mockImplementationOnce(() => new Promise((resolve) => { respond = resolve }))
  const loading = loadConfig()
  fetch.mockResolvedValueOnce(new Response('{"was_current":true}'))
  await api.revokeSession('demo')
  respond(new Response('{"people":[],"calendars":[]}'))
  await loading
  expect(state.needLogin).toBe(true)
  expect(state.config).toBeNull()
})

it('при смене сервера не переносит данные в новое подключение', async () => {
  const { snapshotConfig, api } = await open()
  expect(snapshotConfig().people).toEqual(snapshot.people)
  window.HomeHubApp.unifiedScope = () => 'other'
  expect(snapshotConfig()).toBeNull()
  await expect(api.lists()).rejects.toMatchObject({ offline: true })
})

it('ограничивает ожидание GET и сохраняет черновик при восстановлении', async () => {
  vi.useFakeTimers()
  const { state, net, reload, api } = await open()
  state.editor = { draft: 'Демо' }
  fetch.mockImplementationOnce((_, { signal }) => new Promise((resolve, reject) => {
    signal.addEventListener('abort', () => reject(new Error('timeout')))
  }))
  const response = api.events(day, end)
  await vi.advanceTimersByTimeAsync(8001)
  expect(await response).toHaveLength(2)
  expect(net.offline).toBe(true)
  fetch.mockResolvedValueOnce(new Response('{"people":[],"calendars":[]}')).mockResolvedValueOnce(new Response('{}'))
  await reload()
  expect(state.editor).toEqual({ draft: 'Демо' })
  expect(net.offline).toBe(false)
})

it('не раскрывает снимок и старый кэш после выхода даже при очистке отметки в браузере', async () => {
  localStorage.setItem('homecal.config.demo', JSON.stringify({ title: 'Сохранённое' }))
  const { state, snapshotConfig } = await open({ isSessionLocked: () => true })
  expect(state.config).toBeNull()
  expect(state.needLogin).toBe(true)
  expect(snapshotConfig()).toBeNull()
})

it('свежий снимок для недели не стирает остальную часть сохранённого месяца', async () => {
  const { snapshotEvents } = await open()
  const outside = { id: 'later', start: '2026-12-27T08:00:00', end: '2026-12-27T09:00:00' }
  const gone = { id: 'gone', start: day, end }
  const items = snapshotEvents(new Date(day), new Date('2026-12-31'), [outside, gone])
  expect(items).toContain(outside)
  expect(items).not.toContain(gone)
})

it('переносит настройки и не даёт редактировать сокращённую карточку после подключения', async () => {
  localStorage.setItem('homecal.prefs', JSON.stringify({ textSize: 'large', hiddenPeople: ['b'] }))
  const { state, snapshotEvents, editEvent } = await open()
  expect(state.textSize).toBe('large')
  expect(state.hiddenPeople).toEqual(['b'])
  const [trip, school] = snapshotEvents(new Date(day), new Date(end))
  expect(trip.duty.parent._snapshot).toBe(true)
  editEvent(school)
  expect(state.editor).toBeFalsy()
})

it('не считает полным день, когда снимок заканчивается в 22 часа по местному времени', async () => {
  const { net, coveredDay } = await open({ getSnapshot: () => JSON.stringify({
    ...snapshot, range_end: new Date('2026-12-23T22:00:00').toISOString(),
  }) })
  net.offline = true
  expect(coveredDay(new Date(day))).toBe(false)
})
