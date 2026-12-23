<template>
  <div class="row stack" role="group" :aria-label="'Встречи Outlook · ' + calendar.name" :aria-busy="saving">
    <label class="mode">
      <span><i class="stripe is-tentative" aria-hidden="true"></i>Предварительные встречи Outlook</span>
      <select class="sel" :value="prefs.mode" :disabled="saving" @change="save('mode', $event.target.value)">
        <option value="highlight">Выделять штриховкой</option>
        <option value="all">Показывать как обычные</option>
        <option value="hide">Скрывать</option>
      </select>
    </label>
    <template v-if="prefs.mode !== 'hide'">
      <label class="choice">
        Учитывать при поиске свободного времени
        <input type="checkbox" class="switch" :checked="prefs.busy" :disabled="saving" @change="save('busy', $event.target.checked)" />
      </label>
      <label class="choice">
        Напоминать о них
        <input type="checkbox" class="switch" :checked="prefs.remind" :disabled="saving" @change="save('remind', $event.target.checked)" />
      </label>
    </template>
    <small v-else>Скрытые встречи не занимают время и не вызывают напоминаний.</small>
    <small>Для всех устройств. Outlook передаёт предварительную занятость без сведений об ответе на приглашение.</small>
    <small v-if="error" role="alert">{{ error }}</small>
  </div>
</template>

<script setup>
import { ref, watch } from 'vue'
import { api } from '../lib/api'
import { reload } from '../lib/store'

const props = defineProps({ calendar: { type: Object, required: true } })
const prefs = ref(props.calendar.outlook)
const saving = ref(false)
const error = ref('')
watch(() => props.calendar.outlook, (value) => { prefs.value = value })

async function save(field, value) {
  saving.value = true
  error.value = ''
  const next = { ...prefs.value, [field]: value }
  prefs.value = next
  try {
    await api.saveOutlook(props.calendar.key, next)
    await reload()
  } catch (e) {
    prefs.value = props.calendar.outlook
    error.value = 'Не удалось сохранить настройки Outlook. ' + e.message
  } finally {
    saving.value = false
  }
}
</script>

<style scoped>
.mode { display: grid; gap: 8px; grid-template-columns: minmax(0, 1fr); }
.mode select { min-height: 44px; width: 100%; }
.stripe { display: inline-block; vertical-align: middle; height: 1.2em; width: 5px; margin-right: 7px; border-radius: 2px; --c: var(--tint); background: var(--tentative-stripe); }
.choice { display: flex; align-items: center; justify-content: space-between; gap: 12px; min-height: 44px; }
small { color: var(--ink-2); line-height: 1.4; }
[role="alert"] { color: var(--red); }
</style>
