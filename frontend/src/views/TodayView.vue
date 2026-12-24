<template>
  <div class="today" :class="{ kiosk: state.kiosk, phone }">
    <div v-if="phone" class="day-switch">
      <div class="dates" role="group" aria-label="Дни недели">
        <button v-for="d in week" :key="isoDate(d)" :aria-label="formatDayLong(d)" :aria-pressed="sameDay(day, d)"
                :class="{ current: sameDay(d, now) }" @click="state.cursor = d">
          {{ d.toLocaleDateString('ru-RU', { weekday: 'short' }) }}<b>{{ d.getDate() }}</b>
        </button>
      </div>
      <div class="seg" role="group" aria-label="Расписание дня">
        <button :class="{ on: !grid }" :aria-pressed="!grid" @click="grid = false">Список</button>
        <button :class="{ on: grid }" :aria-pressed="grid" @click="grid = true">Сетка</button>
      </div>
    </div>
    <section class="hero">
      <div class="clock">
        <span class="hm">{{ hm }}</span>
        <span v-if="holiday && holiday.type !== 'vacation'" class="holiday">{{ holiday.name }}</span>
        <span v-if="holiday?.vacation" class="vacation">{{ holiday.vacation }}</span>
      </div>
      <WeatherNow />
    </section>

    <NowNext v-if="isToday && !state.kiosk" :events="todays" :now="now" />

    <DayTasks v-if="calendarDevice === 'iPhone' && phone" :date="isoDate(day)" :today="isToday" />

    <details v-if="phone && clashes.length" :key="'overlap-' + isoDate(day)" class="brief overlaps">
      <summary>Пересечения в расписании · {{ clashes.length }}</summary>
      <div v-for="pair in clashes" :key="pair.key" class="pair">
        <strong>{{ pair.time }}</strong>
        <button v-for="e in pair.events" :key="e.id" @click="openEvent(e)">
          {{ titleWithIcon(e) }} · {{ who(e) }}
        </button>
      </div>
    </details>

    <details v-if="evening && coveredDay(nextDay) && (loaded || tomorrow.length)" class="brief evening">
      <summary>Завтра · {{ tomorrow.length ? 'событий ' + tomorrow.length : 'нет событий' }}
        <small v-if="firstTomorrow">С {{ formatTime(firstTomorrow.start) }} · {{ firstTomorrow.e.title }}</small>
      </summary>
      <div class="next-list">
        <EventPill v-for="e in tomorrow" :key="e.id" :e="e" hide-escort />
        <button class="btn" @click="state.cursor = nextDay">Открыть завтра</button>
      </div>
    </details>

    <form class="quick" @submit.prevent="addQuick">
      <input v-model="quickText" :placeholder="offline ? 'Событие, например «Йога 24.12 в 18:30»' : 'Быстро: «Йога завтра в 18:30», «купить молоко», «дело: …»'"
             :aria-label="offline ? 'Добавить событие в очередь' : 'Быстро добавить событие, дело или покупку'"
             autocomplete="off" enterkeyhint="go" />
      <MicButton @text="(t) => { quickText = t; addQuick() }" @error="(m) => toast(m)" />
      <button class="btn filled" :aria-label="quickText.trim() ? 'Добавить' : 'Новое событие'">＋</button>
    </form>

    <p v-for="op in phrases" :key="op.id" class="small faint">{{ op.text }} · в очереди</p>

    <BirthdayStrip />
    <CountdownStrip />

    <!-- Поездки детей: сегодня и завтра -->
    <section v-if="trips.length" class="trips">
      <h2 class="sec">Отвезти и забрать</h2>
      <div class="group">
        <template v-for="t in trips" :key="t.e.id">
        <button class="row trip" :class="t.e.escort_issue" @click="openEvent(t.e)">
          <span class="when">
            <strong>{{ t.time }}</strong>
            <small>{{ t.day }}</small>
          </span>
          <span class="what">
            <span class="title"><span v-if="t.e.escort_issue" class="state" :title="t.stateText"><Ico name="car" /></span>{{ titleWithIcon(t.e) }}</span>
            <span class="sr-only">{{ t.stateText }}</span>
            <EscortBadge :e="t.e" />
          </span>
          <span class="chev" aria-hidden="true">›</span>
        </button>
        <div v-if="t.fixes.length" class="row fixrow">
          <button v-for="f in t.fixes" :key="f.role" class="fixbtn" :disabled="fixing" :title="f.text" @click="applyFix(t.e, f)">
            {{ f.role === 'dropoff' ? 'Отвезёт' : 'Заберёт' }} {{ f.name }}
          </button>
        </div>
        </template>
      </div>
    </section>

    <!-- Пустой день: что ближайшее и когда, и как быстро что-то добавить -->
    <section v-if="freeDay" class="free-day">
      <div class="fd-head">
        <span class="fd-ico" aria-hidden="true"><Ico name="sun" /></span>
        <div>
          <strong>{{ isToday ? 'Сегодня' : 'В этот день' }} свободно</strong>
          <span v-if="nextLoaded && !nextList.length && coveredDay(addDays(day, 30))" class="faint">В ближайший месяц событий нет</span>
          <span v-else-if="nextList.length" class="faint">Ближайшее:</span>
        </div>
      </div>
      <button v-for="n in nextList" :key="n.id" class="fd-next" @click="goToDay(n.date)">
        <span class="fd-when">{{ n.when }}</span>
        <span class="fd-title">{{ n.title }}</span>
        <span class="chev" aria-hidden="true">›</span>
      </button>
      <div v-if="!state.kiosk" class="fd-acts">
        <button class="btn filled" @click="newEvent(day)">＋ Добавить на {{ isToday ? 'сегодня' : 'этот день' }}</button>
        <span v-if="!touchUi" class="faint fd-hint">или протяните мышью по сетке ниже</span>
        <span v-else class="faint fd-hint">или подержите палец на сетке ниже</span>
      </div>
    </section>

    <Skeleton v-if="!loaded && !todays.length" blocks :rows="3" class="sk" />
    <p v-if="!coveredDay(day) && !todays.length" class="empty">На эту дату нет сохранённых данных.</p>
    <section v-else ref="daySec" class="day-section">
      <DayList v-if="phone && !grid && columns.length" :key="isoDate(day)" :day="day" :now="now" :events="todays" />
      <DayGrid v-else-if="columns.length" :columns="columns" :day="day" :now="now" />
      <p v-else class="empty">Выберите хотя бы одного человека в списке «Люди».</p>
    </section>

    <section v-if="tomorrow.length && !evening" class="next">
      <h2 class="sec">{{ nextLabel }}</h2>
      <div class="next-list">
        <EventPill v-for="e in tomorrow" :key="e.id" :e="e" hide-escort />
      </div>
    </section>
  </div>
</template>

<script setup>
import Ico from '../components/Ico.vue'
import Skeleton from '../components/Skeleton.vue'
import { titleWithIcon } from '../lib/icons'
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from 'vue'
import DayTasks from '../components/DayTasks.vue'
import { phoneAgenda, calendarDevice, state, countsAsBusy, visiblePeople, openEvent, quickAdd, toast, goToDay, isEventVisible, driverFixes, setDriver, newEvent } from '../lib/store'
import { api, net } from '../lib/api'
import { pendingPhrases } from '../lib/androidPending'
import { coveredDay, unifiedAndroid } from '../lib/androidSnapshot'

const offline = computed(() => unifiedAndroid && net.offline)
const phrases = ref([])
watch(() => [state.revision, state.needLogin], () => {
  phrases.value = unifiedAndroid && !state.needLogin ? pendingPhrases() : []
}, { immediate: true })
const quickText = ref('')
async function addQuick() {
  const t = quickText.value.trim()
  if (!t) { newEvent(day.value); return }   // пустое поле — «＋» открывает форму нового события на этот день
  try {
    await quickAdd(t, state.cursor)
    quickText.value = ''
  } catch (err) { toast(err.message) }
}
import { useRange } from '../lib/useRange'
import { formatDayLong, startOfWeek, addDays, startOfDay, overlaps, isoDate, isoLocal, eventRange, sameDay, relativeDayName, formatTime } from '../lib/dates'
import EventPill from '../components/EventPill.vue'
import EscortBadge from '../components/EscortBadge.vue'
import WeatherNow from '../components/WeatherNow.vue'
import NowNext from '../components/NowNext.vue'
import DayList from '../components/DayList.vue'
import DayGrid from '../components/DayGrid.vue'
import BirthdayStrip from '../components/BirthdayStrip.vue'
import CountdownStrip from '../components/CountdownStrip.vue'
import MicButton from '../components/MicButton.vue'

const phone = phoneAgenda && !state.kiosk
const modeKey = 'homecal.' + calendarDevice.toLowerCase() + '.dayMode'
const week = computed(() => Array.from({ length: 7 }, (_, i) => addDays(startOfWeek(day.value), i)))
const grid = ref(false)
if (phone) {
  try { grid.value = localStorage.getItem(modeKey) === 'grid' } catch {}
  watch(grid, (on) => {
    try { localStorage.setItem(modeKey, on ? 'grid' : 'list') } catch {}
  })
}
const now = ref(new Date())
const daySec = ref(null)
let t
onMounted(() => { t = setInterval(() => (now.value = new Date()), 15000) })
onUnmounted(() => clearInterval(t))

const day = computed(() => startOfDay(state.cursor))
const isToday = computed(() => sameDay(day.value, now.value))
const { events, holidayMap, loaded } = useRange(() => ({ start: day.value, end: addDays(day.value, 2) }))

// На телефоне при открытии «Сегодня» сразу показываем сетку дня, а не часы и погоду над ней.
let scrolled = false
function toGrid() {
  if (phone || scrolled || !daySec.value || !isToday.value || state.kiosk || window.innerWidth >= 900) return
  scrolled = true
  // шапка при прокрутке дальше 140 px сворачивается (~80 px) — считаем отступ под ту высоту, что будет после прокрутки
  const full = document.querySelector('.toolbar')?.offsetHeight || 118
  const top = daySec.value.getBoundingClientRect().top + window.scrollY
  const y = top - 84 > 140 ? top - 84 : top - full
  window.scrollTo({ top: Math.max(0, y) })
}
onMounted(() => setTimeout(() => nextTick(toGrid), 1200))
watch(() => events.value.length, (n) => { if (n) setTimeout(() => nextTick(toGrid), 150) }, { once: true })

const hm = computed(() =>
  isToday.value ? now.value.toLocaleTimeString('ru-RU', { hour: '2-digit', minute: '2-digit' }) : String(day.value.getDate()),
)
const holiday = computed(() => holidayMap.value[isoDate(day.value)])

const todays = computed(() => events.value.filter((e) => overlaps(e, day.value, addDays(day.value, 1))))

const columns = computed(() =>
  visiblePeople.value
    .map((person) => {
      const evs = todays.value.filter((e) => e.people.includes(person.id))
      const nowEvent = isToday.value
        ? evs.find((e) => countsAsBusy(e, person.id) && !e.all_day && eventRange(e).start <= now.value && eventRange(e).end > now.value)
        : null
      return { person, events: evs, nowEvent }
    })
    .filter((c) => c.events.length || !c.person.id.startsWith('_')),
)

// День без событий у выбранных людей: показываем, что ближайшее (ищем на месяц вперёд).
const freeDay = computed(() => loaded.value && coveredDay(day.value) && visiblePeople.value.length > 0 && !todays.value.some(isEventVisible))
const upcoming = ref([])
const nextLoaded = ref(false)
watch([freeDay, day, () => state.revision], async ([free]) => {
  nextLoaded.value = false
  upcoming.value = []
  if (!free) return
  const from = addDays(day.value, 1)
  try {
    upcoming.value = await api.events(isoLocal(from), isoLocal(addDays(from, 31)))
  } catch { /* подсказка необязательна */ }
  nextLoaded.value = true
}, { immediate: true })
// До трёх ближайших событий (по одному на день, чтобы не было трёх повторов одной секции).
const nextList = computed(() => {
  const out = []
  const days = new Set()
  for (const e of upcoming.value) {
    if (e.duty || !isEventVisible(e)) continue
    const r = eventRange(e)
    const key = isoDate(r.start)
    if (days.has(key)) continue
    days.add(key)
    const rel = relativeDayName(r.start, now.value)
    const dayText = ['Сегодня', 'Завтра'].includes(rel) ? rel
      : cap(r.start.toLocaleDateString('ru-RU', { weekday: 'short', day: 'numeric', month: 'short' }))
    out.push({ id: e.id, date: r.start, title: e.title, when: e.all_day ? dayText : `${dayText}, ${formatTime(r.start)}` })
    if (out.length === 3) break
  }
  return out
})
const cap = (t) => t.charAt(0).toUpperCase() + t.slice(1)
const touchUi = typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches

const nextDay = computed(() => addDays(day.value, 1))
const nextLabel = computed(() => relativeDayName(nextDay.value, now.value))
const tomorrow = computed(() =>
  events.value.filter((e) => overlaps(e, nextDay.value, addDays(nextDay.value, 1)) &&
    !(e.all_day && overlaps(e, day.value, addDays(day.value, 1)))),
)

const evening = computed(() => phone && isToday.value && now.value.getHours() >= 18)
const timed = (list) => list.filter((e) => !e.all_day && !e.absent)
  .map((e) => ({ e, ...eventRange(e) })).sort((a, b) => a.start - b.start)
const firstTomorrow = computed(() => timed(tomorrow.value).find((item) => item.start >= nextDay.value))
const busyPeople = (e) => visiblePeople.value.filter((p) => e.people.includes(p.id) && countsAsBusy(e, p.id))
const who = (e) => busyPeople(e).map((p) => p.name).join(', ') || 'Семья'

// Сравниваем только видимые события. Касание границ и поездка к своему событию не считаются.
const clashes = computed(() => {
  const items = timed(todays.value).filter(({ e }) => busyPeople(e).length)
  const pairs = []
  for (const [i, a] of items.entries()) {
    for (let j = i + 1; j < items.length && items[j].start < a.end; j++) {
      const b = items[j]
      if (a.e.duty?.parent?.id === b.e.id || b.e.duty?.parent?.id === a.e.id) continue
      const start = Math.max(day.value, b.start)
      const end = Math.min(nextDay.value, a.end, b.end)
      if (start >= end || (isToday.value && end <= now.value)) continue
      pairs.push({ key: JSON.stringify([a.e.id, b.e.id]), events: [a.e, b.e],
        time: formatTime(new Date(start)) + '–' + formatTime(new Date(end)) })
    }
  }
  return pairs
})

// Замена водителя одной кнопкой: занят или никто не назначен → первый свободный взрослый.
const fixing = ref(false)
async function applyFix(e, f) {
  fixing.value = true
  try {
    if (await setDriver(e, f.role, f.person) !== 'queued') toast(f.done)
  } catch (err) { toast('Не удалось: ' + err.message) } finally { fixing.value = false }
}

// Поездки: события детей сегодня (ещё не закончившиеся) и завтра.
const trips = computed(() =>
  events.value
    .filter((e) => e.escort && !e.all_day && eventRange(e).end > now.value)
    .filter((e) => e.escort.mode === 'escort' && ['dropoff', 'pickup'].some((r) => !e.escort[r].skip))
    .map((e) => {
      const r = eventRange(e)
      const issue = e.escort_issue
      return {
        e,
        time: `${formatTime(r.start)}–${formatTime(r.end)}`,
        day: relativeDayName(r.start, now.value),
        stateText: issue === 'conflict' ? 'Назначенный занят' : issue === 'unassigned' ? 'Никто не назначен' : 'Всё в порядке',
        fixes: driverFixes(e),
      }
    }),
)
</script>

<style scoped>
.today { padding: 20px 24px 32px; display: flex; flex-direction: column; gap: 26px; max-width: 1400px; }
.quick { display: flex; gap: 8px; margin: 6px 0 14px; max-width: 640px; }
.quick input { flex: 1; min-width: 0; font: inherit; padding: 10px 14px; border-radius: 12px; border: .5px solid var(--line); background: var(--surface); color: var(--ink); }
.quick .btn { min-width: 44px; font-size: 20px; }
.hero { display: flex; align-items: center; justify-content: space-between; gap: 24px; flex-wrap: wrap; }
.clock { display: flex; align-items: baseline; gap: 18px; flex-wrap: wrap; }
.hm { font-family: var(--font-display); font-size: clamp(64px, 9vw, 112px); font-weight: 200; letter-spacing: -0.04em; line-height: .9; }
.holiday { color: var(--red); font-weight: 600; font-size: 17px; }
/* на компьютере крупные часы не нужны — время скромно, день начинается с событий; на экране на стене — как было */
@media (min-width: 900px) { .today:not(.kiosk) .hm { font-size: 44px; font-weight: 300; letter-spacing: -0.02em; } }
.vacation { color: #34c759; font-weight: 600; font-size: 17px; }
.free-day {
  display: flex; flex-direction: column; gap: 6px; background: var(--surface-2); border-radius: var(--radius-m); padding: 14px 16px; max-width: 760px;
}
.fd-head { display: flex; gap: 12px; align-items: center; }
.fd-head > div { display: flex; flex-direction: column; }
.fd-head strong { font-size: 17px; }
.fd-ico { font-size: 26px; color: #ff9500; line-height: 1; }
.fd-next {
  display: flex; align-items: center; gap: 10px; border: 0; background: var(--surface); border-radius: 10px; padding: 9px 12px;
  font: inherit; color: var(--ink); text-align: left; cursor: pointer;
}
.fd-next:hover { background: var(--fill); }
.fd-when { color: var(--ink-2); font-size: 13px; flex: none; width: 9.5em; font-variant-numeric: tabular-nums; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.fd-title { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-weight: 600; }
.chev { color: var(--ink-3); }
.fd-hint { font-size: 13px; }
.fd-acts { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; margin-top: 4px; }
.sec { font-size: 20px; font-weight: 700; margin: 0 0 10px; letter-spacing: -0.01em; }

.trips .group { background: var(--surface-2); max-width: 760px; }
.fixrow { gap: 8px; align-items: center; flex-wrap: wrap; padding-top: 0 !important; margin-top: -6px; }
.fixrow::before { display: none; }
.fixbtn {
  border: 0; border-radius: 999px; padding: 7px 14px; min-height: 34px; font: inherit; font-size: 13px; font-weight: 600; cursor: pointer;
  background: var(--fill); color: var(--ink);
}
.fixbtn:hover { background: color-mix(in srgb, var(--ink) 14%, transparent); }
.fixbtn:active { transform: scale(.96); }
.trip { width: 100%; border: 0; background: none; text-align: left; color: inherit; }
.trip:hover { background: var(--fill); }
.trip .when { display: flex; flex-direction: column; width: 6.8em; flex: none; white-space: nowrap; }
.trip .when strong { font-size: 14px; font-weight: 600; }
.trip .when small { font-size: 12px; color: var(--ink-2); }
.trip .what { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 2px; }
.trip .title { font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
/* один сигнал: машинка цвета проблемы перед названием (оранжевая — никого, красная — назначенный занят) */
.trip .state { display: inline-flex; margin-right: 6px; color: var(--warn); font-size: 16px; vertical-align: -2px; }
.trip.conflict .state { color: var(--red); }
.trip .chev { color: var(--ink-3); font-size: 20px; flex: none; }
.fixrow { padding-left: calc(16px + 6.8em + 12px) !important; }
@media (max-width: 600px) { .fixrow { padding-left: 16px !important; } }

.board {
  display: grid; grid-template-columns: repeat(var(--cols), minmax(210px, 1fr)); gap: 12px;
  overflow-x: auto; padding-bottom: 4px;
}
.col { --c: #888; background: var(--surface-2); border-radius: var(--radius-l); padding: 12px 10px 12px; min-width: 0; }
.col h2 { font-size: 17px; font-weight: 700; margin: 0 2px 10px; display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.avatar {
  width: 30px; height: 30px; border-radius: 50%; display: grid; place-items: center; flex: none;
  background: var(--c); color: #fff; font-size: 16px; font-weight: 600;
}
.pn { flex: 1; min-width: 0; }
.status { font-size: 12px; font-weight: 600; color: var(--c); width: 100%; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.list { display: flex; flex-direction: column; gap: 5px; }
.list .empty { padding: 6px 4px; margin: 0; }
.next-list { display: grid; grid-template-columns: repeat(auto-fill, minmax(220px, 1fr)); gap: 6px; }

@media (max-width: 899px) {
  .today { padding: 14px 12px 24px; gap: 22px; }
  .board { grid-template-columns: 1fr; }
  .hm { font-size: 52px; }
  .today { gap: 16px; }
  .day-section { scroll-margin-top: var(--toolbar-h, 118px); }
}
.kiosk .today { padding: 28px 32px; max-width: none; }

.today.phone { gap: 16px; }
.phone .day-switch { order: -5; display: grid; gap: 12px; }
.brief { order: -4; border-radius: 14px; background: var(--surface); padding: 0 14px; overflow-wrap: anywhere; }
.brief summary { padding: 14px 0; cursor: pointer; font-weight: 600; }
.brief summary small { display: block; margin-top: 5px; font-weight: 400; color: var(--ink-2); }
.brief .next-list { padding-bottom: 12px; }
.pair { border-top: 1px solid var(--line); padding: 10px 0; }
.pair button { display: block; width: 100%; text-align: left; min-height: 44px; border: 0; background: none; color: var(--tint); }
.phone .nn { order: -4; max-width: none; }
.phone .nn :deep(.ln) { padding: 14px; overflow-wrap: anywhere; }
.phone .nn :deep(.v .p) { white-space: normal; }
.phone .day-section, .phone .free-day, .phone .sk { order: -3; }
.phone .trips { order: -2; }
.phone .next { order: -1; }
.day-switch .seg button { flex: 1; min-height: 40px; }
.dates { display: grid; grid-template-columns: repeat(7, 1fr); gap: 2px; }
.dates button { display: grid; justify-items: center; gap: 3px; border: 0; padding: 3px 0; background: none; color: var(--ink-2); font-size: 12px; text-transform: uppercase; }
.dates b { color: var(--ink); font-size: 16px; line-height: 34px; width: 34px; border-radius: 50%; }
.dates .current { color: var(--tint); }
.dates .current b { box-shadow: inset 0 0 0 1px var(--tint); }
.dates [aria-pressed=true] b { background: var(--ink); color: var(--surface); box-shadow: none; }
</style>
