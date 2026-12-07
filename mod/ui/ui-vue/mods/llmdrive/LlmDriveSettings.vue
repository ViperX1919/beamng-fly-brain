<template>
  <section class="llm-settings">
    <header class="llm-header">
      <h2>LLM Drive</h2>
      <p>Ray sensor, road info and drive control for language models, served on the game's MCP server.</p>
    </header>

    <div v-if="loadError" class="state-message error">{{ loadError }}</div>
    <div v-else-if="!config" class="state-message">Loading LLM Drive settings…</div>

    <div v-else class="settings-panel">
      <h3>Driver</h3>
      <div class="driver">
        <div class="driver-status">{{ driverStatus }}</div>
        <div class="driver-buttons">
          <BngButton
            v-for="d in driverList"
            :key="d.name"
            :accent="driver.want === d.name ? ACCENTS.main : ACCENTS.outlined"
            :disabled="!driver.serviceAlive || (!!driver.want && driver.want !== d.name)"
            @click="startDriver(d.name)"
          >
            {{ d.label }}
          </BngButton>
          <BngButton :accent="driver.paused ? ACCENTS.main : ACCENTS.outlined" :disabled="!driver.want && !driver.driving" @click="togglePause">
            {{ driver.paused ? "Resume" : "Pause" }}
          </BngButton>
          <BngButton :accent="ACCENTS.destructive" :disabled="!driver.want && !driver.driving" @click="stopDriver">Stop</BngButton>
        </div>
      </div>

      <h3>Driving style</h3>
      <SettingSlider
        v-for="field in styleSliders"
        :key="field.key"
        v-bind="field"
        :model-value="Math.min(config[field.key], field.max)"
        @update:model-value="value => updateStyle(field, value)"
      />
      <div class="setting-switch">
        <div>
          <div class="setting-switch-label">Custom target speed</div>
          <div class="setting-switch-description">
            Any speed from 5 to 400 km/h, beyond the slider's range. Currently {{ config.targetSpeedKmh }} km/h. Press Enter to apply.
          </div>
        </div>
        <input
          v-model="customSpeed"
          class="custom-speed"
          type="number"
          min="5"
          max="400"
          step="1"
          placeholder="km/h"
          aria-label="Custom target speed in km/h"
          @keyup.enter="applyCustomSpeed"
          @blur="applyCustomSpeed"
        />
      </div>
      <div class="driver-buttons">
        <BngButton :accent="ACCENTS.outlined" @click="resetStyle">Reset driving style</BngButton>
      </div>

      <h3>Live sensor</h3>
      <div class="live">
        <svg class="radar" viewBox="-112 -112 224 224" role="img" aria-label="Ray distances around the car">
          <circle v-for="ring in rings" :key="ring.r" class="ring" cx="0" cy="0" :r="ring.r" />
          <text v-for="ring in rings" :key="'t' + ring.r" class="ring-label" x="2" :y="-ring.r - 1.5">{{ ring.label }}</text>
          <g v-for="ray in radarRays" :key="ray.angle">
            <line class="ray" :class="ray.hit" x1="0" y1="0" :x2="ray.x" :y2="ray.y" />
            <circle v-if="ray.hit !== 'none'" class="hit" :class="ray.hit" :cx="ray.x" :cy="ray.y" r="2.4" />
          </g>
          <rect class="car" x="-3.5" y="0" width="7" height="14" rx="1.5" />
        </svg>

        <div class="readout">
          <template v-if="sense">
            <div class="readout-row"><span>Speed</span><strong>{{ sense.vehicle.speedKmh.toFixed(0) }} km/h</strong></div>
            <div class="readout-row"><span>Nearest hit</span><strong>{{ nearestText }}</strong></div>
            <template v-if="sense.road.available">
              <div class="readout-row"><span>Left edge</span><strong>{{ sense.road.leftEdge.toFixed(1) }} m</strong></div>
              <div class="readout-row"><span>Right edge</span><strong>{{ sense.road.rightEdge.toFixed(1) }} m</strong></div>
              <div class="readout-row"><span>Heading error</span><strong>{{ sense.road.headingErrorDeg.toFixed(0) }}°</strong></div>
              <div class="readout-row"><span>On road</span><strong>{{ sense.road.onRoad ? "Yes" : "No" }}</strong></div>
              <div class="readout-row"><span>Road ahead</span><strong>{{ sense.road.aheadBearingDeg.toFixed(0) }}°</strong></div>
              <div class="readout-row"><span>Bend</span><strong>{{ sense.road.bendDeg.toFixed(0) }}°</strong></div>
            </template>
            <div v-else class="readout-note">No road data here.</div>
            <div class="readout-row"><span>Steering</span><strong>{{ sense.control.steering.toFixed(2) }}</strong></div>
            <div class="readout-row"><span>Throttle</span><strong>{{ sense.control.throttle.toFixed(2) }}</strong></div>
            <div class="readout-row"><span>Brake</span><strong>{{ sense.control.brake.toFixed(2) }}</strong></div>
          </template>
          <div v-else class="readout-note">Spawn a vehicle to see sensor data.</div>
          <div class="legend">
            <span class="swatch none"></span>Clear
            <span class="swatch static"></span>World
            <span class="swatch vehicle"></span>Vehicle
          </div>
        </div>
      </div>

      <h3>In-world visuals</h3>
      <div v-for="field in visualSwitches" :key="field.key" class="setting-switch">
        <div>
          <div class="setting-switch-label">{{ field.label }}</div>
          <div class="setting-switch-description">{{ field.description }}</div>
        </div>
        <BngSwitch
          :model-value="config[field.key] === true"
          :disabled="field.needsDraw && !config.debugDraw"
          :aria-label="field.label"
          @update:model-value="value => update(field.key, value)"
        />
      </div>

      <h3>Ray fan</h3>
      <SettingSlider
        v-for="field in raySliders"
        :key="field.key"
        v-bind="field"
        :model-value="config[field.key]"
        @update:model-value="value => update(field.key, value)"
      />
      <div v-for="field in raySwitches" :key="field.key" class="setting-switch">
        <div>
          <div class="setting-switch-label">{{ field.label }}</div>
          <div class="setting-switch-description">{{ field.description }}</div>
        </div>
        <BngSwitch
          :model-value="config[field.key] === true"
          :aria-label="field.label"
          @update:model-value="value => update(field.key, value)"
        />
      </div>

      <h3>Road</h3>
      <SettingSlider
        v-for="field in roadSliders"
        :key="field.key"
        v-bind="field"
        :model-value="config[field.key]"
        @update:model-value="value => update(field.key, value)"
      />

      <h3>Safety</h3>
      <div class="setting-switch">
        <div>
          <div class="setting-switch-label">Brake when commands stop</div>
          <div class="setting-switch-description">
            Hold the car on the brake when no driver is sending commands. Turn off to drive it yourself and watch the rays.
          </div>
        </div>
        <BngSwitch
          :model-value="config.brakeWhenIdle === true"
          aria-label="Brake when commands stop"
          @update:model-value="value => update('brakeWhenIdle', value)"
        /></div>
      <SettingSlider
        v-bind="watchdogSlider"
        :model-value="config.watchdogSec"
        @update:model-value="value => update('watchdogSec', value)"
      />
    </div>
  </section>
</template>

<script setup>
import { computed, onBeforeUnmount, onMounted, ref } from "vue"
import { ACCENTS, BngButton, BngSwitch } from "@/common/components/base"
import { runRaw, serialize } from "@/bridge/libs/Lua.js"
import SettingSlider from "./SettingSlider.vue"

const POLL_MS = 150
const RADAR_RADIUS = 100

const visualSwitches = [
  { key: "debugDraw", label: "Draw rays", description: "Show every ray in the world: green = clear, red = world hit, orange = vehicle." },
  { key: "drawLabels", label: "Distance labels", description: "Show the measured distance at each hit point.", needsDraw: true },
  { key: "drawRoad", label: "Road edges", description: "Outline the road segment the edge distances are measured against, and mark the aim point ahead in yellow.", needsDraw: true },
]

const raySliders = [
  { key: "rayCount", label: "Ray count", description: "Number of rays in the fan.", min: 1, max: 61, step: 1 },
  { key: "fovDeg", label: "Spread", description: "Total angle covered, centred straight ahead. 360 is a full ring.", min: 10, max: 360, step: 5, unit: "°" },
  { key: "range", label: "Range", description: "Ray length. A ray that hits nothing reports this value.", min: 10, max: 300, step: 5, unit: "m" },
  { key: "height", label: "Height", description: "Ray origin above the bottom of the vehicle.", min: 0.1, max: 2, step: 0.05, unit: "m" },
]

const raySwitches = [
  { key: "includeTerrain", label: "Hit terrain", description: "Rays also stop at hills and banks, not only at objects." },
  { key: "ignoreGround", label: "Ignore drivable ground", description: "A ray that only grazes the surface the car is driving on counts as clear." },
]

// applied by the running driver on its next tick, so these can be changed while it drives
const STYLE_DEFAULTS = { targetSpeedKmh: 120, aggression: 0.45, roadInfluence: 1, steerStrength: 1, racingLine: 1, lookahead: 10, lookaheadTime: 1.2 }

const styleSliders = [
  { key: "targetSpeedKmh", label: "Target speed", description: "Cruising speed on a straight road. Drag up to 120, or type any value up to 400 in the box below. The fly has been tested up to 60; at 80 it leaves the road in bends.", min: 10, max: 120, step: 5, unit: "km/h" },
  { key: "aggression", label: "Aggression", description: "How much speed it keeps. Low: slows well before bends. High: hardly lifts for bends, brakes late and uses full throttle. 0.3 is the tested setting; expect it to run wide or crash as you raise it.", min: 0, max: 1, step: 0.05 },
  { key: "roadInfluence", label: "Road influence", description: "How strongly the road's direction pulls the driver. Raise it if it runs wide on fast, open bends: a small angle to the road then already counts as a strong pull. Too high and it twitches on straights. 0 ignores the road entirely.", min: 0, max: 4, step: 0.1, unit: "x" },
  { key: "steerStrength", label: "Steering strength", description: "Multiplier on the driver's steering. Lower is calmer but runs wide in bends; higher turns in harder and can start a wobble.", min: 0.4, max: 2, step: 0.05, unit: "x" },
]

const roadSliders = [
  { key: "racingLine", label: "Racing line", description: "How freely it may cut across curves. 1 is unlimited: it takes lines, and at high speed can run off the inside. Lower it to hold it nearer the middle of the road; 0 hugs the centre.", min: 0, max: 1, step: 0.05 },
  { key: "lookahead", label: "Lookahead distance", description: "The aim point (yellow marker with Road edges on) sits this far along the road at a standstill.", min: 2, max: 60, step: 1, unit: "m" },
  { key: "lookaheadTime", label: "Lookahead time", description: "Plus this many seconds of travel at the current speed, so the driver looks further ahead when going faster. Longer is smoother but cuts corners.", min: 0, max: 3, step: 0.1, unit: "s" },
]

// A custom value above the slider's range shows as the slider sitting at its maximum. The slider
// reporting that maximum back (e.g. when the page opens) must not overwrite the custom value.
function updateStyle(field, value) {
  if (value >= field.max && config.value[field.key] > field.max) return
  update(field.key, value)
}

const customSpeed = ref("")

async function applyCustomSpeed() {
  const value = Number(customSpeed.value)
  if (customSpeed.value === "" || !Number.isFinite(value)) return
  await update("targetSpeedKmh", Math.min(400, Math.max(5, value)))
  customSpeed.value = ""
}

async function resetStyle() {
  const saved = await runRaw(`extensions.llmdrive.setConfig(${serialize(STYLE_DEFAULTS)})`)
  if (saved?.rayCount) config.value = saved
}

const watchdogSlider = {
  label: "Watchdog",
  description: "How long without a drive command before the car is braked (or released, with the switch above off). 0 turns it off.",
  min: 0, max: 30, step: 0.5, unit: "s",
}

const config = ref(null)
const sense = ref(null)
const loadError = ref("")
let pollTimer = null

const rings = computed(() => {
  const range = config.value?.range || 100
  return [0.25, 0.5, 0.75, 1].map(f => ({ r: f * RADAR_RADIUS, label: `${Math.round(f * range)} m` }))
})

const radarRays = computed(() => {
  const data = sense.value
  if (!data || !Array.isArray(data.rays)) return []
  return data.rays.map(ray => {
    const a = (ray.angle * Math.PI) / 180
    const len = (Math.min(ray.dist, data.rayRange) / data.rayRange) * RADAR_RADIUS
    return { angle: ray.angle, hit: ray.hit, x: Math.sin(a) * len, y: -Math.cos(a) * len }
  })
})

const nearestText = computed(() => {
  const hits = (sense.value?.rays || []).filter(ray => ray.hit !== "none")
  if (!hits.length) return "None in range"
  const nearest = hits.reduce((best, ray) => (ray.dist < best.dist ? ray : best))
  return `${nearest.dist.toFixed(1)} m at ${nearest.angle.toFixed(0)}°`
})

const driver = ref({})

const driverList = computed(() => {
  const names = Object.keys(driver.value.drivers || {})
  return names.length ? names.sort().map(name => ({ name, label: driver.value.drivers[name] })) : [{ name: "fly", label: "Fly brain" }]
})

const driverStatus = computed(() => {
  const d = driver.value
  if (!d.serviceAlive) return d.driving ? "A driver started outside the game has the car." : "Companion service not running. Start it with: python agent\\service.py"
  const car = d.vehicle ? ` the ${d.vehicle}${d.playerInIt ? "" : " (not the car you are in)"}` : ""
  if (d.paused && (d.want || d.driving)) return `Paused${car ? ":" + car : ""}. The fly has let go of the car and stays loaded; drive it yourself, or Resume.`
  if (d.driving) return (d.want ? `Driving${car}. ` : "Stopping. ") + (d.message || "")
  if (d.want) return "Starting: " + (d.message || "loading the driver")
  return (d.message ? d.message + ". " : "") + "Ready. The driver takes the car you are in when you start it, and keeps it if you switch to another car."
})

async function startDriver(name) {
  await runRaw(`extensions.llmdrive.startDriver(${serialize(name)})`)
}

async function togglePause() {
  await runRaw(`extensions.llmdrive.pauseDriver(${!driver.value.paused})`)
}

async function stopDriver() {
  await runRaw("extensions.llmdrive.stopDriver()")
}

async function refresh() {
  try {
    driver.value = (await runRaw("extensions.llmdrive.driverState()")) || {}
    const state = await runRaw("extensions.llmdrive.getState()")
    if (!state?.config) throw new Error("no data")
    if (!config.value) config.value = state.config
    sense.value = state.sense || null
    loadError.value = ""
  } catch (err) {
    if (!config.value) loadError.value = "The LLM Drive extension is not loaded. Reload Lua with Ctrl+L."
  }
}

async function update(key, value) {
  config.value = { ...config.value, [key]: value }
  const saved = await runRaw(`extensions.llmdrive.setConfig(${serialize({ [key]: value })})`)
  if (saved?.rayCount) config.value = saved
}

onMounted(() => {
  refresh()
  pollTimer = setInterval(refresh, POLL_MS)
})

onBeforeUnmount(() => clearInterval(pollTimer))
</script>

<style scoped lang="scss">
.llm-settings {
  display: flex;
  flex: 1 1 auto;
  flex-direction: column;
  min-height: 0;
  gap: 0.75rem;
  color: var(--bng-off-white);
}

.llm-header {
  padding: 0.25rem 0.3rem;

  h2 {
    margin: 0;
    font-size: 1.45rem;
  }

  p {
    margin: 0.15rem 0 0;
    color: rgba(var(--bng-off-white-rgb), 0.72);
  }
}

.state-message {
  padding: 2rem;
  text-align: center;

  &.error {
    color: var(--bng-add-red-300);
  }
}

.settings-panel {
  display: flex;
  flex: 1 1 auto;
  flex-direction: column;
  gap: 0.5rem;
  min-height: 0;
  overflow-x: hidden;
  overflow-y: auto;
  padding: 0.8rem;

  h3 {
    margin: 0.3rem 0 0.1rem;
    padding-bottom: 0.25rem;
    border-bottom: 0.1rem solid rgba(var(--bng-orange-500-rgb), 0.75);
    font-size: 1.05rem;
  }
}

.driver {
  display: flex;
  flex-direction: column;
  gap: 0.5rem;
  padding: 0.65rem 0.8rem;
  border-radius: var(--bng-corners-1);
  background: rgba(var(--bng-cool-gray-700-rgb), 0.26);
}

.custom-speed {
  width: 6rem;
  padding: 0.35rem 0.5rem;
  border: 0;
  border-bottom: 0.1rem solid var(--bng-off-white);
  border-radius: var(--bng-corners-1) var(--bng-corners-1) 0 0;
  background: rgba(0, 0, 0, 0.45);
  color: var(--bng-off-white);
  font: inherit;
  font-size: 1rem;
}

.driver-status {
  color: rgba(var(--bng-off-white-rgb), 0.8);
  font-size: 0.86rem;
  line-height: 1.25;
}

.driver-buttons {
  display: flex;
  flex-wrap: wrap;
  gap: 0.5rem;
}

.live {
  display: flex;
  flex-direction: column;
  gap: 0.6rem;
  padding: 0.65rem 0.8rem;
  border-radius: var(--bng-corners-1);
  background: rgba(var(--bng-cool-gray-700-rgb), 0.26);
}

.radar {
  align-self: center;
  width: 100%;
  max-width: 17rem;
  aspect-ratio: 1;

  .ring {
    fill: none;
    stroke: rgba(var(--bng-off-white-rgb), 0.18);
    stroke-width: 0.6;
  }

  .ring-label {
    fill: rgba(var(--bng-off-white-rgb), 0.5);
    font-size: 6px;
  }

  .ray {
    stroke-width: 1.2;
    stroke-linecap: round;
  }

  .car {
    fill: var(--bng-off-white);
  }
}

.none {
  stroke: #33ff4d;
  background: #33ff4d;
}

.static {
  stroke: #ff2619;
  fill: #ff2619;
  background: #ff2619;
}

.vehicle {
  stroke: #ff9900;
  fill: #ff9900;
  background: #ff9900;
}

.readout {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 0.3rem 1.2rem;
  min-width: 0;
  font-size: 0.9rem;
}

.readout-note,
.legend {
  grid-column: 1 / -1;
}

.readout-row {
  display: flex;
  justify-content: space-between;
  gap: 0.5rem;

  span {
    color: rgba(var(--bng-off-white-rgb), 0.68);
  }
}

.readout-note {
  color: rgba(var(--bng-off-white-rgb), 0.68);
}

.legend {
  display: flex;
  align-items: center;
  gap: 0.35rem;
  margin-top: auto;
  color: rgba(var(--bng-off-white-rgb), 0.68);
  font-size: 0.8rem;
}

.swatch {
  flex: 0 0 auto;
  width: 0.7rem;
  height: 0.7rem;
  margin-left: 0.4rem;
  border-radius: 50%;

  &:first-child {
    margin-left: 0;
  }
}

.setting-switch {
  display: grid;
  grid-template-columns: minmax(0, 1fr) auto;
  align-items: center;
  gap: 0.75rem;
  padding: 0.65rem 0.8rem;
  border-radius: var(--bng-corners-1);
  background: rgba(var(--bng-cool-gray-700-rgb), 0.26);
}

.setting-switch-label {
  font-size: 1rem;
  font-weight: 600;
}

.setting-switch-description {
  margin-top: 0.15rem;
  color: rgba(var(--bng-off-white-rgb), 0.68);
  font-size: 0.82rem;
  line-height: 1.25;
}
</style>
