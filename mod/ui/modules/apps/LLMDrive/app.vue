<template>
  <div class="bngApp llmdrive">
    <div class="head">
      <span class="title">LLM Drive</span>
      <span class="dot" :class="dot"></span>
      <span class="status">{{ status }}</span>
    </div>
    <div class="message" :title="message">{{ message }}</div>

    <div class="buttons">
      <button
        v-for="d in drivers"
        :key="d.name"
        class="btn"
        :class="{ active: state.want === d.name }"
        :disabled="!state.serviceAlive || (!!state.want && state.want !== d.name)"
        @click="start(d.name)"
      >
        {{ d.label }}
      </button>
      <button class="btn stop" :disabled="!state.want && !state.driving" @click="stop">Stop</button>
    </div>

    <div class="row">
      <span class="label">Target</span>
      <input type="range" min="10" max="120" step="5" :value="Math.min(values.targetSpeedKmh, 120)" @input="e => set('targetSpeedKmh', e.target.value)" />
      <input
        v-model="typedSpeed"
        v-bng-text-input
        class="number"
        type="text"
        inputmode="numeric"
        maxlength="3"
        title="Type any speed from 5 to 400 km/h, then press Enter"
        @keydown.enter="e => e.target.blur()"
        @blur="commitSpeed"
      />
      <span class="unit">km/h</span>
    </div>
    <div class="row">
      <span class="label">Aggression</span>
      <input type="range" min="0" max="1" step="0.05" :value="values.aggression" @input="e => set('aggression', e.target.value)" />
      <span class="value">{{ values.aggression.toFixed(2) }}</span>
    </div>
    <div class="row">
      <span class="label">Road pull</span>
      <input type="range" min="0" max="4" step="0.1" :value="values.roadInfluence" @input="e => set('roadInfluence', e.target.value)" />
      <span class="value">{{ values.roadInfluence.toFixed(1) }}x</span>
    </div>

    <div class="foot">
      <button class="btn small" :class="{ active: state.debugDraw }" @click="toggleRays">Rays</button>
      <span class="speed">{{ state.speedKmh || 0 }} km/h</span>
    </div>
  </div>
</template>

<script setup>
import { computed, onMounted, onUnmounted, reactive, ref } from "vue"
import { vBngTextInput } from "@/common/directives" // tells the game the keyboard is typing into the UI
import { runRaw, serialize } from "@/bridge/libs/Lua.js"

const POLL_MS = 500
const HOLD_MS = 1500 // after the player moves a control, do not let a poll move it back
const state = ref({})
const values = reactive({ targetSpeedKmh: 60, aggression: 0.3, roadInfluence: 1 })
// The custom-speed box has its own value: while the player is editing it (it differs from what was
// last shown there) neither a poll nor the slider may overwrite it.
const typedSpeed = ref(60)
let shownSpeed = 60
let touchedAt = 0
let timer = null

const drivers = computed(() => {
  const known = state.value.drivers || {}
  const names = Object.keys(known).sort()
  return names.length ? names.map(name => ({ name, label: known[name] })) : [{ name: "fly", label: "Fly brain" }, { name: "llm", label: "LLM" }]
})

const car = computed(() => (state.value.vehicle ? `${state.value.vehicle}${state.value.playerInIt ? "" : " (other car)"}: ` : ""))

const status = computed(() => {
  const s = state.value
  if (!s.serviceAlive) return s.driving ? "driving" : "service not running"
  if (s.driving) return s.want ? "driving" : "stopping"
  return s.want ? "starting" : "ready"
})

const message = computed(() => {
  const s = state.value
  if (!s.serviceAlive) return s.driving ? "A driver started outside the app has the car." : "Start it: python agent\\service.py"
  if (s.driving) return car.value + (s.message || "")
  if (s.want) return s.message || "loading the driver"
  return s.message || "Pick a driver."
})

const dot = computed(() => {
  const s = state.value
  if (s.driving) return "on"
  if (!s.serviceAlive) return "off"
  return s.want ? "wait" : "idle"
})

async function poll() {
  const s = await runRaw("extensions.llmdrive and extensions.llmdrive.driverState()")
  if (!s) return
  state.value = s
  if (Date.now() - touchedAt > HOLD_MS) {
    for (const key of Object.keys(values)) if (typeof s[key] === "number") values[key] = s[key]
    showSpeed(values.targetSpeedKmh)
  }
}

function showSpeed(value) {
  if (String(typedSpeed.value) !== String(shownSpeed)) return // being edited: leave it alone
  typedSpeed.value = shownSpeed = Math.round(value)
}

function set(key, raw) {
  const value = Number(raw)
  if (raw === "" || raw === null || !Number.isFinite(value)) return
  touchedAt = Date.now()
  values[key] = value
  if (key === "targetSpeedKmh") showSpeed(value)
  runRaw(`extensions.llmdrive.setConfig(${serialize({ [key]: value })})`)
}

// Applied on Enter or on leaving the box, never per keystroke: that would send the driver a target
// of 2, then 23, on the way to 235.
function commitSpeed() {
  const text = String(typedSpeed.value).trim()
  const value = Number(text)
  if (text === "" || !Number.isFinite(value)) { // cleared or not a number: put back what was there
    typedSpeed.value = shownSpeed
    return
  }
  const speed = Math.min(400, Math.max(5, Math.round(value)))
  typedSpeed.value = shownSpeed = speed
  set("targetSpeedKmh", speed)
}

function start(name) {
  runRaw(`extensions.llmdrive.startDriver(${serialize(name)})`).then(poll)
}

function stop() {
  runRaw("extensions.llmdrive.stopDriver()").then(poll)
}

function toggleRays() {
  runRaw(`extensions.llmdrive.setConfig(${serialize({ debugDraw: !state.value.debugDraw })})`).then(poll)
}

onMounted(() => {
  poll()
  timer = setInterval(poll, POLL_MS)
})

onUnmounted(() => clearInterval(timer))
</script>

<style scoped lang="scss">
.llmdrive {
  box-sizing: border-box;
  display: flex;
  flex-direction: column;
  gap: 3px;
  width: 100%;
  height: 100%;
  padding: 6px 10px;
  overflow-y: auto; // placed smaller than its content: scroll rather than hide controls
  border-radius: 6px;
  background: rgba(20, 24, 32, 0.82);
  color: #f2f2f2;
  font-size: 13px;
  pointer-events: auto;
}

.head,
.buttons,
.row,
.foot {
  display: flex;
  flex: 0 0 auto;
  align-items: center;
  gap: 6px;
}

.title {
  margin-right: auto;
  font-size: 14px;
  font-weight: 700;
}

.dot {
  width: 9px;
  height: 9px;
  border-radius: 50%;
  background: #777;

  &.on { background: #33ff4d; }
  &.wait { background: #ff9900; }
  &.idle { background: #4cc9f0; }
  &.off { background: #ff2619; }
}

.status {
  font-size: 11px;
  letter-spacing: 0.04em;
  text-transform: uppercase;
}

.message {
  flex: 0 0 auto;
  min-height: 1.2em;
  overflow: hidden;
  color: rgba(242, 242, 242, 0.72);
  font-size: 11px;
  line-height: 1.25;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.btn {
  flex: 1 1 0;
  padding: 6px 4px;
  border: 1px solid rgba(255, 255, 255, 0.25);
  border-radius: 4px;
  background: rgba(255, 255, 255, 0.08);
  color: inherit;
  font: inherit;
  font-weight: 600;
  cursor: pointer;

  &:hover:not(:disabled) { background: rgba(255, 102, 0, 0.35); }
  &.active { border-color: #ff6600; background: rgba(255, 102, 0, 0.55); }
  &.stop { flex: 0 0 auto; padding: 6px 12px; border-color: rgba(255, 38, 25, 0.7); }
  &.small { flex: 0 0 auto; padding: 3px 10px; font-size: 11px; }
  &:disabled { opacity: 0.4; cursor: default; }
}

.row {
  color: rgba(242, 242, 242, 0.85);
  font-size: 11px;

  .label { flex: 0 0 4.8em; }

  input[type="range"] {
    flex: 1 1 auto;
    min-width: 0;
    accent-color: #ff6600;
  }

  .number {
    flex: 0 0 auto;
    box-sizing: border-box;
    width: 3.4em;
    padding: 2px 4px;
    border: 1px solid rgba(255, 255, 255, 0.3);
    border-radius: 3px;
    background: rgba(0, 0, 0, 0.45);
    color: #f2f2f2;
    font: inherit;
    font-variant-numeric: tabular-nums;
    text-align: right;

    &:focus {
      border-color: #ff6600;
      outline: none;
    }
  }

  .unit { flex: 0 0 auto; }

  .value {
    flex: 0 0 3.2em;
    text-align: right;
    font-variant-numeric: tabular-nums;
  }
}

.speed {
  margin-left: auto;
  color: rgba(242, 242, 242, 0.8);
  font-variant-numeric: tabular-nums;
}
</style>
