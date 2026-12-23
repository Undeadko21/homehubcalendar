<template>
  <div class="lists">
    <Skeleton v-if="!listsLoaded && !listsOffline" :rows="5" />
    <p v-if="(offline || listsOffline) && !lists.length" class="empty">Списки появятся, когда будет связь с домом.</p>
    <div v-if="lists.length" class="tabs">
      <div class="seg" role="tablist" aria-label="Списки">
        <button v-for="l in lists" :key="l.id" role="tab" :aria-selected="l.id === currentId"
                :class="{ on: l.id === currentId }" @click="currentId = l.id">
          {{ l.name }}<small v-if="open(l)"> {{ open(l) }}</small>
        </button>
      </div>
      <button v-if="!offline" class="btn" @click="adding = !adding">＋ Список</button>
    </div>
    <form v-if="!offline && (adding || (listsLoaded && !lists.length))" class="group add-list" @submit.prevent="createList">
      <div class="row">
        <input v-model="newList" class="inline grow" placeholder="Название списка, например «Дача»" aria-label="Название нового списка" />
        <button class="btn filled" :disabled="!newList.trim()">Создать</button>
      </div>
    </form>

    <template v-if="current">
      <form class="group add" @submit.prevent="addItem">
        <div class="row">
          <input v-model="text" class="inline grow" :placeholder="current.name === 'Покупки' ? 'Что купить?' : 'Что добавить?'"
                 aria-label="Новая запись" autocomplete="off" enterkeyhint="done" />
          <button class="btn filled" :disabled="!text.trim()">Добавить</button>
        </div>
        <div v-if="extra" class="row extra">
          <select v-model="newPerson" class="sel" aria-label="Кому">
            <option value="">Кому: всем</option>
            <option v-for="p in people" :key="p.id" :value="p.id">{{ p.name }}</option>
          </select>
          <input v-if="!offline || newDue" v-model="newDue" class="sel" type="date" aria-label="Срок" />
        </div>
        <div class="row"><button type="button" class="btn link" @click="extra = !extra">{{ extra ? 'Скрыть' : offline ? 'Кому' : 'Кому и до какого числа' }}</button></div>
      </form>

      <p v-if="!current.items.length" class="empty">{{ isShopping ? 'Покупать нечего. Добавьте первую покупку выше или скажите Алисе «добавь молоко в покупки».' : 'Список пуст — добавьте первое дело выше.' }}</p>
      <div v-else class="group items">
        <template v-for="g in sections" :key="g.key">
        <div v-if="g.title" class="sec-h"><span aria-hidden="true">{{ g.icon }}</span> {{ g.title }} <small>{{ g.items.filter((i) => !i.done).length || '' }}</small></div>
        <div v-for="i in g.items" :key="i.id" v-swipe="{ right: () => toggle(i), left: () => toggle(i) }" class="row item" :class="{ done: i.done, just: justDone === i.id }">
          <button class="check" :disabled="i._pending" :aria-label="i.done ? 'Вернуть в список' : 'Отметить выполненным'" :aria-pressed="i.done" @click="toggle(i)">
            <svg v-if="i.done" viewBox="0 0 24 24" aria-hidden="true"><path d="M6 12.5l4 4 8-9" /></svg>
          </button>
          <span class="txt" @click="toggle(i)">{{ i.text }}
            <small v-if="i.person_id || i.due" class="meta">
              <span v-if="i.person_id" class="who" :style="{ '--c': colorOf(i.person_id) }"><i></i>{{ nameOf(i.person_id) }}</span>
              <span v-if="i.due" :class="{ late: !i.done && i.due < today }">до {{ dueText(i.due) }}</span>
            </small>
            <small v-if="i._pending" class="meta">В очереди</small>
            <small v-if="i.files" class="meta"><span class="clip"><Ico name="clip" /> {{ i.files }}</span></small>
          </span>
          <button v-if="!offline && !i._pending" class="x" :class="{ has: i.files }" aria-label="Кому, когда и вложения" title="Кому, когда и вложения" @click="editId = editId === i.id ? null : i.id">⋯</button>
          <button v-if="!i._pending" class="x" aria-label="Удалить" @click="remove(i)">×</button>
          <div v-if="!offline && editId === i.id" class="edit">
            <select :value="i.person_id || ''" class="sel" aria-label="Кому" @change="setPerson(i, $event.target.value)">
              <option value="">Кому: всем</option>
              <option v-for="p in people" :key="p.id" :value="p.id">{{ p.name }}</option>
            </select>
            <input :value="i.due || ''" class="sel" type="date" aria-label="Срок" @change="setDue(i, $event.target.value)" />
            <select v-if="isShopping" :value="i.category || 'other'" class="sel" aria-label="Отдел магазина" @change="setCategory(i, $event.target.value)">
              <option v-for="sh in shopList" :key="sh.key" :value="sh.key">{{ sh.icon }} {{ sh.name }}</option>
            </select>
            <FilesBox class="ifiles" :uid="'item:' + i.id" empty="Справка, билет, фото чека…" @changed="(n) => (i.files = n)" />
          </div>
        </div>
        </template>
      </div>

      <p v-if="touch && current.items.some((i) => !i.done)" class="faint small swipe-hint">Проведите по строке — {{ isShopping ? 'куплено' : 'готово' }}.</p>

      <div v-if="!offline" class="manage">
        <button v-if="current.items.some((i) => i.done)" class="btn" @click="clearDone">Убрать выполненные</button>
        <button class="btn" @click="rename">Переименовать</button>
        <button class="btn danger" @click="removeList">Удалить список</button>
      </div>
    </template>
    <p v-if="error" class="err">{{ error }}</p>
  </div>
</template>

<script setup>
import Ico from '../components/Ico.vue'
import Skeleton from '../components/Skeleton.vue'
import { haptic } from '../lib/haptic'
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import { api, net } from '../lib/api'
import { queueCloud, pendingOps, applyPending } from '../lib/androidPending'
import { unifiedAndroid } from '../lib/androidSnapshot'
import { state, people as allPeople, personById, toast } from '../lib/store'
import { vSwipe } from '../lib/swipe'
import FilesBox from '../components/FilesBox.vue'

const offline = computed(() => unifiedAndroid && net.offline)
const lists = ref([])
const listsLoaded = ref(false)
const listsOffline = ref(false)
const currentId = ref(null)
const text = ref('')
const adding = ref(false)
const newList = ref('')
const error = ref('')
const current = computed(() => lists.value.find((l) => l.id === currentId.value) || null)
const extra = ref(false)
const newPerson = ref('')
const newDue = ref('')
const editId = ref(null)
const people = computed(() => allPeople.value.filter((p) => !p.id.startsWith('_')))
const nameOf = (id) => personById.value[id]?.name || id
const colorOf = (id) => personById.value[id]?.color || '#8a94a6'
const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
const today = computed(() => iso(new Date()))
function dueText(d) {
  const t = new Date(); const tm = new Date(t.getTime() + 864e5)
  if (d === iso(t)) return 'сегодня'
  if (d === iso(tm)) return 'завтра'
  return new Date(d + 'T00:00:00').toLocaleDateString('ru-RU', { day: 'numeric', month: 'short' })
}
const setPerson = (i, v) => guard(() => api.patchItem(i.id, { person_id: v || null }))
const setDue = (i, v) => guard(() => api.patchItem(i.id, { due: v || null }))
const open = (l) => l.items.filter((i) => !i.done).length || ''

// Список общий для всей семьи — подтягиваем чужие изменения.
async function load() {
  try {
    const result = await api.lists()
    lists.value = unifiedAndroid && !offline.value
      ? applyPending({ lists: result }, pendingOps(), true).lists : result
    listsLoaded.value = true
    listsOffline.value = false
    if (!current.value) currentId.value = lists.value[0]?.id ?? null
    error.value = ''
  } catch (e) {
    if (e.offline) listsOffline.value = true
    else { listsLoaded.value = true; error.value = 'Не удалось загрузить: ' + e.message }
  }
}
let timer
onMounted(() => { load(); timer = setInterval(load, 20000) })
onUnmounted(() => clearInterval(timer))
watch(() => [state.revision, state.listsRev], load)
const isShopping = computed(() => /покуп|магазин/i.test(current.value?.name || ''))

// Покупки по отделам магазина (в порядке обхода), купленное — отдельной группой внизу.
const shopList = ref([])
api.shops().then((r) => (shopList.value = r)).catch(() => {})
const sections = computed(() => {
  const items = current.value?.items || []
  if (!isShopping.value || !shopList.value.length) return [{ key: 'all', items }]
  const out = shopList.value.map((sh) => ({ key: sh.key, title: sh.name, icon: sh.icon, items: items.filter((i) => !i.done && (i.category || 'other') === sh.key) }))
    .filter((g) => g.items.length)
  const done = items.filter((i) => i.done)
  if (done.length) out.push({ key: 'done', title: 'Куплено', icon: '✓', items: done })
  return out.length > 1 || out[0]?.key === 'done' ? out : [{ key: 'all', items }]
})
function setCategory(i, v) {
  i.category = v
  return guard(() => api.patchItem(i.id, { category: v }))
}
const touch = typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches

async function guard(fn) {
  try {
    await fn()
    await load()
    return true
  } catch (e) {
    await load()
    toast('Не удалось сохранить: ' + e.message)
    return false
  }
}

function enqueue(op) {
  try {
    queueCloud(op)
    toast('В очереди')
    return true
  } catch (e) {
    toast(e.message)
    return false
  }
}
function addItem() {
  const t = text.value.trim()
  if (!t) return
  const p = newPerson.value || null; const d = newDue.value || null
  if (unifiedAndroid && pendingOps().some((op) => op.type === 'item_add' && op.list_id === current.value.id &&
      op.text === t && (op.person_id ?? null) === p)) return toast('Эта запись уже в очереди.')
  const queued = offline.value
  if (queued) {
    if (d) return toast('Для отправки без связи уберите срок.')
    if (!enqueue({ type: 'item_add', list_id: current.value.id, text: t, person_id: p })) return
  }
  text.value = ''
  newPerson.value = ''; newDue.value = ''
  if (!queued) return guard(() => api.addItem(current.value.id, t, p, d))
}
const justDone = ref(null)   // анимация галочки только у той, что отметили сейчас, а не у всех при открытии списка
function toggle(i) {
  if (i._pending) return
  if (offline.value) {
    if (enqueue({ type: 'item_done', item_id: i.id, done: !i.done })) i._pending = true
    return
  }
  i.done = !i.done
  justDone.value = i.done ? i.id : null
  if (i.done) setTimeout(() => { if (justDone.value === i.id) justDone.value = null }, 600)
  haptic(i.done ? 'success' : 'tap')
  return guard(() => api.patchItem(i.id, { done: i.done }))
}
async function remove(i) {
  const lid = current.value.id
  if (offline.value) {
    if (enqueue({ type: 'item_delete', item_id: i.id })) i._pending = true
    return
  }
  if (!await guard(() => api.deleteItem(i.id))) return
  toast(`Удалено: ${i.text}`, async () => { await api.addItem(lid, i.text, i.person_id, i.due); await load() })
}
function clearDone() { return guard(() => api.clearDone(current.value.id)) }
function rename() {
  const name = prompt('Название списка', current.value.name)
  if (name && name.trim()) return guard(() => api.renameList(current.value.id, name))
}
function removeList() {
  if (!confirm(`Удалить список «${current.value.name}» вместе с записями?`)) return
  const id = current.value.id
  currentId.value = null
  return guard(() => api.deleteList(id))
}
async function createList() {
  const name = newList.value.trim()
  if (!name) return
  newList.value = ''
  adding.value = false
  await guard(async () => { currentId.value = (await api.addList(name)).id })
}
</script>

<style scoped>
.lists { padding: 12px 16px 32px; max-width: 760px; display: flex; flex-direction: column; gap: 14px; }
.tabs { display: flex; align-items: center; gap: 8px; justify-content: space-between; flex-wrap: wrap; }
.tabs .seg { flex-wrap: wrap; }
.tabs small { color: var(--ink-3); font-weight: 400; }
.add .row, .add-list .row { gap: 8px; }
.item { gap: 12px; }
.check {
  width: 24px; height: 24px; border-radius: 50%; flex: none; padding: 0; display: grid; place-items: center;
  border: 1.5px solid var(--ink-3); background: none; color: #fff;
}
.item.done .check { background: var(--tint); border-color: var(--tint); }
.check svg { width: 16px; height: 16px; fill: none; stroke: currentColor; stroke-width: 2.4; stroke-linecap: round; stroke-linejoin: round; }
.check { transition: background .18s, border-color .18s, transform .12s; }
.check:active { transform: scale(.88); }
.item.just .check { animation: chk-pop .28s cubic-bezier(.3, 1.6, .5, 1); }
.item.just .check svg path { stroke-dasharray: 20; stroke-dashoffset: 0; animation: chk-draw .22s ease-out .05s both; }
@keyframes chk-pop { 50% { transform: scale(1.15); } }
@keyframes chk-draw { from { stroke-dashoffset: 20; } }
.txt { flex: 1; min-width: 0; overflow-wrap: anywhere; cursor: pointer; }
.item.done .txt { color: var(--ink-3); text-decoration: line-through; }
.x { border: 0; background: none; color: var(--ink-3); font-size: 22px; line-height: 1; padding: 4px 8px; }
.x:hover { color: var(--red); }
.extra { gap: 8px; flex-wrap: wrap; }
.sel { font: inherit; padding: 6px 8px; border-radius: 8px; border: .5px solid var(--line); background: var(--surface); color: var(--ink); }
.meta { display: flex; gap: 10px; flex-wrap: wrap; font-size: 12px; color: var(--ink-2); margin-top: 2px; }
.who { display: inline-flex; align-items: center; gap: 4px; }
.who i { width: 8px; height: 8px; border-radius: 50%; background: var(--c); display: block; }
.late { color: var(--red); font-weight: 600; }
.item { flex-wrap: wrap; }
.edit { flex-basis: 100%; display: flex; gap: 8px; flex-wrap: wrap; padding-left: 36px; }
.manage { display: flex; gap: 4px; flex-wrap: wrap; }
.danger { color: var(--red); }
.err { color: var(--red); font-size: 14px; }
.ifiles { flex-basis: 100%; margin-top: 4px; border-radius: 10px; }
.ifiles :deep(.row) { padding-left: 10px; }
.clip { color: var(--ink-2); }
.sec-h {
  padding: 12px 16px 4px; font-size: 13px; font-weight: 700; color: var(--ink-2); text-transform: uppercase; letter-spacing: .03em;
  border-bottom: .5px solid var(--line);
}
.sec-h small { font-weight: 500; color: var(--ink-3); margin-left: 4px; }
.swipe-hint { margin: -6px 4px 0; font-size: 13px; }
.item.swiping { background: var(--surface); }
.item.swipe-go { background: color-mix(in srgb, var(--ok) 22%, var(--surface)); }
</style>
