import { afterEach, expect, it, vi } from 'vitest'
import { createApp, nextTick } from 'vue'
import AccessSettings from '../src/components/AccessSettings.vue'
import { api } from '../src/lib/api'

vi.mock('../src/lib/api', () => ({ api: {
  access: async () => ({}), sessions: async () => ({ pin: true, log: [] }), devices: vi.fn(),
} }))

let app
afterEach(() => {
  app?.unmount()
  delete window.HomeHubApp
})

async function render(overview) {
  api.devices.mockResolvedValue(overview)
  const el = document.createElement('div')
  app = createApp(AccessSettings, { part: 'devices' })
  app.mount(el)
  await new Promise((resolve) => setTimeout(resolve, 0))
  return el
}

it('показывает отчёт с конфликтами отдельно от устройства без отчёта', async () => {
  const el = await render({
    pin: true, latest: { mac: '1.9.0' }, cloud_only: [],
    devices: [
      { id: 'm', label: 'Mac', app: '1.9.0', last: '2026-12-22', sync: { pending: 2, conflicts: 1, reported_at: '2026-12-22' } },
      { id: 'a', label: 'Android', app: '2.13', last: '2026-12-22' },
    ],
  })
  expect(el.textContent).toContain('Нет отчёта об офлайн-изменениях')
  expect(el.textContent).toContain('Конфликты · 1')
  expect(el.textContent).not.toContain('Офлайн-события')
  el.querySelector('button[aria-pressed]').click()
  await nextTick()
  expect(el.querySelectorAll('.device-card')).toHaveLength(1)
  expect(el.textContent).not.toContain('Нет отчёта об офлайн-изменениях')
})

it('открывает очередь Android даже без PIN', async () => {
  window.HomeHubApp = { openOfflineEvents: vi.fn() }
  const el = await render({ pin: false, devices: [], cloud_only: [] })
  Array.from(el.querySelectorAll('button')).find((b) => b.textContent === 'Офлайн-события').click()
  expect(window.HomeHubApp.openOfflineEvents).toHaveBeenCalledOnce()
  expect(el.textContent).toContain('Пароль на вход не задан')
})
