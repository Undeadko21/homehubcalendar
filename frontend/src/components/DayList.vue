<template>
  <div class="day-list">
    <section v-for="group in groups" :key="group.label">
      <button v-if="group.past" class="history" :aria-expanded="expanded" @click="expanded = !expanded">
        Прошедшие · {{ group.rows.length }} <span aria-hidden="true">{{ expanded ? '−' : '+' }}</span>
      </button>
      <h2 v-else>{{ group.label }}</h2>
      <div v-if="!group.past || expanded" class="rows">
        <div v-for="{ e, active } in group.rows" :key="e.id" :class="{ active }" :style="{ '--stripe': eventColor(e) }">
          <button class="entry" @click="openEvent(e)">
            <span class="time">{{ formatEventTime(e) }}</span>
            <span class="body" :class="{ 'is-tentative': e.tentative }">
              <strong :class="{ absent: e.absent }">{{ titleWithIcon(e) }}</strong>
              <small v-if="e.tentative">Предварительно</small>
              <small v-if="participants(e)">{{ participants(e) }}</small>
              <small v-if="e.location">{{ e.location }}</small>
              <EscortBadge v-if="e.escort" :e="e" />
            </span>
          </button>
          <button v-if="active && canTime && !e.absent" class="timer" @click="openTimer">Таймер</button>
        </div>
      </div>
    </section>
  </div>
</template>

<script setup>
import { computed, ref } from 'vue'
import { eventColor, openEvent, personById } from '../lib/store'
import { eventRange, formatEventTime, sameDay } from '../lib/dates'
import { titleWithIcon } from '../lib/icons'
import EscortBadge from './EscortBadge.vue'

const props = defineProps({ day: Date, now: Date, events: Array })
const expanded = ref(false)
const canTime = typeof window.HomeHubApp?.openLiveUpdates === 'function'
const openTimer = () => window.HomeHubApp.openLiveUpdates()
const participants = (e) => e.people.map((id) => personById.value[id]?.name).filter(Boolean).join(', ')
const groups = computed(() => {
  const today = sameDay(props.day, props.now)
  const sections = ['Весь день', 'Прошедшие', 'Утро', 'День', 'Вечер']
    .map((label, i) => ({ label, past: i === 1, rows: [] }))
  for (const e of props.events) {
    const { start, end } = eventRange(e)
    const hour = start < props.day ? 0 : start.getHours()
    const i = e.all_day ? 0 : today && end <= props.now ? 1 : hour < 12 ? 2 : hour < 18 ? 3 : 4
    sections[i].rows.push({ e, start, active: today && !e.all_day && start <= props.now && end > props.now })
  }
  for (const section of sections) section.rows.sort((a, b) => a.start - b.start)
  return sections.filter((section) => section.rows.length)
})
</script>

<style scoped>
.day-list { display: grid; gap: 18px; }
h2 { font-size: 17px; margin: 0 4px 8px; }
.history, .entry, .timer { border: 0; background: none; text-align: left; width: 100%; color: var(--ink); }
.history { display: flex; justify-content: space-between; align-items: center; min-height: 44px; padding: 0 8px; color: var(--ink-2); font-weight: 600; }
.history span { font-size: 20px; }
.rows { background: var(--surface); border-radius: 16px; overflow: hidden; }
.rows > div + div { border-top: 1px solid var(--line); }
.entry { display: grid; grid-template-columns: 32% minmax(0, 1fr); align-items: start; padding: 14px 12px; overflow-wrap: anywhere; }
.time { font-size: 14px; padding-right: 5px; font-variant-numeric: tabular-nums; line-height: 1.5; }
.body { border-left: 3px solid var(--stripe); padding-left: 10px; display: grid; gap: 3px; }
.body.is-tentative { --c: var(--stripe); border-left: 0; padding-left: 13px; background: var(--tentative-stripe) left / 5px 100% no-repeat; }
.body strong { font-size: 16px; line-height: 1.35; }
.body small { font-size: 14px; color: var(--ink-2); }
.absent { text-decoration: line-through; }
.active { background: color-mix(in srgb, var(--stripe) 10%, var(--surface)); }
.timer { text-align: center; font-weight: 600; min-height: 44px; color: var(--tint); }
.entry:active, .timer:active { background: var(--fill); }
</style>
