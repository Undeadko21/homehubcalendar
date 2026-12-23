<template>
  <Sheet :open="!!e" :label="e?.title || ''" @close="close">
    <div v-if="e" class="ev" :style="{ '--c': color }">
      <div class="head">
        <h2>{{ e.title }}</h2>
        <button class="btn close" @click="close">Готово</button>
      </div>
      <p class="when">
        {{ dayLabel }}<br />
        <span class="time">{{ formatEventTime(e) }}</span>
        <span v-if="e.recurring" class="tag">повторяется</span>
        <span v-if="e.tentative" class="tag">предварительно</span>
        <template v-if="e.location"><br /><a :href="mapUrl" target="_blank" rel="noopener" class="where-top"><Ico name="pin" /> {{ e.location }}</a></template>
      </p>

      <p v-if="e.tentative_busy === false || e.tentative_remind === false" class="hint">
        <span v-if="e.tentative_busy === false">Не занимает время при поиске свободных окон. </span>
        <span v-if="e.tentative_remind === false">Напоминания об этой встрече отключены.</span>
      </p>
      <p v-if="writeStatus" class="hint" :class="{ warn: writeStatus !== 'sent' }" role="status">
        <template v-if="writeStatus === 'sent'">Последняя правка отправлена в Яндекс.</template>
        <template v-else-if="writeStatus === 'pending'">
          Правка сохранена дома и ждёт отправки в Яндекс.
          <button class="btn link inline" :disabled="retryingWrite" @click="retryWrite">Повторить отправку</button>
        </template>
        <template v-else-if="writeStatus === 'conflict'">Конфликт с версией Яндекса. Откройте «Изменить», чтобы внести правку в актуальное событие.</template>
        <template v-else>Яндекс отклонил правку. Откройте «Изменить» и попробуйте сохранить снова.</template>
      </p>
      <p v-if="writeRetryError" class="hint warn" role="alert">{{ writeRetryError }}</p>

      <!-- Главные действия — сразу под названием -->
      <div v-if="!e.private" class="acts" role="toolbar" aria-label="Действия с событием">
        <button v-if="canEdit && !offline && !e._snapshot" class="act" @click="edit"><span class="ai"><Ico name="edit" /></span>Изменить</button>
        <button v-if="canEdit && offline && !e.recurring && e.revision" class="act" @click="edit"><span class="ai"><Ico name="edit" /></span>Изменить или удалить</button>
        <button v-if="movable && !offline && !e._snapshot" class="act" :class="{ on: panel === 'move' }" :aria-expanded="panel === 'move'" @click="toggle('move')"><span class="ai"><Ico name="move" /></span>Перенести</button>
        <button v-if="!offline && !e.duty" class="act star" :class="{ on: e.star }" :aria-pressed="!!e.star" :disabled="saving" @click="toggleStar"><span class="ai"><Ico :name="e.star ? 'star-fill' : 'star'" /></span>{{ e.star ? 'Важное' : 'Отметить' }}</button>
        <a v-if="e.location" class="act" :href="routeUrl" target="_blank" rel="noopener"><span class="ai"><Ico name="route" /></span>Маршрут</a>
        <button v-if="!offline && absentKids.length" class="act" :class="{ on: e.absent }" :aria-pressed="!!e.absent" :disabled="saving" @click="toggleAbsent">
          <span class="ai"><Ico :name="e.absent ? 'check' : 'close'" /></span>{{ e.absent ? 'Идёт' : 'Не идёт' }}
        </button>
        <button v-if="canEdit && !offline && !e._snapshot" class="act danger" :class="{ on: panel === 'delete' }" :aria-expanded="panel === 'delete'" @click="toggle('delete')"><span class="ai"><Ico name="trash" /></span>Удалить</button>
      </div>
      <div v-if="!offline && panel === 'move'" class="panel">
        <button v-for="o in MOVES" :key="o.id" class="chip-btn" :disabled="saving" @click="quickMove(o)">{{ o.label }}</button>
        <p class="faint small panel-note">{{ e.recurring ? 'Потом спрошу: только это или вся серия.' : 'Время и длительность сохранятся.' }}</p>
      </div>
      <div v-if="!offline && panel === 'delete'" class="panel">
        <template v-if="e.recurring">
          <button class="chip-btn danger" :disabled="saving" @click="removeEvent(true)">Только {{ shortDay }}</button>
          <button class="chip-btn danger" :disabled="saving" @click="removeEvent(false)">Всю серию</button>
        </template>
        <button v-else class="chip-btn danger" :disabled="saving" @click="removeEvent(false)">Удалить событие</button>
        <button class="chip-btn" @click="panel = null">Отмена</button>
        <p class="faint small panel-note">Удалится и в Яндексе. Сразу после можно нажать «Отменить» внизу экрана.</p>
      </div>

      <!-- Кто отвозит / забирает -->
      <template v-if="e.escort">
        <h3 class="group-title">Как добирается {{ childNames }}</h3>
        <div v-if="e.escort.mode === 'absent'" class="group absent-box">
          <p class="row hint muted">
            {{ (e.absent?.note && e.absent.note !== 'не идёт') ? 'Не идёт: ' + e.absent.note : 'Не идёт' }} — водитель не нужен, поездки и напоминаний нет.
            Вернуть — кнопкой «Идёт» вверху или в настройках («Болеет / не идёт»).
          </p>
        </div>
        <div v-else class="group">
          <div v-if="e.recurring" class="row">
            <div class="seg scope" role="tablist" aria-label="Как применить">
              <button :class="{ on: scope === 'series' }" @click="scope = 'series'">Всегда</button>
              <button :class="{ on: scope === 'once' }" @click="scope = 'once'">Только {{ shortDay }}</button>
            </div>
          </div>
          <div class="row stack">
            <div class="seg modes" role="radiogroup" aria-label="Как добирается">
              <button v-for="m in MODES" :key="m.id" role="radio" :aria-checked="e.escort.mode === m.id"
                      :class="{ on: e.escort.mode === m.id }" :disabled="saving" @click="setMode(m.id)">{{ m.label }}</button>
            </div>
            <p class="hint muted">
              <template v-if="e.escort.mode === 'together'">
                Едут все вместе — выбирать, кто везёт, не нужно.
                <template v-if="(e.escort.together_people || []).length">Событие показано у: {{ e.escort.together_people.map(personName).join(', ') }} (поменять — в «Чьё событие»).</template>
              </template>
              <template v-else-if="e.escort.mode === 'home'">Событие дома — везти никуда не нужно.</template>
              <template v-else-if="e.escort.only === 'dropoff'">Это событие — сама поездка «отвезти»: выберите, кто отвозит.</template>
              <template v-else-if="e.escort.only === 'pickup'">Это событие — сама поездка «забрать»: выберите, кто забирает.</template>
              <template v-else>Кто-то отвозит и забирает — выберите кто ниже. Поездка появится в календаре у этого взрослого.</template>
              <template v-if="e.escort.mode_auto && e.escort.mode_reason"> Определено само: {{ e.escort.mode_reason }}.</template>
              <template v-if="!e.escort.mode_auto">
                Выбрано вручную{{ e.escort.mode_scope === 'once' ? ' на этот день' : '' }}.
                <button class="btn link inline" :disabled="saving" @click="resetMode">Определять само</button>
              </template>
            </p>
          </div>
          <div v-for="role in shownRoles" :key="role.id" class="row stack">
            <div class="row-head">
              <span class="label">{{ role.label }} <span class="faint win">{{ windowText(role.id) }}</span></span>
              <button v-if="e.escort[role.id].scope === 'once'" class="btn link" :disabled="saving"
                      @click="setEscort(role.id, null, 'once')">Как обычно</button>
            </div>
            <div class="drivers" role="radiogroup" :aria-label="role.label">
              <button v-for="p in adults" :key="p.id" role="radio" class="driver"
                      :aria-checked="e.escort[role.id].person === p.id"
                      :class="{ on: e.escort[role.id].person === p.id, busy: !e.escort[role.id].free.includes(p.id) }"
                      :style="{ '--c': p.color }" :disabled="saving" @click="setEscort(role.id, p.id)">
                <span class="ava">{{ p.emoji || p.name.slice(0, 1) }}</span>
                <span class="dn">{{ p.name }}</span>
                <span class="ds">{{ e.escort[role.id].person === p.id ? (e.escort[role.id].conflicts.length ? 'занят(а)' : 'везёт') : e.escort[role.id].free.includes(p.id) ? 'свободен' : 'занят(а)' }}</span>
              </button>
              <button role="radio" class="driver skip" :aria-checked="e.escort[role.id].skip"
                      :class="{ on: e.escort[role.id].skip }" :disabled="saving" @click="setEscort(role.id, '-')">
                <span class="ava">—</span><span class="dn">Не нужно</span><span class="ds">&nbsp;</span>
              </button>
            </div>
            <p v-if="e._pending" class="hint">Изменения в очереди. Сервер проверит пересечения после подключения.</p>
            <p v-else-if="e.escort[role.id].conflicts.length" class="conflict">
              {{ personName(e.escort[role.id].person) }} в это время занят(а):
              {{ e.escort[role.id].conflicts.map((c) => `${c.title} (${timeRange(c)})`).join(', ') }}.
              <template v-if="freeOthers(role.id).length">Свободны: {{ freeOthers(role.id).map(personName).join(', ') }}.</template>
            </p>
            <p v-else-if="!e.escort[role.id].person && !e.escort[role.id].skip" class="hint warn">
              Никто не назначен.
              <template v-if="e.escort[role.id].free.length">Свободны: {{ e.escort[role.id].free.map(personName).join(', ') }}.</template>
              <template v-else>Все взрослые в это время заняты.</template>
            </p>
            <p v-else-if="e.escort[role.id].person" class="hint ok">
              Конфликтов нет{{ e.escort[role.id].scope === 'once' ? ', замена только на этот день' : e.escort[role.id].scope === 'template' ? ', назначено по шаблону дня недели' : '' }}.
            </p>
            <div v-for="f in fixes.filter((x) => x.role === role.id)" :key="f.person" class="fixline">
              <button class="btn filled sm" :disabled="saving" @click="fix(f)">{{ f.label }}</button>
              <small class="faint">{{ e.recurring ? (scope === 'once' ? 'только ' + shortDay : 'всегда') : '' }}</small>
            </div>
          </div>
          <div v-if="!offline && e.escort.mode === 'escort' && !e.escort.only" class="row stack">
            <div class="row-head">
              <span class="label">В пути <span class="faint win">{{ travelText }}</span></span>
            </div>
            <div class="choices" role="radiogroup" aria-label="Время в пути">
              <button class="choice skip" role="radio" :aria-checked="e.escort.travel.source !== 'once' && e.escort.travel.source !== 'series'"
                      :class="{ on: e.escort.travel.source !== 'once' && e.escort.travel.source !== 'series' }"
                      :disabled="saving" @click="setTravel(null)">Как в настройках</button>
              <button v-for="m in TRAVEL" :key="m" class="choice skip" role="radio"
                      :aria-checked="travelOwn === m" :class="{ on: travelOwn === m }" :disabled="saving"
                      @click="setTravel(m)">{{ m }} мин</button>
              <button v-if="e.location" class="choice skip map" :disabled="saving || routing" @click="byMap">{{ routing ? 'Считаю…' : 'По карте' }}</button>
            </div>
            <p v-if="routeNote" class="hint" :class="routeOk ? 'ok' : 'warn'">{{ routeNote }}</p>
          </div>
        </div>
        <p v-if="!offline && e.escort.mode === 'escort' && !e.escort.only" class="group-note">
          <template v-if="e.escort.travel.minutes != null">
            Дорога {{ e.escort.travel.minutes }} мин + запас {{ e.escort.travel.buffer }} мин в каждую сторону.
          </template>
          <template v-else>Учитывается {{ escortCfg.before_minutes }} мин до начала и {{ escortCfg.after_minutes }} мин после конца.</template>
          Времена по умолчанию и по местам — в настройках.
        </p>
      </template>

      <!-- Чьё событие -->
      <div class="group">
        <div class="row stack">
          <div class="row-head">
            <span class="label">Чьё событие</span>
            <button v-if="!offline && !editingPeople" class="btn link" @click="startEdit">Изменить</button>
          </div>
          <div v-if="!editingPeople" class="persons">
            <span v-for="p in persons" :key="p.id" class="person" :style="{ '--c': p.color }">
              <i></i>{{ p.emoji }} {{ p.name }}
            </span>
            <span v-if="!persons.length" class="faint">Без владельца</span>
            <span v-if="e.people_override" class="faint small">выбрано вручную</span>
          </div>
          <template v-else>
            <PeoplePicker v-model="draft" faces label="Чьё событие" :disabled="saving" />
            <p class="faint small">
              {{ e.recurring ? 'Применится ко всем повторам. ' : '' }}Меняется только здесь — в Яндексе событие останется как было.
            </p>
            <div class="actions">
              <button class="btn filled" :disabled="saving" @click="savePeople(draft)">Сохранить</button>
              <button class="btn gray" :disabled="saving" @click="editingPeople = false">Отмена</button>
              <button v-if="e.people_override" class="btn" :disabled="saving" @click="savePeople(null)">Как в календаре</button>
            </div>
          </template>
        </div>
      </div>

      <div v-if="e.url || e.description" class="group details">
        <div v-if="e.url" class="row">
          <span class="label">Ссылка</span>
          <a :href="e.url" target="_blank" rel="noopener" class="val">{{ e.url }}</a>
        </div>
        <div v-if="e.description" class="row stack desc"><template v-for="(part, i) in descParts" :key="i"><a v-if="part.url" :href="part.url" target="_blank" rel="noopener">{{ part.text }}</a><template v-else>{{ part.text }}</template></template></div>
      </div>

      <EventListBox v-if="!offline && !e.private && !e.birthday && e.uid" :e="e" />

      <!-- Вложения и ссылки: справка, билет, запись к врачу -->
      <template v-if="!offline && !e.private && !e.birthday">
        <h3 class="group-title">Вложения и ссылки</h3>
        <FilesBox :uid="e.uid" @changed="reload()" />
        <p class="group-note">{{ e.recurring ? 'Вложения общие для всех повторов. ' : '' }}Хранятся на домашнем сервере (до 15 МБ на файл), в Яндекс не попадают.</p>
      </template>
      <!-- Цвет: свёрнут в одну строку, раскрывается по нажатию -->
      <div v-if="!offline && !e.duty && !e.private" class="group">
        <button class="row color-row" :aria-expanded="showColor" @click="showColor = !showColor">
          <span class="label">Цвет события</span>
          <span class="faint win">{{ ownColor ? 'свой' : sharedColor && persons.length > 1 ? 'как у общих встреч' : 'по человеку' }}</span>
          <i class="swatch" :style="{ background: color }"></i>
          <span class="chev" aria-hidden="true">{{ showColor ? '⌃' : '›' }}</span>
        </button>
        <div v-if="showColor" class="row stack">
          <ColorPick :model-value="ownColor" none-label="По умолчанию" label="Цвет события" :disabled="saving" @update:model-value="saveColor" />
        </div>
      </div>
      <!-- Значок: свой (запоминается и для событий с таким же названием) или по словам -->
      <div v-if="!offline && !e.duty && !e.private && !e.birthday" class="group">
        <button class="row color-row" :aria-expanded="showIcon" @click="showIcon = !showIcon">
          <span class="label">Значок</span>
          <span class="faint win">{{ typeof e.icon === 'string' ? (e.icon ? 'свой' : 'без значка') : autoIcon ? 'по названию' : 'нет' }}{{ state.icons ? '' : ' · значки выключены' }}</span>
          <span class="ico-now" aria-hidden="true">{{ shownIcon }}</span>
          <span class="chev" aria-hidden="true">{{ showIcon ? '⌃' : '›' }}</span>
        </button>
        <div v-if="showIcon" class="row stack">
          <label class="same"><input v-model="iconSameTitle" type="checkbox" /> Для всех событий «{{ e.title }}»</label>
          <IconPick :model-value="typeof e.icon === 'string' ? e.icon : null" :disabled="saving" @update:model-value="saveIcon" />
          <p v-if="!state.icons" class="faint small">Значки выключены на этом устройстве — «Настройки» → «Внешний вид».</p>
        </div>
      </div>
      <p v-if="e.private" class="faint small">Детали скрыты: у календаря включено «только занят».</p>
      <p v-if="error" class="conflict">{{ error }}</p>
      <p class="faint small src">Календари: {{ calNames }}</p>
    </div>
  </Sheet>
</template>

<script setup>
import Ico from './Ico.vue'
import { computed, ref, watch } from 'vue'
import { state, personById, eventColor, reload, refreshSelected, editEvent, toast, undoOf, driverFixes } from '../lib/store'
import { canMove, moveEvent, writableCal } from '../lib/moveEvent'
import { haptic } from '../lib/haptic'
import { eventRange, formatEventTime, formatTime, relativeDayName } from '../lib/dates'
import { api, net } from '../lib/api'
import { unifiedAndroid } from '../lib/androidSnapshot'
import { queueCloud } from '../lib/androidPending'
import PeoplePicker from './PeoplePicker.vue'
import ColorPick from './ColorPick.vue'
import IconPick from './IconPick.vue'
import { eventIcon } from '../lib/icons'
import FilesBox from './FilesBox.vue'
import EventListBox from './EventListBox.vue'
import Sheet from './Sheet.vue'

const MODES = [
  { id: 'escort', label: 'Отвозят' },
  { id: 'together', label: 'Все вместе' },
  { id: 'home', label: 'Дома' },
]
const TRAVEL = [5, 10, 15, 20, 30, 45, 60]
const ROLES = [
  { id: 'dropoff', label: 'Отвезти' },
  { id: 'pickup', label: 'Забрать' },
]

const e = computed(() => state.selected)
const offline = computed(() => unifiedAndroid && net.offline)
// Свой цвет: тот, что отличается от общего цвета встреч (сервер отдаёт один и тот же ключ color).
const sharedColor = computed(() => state.config?.shared_color || null)
const showIcon = ref(false)
const iconSameTitle = ref(true)
watch(() => e.value?.uid, () => { iconSameTitle.value = true; showIcon.value = false })
const autoIcon = computed(() => (e.value ? eventIcon({ ...e.value, icon: undefined }) : ''))
const shownIcon = computed(() => (e.value ? eventIcon(e.value) : ''))
async function saveIcon(i) {
  if (!e.value) return
  saving.value = true
  error.value = ''
  try {
    await api.setEventIcon(e.value.uid, e.value.title, i, iconSameTitle.value)
    await reload()
    await refreshSelected()
  } catch (err) { error.value = err.message } finally { saving.value = false }
}
const ownColor = ref(null)
watch(e, (v) => { ownColor.value = v?.color && v.color !== sharedColor.value ? v.color : null }, { immediate: true })
async function saveColor(c) {
  if (!e.value) return
  saving.value = true
  error.value = ''
  try {
    await api.setEventColor(e.value.uid, c || null)
    ownColor.value = c || null
    await reload()
    await refreshSelected()
  } catch (err) { error.value = err.message } finally { saving.value = false }
}
const color = computed(() => (e.value ? eventColor(e.value) : '#888'))
const persons = computed(() =>
  (e.value?.people || []).filter((id) => !id.startsWith('_')).map((id) => personById.value[id]).filter(Boolean),
)
const dayLabel = computed(() => {
  if (!e.value) return ''
  const d = eventRange(e.value).start
  const full = d.toLocaleDateString('ru-RU', { weekday: 'long', day: 'numeric', month: 'long' })
  const rel = relativeDayName(d)
  return ['Сегодня', 'Завтра', 'Вчера'].includes(rel) ? `${rel}, ${full}` : full.charAt(0).toUpperCase() + full.slice(1)
})
const shortDay = computed(() => (e.value ? eventRange(e.value).start.toLocaleDateString('ru-RU', { day: 'numeric', month: 'short' }) : ''))
// «Маршрут»: Яндекс Карты строят путь от текущего места до адреса события.
const routeUrl = computed(() => 'https://yandex.ru/maps/?rtt=auto&rtext=~' + encodeURIComponent(e.value?.location || ''))
// Ссылки в описании — кликабельные.
const descParts = computed(() => {
  const text = e.value?.description || ''
  const out = []
  let last = 0
  for (const m of text.matchAll(/https?:\/\/[^\s<>"']+/g)) {
    if (m.index > last) out.push({ text: text.slice(last, m.index) })
    const url = m[0].replace(/[.,;:!?)]+$/, '')
    out.push({ text: url, url })
    last = m.index + url.length
  }
  if (last < text.length) out.push({ text: text.slice(last) })
  return out
})
// Событие-поездка («Отвезти…», «Забрать…») показывает только свою роль.
const shownRoles = computed(() => {
  const esc = e.value?.escort
  if (!esc || esc.mode !== 'escort') return []
  return ROLES.filter((r) => !esc.only || esc.only === r.id)
})

// --- время в дороге по карте ---
const routing = ref(false)
const routeNote = ref('')
const routeOk = ref(false)
async function byMap() {
  routing.value = true
  routeNote.value = ''
  try {
    const r = await api.route(e.value.location)
    routeOk.value = true
    routeNote.value = `По карте от дома около ${r.minutes} мин (с запасом на пробки) — записано для этого события.`
    await setTravel(r.minutes)
  } catch (err) {
    routeOk.value = false
    routeNote.value = err.message
  } finally { routing.value = false }
}

const mapUrl = computed(() => 'https://yandex.ru/maps/?text=' + encodeURIComponent(e.value?.location || ''))
const calNames = computed(() => {
  const all = state.config?.calendars || []
  return (e.value?.calendars || []).map((k) => all.find((c) => c.key === k)?.name || k).join(', ')
})
const adults = computed(() => (state.config?.people || []).filter((p) => !p.id.startsWith('_') && !p.needs_escort && !p.hidden))
const personName = (id) => personById.value[id]?.name || id
const childNames = computed(() => (e.value?.escort?.children || []).map(personName).join(', '))
const escortCfg = computed(() => state.config?.escort || { before_minutes: 30, after_minutes: 30 })
const timeRange = (c) => `${formatTime(new Date(c.start))}–${formatTime(new Date(c.end))}`
const freeOthers = (role) => e.value.escort[role].free.filter((id) => id !== e.value.escort[role].person)
function windowText(role) {
  const w = e.value.escort[role].window
  return `${formatTime(new Date(w[0]))}–${formatTime(new Date(w[1]))}`
}

const travelOwn = computed(() => {
  const t = e.value?.escort?.travel
  return t && (t.source === 'once' || t.source === 'series') ? t.minutes : null
})
const travelText = computed(() => {
  const t = e.value?.escort?.travel
  if (!t || t.minutes == null) return 'не задано'
  const src = { once: 'на этот день', series: 'для события', place: 'по месту из настроек', map: 'по карте' }[t.source]
  return `${t.minutes} мин, ${src}`
})
function setTravel(minutes) {
  const sc = e.value.recurring ? scope.value : 'series'
  return run(() => api.setEscort(e.value.uid, sc === 'once' ? e.value.start : null, 'travel', minutes == null ? null : String(minutes)))
}

const editingPeople = ref(false)
const saving = ref(false)
const error = ref('')
const draft = ref([])
const scope = ref('series')

watch(() => e.value?.id, () => {
  editingPeople.value = false
  error.value = ''
  scope.value = 'series'
  routeNote.value = ''
})

function startEdit() {
  draft.value = (e.value?.people || []).filter((id) => !id.startsWith('_'))
  editingPeople.value = true
}

async function run(fn) {
  saving.value = true
  error.value = ''
  try {
    await fn()
    await refreshSelected()
    reload()
  } catch (err) {
    error.value = 'Не удалось сохранить: ' + err.message
    refreshSelected().catch(() => {})   // вернуть то, что на самом деле сохранено
  } finally {
    saving.value = false
  }
}

function savePeople(people) {
  return run(async () => {
    await api.setEventPeople(e.value.uid, people)
    editingPeople.value = false
  })
}

// Для разовых событий «вся серия» и «только этот день» — одно и то же, храним как серию.
function setEscort(role, person, forceScope) {
  const sc = forceScope || (e.value.recurring ? scope.value : 'series')
  if (offline.value) {
    try {
      queueCloud({ type: 'escort', uid: e.value.uid, occurrence: sc === 'once' ? e.value.start : null, role, person })
      close()
      toast('Изменение поездки в очереди')
    } catch (err) { error.value = err.message }
    return
  }
  // Сразу показываем выбор, не дожидаясь сервера; если не получится — карточка перечитается и вернёт как было.
  const info = e.value.escort?.[role]
  if (info && person !== null && ['dropoff', 'pickup'].includes(role)) {
    info.person = person === '-' ? null : person
    info.skip = person === '-'
  }
  if (person !== null) haptic('tap')
  return run(() => api.setEscort(e.value.uid, sc === 'once' ? e.value.start : null, role, person))
}

// «Как добирается»: с учётом выбранного «Всегда / Только этот день».
function setMode(mode) {
  return setEscort('mode', mode)
}
function resetMode() {
  const sc = e.value.escort.mode_scope || 'series'
  return setEscort('mode', null, sc)
}

const canEdit = computed(() => !!e.value && !e.value.private && !e.value.duty && !e.value.birthday && !!writableCal(e.value))
const writeStatus = ref(null)
const retryingWrite = ref(false)
const writeRetryError = ref('')
const writeUid = computed(() => canEdit.value ? e.value.uid : null)
const writeCalendar = computed(() => canEdit.value ? writableCal(e.value) : null)

watch([writeUid, writeCalendar], () => { writeRetryError.value = '' })
watch([writeUid, writeCalendar, () => state.revision], async ([uid, calendar], _, onCleanup) => {
  writeStatus.value = null
  if (!uid || !calendar) return
  const controller = new AbortController()
  onCleanup(() => controller.abort())
  try {
    const { status } = await api.eventWriteStatus(uid, calendar, controller.signal)
    if (!controller.signal.aborted) writeStatus.value = status
  } catch { /* Статус отправки неизвестен. */ }
}, { immediate: true })

async function retryWrite() {
  const uid = writeUid.value
  const calendar = writeCalendar.value
  retryingWrite.value = true
  writeRetryError.value = ''
  try {
    await api.flushChanges()
    await reload()
  } catch (err) {
    if (uid === writeUid.value && calendar === writeCalendar.value) writeRetryError.value = err.message
  } finally {
    retryingWrite.value = false
  }
}
function edit() { const ev = e.value; state.selected = null; editEvent(ev) }

function close() { state.selected = null }

// --- важное событие (обратный отсчёт) ---
async function toggleStar() {
  const on = !e.value.star
  e.value.star = on
  haptic('tap')
  await run(() => api.setEventStar(e.value.uid, on))
  if (!error.value) toast(on ? 'Отмечено как важное — обратный отсчёт на «Сегодня»' : 'Больше не важное')
}

// --- замена водителя одной кнопкой ---
const fixes = computed(() => driverFixes(e.value))
function fix(f) {
  return setEscort(f.role, f.person, e.value.recurring ? scope.value : 'series')
}

// --- быстрые действия: перенос и удаление ---
const MOVES = [
  { id: 'h1', label: '+1 час', ms: 3600_000 },
  { id: 'd1', label: 'На завтра', days: 1 },
  { id: 'd2', label: 'Послезавтра', days: 2 },
  { id: 'w1', label: 'Через неделю', days: 7 },
]
const panel = ref(null)
const showColor = ref(false)
// «Не идёт» в этот день — для событий ребёнка (отметка на день для всех его детей, см. «Болеет / не идёт» в настройках)
const absentKids = computed(() => (e.value && !e.value.duty ? (e.value.escort?.children || []) : []))
async function toggleAbsent() {
  const ev = e.value
  const day = ev.start.slice(0, 10)
  saving.value = true
  try {
    const cur = (await api.absences()).items
    let next
    if (ev.absent) {
      const mine = cur.filter((a) => absentKids.value.includes(a.person) && a.from <= day && day <= a.to)
      if (mine.some((a) => a.from !== a.to)) { toast('Отмечено на несколько дней — изменить в настройках, «Болеет / не идёт»'); return }
      next = cur.filter((a) => !mine.includes(a))
    } else {
      next = [...cur, ...absentKids.value.map((p) => ({ person: p, from: day, to: day, note: 'не идёт' }))]
    }
    await api.saveAbsences(next)
    haptic('success')
    toast(ev.absent ? 'Снова идёт' : `${childNames.value || 'Ребёнок'} не идёт весь этот день`)
    await reload()
    await refreshSelected()
  } catch (err) { toast('Не удалось: ' + err.message) } finally { saving.value = false }
}
watch(() => e.value?.id, () => { showColor.value = false })
const movable = computed(() => canMove(e.value))
function toggle(p) { panel.value = panel.value === p ? null : p }
watch(() => e.value?.id, () => { panel.value = null })
async function quickMove(o) {
  const ev = e.value
  const r = eventRange(ev)
  const shift = (d) => (o.ms ? new Date(d.getTime() + o.ms) : new Date(d.getFullYear(), d.getMonth(), d.getDate() + o.days, d.getHours(), d.getMinutes()))
  if (o.ms && ev.all_day) return
  state.selected = null
  const ok = await moveEvent(ev, shift(r.start), shift(r.end))
  if (ok === true) haptic('success')
}
async function removeEvent(onlyThis) {
  const ev = e.value
  saving.value = true
  error.value = ''
  try {
    const res = await api.deleteEvent(ev.uid, writableCal(ev), onlyThis ? ev.start : null)
    state.selected = null
    haptic('success')
    toast('Удалено: ' + ev.title, undoOf(res.changes))
    reload()
  } catch (err) {
    error.value = 'Не удалось удалить: ' + err.message
  } finally { saving.value = false }
}
</script>

<style scoped>
.ev { padding-top: 6px; }
.head { display: flex; align-items: flex-start; gap: 8px; }
.acts { display: grid; grid-template-columns: repeat(auto-fill, minmax(72px, 1fr)); gap: 8px; margin: 2px 0 14px; }
.where-top { display: inline-block; margin-top: 4px; color: var(--tint); text-decoration: none; font-size: 15px; }
.color-row { width: 100%; display: flex; align-items: center; gap: 8px; border: 0; background: none; font: inherit; color: inherit; text-align: left; cursor: pointer; }
.color-row .label { flex: none; }
.color-row .win { flex: 1; }
.color-row .swatch { width: 18px; height: 18px; border-radius: 50%; flex: none; box-shadow: inset 0 0 0 .5px rgba(0,0,0,.2); }
.color-row .ico-now { font-size: 18px; min-width: 18px; text-align: center; }
.same { display: flex; align-items: center; gap: 8px; margin-bottom: 10px; font-size: 14px; color: var(--ink-2); }
.same input { accent-color: var(--accent, #ff3b30); }
.group + .group { margin-top: 12px; }
.color-row .chev { color: var(--ink-3); font-size: 18px; width: 14px; text-align: center; }
.act {
  display: flex; flex-direction: column; align-items: center; gap: 3px; padding: 9px 4px 8px; border: 0; border-radius: 12px;
  background: var(--surface-2); color: var(--tint); font: inherit; font-size: 13px; font-weight: 600; text-decoration: none; cursor: pointer;
}
.act .ai { font-size: 19px; line-height: 1; }
.act.on { background: color-mix(in srgb, var(--tint) 14%, var(--surface-2)); }
.act.danger { color: var(--red); }
.act.star.on { color: #ff9500; }
.fixline { display: flex; align-items: center; gap: 10px; margin-top: 8px; }
.act:active { transform: scale(.97); }
.panel { display: flex; flex-wrap: wrap; gap: 8px; margin: -4px 0 16px; padding: 10px; border-radius: 12px; background: var(--surface-2); }
.chip-btn { border: 0; border-radius: 999px; padding: 7px 14px; background: var(--surface); color: var(--ink); font: inherit; font-size: 14px; font-weight: 600; box-shadow: inset 0 0 0 1px var(--line); }
.chip-btn.danger { color: #fff; background: var(--red); box-shadow: none; }
.panel-note { flex-basis: 100%; margin: 2px 2px 0; }
.drivers { display: grid; grid-template-columns: repeat(auto-fill, minmax(92px, 1fr)); gap: 8px; }
.driver {
  --c: #8e8e93; display: flex; flex-direction: column; align-items: center; gap: 2px; padding: 10px 6px 8px; border: 0; border-radius: 14px;
  background: var(--surface); box-shadow: inset 0 0 0 1px var(--line); color: var(--ink); font: inherit; cursor: pointer;
}
.driver .ava {
  width: 44px; height: 44px; border-radius: 50%; display: grid; place-items: center; font-size: 24px; margin-bottom: 2px;
  background: color-mix(in srgb, var(--c) 18%, var(--surface)); box-shadow: 0 0 0 2px color-mix(in srgb, var(--c) 45%, transparent);
}
.driver .dn { font-weight: 600; font-size: 15px; }
.driver .ds { font-size: 12px; color: var(--ok); }
.driver.busy .ds { color: var(--ink-3); }
.driver.busy:not(.on) .ava { filter: grayscale(.7); opacity: .7; }
.driver.on { background: var(--c); color: #fff; box-shadow: none; }
.driver.on .ds { color: rgba(255, 255, 255, .85); }
.driver.on .ava { background: rgba(255, 255, 255, .25); box-shadow: 0 0 0 2px rgba(255, 255, 255, .7); }
.driver.skip.on { background: var(--ink-2); }
.driver.skip .ava { font-size: 18px; color: var(--ink-3); }
.driver:active { transform: scale(.97); }
h2 { flex: 1; margin: 0; font-size: 22px; line-height: 1.2; font-weight: 700; letter-spacing: -0.02em; }
.close { margin: -2px -10px 0 0; font-weight: 600; }
.when { margin: 6px 0 16px; color: var(--ink-2); line-height: 1.45; }
.time { color: var(--ink); }
.tag { display: inline-block; font-size: 12px; background: var(--fill); color: var(--ink-2); border-radius: 6px; padding: 1px 7px; margin-left: 6px; }

.group { background: var(--surface-2); }
.row.stack { flex-direction: column; align-items: stretch; gap: 8px; padding-top: 10px; padding-bottom: 12px; }
.row-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
.label { font-weight: 600; font-size: 15px; }
.win { font-weight: 400; margin-left: 4px; }
.row > .label { min-width: 64px; }
.val { overflow-wrap: anywhere; }
.btn.link { padding: 2px 0; font-weight: 500; }
.persons { display: flex; flex-wrap: wrap; gap: 6px; align-items: center; }
.person { --c: #888; display: inline-flex; align-items: center; gap: 6px; background: color-mix(in srgb, var(--c) 16%, var(--surface)); border-radius: 999px; padding: 3px 10px 3px 8px; font-weight: 600; font-size: 14px; }
.person i { width: 8px; height: 8px; border-radius: 50%; background: var(--c); }
.small { font-size: 13px; margin: 0; }
.actions { display: flex; gap: 8px; flex-wrap: wrap; }
.group-title { margin: 22px 4px 6px; }
.absent-box { margin-bottom: 14px; }
.group-note { margin: 6px 4px 0; }
.scope, .modes { width: 100%; }
.modes button { flex: 1; }
.btn.link.inline { padding: 0; font-size: 13px; vertical-align: baseline; }
.scope button { flex: 1; }

.choices { display: flex; flex-wrap: wrap; gap: 6px; }
.choice {
  --c: #8e8e93; border: 0; background: var(--surface); border-radius: 999px; padding: 6px 12px;
  font-size: 14px; font-weight: 500; box-shadow: inset 0 0 0 1px var(--line);
}
.choice.free:not(.on) { box-shadow: inset 0 0 0 1.5px color-mix(in srgb, var(--ok) 70%, transparent); }
.choice.on { background: var(--c); color: #fff; box-shadow: none; font-weight: 600; }
.choice.skip.on { background: var(--ink-2); }
.conflict { color: var(--red); font-size: 13px; margin: 0; font-weight: 500; }
.hint { font-size: 13px; margin: 0; }
.hint.warn { color: var(--warn); }
.hint.ok { color: var(--ok); }
.details { margin-top: 20px; }
.where .val { flex: 1; min-width: 0; }
.route { flex: none; background: var(--fill); border-radius: 999px; padding: 4px 12px; font-weight: 600; text-decoration: none; }
.choice.map { box-shadow: inset 0 0 0 1px var(--tint); color: var(--tint); }
.desc { white-space: pre-wrap; overflow-wrap: anywhere; color: var(--ink-2); }
.src { margin-top: 14px; }
</style>
