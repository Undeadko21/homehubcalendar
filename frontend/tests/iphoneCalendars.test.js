import { afterEach, describe, expect, it, vi } from 'vitest'

async function openOn(userAgent) {
  vi.resetModules()
  vi.stubGlobal('navigator', { userAgent })
  return import('../src/lib/store.js')
}

afterEach(() => {
  localStorage.clear()
  vi.unstubAllGlobals()
})

describe('Календари на iPhone', () => {
  it('сохраняет выбор на устройстве и оставляет событие из видимой копии', async () => {
    const ua = 'Mozilla/5.0 (iPhone) HomeHubApp/1.7.2 (iPhone)'
    const { state, setCalendarShown, calendarEventVisible } = await openOn(ua)
    setCalendarShown('ya/work', false)
    expect(state.hiddenCalendars).toEqual(['ya/work'])
    expect(calendarEventVisible({ calendars: ['ya/work'] })).toBe(false)
    expect(calendarEventVisible({ calendars: ['ya/work', 'ya/home'] })).toBe(true)
    expect(calendarEventVisible({})).toBe(true)
    const reopened = await openOn(ua)
    expect(reopened.state.hiddenCalendars).toEqual(['ya/work'])
    reopened.setCalendarShown('ya/work', true)
    expect(reopened.calendarEventVisible({ calendars: ['ya/work'] })).toBe(true)
  })

  it('обычный браузер игнорирует сохранённый выбор iPhone', async () => {
    localStorage.setItem('homecal.iphone.hiddenCalendars', '["ya/work"]')
    const { state, calendarDevice, setCalendarShown, calendarEventVisible } = await openOn('Mozilla/5.0 (iPhone)')
    setCalendarShown('ya/home', false)
    expect(calendarDevice).toBe('')
    expect(state.hiddenCalendars).toEqual([])
    expect(calendarEventVisible({ calendars: ['ya/work'] })).toBe(true)
  })
})
