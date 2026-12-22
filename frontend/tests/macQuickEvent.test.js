import { beforeEach, describe, expect, it } from 'vitest'
import { state, openQuickEvent } from '../src/lib/store'

describe('ввод с клавиатуры Mac', () => {
  beforeEach(() => {
    Object.assign(state, { config: { calendars: [{ writable: true }] }, editor: null, needLogin: false, kiosk: false })
  })
  it('открывает черновик для выбранной локальной даты и защищает от повторного открытия', () => {
    expect(openQuickEvent(2028, 2, 29)).toBe('opened')
    expect(state.editor).toEqual({ date: new Date(2028, 1, 29, 12), focusPhrase: true })
    const draft = state.editor
    expect(openQuickEvent(2028, 3, 1)).toBe('draft')
    expect(state.editor).toBe(draft)
  })
  it('не открывает форму до входа и без прав на запись', () => {
    state.needLogin = true
    expect(openQuickEvent(2027, 1, 1)).toBe('login')
    state.needLogin = false
    state.config = null
    expect(openQuickEvent(2027, 1, 1)).toBe('loading')
    state.config = { calendars: [] }
    expect(openQuickEvent(2027, 1, 1)).toBe('readonly')
    expect(state.editor).toBeNull()
  })
})
