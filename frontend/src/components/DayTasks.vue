<template>
  <section v-if="tasks.length || error" class="day-tasks">
    <h2 class="sec">Дела <small v-if="tasks.length">· {{ tasks.length }}</small></h2>
    <div class="group">
      <button v-for="item in tasks" :key="item.id" class="row task" :disabled="saving !== null"
              :aria-label="'Выполнить ' + item.text" @click="complete(item)">
        <span class="circle" aria-hidden="true"></span>
        <span>{{ item.text }}<small>{{ item.list }}{{ item.person ? ' · ' + item.person : '' }}</small></span>
        <small v-if="item.due < date" class="late">Просрочено</small>
      </button>
      <button v-if="error" class="row" @click="load">Не удалось загрузить дела. Повторить</button>
    </div>
  </section>
</template>

<script setup>
import { computed, ref, watch } from 'vue'
import { api } from '../lib/api'
import { state, personById, toast } from '../lib/store'

const props = defineProps({ date: String, today: Boolean })
const lists = ref([])
const saving = ref(null)
const error = ref(false)
const tasks = computed(() => lists.value.flatMap((list) => list.items
  .filter((i) => !i.done && i.due && (i.due === props.date || (props.today && i.due < props.date)) &&
    (!i.person_id || !state.hiddenPeople.includes(i.person_id)))
  .map((i) => ({ ...i, list: list.name, person: personById.value[i.person_id]?.name })))
  .sort((a, b) => a.due.localeCompare(b.due)))
let request = 0
async function load() {
  const id = ++request
  error.value = false
  if (state.needLogin) { lists.value = []; return }
  try {
    const data = await api.lists()
    if (request === id) lists.value = data
  } catch {
    if (request === id) error.value = true
  }
}
watch(() => [state.listsRev, state.revision, state.needLogin], load, { immediate: true })
async function complete(item) {
  if (saving.value !== null) return
  saving.value = item.id
  try {
    await api.patchItem(item.id, { done: true })
    state.listsRev++
    toast('Дело выполнено', async () => {
      await api.patchItem(item.id, { done: false })
      state.listsRev++
    })
  } catch { toast('Не удалось подтвердить выполнение. Проверьте списки.'); await load() }
  finally { saving.value = null }
}
</script>

<style scoped>
.day-tasks { order: -2; }
.day-tasks button.row { appearance: none; border: 0; background: transparent; color: var(--ink); width: 100%; text-align: left; min-height: 48px; }
.day-tasks button.row + .row { border-top: 1px solid var(--line); }
.task span { overflow-wrap: anywhere; }
.task small { display: block; color: var(--ink-2); font-size: 13px; }
.task .late { color: var(--tint); margin-left: auto; }
.circle { flex: 0 0 21px; height: 21px; border-radius: 50%; border: 1.5px solid var(--tint); }
</style>
