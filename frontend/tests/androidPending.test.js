import { afterEach, expect, it, vi } from 'vitest'
import { applyPending, queueCloud } from '../src/lib/androidPending'

afterEach(() => { delete window.HomeHubApp })

it('не ставит команду без облака и не повторяет неоднозначный запрос', () => {
  const queueOp = vi.fn(() => { throw new Error('test') })
  window.HomeHubApp = { unifiedScope: () => 's', canQueueCloud: () => false, queueOp }
  const op = { type: 'item_done', item_id: 7, done: true }
  expect(() => queueCloud(op)).toThrow(/Диск/)
  expect(queueOp).not.toHaveBeenCalled()
  window.HomeHubApp.canQueueCloud = () => true
  expect(() => queueCloud(op)).toThrow(/перед повтором/)
  expect(queueOp).toHaveBeenCalledTimes(1)
})

it('не отправляет покупки как встречу, проверяет дубли и оповещает об очереди', () => {
  const queueOp = vi.fn(() => 'op1')
  window.HomeHubApp = { unifiedScope: () => 's', canQueueCloud: () => true, queueOp,
    getPending: () => JSON.stringify([{ type: 'event_quick', text: 'Врач 13.01' }]) }
  const submit = (text) => queueCloud({ type: 'event_quick', text })
  expect(() => submit('Купить хлеб')).toThrow(/Списках/)
  expect(() => submit('Врач 13.01')).toThrow(/очереди/)
  const changed = vi.fn()
  window.addEventListener('homehub:pending', changed, { once: true })
  expect(submit('Зал 15.01')).toBe('op1')
  expect(changed).toHaveBeenCalledOnce()
  expect(queueOp).toHaveBeenCalledTimes(1)
  expect(JSON.parse(queueOp.mock.calls[0][0])).toEqual({ type: 'event_quick', text: 'Зал 15.01' })
})

it('учитывает только неподтверждённые операции и сохраняет исходный снимок', () => {
  const snap = { lists: [{ id: 2, items: [{ id: 3, done: false }, { id: 4 }] }], applied: ['old'] }
  const pending = [
    { type: 'item_add', id: 'old', list_id: 2, text: 'Уже подтверждено' },
    { type: 'item_add', id: 'new', list_id: 2, text: 'Хлеб', person_id: 'p' },
    { type: 'item_done', id: 'mark', item_id: 3, done: true },
    { type: 'item_delete', id: 'remove', item_id: 4 },
  ]
  const next = applyPending(snap, pending)
  expect(next.lists[0].items).toEqual([{ id: 3, done: true, _pending: true },
    { id: 'p:new', done: false, text: 'Хлеб', person_id: 'p', _pending: true }])
  expect(applyPending(next, pending)).toEqual(next)
  expect(snap.lists[0].items).toEqual([{ id: 3, done: false }, { id: 4 }])
})

it('сохраняет приоритет разового водителя над назначением всей серии', () => {
  const event = (start) => ({ uid: 'e', start, escort: { pickup: {} } })
  const op = { type: 'escort', uid: 'e', role: 'pickup', person: 'p' }
  const next = applyPending({ events: [event('10'), event('11')] }, [
    { ...op, id: 'a', occurrence: '10' }, { ...op, id: 'b', person: '-' },
  ])
  expect(next.events[0].escort.pickup.person).toBe('p')
  expect(next.events[1].escort.pickup.skip).toBe(true)
})
