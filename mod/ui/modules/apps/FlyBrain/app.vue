<template>
  <div ref="root" class="bngApp flybrain">
    <canvas ref="canvas" class="scene"></canvas>

    <div class="head">
      <span class="title">Fly brain</span>
      <span class="dot" :class="live ? (paused ? 'wait' : 'on') : 'off'"></span>
      <span class="status">{{ live ? (paused ? "paused" : "live") : "asleep" }}</span>
    </div>
    <div class="sub">{{ subtitle }}</div>

    <div class="io reads">
      <div class="io-title">Reads</div>
      <svg class="fan" viewBox="-52 -52 104 56" aria-hidden="true">
        <line v-for="ray in fan" :key="ray.a" x1="0" y1="0" :x2="ray.x" :y2="ray.y" :class="ray.hit" />
        <rect x="-3" y="-1" width="6" height="5" rx="1" />
      </svg>
      <div class="io-line">{{ speed }} km/h</div>
    </div>

    <div class="io sends">
      <div class="io-title">Sends</div>
      <div class="steer" title="steering">
        <span class="steer-fill" :style="steerStyle"></span>
        <span class="steer-mid"></span>
      </div>
      <div class="pedals">
        <span class="pedal go" title="throttle"><i :style="{ height: pct(control.throttle) }"></i></span>
        <span class="pedal stop" title="brake"><i :style="{ height: pct(control.brake) }"></i></span>
      </div>
    </div>
  </div>
</template>

<script setup>
import { computed, onMounted, onUnmounted, reactive, ref } from "vue"
import { runRaw } from "@/bridge/libs/Lua.js"

const LAYOUT_FILE = "/ui/modules/apps/FlyBrain/layout.json"
const POLL_MS = 100
const TOTAL_NEURONS = 166700
// region colours, in the order of layout.regions: optic lobe, visual projection, central brain, descending, nerve cord, motor
const COLOURS = ["#4cc9f0", "#ffd166", "#b388ff", "#ff7a1a", "#39d98a", "#ff4d8d"]
const GLOW_SECONDS = 0.22 // how long a spike stays lit

const root = ref(null)
const canvas = ref(null)
const live = ref(false)
const paused = ref(false)
const firing = ref(0)
const speed = ref(0)
const control = reactive({ steering: 0, throttle: 0, brake: 0 })
const fan = ref([])

let layout = null
let glow = null // per drawn neuron, 1 when it just fired, fading to 0
let byRegion = [] // neuron numbers grouped by region, so the fill colour changes six times a frame, not 8,000
let px = null, py = null // canvas positions
let base = null // the resting brain, drawn once per size
let seq = 0
let lastFrameAt = 0
let pollTimer = null
let raf = 0
let lastDraw = 0
let particles = []
const level = { motion_L: 0, motion_R: 0, descending: 0, cord: 0, loom: 0, escape: 0 } // smoothed share of each group firing

const subtitle = computed(() =>
  live.value
    ? `${firing.value.toLocaleString()} of ${layout ? layout.n.toLocaleString() : "?"} shown firing · ${TOTAL_NEURONS.toLocaleString()} simulated`
    : "Start the fly brain to watch it think."
)

const steerStyle = computed(() => {
  const s = Math.max(-1, Math.min(1, control.steering || 0))
  return s >= 0 ? { left: "50%", width: `${s * 50}%` } : { left: `${50 + s * 50}%`, width: `${-s * 50}%` }
})

const pct = v => `${Math.round(Math.max(0, Math.min(1, v || 0)) * 100)}%`

function list(value) {
  // an empty Lua table arrives as an object, a filled one as an array
  return Array.isArray(value) ? value : value && typeof value === "object" ? Object.values(value) : []
}

function decodeBits(b64) {
  const raw = atob(b64)
  const bytes = new Uint8Array(raw.length)
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)
  return bytes
}

function applyFrame(frame) {
  if (!layout || typeof frame.bits !== "string") return
  const bytes = decodeBits(frame.bits)
  let count = 0
  for (let i = 0; i < layout.n; i++) {
    if ((bytes[i >> 3] >> (7 - (i & 7))) & 1) { // most significant bit first, as numpy packs them
      glow[i] = 1
      count++
    }
  }
  firing.value = count
  for (const name of Object.keys(level)) {
    const members = layout.groups[name]
    if (!members || !members.length) continue
    let on = 0
    for (const i of members) if ((bytes[i >> 3] >> (7 - (i & 7))) & 1) on++
    level[name] += 0.35 * (on / members.length - level[name])
  }
}

async function poll() {
  const s = await runRaw(`extensions.llmdrive and extensions.llmdrive.vizState(${seq})`)
  if (!s) return
  const frames = list(s.frames)
  if (frames.length) {
    for (const frame of frames) applyFrame(frame)
    lastFrameAt = performance.now()
  }
  if (typeof s.seq === "number") seq = s.seq
  live.value = performance.now() - lastFrameAt < 1500 && lastFrameAt > 0
  paused.value = !!s.paused && live.value
  speed.value = Math.round(s.speedKmh || 0)
  const c = s.control || {}
  control.steering = live.value ? c.steering || 0 : 0
  control.throttle = live.value ? c.throttle || 0 : 0
  control.brake = live.value ? c.brake || 0 : 0
  const reach = s.rayRange || 100
  fan.value = list(s.rays).map(ray => {
    const a = (ray.angle * Math.PI) / 180
    const len = 8 + (Math.min(ray.dist, reach) / reach) * 42
    return { a: ray.angle, hit: ray.hit, x: Math.sin(a) * len, y: -Math.cos(a) * len }
  })
  if (!live.value) for (const name of Object.keys(level)) level[name] *= 0.8
}

// ---- drawing ------------------------------------------------------------------------------------

let view = { w: 0, h: 0, dpr: 1, ox: 0, oy: 0, s: 1 }

function place() {
  const el = root.value, cv = canvas.value
  if (!el || !cv || !layout) return
  const dpr = window.devicePixelRatio || 1
  const w = Math.max(1, Math.round(el.clientWidth * dpr)), h = Math.max(1, Math.round(el.clientHeight * dpr))
  cv.width = w
  cv.height = h
  // the figure is as wide as it is tall; keep room for the header above and the read-outs below
  const top = 44 * dpr, bottom = 58 * dpr
  const s = Math.min(w * 0.96, h - top - bottom)
  view = { w, h, dpr, s, ox: (w - s) / 2, oy: top + (h - top - bottom - s) / 2 }
  for (let i = 0; i < layout.n; i++) {
    px[i] = view.ox + (layout.x[i] / 1000) * s
    py[i] = view.oy + (layout.y[i] / 1000) * s
  }
  base = document.createElement("canvas")
  base.width = w
  base.height = h
  const b = base.getContext("2d")
  const r = Math.max(0.7, 0.85 * dpr)
  b.globalAlpha = 0.3
  byRegion.forEach((members, region) => {
    b.fillStyle = COLOURS[region]
    for (const i of members) b.fillRect(px[i] - r / 2, py[i] - r / 2, r, r)
  })
}

const point = (mark, dx = 0, dy = 0) => ({ x: view.ox + ((mark[0] + dx) / 1000) * view.s, y: view.oy + ((mark[1] + dy) / 1000) * view.s })

// where the data travels: from each eye into its optic lobe, and from the output neurons down the cord to the car
function routes() {
  const m = layout.marks
  const out = []
  if (m.motion_L) out.push({ name: "motion_L", from: point(m.motion_L, -260, 40), to: point(m.motion_L), bend: -0.18, colour: COLOURS[0] })
  if (m.motion_R) out.push({ name: "motion_R", from: point(m.motion_R, 260, 40), to: point(m.motion_R), bend: 0.18, colour: COLOURS[0] })
  if (m.descending && m.motor) {
    out.push({ name: "descending", from: point(m.descending), to: point(m.motor), bend: 0.06, colour: COLOURS[3] })
    out.push({ name: "cord", from: point(m.motor), to: { x: view.w / 2, y: view.h - 30 * view.dpr }, bend: -0.05, colour: COLOURS[5] })
  }
  return out
}

function along(route, t) {
  // a gentle curve: the midpoint pushed sideways by `bend` times the length
  const mx = (route.from.x + route.to.x) / 2 - (route.to.y - route.from.y) * route.bend
  const my = (route.from.y + route.to.y) / 2 + (route.to.x - route.from.x) * route.bend
  const u = 1 - t
  return { x: u * u * route.from.x + 2 * u * t * mx + t * t * route.to.x, y: u * u * route.from.y + 2 * u * t * my + t * t * route.to.y }
}

function draw(now) {
  raf = requestAnimationFrame(draw)
  const cv = canvas.value
  if (!cv || !layout || !base) return
  const dt = Math.min(0.1, (now - (lastDraw || now)) / 1000)
  lastDraw = now
  const ctx = cv.getContext("2d")
  const { dpr } = view
  ctx.globalCompositeOperation = "source-over"
  ctx.globalAlpha = 1
  ctx.clearRect(0, 0, view.w, view.h)
  ctx.drawImage(base, 0, 0)

  // spikes: brighter and larger the more recent, colours adding up where many fire together
  ctx.globalCompositeOperation = "lighter"
  const fade = Math.exp(-dt / GLOW_SECONDS)
  byRegion.forEach((members, region) => {
    ctx.fillStyle = COLOURS[region]
    for (const i of members) {
      const g = glow[i]
      if (g < 0.04) continue
      const r = (0.9 + 1.9 * g) * dpr
      ctx.globalAlpha = g
      ctx.beginPath()
      ctx.arc(px[i], py[i], r, 0, 6.2832)
      ctx.fill()
      glow[i] = g * fade
    }
  })

  // the data in motion: more pulses the busier that pathway is
  const paths = routes()
  if (live.value && !paused.value) {
    for (const route of paths) {
      const busy = Math.min(1, level[route.name] * 4)
      if (Math.random() < (0.5 + 14 * busy) * dt) particles.push({ route, t: 0, v: 0.9 + Math.random() * 0.7 })
    }
  }
  particles = particles.filter(p => (p.t += p.v * dt) < 1)
  for (const p of particles) {
    ctx.fillStyle = p.route.colour
    for (let k = 0; k < 4; k++) { // a short tail
      const t = p.t - k * 0.035
      if (t < 0) break
      const at = along(p.route, t)
      ctx.globalAlpha = (0.9 - k * 0.22) * Math.sin(Math.PI * Math.min(1, p.t * 1.15))
      ctx.beginPath()
      ctx.arc(at.x, at.y, (2.1 - k * 0.35) * dpr, 0, 6.2832)
      ctx.fill()
    }
  }

  // labels, lit while their neurons are busy
  ctx.globalCompositeOperation = "source-over"
  ctx.font = `600 ${10 * dpr}px sans-serif`
  ctx.textAlign = "center"
  const label = (text, mark, dy, activity, colour) => {
    if (!mark) return
    const at = point(mark, 0, dy)
    ctx.globalAlpha = 0.45 + 0.55 * Math.min(1, activity * 4)
    ctx.fillStyle = colour
    ctx.fillText(text, at.x, at.y)
  }
  const m = layout.marks
  label("motion", m.motion_L, 150, level.motion_L, COLOURS[0])
  label("motion", m.motion_R, 150, level.motion_R, COLOURS[0])
  label("looming", m.loom_L, -95, level.loom, COLOURS[1])
  label("looming", m.loom_R, -95, level.loom, COLOURS[1])
  label("output neurons", m.descending, 105, level.descending, COLOURS[3])
  label("nerve cord", m.motor, 175, level.cord, COLOURS[4])
  // the giant fibres: a ring that flares when either fires (the escape reflex)
  for (const mark of [m.escape_L, m.escape_R]) {
    if (!mark || level.escape < 0.05) continue
    const at = point(mark)
    ctx.globalAlpha = Math.min(1, level.escape * 1.5)
    ctx.strokeStyle = "#ffffff"
    ctx.lineWidth = 1.5 * dpr
    ctx.beginPath()
    ctx.arc(at.x, at.y, (5 + 6 * level.escape) * dpr, 0, 6.2832)
    ctx.stroke()
  }
  ctx.globalAlpha = 1
}

let resizer = null

onMounted(async () => {
  layout = await runRaw(`jsonReadFile('${LAYOUT_FILE}')`)
  if (!layout || !layout.n) {
    layout = null
    return
  }
  layout.x = list(layout.x)
  layout.y = list(layout.y)
  layout.r = list(layout.r)
  for (const name of Object.keys(layout.groups || {})) layout.groups[name] = list(layout.groups[name])
  glow = new Float32Array(layout.n)
  px = new Float32Array(layout.n)
  py = new Float32Array(layout.n)
  byRegion = COLOURS.map(() => [])
  layout.r.forEach((region, i) => (byRegion[region] || byRegion[2]).push(i))
  place()
  resizer = new ResizeObserver(place)
  resizer.observe(root.value)
  pollTimer = setInterval(poll, POLL_MS)
  raf = requestAnimationFrame(draw)
})

onUnmounted(() => {
  clearInterval(pollTimer)
  cancelAnimationFrame(raf)
  if (resizer) resizer.disconnect()
})
</script>

<style scoped lang="scss">
.flybrain {
  position: relative;
  box-sizing: border-box;
  width: 100%;
  height: 100%;
  overflow: hidden;
  border-radius: 8px;
  background: radial-gradient(120% 90% at 50% 38%, rgba(30, 36, 54, 0.9), rgba(9, 11, 18, 0.92));
  color: #f2f2f2;
  font-size: 12px;
}

.scene {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
}

.head {
  position: absolute;
  top: 8px;
  right: 12px;
  left: 12px;
  display: flex;
  align-items: center;
  gap: 6px;
}

.title {
  margin-right: auto;
  font-size: 14px;
  font-weight: 700;
  letter-spacing: 0.02em;
}

.dot {
  width: 8px;
  height: 8px;
  border-radius: 50%;
  background: #5a6270;

  &.on { background: #33ff4d; box-shadow: 0 0 6px #33ff4d; }
  &.wait { background: #ffb020; }
}

.status {
  font-size: 10px;
  letter-spacing: 0.06em;
  text-transform: uppercase;
}

.sub {
  position: absolute;
  top: 27px;
  right: 12px;
  left: 12px;
  overflow: hidden;
  color: rgba(242, 242, 242, 0.6);
  font-size: 10px;
  font-variant-numeric: tabular-nums;
  text-overflow: ellipsis;
  white-space: nowrap;
}

// what comes in (bottom left) and what goes out (bottom right)
.io {
  position: absolute;
  bottom: 8px;
  display: flex;
  flex-direction: column;
  gap: 3px;
  width: 31%;
}

.reads { left: 12px; }

.sends {
  right: 12px;
  align-items: flex-end;
}

.io-title {
  color: rgba(242, 242, 242, 0.55);
  font-size: 9px;
  font-weight: 700;
  letter-spacing: 0.1em;
  text-transform: uppercase;
}

.io-line {
  font-size: 11px;
  font-variant-numeric: tabular-nums;
}

.fan {
  width: 100%;
  max-width: 78px;
  height: auto;

  line {
    stroke-width: 2;
    stroke-linecap: round;
    stroke: #33ff4d;
    opacity: 0.75;

    &.static { stroke: #ff3b30; opacity: 1; }
    &.vehicle { stroke: #ff9900; opacity: 1; }
  }

  rect { fill: #f2f2f2; }
}

.steer {
  position: relative;
  width: 100%;
  max-width: 96px;
  height: 7px;
  border-radius: 4px;
  background: rgba(255, 255, 255, 0.14);
}

.steer-fill {
  position: absolute;
  top: 0;
  bottom: 0;
  border-radius: 4px;
  background: #ff7a1a;
  transition: left 0.08s linear, width 0.08s linear;
}

.steer-mid {
  position: absolute;
  top: -2px;
  bottom: -2px;
  left: 50%;
  width: 1px;
  background: rgba(255, 255, 255, 0.7);
}

.pedals {
  display: flex;
  gap: 5px;
  height: 26px;
}

.pedal {
  position: relative;
  width: 9px;
  height: 100%;
  overflow: hidden;
  border-radius: 3px;
  background: rgba(255, 255, 255, 0.14);

  i {
    position: absolute;
    right: 0;
    bottom: 0;
    left: 0;
    transition: height 0.08s linear;
  }

  &.go i { background: #39d98a; }
  &.stop i { background: #ff3b30; }
}
</style>
