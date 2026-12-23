// Облачная очередь Android хранит команды до подтверждения в поле applied.
// Вызываем только до сетевой записи, никогда из catch после неопределённого ответа.
export function queueCloud(op) {
  const app = window.HomeHubApp
  if (!app?.unifiedScope?.() || !app.canQueueCloud?.() || !app.queueOp) {
    throw new Error('Без связи нужна настроенная отправка через Диск. Попробуйте после подключения.')
  }
  if (op.text?.length > 300) throw new Error('Сократите запись до 300 символов.')
  if (op.type === 'event_quick' && /^(?:дело|задача|сделать|надо|нужно|не\s+забыть|напомни(?:ть)?|купи(?:ть|те)?|докупи(?:ть)?|покупки)(?=[\s:,—-]|$)|(?:^|\s)в\s+(?:список\s+)?покуп(?:ки|ок)(?=\s|$)/iu.test(op.text)) {
    throw new Error('Без связи добавляйте дела и покупки в «Списках».')
  }
  if (op.type === 'event_quick' && pendingPhrases().some((p) => p.text === op.text)) {
    throw new Error('Эта фраза уже в очереди.')
  }
  if (op.type === 'item_add' && pendingOps().some((p) => p.type === op.type &&
      p.list_id === op.list_id && p.text === op.text && p.person_id === op.person_id)) {
    throw new Error('Эта запись уже в очереди.')
  }
  let id
  try { id = app.queueOp(JSON.stringify(op)) } catch { /* запись могла пройти */ }
  window.dispatchEvent(new Event('homehub:pending'))
  if (!id) throw new Error('Не удалось подтвердить запись. Проверьте очередь перед повтором.')
  return id
}

export function pendingOps() {
  try {
    const app = window.HomeHubApp
    if (!app?.unifiedScope?.()) return []
    const ops = JSON.parse(app.getPending())
    return Array.isArray(ops) ? ops.filter(Boolean) : []
  } catch { return [] }
}

export function pendingPhrases() {
  return pendingOps().filter((op) => op.type === 'event_quick')
}

function assign(event, op) {
  const esc = event.escort
  if (!esc || event.duty || op.uid !== event.uid || (op.occurrence && event.start !== op.occurrence)) return
  const scope = op.occurrence ? 'once' : 'series'
  if (op.role === 'mode') {
    if (!op.occurrence && esc.mode_scope === 'once') return
    if (op.person && esc.mode !== 'absent') esc.mode = op.person
    esc.mode_scope = op.person ? scope : null
  } else if (['pickup', 'dropoff'].includes(op.role)) {
    const role = esc[op.role]
    if (!role || (!op.occurrence && role.scope === 'once')) return
    role.skip = op.person === '-'
    role.person = role.skip ? null : op.person
    role.scope = op.person ? scope : null
    role.conflicts = []
    event.escort_issue = null
  } else return
  event._pending = true
}

// Исходный снимок нужен для следующих обновлений, в том числе при отказе сервера.
export function applyPending(snap, pending, online = false) {
  const active = pending?.filter((op) => op?.id && !snap?.applied?.includes(op.id))
  if (!snap || !active?.length) return snap
  const next = JSON.parse(JSON.stringify(snap))
  for (const op of active) {
    if (op.type === 'escort') {
      for (const event of next.events || []) assign(event, op)
    } else if (op.type === 'item_add') {
      const list = next.lists?.find((l) => l.id === op.list_id)
      if (online && list?.items?.some((i) => !i.done && i.text === op.text &&
          (i.person_id ?? null) === (op.person_id ?? null))) continue
      const id = 'p:' + op.id
      if (list?.items && !list.items.some((i) => i.id === id)) {
        list.items.push({ id, text: op.text, done: false, person_id: op.person_id, _pending: true })
      }
    } else if (op.type === 'item_done' || op.type === 'item_delete') {
      for (const list of next.lists || []) {
        const pos = list.items?.findIndex((i) => i.id === op.item_id)
        if (!(pos >= 0)) continue
        if (op.type === 'item_delete') list.items.splice(pos, 1)
        else Object.assign(list.items[pos], { done: !!op.done, _pending: true })
      }
    }
  }
  return next
}
