// Общее состояние приложения: настройки, фильтр людей, загрузка событий.
import { reactive, computed, nextTick } from 'vue'
import { api, net, CLIENT_ID, setAuthHandler } from './api'
import { unifiedAndroid, scopedKey, sessionLocked, snapshotConfig, snapshotEvents } from './androidSnapshot'
import { queueCloud, pendingPhrases } from './androidPending'
import { isoLocal, isoDate } from './dates'

const LS_KEY = scopedKey('homecal.prefs')

function loadPrefs() {
  try {
    if (unifiedAndroid && !localStorage.getItem(LS_KEY)) {
      const legacy = localStorage.getItem('homecal.prefs')
      if (legacy) {
        localStorage.setItem(LS_KEY, legacy)
        localStorage.removeItem('homecal.prefs')
      }
    }
    return JSON.parse(localStorage.getItem(LS_KEY) || '{}')
  } catch { return {} }
}
export function savePrefs() {
  try {
    localStorage.setItem(LS_KEY, JSON.stringify({ hiddenPeople: state.hiddenPeople, view: state.view, calView: state.calView, timelineDays: state.timelineDays, weekDays: state.weekDaysPref,
      textSize: state.textSize, initials: state.initials, onboarded: state.onboarded, haptics: state.haptics, icons: state.icons, iconsV: 2, weekDense: state.weekDense, newsSeen: state.newsSeen }))
  } catch {}
}

const CFG_KEY = scopedKey('homecal.config')
const EV_KEY = scopedKey('homecal.events')
function readJson(key, fallback) {
  try { return JSON.parse(localStorage.getItem(key) || 'null') ?? fallback } catch { return fallback }
}
function writeJson(key, value) {
  try { localStorage.setItem(key, JSON.stringify(value)) } catch {}
}
// Выход/потеря доступа: забываем сохранённые данные семьи.
function forgetCached() {
  try { localStorage.removeItem(CFG_KEY); localStorage.removeItem(EV_KEY) } catch {}
}

// Старые Android-клиенты добавляют только версию без имени платформы.
const app = /HomeHubApp\/\S+(?: \((iPhone|Mac)\))?$/.exec(globalThis.navigator?.userAgent || '')
export const calendarDevice = app ? (app[1] || 'Android') : ''
export const androidApp = calendarDevice === 'Android'
export const phoneAgenda = androidApp || calendarDevice === 'iPhone'
const calendarKey = scopedKey(`homecal.${calendarDevice.toLowerCase()}.hiddenCalendars`)
function readDeviceCalendars() {
  if (calendarDevice !== 'Android') return globalThis.window?.HomeHubIPhoneHiddenCalendars
  try { return JSON.parse(window.HomeHubApp?.getHiddenCalendars?.() ?? 'null') }
  catch { return null }
}
const deviceCalendars = readDeviceCalendars()
const savedCalendars = Array.isArray(deviceCalendars) ? deviceCalendars : readJson(calendarKey, [])

const prefs = loadPrefs()
const params = new URLSearchParams(location.search)

export const state = reactive({
  config: sessionLocked() ? null : readJson(CFG_KEY, null) || snapshotConfig(), // прошлые настройки — экран рисуется сразу, свежие подтянутся
  error: null,
  needLogin: sessionLocked(),
  // В приложении открываем день, в мобильном браузере — месяц.
  view: params.get('view') || (params.has('kiosk') ? prefs.view : phoneAgenda ? 'today' : (typeof matchMedia === 'function' && matchMedia('(max-width: 599px)').matches ? 'month' : prefs.view)) || 'today',
  kiosk: params.has('kiosk'),
  cursor: new Date(), // дата, вокруг которой строится текущий вид
  hiddenPeople: prefs.hiddenPeople || [],
  hiddenCalendars: calendarDevice && Array.isArray(savedCalendars)
    ? savedCalendars.filter((key) => typeof key === 'string') : [],
  status: null,
  revision: 0, // увеличивается после синхронизации — виды перезагружают данные
  selected: null, // открытое в карточке событие
  driverPick: null, // событие, для которого открыт быстрый выбор водителя
  timelineDays: prefs.timelineDays || 7,
  weekDaysPref: prefs.weekDays || null, // 3 | 5 | 7; пусто — по размеру экрана
  calView: prefs.calView || 'timeline', // последний календарный вид (вкладка «Календарь» на телефоне)
  moveWarn: null, // предупреждение о конфликтах при переносе: { e, items, resolve }
  moveAsk: null, // перенос повторяющегося события: ждём «только это / вся серия»
  wizard: false, // мастер секции
  editor: null, // { event } — правка, {} — новое событие
  peopleSheet: false, // лист «Люди» на телефоне
  personSheet: null, // id человека, чей профиль открыт
  toast: null, // { text, undo } — плашка внизу с «Отменить»
  quickAdd: false, // лист ввода фразой
  uiUpdate: '', // версия, которую можно применить после закрытия черновика
  listsRev: 0, // списки изменились не на странице списков — перечитать
  textSize: params.get('size') || prefs.textSize || 'normal', // compact | normal | large
  initials: params.has('initials') ? params.get('initials') !== '0' : !!prefs.initials, // буква человека на плашке (не только цвет)
  onboarded: !!prefs.onboarded || (unifiedAndroid && !!snapshotConfig()), // знакомство пройдено на этом устройстве
  onboarding: false,
  haptics: prefs.haptics !== false, // отклик (вибрация) на важные нажатия
  icons: params.has('icons') ? params.get('icons') !== '0' : prefs.iconsV === 2 ? !!prefs.icons : true, // значки событий 🏊 🩺 🎂; с v0.20 включены по умолчанию (iconsV)
  weekDense: prefs.weekDense !== false, // «Неделя» на компьютере плотнее (час ниже)
  newsSeen: prefs.newsSeen || 0, // номер последней увиденной записи «Что нового» (lib/news.js)
  newsSeenAtOpen: null,
  datePicker: false, // лист «Перейти к дате» (нажатие на заголовок)
  navDir: 0, // направление последнего сдвига дня/недели — для анимации
})

// Внешний вид: размер текста — множитель --fs (сборка переводит все font-size в calc(… * var(--fs))).
const SIZES = { compact: 0.9, normal: 1, large: 1.15, xlarge: 1.3 }
export function applyLook() {
  if (typeof document === 'undefined') return
  const k = SIZES[state.textSize] || 1
  document.documentElement.style.setProperty('--fs', String(k))
  document.documentElement.dataset.size = state.textSize
}
export function setTextSize(v) { state.textSize = v; savePrefs(); applyLook() }
export function setInitials(v) { state.initials = !!v; savePrefs() }
export function setHaptics(v) { state.haptics = !!v; savePrefs() }
export function setIcons(v) { state.icons = !!v; savePrefs() }
export function finishOnboarding() { state.onboarded = true; state.onboarding = false; savePrefs() }
applyLook()

// Плашка внизу экрана: «Перенесено · Отменить». undo — функция или пусто.
let toastTimer = 0
export function toast(text, undo) {
  clearTimeout(toastTimer)
  state.toast = { text, undo: undo || null, busy: false }
  toastTimer = setTimeout(() => { state.toast = null }, undo ? 6000 : 3500)
}
export function hideToast() { clearTimeout(toastTimer); state.toast = null }
export async function runToastUndo() {
  const t = state.toast
  if (!t?.undo || t.busy) return
  clearTimeout(toastTimer)
  t.busy = true
  try {
    await t.undo()
    toast('Отменено')
  } catch (err) {
    toast('Не удалось отменить: ' + err.message)
  }
}
// Отмена записи в календарь по номерам журнала, которые вернул сервер (в обратном порядке).
export function undoOf(changes) {
  if (!changes?.length) return null
  return async () => {
    for (const id of [...changes].reverse()) await api.undoChange(id)
    await reload()
  }
}

export const CAL_VIEWS = ['timeline', 'week', 'family', 'month', 'agenda']

// Узкий экран (телефон): «Неделя» показывает 3 дня, как iPhone в портретной ориентации.
const mq = typeof matchMedia === 'function' ? matchMedia('(max-width: 599px)') : null
export const screen = reactive({ narrow: !!mq?.matches })
mq?.addEventListener?.('change', (e) => { screen.narrow = e.matches })
export const weekDays = () => state.weekDaysPref || (screen.narrow ? 3 : 7)
export function setWeekDays(n) {
  state.weekDaysPref = n
  savePrefs()
}

export const writableCalendars = () => (state.config?.calendars || []).filter((c) => c.writable && !c.hidden)

// Запрос приложения Mac создаёт только черновик. Сохранение остаётся в EventEditor.
export function openQuickEvent(year, month, day) {
  if (state.needLogin) return 'login'
  if (!state.config) return 'loading'
  if (state.kiosk || !writableCalendars().length) return 'readonly'
  if (hasOpenDraft.value || document.querySelector('[aria-modal="true"]')) return 'draft'
  const date = new Date(year, month - 1, day, 12)
  if (date.getFullYear() !== year || date.getMonth() + 1 !== month || date.getDate() !== day) return 'blocked'
  state.editor = { date, focusPhrase: true }
  return 'opened'
}

export function newEvent(date, template) {
  if (unifiedAndroid && net.offline) return window.HomeHubApp.openOfflineEvents()
  state.editor = { date: date || state.cursor, ...(template ? { template } : {}) }
}
// Новое событие на отрезок, протянутый пальцем/мышью по пустому месту сетки (+ чья колонка).
export function newEventAt(start, end, people, allDay = false) {
  if (unifiedAndroid && net.offline) return window.HomeHubApp.openOfflineEvents()
  state.editor = { date: start, end, ...(allDay ? { allDay: true } : {}), ...(people?.length ? { people } : {}) }
}
// Быстрый выбор водителя по значку «🚗?» на плашке — без карточки события.
export function openDriverPick(e) { state.driverPick = e?.duty ? e.duty.parent : e }
export function editEvent(e) {
  if (unifiedAndroid && net.offline) return window.HomeHubApp.openOfflineEvents()
  if (e._snapshot) return toast('Откройте событие заново после обновления.')
  state.editor = { event: e }
}

export function openEvent(e) {
  // Поездка («Отвезти Марка…») открывает карточку исходного события ребёнка.
  state.selected = e?.duty ? e.duty.parent : e
}

// Перечитать открытое событие после изменений (участники, поездки).
export async function refreshSelected() {
  const e = state.selected
  if (!e) return
  const d = new Date(e.all_day ? e.start + 'T00:00' : e.start)
  const from = new Date(d); from.setDate(from.getDate() - 1)
  const to = new Date(d); to.setDate(to.getDate() + 2)
  const list = await api.events(isoLocal(from), isoLocal(to))
  const fresh = list.find((x) => x.id === e.id) || list.find((x) => x.uid === e.uid && x.start === e.start)
  if (fresh && state.selected?.id === e.id) state.selected = fresh
}

// Перейти к дню на ленте (из поиска, пустых состояний).
export function goToDay(date) {
  state.cursor = new Date(date)
  state.selected = null
  setView('timeline')
}

// Единое «Быстро»: сервер решает, событие это, дело или покупка. Событие открывается в форме для проверки,
// дело и покупки добавляются сразу (с «Отменить»). Возвращает вид того, что получилось.
export async function quickAdd(text, date, draft) {
  if (unifiedAndroid && net.offline) {
    if (draft) throw new Error('Без связи не удалось разобрать фразу. Черновик сохранён на экране.')
    queueCloud({ type: 'event_quick', text })
    toast('Фраза в очереди. Сервер разберёт её после подключения.')
    return 'queued'
  }
  if (unifiedAndroid && pendingPhrases().some((p) => p.text === text)) throw new Error('Эта фраза уже в очереди.')
  const r = await api.quick(text)
  if (r.kind !== 'event') import('./haptic').then((m) => m.haptic('success'))
  if (r.kind === 'event') {
    if (!writableCalendars().length) throw new Error('Нет календаря, в который можно записать событие')
    if (draft && state.editor === draft) draft.parsed = r
    else state.editor = { date: date || state.cursor, parsed: r }
    return 'event'
  }
  if (!r.list_id) throw new Error('Сначала создайте список в разделе «Списки»')
  const ids = []
  if (r.kind === 'shopping') {
    for (const item of r.items) ids.push((await api.addItem(r.list_id, item)).id)
    toast(`В «${r.list_name}»: ${r.items.join(', ')}`, undoItems(ids))
  } else {
    ids.push((await api.addItem(r.list_id, r.text, r.person_id, r.due)).id)
    const due = r.due ? ' · до ' + new Date(r.due + 'T00:00:00').toLocaleDateString('ru-RU', { day: 'numeric', month: 'short' }) : ''
    toast(`В «${r.list_name}»: ${r.text}${due}`, undoItems(ids))
  }
  state.listsRev++
  return r.kind
}
function undoItems(ids) {
  return async () => {
    for (const id of ids) await api.deleteItem(id)
    state.listsRev++
  }
}

// --- замена водителя одной кнопкой ---
// Что можно исправить в поездке: роль занята конфликтом или никто не назначен, и есть свободный взрослый.
export function driverFixes(e) {
  const esc = e?.escort
  if (!esc || esc.mode !== 'escort') return []
  const out = []
  for (const role of ['dropoff', 'pickup']) {
    const r = esc[role]
    if (!r || r.skip) continue
    const busy = r.person && r.conflicts?.length
    if (r.person && !busy) continue
    const cand = (r.free || []).find((id) => id !== r.person)
    if (!cand) continue
    const name = personById.value[cand]?.name || cand
    const was = r.person ? personById.value[r.person]?.name || r.person : null
    const verb = role === 'dropoff' ? 'отвезёт' : 'заберёт'
    out.push({
      role, person: cand, name,
      text: was ? `${was} занят(а) — ${name} свободен(на)` : `${role === 'dropoff' ? 'Отвезти' : 'Забрать'}: никто не назначен`,
      label: was ? `Заменить на ${name}` : `Назначить: ${name}`,
      done: `${name} ${verb}${e.recurring ? ' (только в этот день)' : ''}`,
    })
  }
  return out
}
// Для повторяющихся — только на этот день (замена обычно разовая).
export async function setDriver(e, role, person) {
  if (unifiedAndroid && net.offline) {
    queueCloud({ type: 'escort', uid: e.uid, occurrence: e.recurring ? e.start : null, role, person })
    toast('Назначение в очереди')
    return 'queued'
  }
  await api.setEscort(e.uid, e.recurring ? e.start : null, role, person)
  import('./haptic').then((m) => m.haptic('success'))
  await reload()
}

// Буква человека для плашек: первая буква имени, а если у двоих совпадает — две.
export const personMark = computed(() => {
  const list = (state.config?.people || []).filter((p) => !p.id.startsWith('_'))
  const first = (p) => (p.name || '?').trim().slice(0, 1).toUpperCase()
  const count = {}
  for (const p of list) count[first(p)] = (count[first(p)] || 0) + 1
  return Object.fromEntries(list.map((p) => [p.id, count[first(p)] > 1 ? (p.name || '?').trim().slice(0, 2) : first(p)]))
})

export const people = computed(() => (state.config?.people || []).filter((p) => !p.hidden))
export const personById = computed(() => Object.fromEntries((state.config?.people || []).map((p) => [p.id, p])))
export const visiblePeople = computed(() => people.value.filter((p) => !state.hiddenPeople.includes(p.id)))

export function setTimelineDays(n) {
  state.timelineDays = n
  savePrefs()
}

// Плавная смена экрана/дня: View Transitions API там, где он есть (Chrome/Android WebView 111+, Safari 18+);
// направление (−1 назад, 1 вперёд, 0 — смена вида) задаёт анимацию в styles.css. Без поддержки — как раньше, сразу.
export function animate(dir, fn) {
  const reduce = typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches
  if (typeof document === 'undefined' || !document.startViewTransition || reduce || state.kiosk) { fn(); return }
  document.documentElement.dataset.nav = dir > 0 ? 'fwd' : dir < 0 ? 'back' : 'fade'
  try {
    document.startViewTransition(async () => { fn(); await nextTick() })
  } catch { fn() }
}

export function setView(v) {
  if (v === state.view) return
  animate(0, () => {
    state.view = v
    if (CAL_VIEWS.includes(v)) state.calView = v
    savePrefs()
  })
}

export function togglePerson(id) {
  const i = state.hiddenPeople.indexOf(id)
  if (i >= 0) state.hiddenPeople.splice(i, 1)
  else state.hiddenPeople.push(id)
  savePrefs()
}

export function showOnly(id) {
  state.hiddenPeople = people.value.map((p) => p.id).filter((x) => x !== id)
  savePrefs()
}

export function showAll() {
  state.hiddenPeople = []
  savePrefs()
}

// Цвет события: свой/общий цвет (если задан), иначе цвет первого видимого участника.
export function eventColor(e) {
  if (e.color) return e.color
  const p = e.people.map((id) => personById.value[id]).find(Boolean)
  return p?.color || '#8a94a6'
}

// Одна копия общей встречи может занимать время только у части участников.
export function countsAsBusy(e, personId) {
  return e.tentative_busy !== false && !e.tentative_free_people?.includes(personId)
}

export function calendarEventVisible(event) {
  return !state.hiddenCalendars.length || !event.calendars?.length
    || event.calendars.some((key) => !state.hiddenCalendars.includes(key))
}

export function setCalendarShown(key, shown) {
  if (!calendarDevice) return
  const hidden = new Set(state.hiddenCalendars)
  if (shown) hidden.delete(key)
  else hidden.add(key)
  const keys = [...hidden]
  state.hiddenCalendars = keys
  writeJson(calendarKey, keys)
  saveDeviceCalendarSelection(keys)
}

function saveDeviceCalendarSelection(keys) {
  try {
    if (calendarDevice === 'Android') window.HomeHubApp?.setHiddenCalendars?.(JSON.stringify(keys))
    else window.webkit?.messageHandlers?.homeHubHiddenCalendars?.postMessage(keys)
  } catch { /* старое приложение */ }
}

if (calendarDevice && !Array.isArray(deviceCalendars) && state.hiddenCalendars.length) {
  saveDeviceCalendarSelection(state.hiddenCalendars)
}

export function isEventVisible(e) {
  return calendarEventVisible(e) && e.people.some((id) => !state.hiddenPeople.includes(id))
}

setAuthHandler(() => {
  state.needLogin = true
  state.config = null
  if (unifiedAndroid) {
    forgetCached()
    cache.clear()
    state.selected = state.driverPick = state.editor = state.toast = null
    state.quickAdd = false
  }
})

export async function loadConfig() {
  try {
    state.config = await api.config()
    if (!unifiedAndroid || !net.offline) writeJson(CFG_KEY, state.config)
    state.error = null
    state.needLogin = false
    if (state.config.title) document.title = state.config.title
  } catch (e) {
    if (e.auth) { state.needLogin = true; state.config = null; forgetCached() }
    else if (!state.config) state.error = e.message
  }
}

const cache = new Map()

// Последние несколько диапазонов лежат в localStorage: открытие приложения не ждёт сервер.
function saveEventsCache(key, list) {
  const all = readJson(EV_KEY, {})
  all[key] = { t: Date.now(), list }
  const keys = Object.keys(all).sort((a, b) => all[b].t - all[a].t)
  for (const k of keys.slice(6)) delete all[k]
  try {
    localStorage.setItem(EV_KEY, JSON.stringify(all))
  } catch { // не влезло — оставляем только свежий ответ
    try { localStorage.setItem(EV_KEY, JSON.stringify({ [key]: all[key] })) } catch {}
  }
}

// События и особые дни грузятся независимо: праздники не должны задерживать показ событий.
export function fetchRange(start, end) {
  const key = `${state.revision}|${+start}|${+end}`
  if (cache.has(key)) return cache.get(key)
  const ckey = `${isoLocal(start)}|${isoLocal(end)}`
  const previous = sessionLocked() ? null : readJson(EV_KEY, {})[ckey]?.list
  const local = () => snapshotEvents(start, end, previous || []) || previous || null
  const events = api.events(isoLocal(start), isoLocal(end)).then((list) =>
    unifiedAndroid && net.offline && previous ? (local() || list) : list)
  events.then((list) => {
    if (!unifiedAndroid || (!net.offline && !sessionLocked())) saveEventsCache(ckey, list)
  }).catch(() => {})
  const holidays = api.holidays(isoDate(start), isoDate(end)).catch(() => [])
  // cached — прошлый ответ для этого диапазона: показываем сразу, пока идёт запрос.
  const cached = unifiedAndroid && net.offline ? local() : previous || snapshotEvents(start, end)
  const entry = { events, holidays, cached }
  cache.set(key, entry)
  events.catch(() => cache.delete(key))
  if (cache.size > 30) cache.delete(cache.keys().next().value)
  return entry
}

// Версия интерфейса, с которой собрана эта страница (хеш коммита подставляет сборка образа), и проверка, не вышла ли новее.
export const UI_BUILD = import.meta.env.VITE_BUILD || ''
export const hasOpenDraft = computed(() => !!(state.editor || state.wizard || state.quickAdd))
let checking = false

export function applyUiUpdate() {
  if (hasOpenDraft.value || !state.uiUpdate) return
  const server = state.uiUpdate
  try {
    if (sessionStorage.getItem('homecal.reloaded') === server) return
    sessionStorage.setItem('homecal.reloaded', server)
  } catch { /* хранилище может быть недоступно */ }
  location.reload()
}

export async function checkUiVersion() {
  if (!UI_BUILD || checking) return
  checking = true
  try {
    const r = await fetch('/api/health', { cache: 'no-store' })
    const v = String((await r.json()).version || '')
    const server = v.includes('+') ? v.split('+')[1] : ''
    if (server && server !== UI_BUILD) {
      const awaitingUser = !!state.uiUpdate
      state.uiUpdate = server
      if (!awaitingUser) applyUiUpdate()
    } else if (server === UI_BUILD) state.uiUpdate = ''
  } catch {} finally { checking = false }
}
if (typeof document !== 'undefined') {
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') checkUiVersion() })
  setInterval(checkUiVersion, 5 * 60 * 1000)
  setTimeout(checkUiVersion, 3000)
}

// Живое обновление: сервер сообщает по SSE, что данные изменились (с этого или другого устройства) — перезагружаемся.
let live = null
export function connectLive() {
  if (live || typeof EventSource === 'undefined') return
  let rev = null
  let t = 0
  live = new EventSource('/api/stream')
  live.onmessage = (m) => {
    let d
    try { d = JSON.parse(m.data) } catch { d = { rev: m.data } }
    // Свою запись пропускаем, если экран только что перезагрузился сам; иначе (запись без перезагрузки) обновляемся как раньше.
    const ownDone = d.o === CLIENT_ID && Date.now() - lastReloadAt < 5000
    if (rev !== null && d.rev !== rev && !ownDone) {
      clearTimeout(t)
      t = setTimeout(() => reload().catch(() => {}), 400)
    }
    rev = d.rev
  }
}

export async function refreshStatus() {
  try { state.status = await api.status() } catch {}
}

export async function syncNow() {
  await api.sync()
  await reload()
}

export function refreshSavedData() {
  cache.clear()
  state.revision++
  state.listsRev++
}

let lastReloadAt = 0

export async function reload() {
  lastReloadAt = Date.now()
  // Внутри Android-приложения — сразу обновить виджет на рабочем столе.
  try { window.HomeHubApp?.refreshWidget() } catch {}
  cache.clear()
  await loadConfig()
  await refreshStatus()
  if (unifiedAndroid && !net.offline && state.selected?._snapshot) await refreshSelected().catch(() => {})
  state.revision++
}
