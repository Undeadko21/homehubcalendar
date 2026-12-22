<template>
  <div>
    <div v-if="part === 'devices' && canOpenOffline" class="group">
      <div class="row"><button class="btn" @click="openOffline">Офлайн-события</button></div>
    </div>
    <div v-if="!st" class="group"><div class="row">
      <span v-if="err" class="lbl err">Не удалось загрузить: {{ err }}</span>
      <span v-else class="muted">Загружаю…</span>
    </div></div>
    <div v-if="st">
    <!-- Сводка -->
    <template v-if="part === 'status'">
      <div class="group">
        <div v-for="c in st.checks" :key="c.id" class="row">
          <i class="dot" :class="c.level" aria-hidden="true"></i>
          <span class="lbl">{{ c.title }} <small v-if="c.detail" class="muted block">{{ c.detail }}</small></span>
        </div>
        <div class="row">
          <button class="btn" :disabled="busy" @click="probe">Проверить снаружи</button>
          <span v-if="probed" class="val muted">{{ probed }}</span>
        </div>
      </div>
      <p v-if="err" class="group-note err">{{ err }}</p>
      <Help title="Как это устроено">
        <p>Дома приложения ходят прямо на сервер. Вне дома они сначала пробуют публичный адрес (через ваш VPS), а если он недоступен — читают зашифрованный снимок из облака Яндекс.Диска. Зелёные точки — всё работает, красные — звено оборвано.</p>
      </Help>
    </template>

    <!-- Адрес и доступ приложений -->
    <template v-if="part === 'address'">
      <h3 class="group-title">Публичный адрес</h3>
      <form class="group" @submit.prevent="savePublic">
        <div class="row stack">
          <input v-model="publicUrl" class="field" placeholder="https://имя.ru" autocapitalize="off" autocomplete="off" aria-label="Публичный адрес" />
          <button class="btn filled" :disabled="busy || publicUrl.trim() === st.public_url">Сохранить</button>
        </div>
      </form>
      <p class="group-note">По этому адресу приложения заходят вне дома; он попадает в код подключения.</p>

      <h3 class="group-title">Свой домен</h3>
      <form class="group" @submit.prevent="checkDomain">
        <div class="row stack">
          <input v-model="domain" class="field" placeholder="например, homehubcalendar.ru" autocapitalize="off" autocomplete="off" spellcheck="false" aria-label="Домен" />
          <button class="btn" :disabled="busy || !domain.trim()">{{ dchecking ? 'Проверяю…' : 'Проверить домен' }}</button>
        </div>
        <template v-if="dres">
          <div v-for="x in dres.steps" :key="x.id" class="row">
            <i class="dot" :class="x.ok ? 'ok' : 'bad'" aria-hidden="true"></i><span class="lbl">{{ x.text }}</span>
          </div>
          <div v-if="dres.ok && dres.url !== st.public_url" class="row">
            <button type="button" class="btn filled" :disabled="busy" @click="useDomain">Сделать основным адресом</button>
          </div>
          <div v-else-if="dres.ok" class="row"><span class="muted small">Это уже основной адрес.</span></div>
        </template>
      </form>
      <Help title="Как подключить домен к VPS">
        <p>1. У регистратора домена добавьте A-запись: имя «@», значение — IP вашего VPS. Обновление занимает от минут до нескольких часов.</p>
        <p>2. На VPS под root добавьте домен в Caddy (старый адрес остаётся рабочим), команда целиком:</p>
        <pre class="cmd">{{ caddyCmd }}</pre>
        <button type="button" class="btn mini" @click="copy(caddyCmd)">Скопировать команду</button>
        <p>3. Через минуту нажмите «Проверить домен». Когда всё зелёное — «Сделать основным адресом» и заново подключите приложения новым кодом (уже подключённые продолжат работать по старому адресу, пока он жив).</p>
      </Help>

      <h3 class="group-title">Списки на Kindle</h3>
      <div class="group">
        <div class="row">
          <span class="lbl">{{ st.kindle_lists ? 'Доступ включён' : 'Доступ отключён' }}</span>
          <button class="btn" :disabled="busy" @click="grantKindle(true)">{{ st.kindle_lists ? 'Сменить код' : 'Создать код' }}</button>
        </div>
        <div v-if="kindleCode" class="row stack">
          <div class="code kindle-code"><code>{{ kindleCode }}</code><button class="btn" @click="copy(kindleCode)">{{ copied ? 'Скопировано' : 'Копировать' }}</button></div>
          <small class="muted">Введите код в KOReader. После закрытия страницы он больше не показывается.</small>
          <button class="btn" @click="kindleCode = ''">Скрыть код</button>
        </div>
        <div v-if="st.kindle_lists" class="row">
          <button class="btn" :disabled="busy" @click="grantKindle(false)">Отключить доступ</button>
        </div>
      </div>
      <p class="group-note">Отдельный код позволяет читать все списки, добавлять пункты и отмечать их выполнение. Смена или отключение кода отзовёт доступ у всех читалок. Доступ к календарю останется прежним.</p>

      <h3 class="group-title">Приложения и виджеты вне дома</h3>
      <div class="group">
        <label class="row">
          <span class="lbl">Читать с сервера <small class="muted block">свежие данные вместо облака раз в час</small></span>
          <input :checked="st.widget" type="checkbox" class="switch" @change="set({ widget: $event.target.checked })" />
        </label>
        <div v-if="st.widget" class="row">
          <span class="lbl">Токен «только чтение»</span>
          <button class="btn" :disabled="busy" @click="rotate('widget')">Выпустить новый</button>
        </div>
      </div>
      <p v-if="err" class="group-note err">{{ err }}</p>
      <Help>
        <p>Токен даёт приложениям читать сводку по публичному адресу, но не менять данные. После включения заново подключите приложения новым кодом из раздела «Облако Яндекс.Диска». Если токен попал не в те руки — выпустите новый, старый перестанет работать.</p>
      </Help>
    </template>

    <!-- Устройства и вход -->
    <template v-if="part === 'devices'">
      <div class="device-tools">
        <h3 class="group-title">Центр устройств</h3>
        <button class="btn mini" :disabled="loadingDevices || busy" @click="loadDevices">{{ loadingDevices ? 'Загрузка…' : 'Обновить' }}</button>
      </div>
      <p v-if="err || deviceError" role="alert" class="group-note err">{{ err || deviceError }}</p>
      <template v-if="devs">
        <p v-if="latestText" class="group-note">{{ latestText }}</p>
        <template v-if="devs.pin">
          <div class="device-tools">
            <h3 class="group-title">Входов · {{ devs.devices.length }}</h3>
            <button v-if="attentionCount" class="btn mini" :aria-pressed="attentionOnly" @click="attentionOnly = !attentionOnly">
              {{ attentionOnly ? 'Показать все' : 'Требуют внимания · ' + attentionCount }}
            </button>
          </div>
          <div class="group">
            <div v-for="d in shownDevices" :key="d.id" class="row stack device-card">
              <div class="device-tools">
                <strong class="lbl">{{ d.model || d.label }}<small v-if="d.current" class="me block">Это устройство</small></strong>
                <button class="btn mini" :disabled="busy || loadingDevices" @click="revoke(d)">{{ d.current ? 'Выйти' : 'Отключить' }}</button>
              </div>
              <small class="muted block">{{ d.model ? d.label + ' · ' : '' }}{{ d.app ? 'Версия ' + d.app : 'Браузер' }} · {{ d.via }} · {{ d.ip }}</small>
              <small class="muted block">Последний вход или запрос · {{ fmt(d.last) }}</small>
              <template v-if="d.sync">
                <small class="block">{{ d.sync.synced_at ? 'Синхронизация · ' + fmt(d.sync.synced_at) : 'Нет даты синхронизации' }}</small>
                <small class="block" :class="{ warn: d.sync.conflicts }">В очереди · {{ d.sync.pending }} &nbsp; Конфликты · {{ d.sync.conflicts }}</small>
                <small class="muted block">Отчёт получен {{ fmt(d.sync.reported_at) }}</small>
              </template>
              <small v-else-if="d.app" class="muted block">Нет отчёта об офлайн-изменениях</small>
              <small v-if="d.cloud?.ok" class="muted block">Команды из облака читаются{{ d.cloud.last ? ' · ' + fmt(d.cloud.last) : '' }}</small>
              <small v-for="(n, i) in d.notes" :key="i" class="block" :class="n.level === 'warn' ? 'warn' : 'muted'">{{ n.text }}</small>
            </div>
            <div v-if="!devs.devices.length" class="row"><span class="muted small">Пока никого нет.</span></div>
            <div class="row"><button class="btn" :disabled="busy || loadingDevices" @click="revokeAll(true)">Отключить все, кроме этого</button></div>
          </div>
          <p class="group-note">Отключение завершает выбранный вход. Данные на устройстве сохраняются. Общие коды виджетов, облака и списков Kindle продолжают действовать. При потере устройства смените и эти коды. Кнопка «Отключить все, кроме этого» завершает и устаревшие входы.</p>
        </template>
        <p v-else class="group-note">Пароль на вход не задан, поэтому вошедшие устройства не различаются.</p>

        <template v-if="devs.cloud_only.length">
          <h3 class="group-title">Телефоны, которые шлют команды из облака</h3>
          <div class="group">
            <div v-for="c in devs.cloud_only" :key="c.name" class="row">
              <span class="lbl">{{ c.model || 'Устройство ' + c.code }}
                <small class="muted block">{{ c.model ? 'код ' + c.code + ' · ' : '' }}{{ c.last ? 'последняя запись ' + fmt(c.last) : 'записей ещё не было видно' }}</small>
                <small v-if="c.ok" class="muted block">команды доходят</small>
                <small v-else class="warn block">команды не читаются: {{ c.why }}</small>
              </span>
              <button v-if="!c.ok" class="btn" :disabled="busy" @click="forget(c)">Убрать</button>
            </div>
          </div>
          <p class="group-note">Это Android-телефоны, подключённые кодом: они назначают поездки и правят списки вне дома. Код телефона виден в нём самом: Настройки → «Приложения и виджеты» → «Это устройство».</p>
        </template>
        <p v-if="devs.widget_last" class="group-note">Виджеты и приложения по токену «только чтение» последний раз читали данные {{ fmt(devs.widget_last) }}.</p>
      </template>
      <h3 class="group-title">Вход по QR-коду</h3>
      <div class="group">
        <div class="row stack">
          <div class="qr-line">
            <button class="btn" :disabled="busy" @click="makeQr">{{ qr ? 'Новый код' : 'Показать код' }}</button>
            <span v-if="qr" class="muted small">осталось {{ left }} с</span>
          </div>
          <img v-if="qr" class="qr" :src="qr" alt="QR-код для входа" width="220" height="220" />
        </div>
      </div>
      <p class="group-note">Наведите камеру нового устройства: пароль вводить не нужно. Ссылка живёт 10 минут и срабатывает один раз.</p>


      <template v-if="dev && dev.pin">
        <template v-if="dev.log.length">
          <h3 class="group-title">Журнал безопасности</h3>
          <div class="group">
            <div v-for="(e, i) in dev.log" :key="i" class="row">
              <span class="lbl">{{ e.text }} <small class="muted block">{{ fmt(e.at) }}{{ e.ip ? ' · ' + e.ip : '' }}</small></span>
            </div>
          </div>
        </template>
      </template>
    </template>

    <!-- VPS и уведомления -->
    <template v-if="part === 'vps'">
      <h3 class="group-title">Сервер в интернете (VPS)</h3>
      <div class="group">
        <label class="row">
          <span class="lbl">Следить за VPS <small class="muted block">отчёты о диске и сертификате, копия настроек раз в сутки</small></span>
          <input :checked="st.vps.enabled" type="checkbox" class="switch" @change="set({ vps: $event.target.checked })" />
        </label>
        <template v-if="st.vps.enabled">
          <div class="row">
            <span class="lbl">Последний отчёт</span>
            <span v-if="!st.vps.report" class="val muted">ещё не было</span>
            <span v-else class="val muted">{{ fmt(st.vps.report.at) }} · диск {{ st.vps.report.disk_pct }}%{{ certText }}</span>
          </div>
          <div v-for="p in st.vps.problems" :key="p" class="row"><span class="val err">{{ p }}</span></div>
          <div class="row">
            <span class="lbl">Копия настроек VPS</span>
            <span v-if="st.vps.backup" class="val muted">{{ fmt(st.vps.backup.at) }}</span>
            <span v-else class="val muted">ещё нет</span>
            <a v-if="st.vps.backup" class="btn" href="/api/access/vps-backup" download>Скачать</a>
          </div>
          <div class="row">
            <span class="lbl">Копия базы на VPS <small class="muted block">зашифрована ключом облака, хранится 14 последних</small></span>
            <span v-if="st.vps.report && st.vps.report.db_copy" class="val muted">{{ fmt(st.vps.report.db_copy.at) }} · {{ st.vps.report.db_copy.count }} шт.</span>
            <span v-else class="val muted">{{ st.vps.report && st.vps.report.agent >= '2' ? 'ещё нет' : 'обновите агента (команда ниже)' }}</span>
          </div>
          <div class="row">
            <span class="lbl">Токен VPS</span>
            <button class="btn" :disabled="busy" @click="rotate('vps')">Выпустить новый</button>
          </div>
        </template>
      </div>
      <h3 class="group-title">Дозор разработки</h3>
      <div class="group">
        <div class="row">
          <span class="lbl">Токен дозора <small class="muted block">{{ st.watch && st.watch.last ? 'последний раз читал ' + fmt(st.watch.last) : 'пока не читал' }}</small></span>
          <input :checked="st.watch && st.watch.enabled" type="checkbox" class="switch" @change="set({ watch: $event.target.checked })" />
        </div>
        <template v-if="st.watch && st.watch.enabled">
          <div class="row stack">
            <div class="code"><code>{{ st.watch.token }}</code><button class="btn" @click="copy(st.watch.token)">{{ copied ? 'Скопировано' : 'Копировать' }}</button></div>
          </div>
          <div class="row"><span class="lbl">Токен</span><button class="btn" :disabled="busy" @click="rotate('watch')">Выпустить новый</button></div>
        </template>
      </div>
      <p class="group-note">Ежедневная проверка по расписанию читает только сводку «Состояния»: версию, список проблем (как на странице «Состояние» — там бывают имена и названия событий), скорость и ошибки экранов. Календаря, списков, адресов и паролей она не видит и ничего не меняет.</p>
      <template v-if="st.vps.enabled">
        <h3 class="group-title">Установка агента</h3>
        <div class="group">
          <div class="row stack">
            <div class="code"><code>{{ st.vps.install }}</code><button class="btn" @click="copy(st.vps.install)">{{ copied ? 'Скопировано' : 'Копировать' }}</button></div>
          </div>
        </div>
        <p class="group-note">Выполните команду на VPS под root один раз. Токен внутри — не показывайте её посторонним.</p>
      </template>

      <h3 class="group-title">Уведомления на телефон</h3>
      <div class="group">
        <label class="row">
          <span class="lbl">Сообщать о сбоях <small class="muted block">если туннель или домашний сервер не отвечают больше 10 минут</small></span>
          <input :checked="st.ntfy.enabled" type="checkbox" class="switch" @change="set({ ntfy: $event.target.checked })" />
        </label>
        <label v-if="st.ntfy.enabled" class="row">
          <span class="lbl">Сообщать о входах <small class="muted block">новый адрес, вход по QR и подбор пароля</small></span>
          <input :checked="st.ntfy.login" type="checkbox" class="switch" @change="set({ login_alerts: $event.target.checked })" />
        </label>
        <template v-if="st.ntfy.enabled">
          <div class="row stack">
            <span class="lbl">Тема для подписки <small class="muted block">приложение ntfy → «+» → вставьте тему</small></span>
            <div class="code"><code>{{ st.ntfy.topic }}</code><button class="btn" @click="copy(st.ntfy.topic)">Копировать</button></div>
          </div>
          <div class="row"><button class="btn" :disabled="busy" @click="test">Отправить пробное уведомление</button>
            <span v-if="tested" class="val muted">{{ tested }}</span></div>
        </template>
      </div>
      <p v-if="err" class="group-note err">{{ err }}</p>
      <p v-if="st.ntfy.enabled" class="group-note">Тема — как пароль: кто её знает, видит ваши уведомления. После включения повторите установку на VPS, чтобы агент узнал тему.</p>
    </template>
    </div>
  </div>
</template>

<script setup>
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import QRCode from 'qrcode'
import { api } from '../lib/api'
import Help from './Help.vue'

const props = defineProps({ part: { type: String, default: 'status' } })

const st = ref(null)
const kindleCode = ref('')
watch(() => props.part, (part) => {
  kindleCode.value = ''
  if (part === 'devices') loadDevices()
})
async function grantKindle(enabled) {
  if (st.value.kindle_lists && !confirm('Старый код для списков перестанет работать на всех читалках. Продолжить?')) return
  busy.value = true
  err.value = ''
  try {
    const result = await api.kindleLists(enabled)
    if (props.part === 'address') kindleCode.value = result.token
    st.value.kindle_lists = enabled
  } catch (e) { err.value = String(e.message || e) } finally { busy.value = false }
}
const publicUrl = ref('')
const busy = ref(false)
const err = ref('')
const copied = ref(false)
const tested = ref('')
const qr = ref('')
const dev = ref(null)
const domain = ref('')
const dres = ref(null)
const dchecking = ref(false)
async function checkDomain() {
  dchecking.value = true; busy.value = true; err.value = ''
  try { dres.value = await api.domainCheck(domain.value.trim()) } catch (e) { err.value = String(e.message || e) } finally { dchecking.value = false; busy.value = false }
}
async function useDomain() {
  if (!confirm(`Сделать ${dres.value.url} основным адресом? Новые коды подключения будут вести на него.`)) return
  await run(() => api.putAccess({ public_url: dres.value.url }))
  publicUrl.value = st.value.public_url
}
const caddyCmd = computed(() => {
  const d = (dres.value?.domain || domain.value.trim() || 'ваш-домен.ru').replace(/^https?:\/\//, '').split('/')[0]
  const old = (st.value?.public_url || '').replace(/^https:\/\//, '')
  const hosts = old && old !== d ? `${d}, ${old}` : d
  return `cp /etc/caddy/Caddyfile /etc/caddy/Caddyfile.bak && sed -i '1s/^[^{]*{/${hosts} {/' /etc/caddy/Caddyfile && caddy validate --config /etc/caddy/Caddyfile && systemctl reload caddy`
})
const probed = ref('')
const left = ref(0)
let timer = null

const fmt = (iso) => new Date(iso).toLocaleString('ru-RU', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })
const certText = computed(() => {
  const c = st.value?.vps.report?.certs || {}
  const k = Object.keys(c)
  return k.length ? ' · сертификат ' + k.map((n) => `${n}: ${c[n]} дн.`).join(', ') : ''
})

const devs = ref(null)
const canOpenOffline = typeof window.HomeHubApp?.openOfflineEvents === 'function'
function openOffline() { window.HomeHubApp.openOfflineEvents() }
const loadingDevices = ref(false)
const deviceError = ref('')
const attentionOnly = ref(false)
const needsAttention = (d) => d.sync?.pending || d.sync?.conflicts || d.notes?.some((n) => n.level === 'warn')
const attentionCount = computed(() => devs.value?.devices.filter(needsAttention).length || 0)
const shownDevices = computed(() => attentionOnly.value && attentionCount.value
  ? devs.value.devices.filter(needsAttention) : devs.value.devices)

const OS = { android: 'Android', ios: 'iPhone', mac: 'Mac' }
const latestText = computed(() => {
  const l = devs.value?.latest || {}
  const parts = Object.keys(OS).filter((k) => l[k]).map((k) => `${OS[k]} ${l[k]}`)
  return parts.length ? `Сервер раздаёт приложения: ${parts.join(', ')}. ` : ''
})
async function loadDevices() {
  if (loadingDevices.value) return
  loadingDevices.value = true
  deviceError.value = ''
  try {
    const [sessions, overview] = await Promise.all([api.sessions().catch(() => null), api.devices()])
    dev.value = sessions
    devs.value = overview
    if (!attentionCount.value) attentionOnly.value = false
  } catch {
    deviceError.value = devs.value ? 'Не удалось обновить список. Показаны прежние данные.' : 'Список устройств недоступен.'
  } finally { loadingDevices.value = false }
}
async function forget(c) {
  if (!confirm('Убрать файл команд этого телефона? Если телефон ещё в ходу, он появится снова после подключения.')) return
  busy.value = true; err.value = ''
  try { await api.forgetOps(c.name); await loadDevices() } catch (e) { err.value = String(e.message || e) } finally { busy.value = false }
}
async function probe() {
  busy.value = true; err.value = ''; probed.value = ''
  try {
    const r = await api.probeAccess()
    st.value = { ...st.value, checks: r.checks }
    probed.value = r.probe.ok ? `отвечает за ${r.probe.ms} мс` : `не отвечает (${r.probe.error})`
  } catch (e) { err.value = String(e.message || e) } finally { busy.value = false }
}
async function revoke(d) {
  if (!confirm(d.current ? 'Отключить это устройство? Придётся войти заново.' : `Завершить вход «${d.model || d.label}»? Общие коды останутся активными.`)) return
  busy.value = true; err.value = ''
  try {
    const r = await api.revokeSession(d.id)
    if (r.was_current) location.reload()
    dev.value = r
    await loadDevices()
  } catch (e) { err.value = String(e.message || e) } finally { busy.value = false }
}
async function revokeAll(keep) {
  if (!confirm('Отключить все устройства, кроме этого?')) return
  busy.value = true; err.value = ''
  try { dev.value = await api.revokeAll(keep); await loadDevices() } catch (e) { err.value = String(e.message || e) } finally { busy.value = false }
}
async function load() {
  if (props.part === 'devices') loadDevices()
  try {
    st.value = await api.access()
    publicUrl.value = st.value.public_url || (location.protocol === 'https:' ? location.origin : '')
  } catch (e) { err.value = String(e.message || e) }
}
async function run(fn) {
  busy.value = true; err.value = ''
  try { st.value = await fn() } catch (e) { err.value = String(e.message || e) } finally { busy.value = false }
}
const set = (body) => run(() => api.putAccess(body))
const rotate = (which) => confirm('Выпустить новый токен? Старый перестанет работать.') && run(() => api.rotateAccess(which))
const savePublic = () => run(() => api.putAccess({ public_url: publicUrl.value.trim() }))

async function makeQr() {
  busy.value = true; err.value = ''
  try {
    const r = await api.loginQr()
    qr.value = await QRCode.toDataURL(r.url, { margin: 1, width: 440, errorCorrectionLevel: 'M' })
    left.value = r.ttl
    clearInterval(timer)
    timer = setInterval(() => { if (--left.value <= 0) { qr.value = ''; clearInterval(timer) } }, 1000)
  } catch (e) { err.value = String(e.message || e) } finally { busy.value = false }
}
async function copy(text) {
  try { await navigator.clipboard.writeText(text); copied.value = true; setTimeout(() => (copied.value = false), 1500) } catch { /* буфер недоступен */ }
}
async function test() {
  busy.value = true; tested.value = ''
  try { await api.ntfyTest(); tested.value = 'отправлено' } catch (e) { tested.value = String(e.message || e) } finally { busy.value = false }
}
onMounted(load)
onBeforeUnmount(() => clearInterval(timer))
</script>

<style scoped>
.device-tools { display: flex; align-items: center; justify-content: space-between; gap: 8px; flex-wrap: wrap; }
.device-tools .group-title { margin: 8px 0; }
.device-card { overflow-wrap: anywhere; }
.device-card .lbl { min-width: 100px; }
.qr-line { display: flex; align-items: center; gap: 12px; }
.qr { display: block; margin: 8px 0 4px; border-radius: 10px; background: #fff; padding: 6px; align-self: center; }
.dot { width: 10px; height: 10px; border-radius: 50%; flex: none; background: var(--ink-3); }
.dot.ok { background: #34c759; }
.dot.warn { background: #ff9500; }
.dot.bad { background: #ff3b30; }
.me { color: var(--red); font-weight: 600; }
small.warn { color: #c93400; }
:root[data-theme='dark'] small.warn { color: #ff9f0a; }
.lbl { flex: 1; min-width: 0; }
.block { display: block; font-weight: 400; font-size: 13px; }
.val { text-align: right; font-size: 14px; overflow-wrap: anywhere; max-width: 60%; }
.err { color: var(--red); }
.small { font-size: 13px; }
.row.stack { flex-direction: column; align-items: stretch; gap: 8px; }
.cmd { white-space: pre-wrap; word-break: break-all; font-size: 12px; background: var(--fill); padding: 8px 10px; border-radius: 8px; margin: 4px 0; }
.mini { padding: 2px 8px; font-size: 13px; }
.code.kindle-code code { white-space: normal; overflow-wrap: anywhere; user-select: all; -webkit-user-select: all; }
.code { display: flex; gap: 8px; align-items: center; }
.code code { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 12px; background: var(--fill); padding: 6px 8px; border-radius: 8px; }
.switch {
  appearance: none; width: 51px; height: 31px; border-radius: 16px; background: var(--fill); position: relative;
  transition: background .2s; flex: none; margin: 0; cursor: pointer;
}
.switch::after { content: ''; position: absolute; top: 2px; left: 2px; width: 27px; height: 27px; border-radius: 50%; background: #fff; box-shadow: 0 2px 6px rgba(0,0,0,.2); transition: transform .2s; }
.switch:checked { background: var(--ok); }
.switch:checked::after { transform: translateX(20px); }
</style>
