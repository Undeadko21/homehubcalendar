import { afterEach, expect, it, vi } from 'vitest'
import { createApp } from 'vue'
import { countsAsBusy } from '../src/lib/store'
import OutlookSettings from '../src/components/OutlookSettings.vue'
import EventPill from '../src/components/EventPill.vue'

const calendar = { key: 'work/feed', name: 'Работа', outlook: { mode: 'highlight', busy: true, remind: true } }
let app

function render(component = OutlookSettings, props = { calendar }) {
  const el = document.createElement('div')
  app = createApp(component, props)
  app.mount(el)
  return el
}

afterEach(() => {
  app?.unmount()
  app = null
  vi.unstubAllGlobals()
})

it('сохраняет показ, занятость и напоминания отдельно для конкретной подписки', async () => {
  const saved = []
  vi.stubGlobal('fetch', async (url, opts) => {
    if (url === '/api/calendars/outlook' && opts.method === 'PUT') saved.push(JSON.parse(opts.body))
    return new Response('{}')
  })
  const el = render()
  const mode = el.querySelector('select')
  expect(mode.value).toBe('highlight')
  const [busy, remind] = el.querySelectorAll('input')
  busy.checked = false
  busy.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(saved).toHaveLength(1))
  remind.checked = false
  remind.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(saved).toHaveLength(2))
  mode.value = 'hide'
  mode.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(el.querySelector('input')).toBeNull())
  expect(saved).toEqual([
    { key: calendar.key, mode: 'highlight', busy: false, remind: true },
    { key: calendar.key, mode: 'highlight', busy: false, remind: false },
    { key: calendar.key, mode: 'hide', busy: false, remind: false },
  ])
  expect(calendar.outlook.busy).toBe(true)
})

it('показывает ошибку и возвращает предыдущий режим при отказе сервера', async () => {
  vi.stubGlobal('fetch', async () => new Response('{}', { status: 403 }))
  const el = render()
  const mode = el.querySelector('select')
  mode.value = 'all'
  mode.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(el.querySelector('[role="alert"]')).toBeTruthy())
  expect(mode.value).toBe('highlight')
})

it('учитывает предварительную занятость каждого участника общей встречи', () => {
  expect(countsAsBusy({}, 'a')).toBe(true)
  expect(countsAsBusy({ tentative_busy: false }, 'a')).toBe(false)
  const shared = { tentative_free_people: ['a'] }
  expect(countsAsBusy(shared, 'a')).toBe(false)
  expect(countsAsBusy(shared, 'b')).toBe(true)
})

it('помечает предварительную встречу штриховкой и доступным текстом', () => {
  const e = { title: 'Встреча', people: [], start: '2026-12-23T09:00', end: '2026-12-23T10:00', tentative: true }
  const el = render(EventPill, { e })
  expect(el.querySelector('.pill.is-tentative .sr-only')?.textContent).toContain('Предварительно')
})
