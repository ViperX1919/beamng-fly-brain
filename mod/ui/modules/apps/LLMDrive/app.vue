<template>
  <div class="bngApp llmdrive">
    <div class="head">
      <span class="title">LLM Drive</span>
      <span class="dot" :class="dot"></span>
      <span class="status">{{ status }}</span>
    </div>
    <div class="message" :title="message">{{ message }}</div>

    <div class="controls">
      <button class="ctl start" :class="{ running: active }" :disabled="!state.serviceAlive || active" title="Start the fly brain on the car you are in" @click="start">
        <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M4 2.5v11l9-5.5z" /></svg>
        <span>Fly brain</span>
      </button>
      <button
        class="ctl pause"
        :class="{ on: state.paused }"
        :disabled="!active"
        :title="state.paused ? 'Hand the car back to the fly' : 'The fly lets go of the car and stays loaded; you can drive'"
        @click="togglePause"
      >
        <svg v-if="state.paused" viewBox="0 0 16 16" aria-hidden="true"><path d="M4 2.5v11l9-5.5z" /></svg>
        <svg v-else viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 2.5h3.2v11H3.5zM9.3 2.5h3.2v11H9.3z" /></svg>
        <span>{{ state.paused ? "Resume" : "Pause" }}</span>
      </button>
      <button class="ctl stop" :disabled="!active" title="The fly brakes, hands the car back and unloads" @click="stop">
        <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3 3h10v10H3z" /></svg>
        <span>Stop</span>
      </button>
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

const DRIVER = "fly" // the one driver this app starts (agent/drivers.json)

// a driver is wanted, loading or has the car: Pause and Stop apply, Start does not
const active = computed(() => !!state.value.want || !!state.value.driving)

const car = computed(() => (state.value.vehicle ? `${state.value.vehicle}${state.value.playerInIt ? "" : " (other car)"}: ` : ""))

const status = computed(() => {
  const s = state.value
  if (!s.serviceAlive) return s.driving ? "driving" : "service not running"
  if (s.driving && !s.want) return "stopping"
  if (s.paused && active.value) return "paused"
  if (s.driving) return "driving"
  return s.want ? "starting" : "ready"
})

const message = computed(() => {
  const s = state.value
  if (!s.serviceAlive) return s.driving ? "A driver started outside the app has the car." : "Start it: python agent\\service.py"
  if (s.paused && active.value) return car.value + "the fly has let go. Drive it yourself, or Resume."
  if (s.driving) return car.value + (s.message || "")
  if (s.want) return s.message || "loading the fly brain"
  return s.message || "Ready."
})

const dot = computed(() => {
  const s = state.value
  if (s.paused && active.value) return "wait"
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

function start() {
  runRaw(`extensions.llmdrive.startDriver(${serialize(DRIVER)})`).then(poll)
}

function togglePause() {
  runRaw(`extensions.llmdrive.pauseDriver(${!state.value.paused})`).then(poll)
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
.row,
.foot {
  display: flex;
  flex: 0 0 auto;
  align-items: center;
  gap: 6px;
}

// Start / Pause / Stop: one segmented bar, the start button a little wider
.controls {
  display: grid;
  flex: 0 0 auto;
  grid-template-columns: 1.35fr 1fr 1fr;
  gap: 1px;
  margin: 2px 0 3px;
  overflow: hidden;
  border: 1px solid rgba(255, 255, 255, 0.18);
  border-radius: 6px;
  background: rgba(255, 255, 255, 0.18); // shows through the 1px gaps as dividers
}

.ctl {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  min-width: 0;
  padding: 7px 4px;
  border: 0;
  background: #262b36;
  color: #f2f2f2;
  font: inherit;
  font-weight: 600;
  white-space: nowrap;
  cursor: pointer;
  transition: background-color 0.12s, color 0.12s;

  svg {
    flex: 0 0 auto;
    width: 11px;
    height: 11px;
    fill: currentColor;
  }

  &:disabled {
    color: rgba(242, 242, 242, 0.32);
    cursor: default;
  }

  &.start {
    color: #ffb27a;
    &:hover:not(:disabled) { background: #ff6600; color: #fff; }
    // the fly has the car: lit, and no longer a button
    &.running, &.running:disabled { background: #ff6600; color: #fff; }
  }

  &.pause {
    &:hover:not(:disabled) { background: #3a4252; }
    &.on { background: #ffb020; color: #1a1300; }
    &.on:hover { background: #ffc24d; }
  }

  &.stop {
    &:not(:disabled) { color: #ff8a80; }
    &:hover:not(:disabled) { background: #d93025; color: #fff; }
  }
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
