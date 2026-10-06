# LLM Drive

A BeamNG.drive mod that gives a language model a distance sensor and a steering wheel, plus a small Python loop that lets a local Ollama model drive. Built for BeamNG.drive 0.39 (no BeamNG.tech licence needed).

The mod adds three tools to the MCP server that ships with the game:

| Tool | What it does |
|---|---|
| `llm_sense` | Returns ray distances, road-edge distances and vehicle state as JSON |
| `llm_drive` | Sets steering, throttle and brake in one call, returns the same JSON |
| `llm_config` | Reads or changes ray count, spread, range, height, debug drawing, watchdog |

It also adds an **LLM Drive** page to the pause menu's Mods tab.

## Setup

1. In BeamNG, turn on the MCP server in Options (setting `enableMcp`). The game log shows `MCP listening on http://127.0.0.1:29292/mcp`.
2. Run `.\install.ps1`. It links `mod\` into `E:\Appdata\current\mods\unpacked\llm_drive` (pass `-UserFolder` if your user folder is elsewhere).
3. Start BeamNG, load a level and spawn a car.

## Starting a driver from inside the game

BeamNG can't launch programs, so a small companion service waits outside the game and starts the driver you pick in game.

1. Start the service and leave it running: `python agent\service.py`. To have it start with Windows instead: `.\install.ps1 -Autostart` (undo with `-RemoveAutostart`).
2. In game, add the **LLM Drive** app to your HUD (Esc > UI Apps > add app, under Vehicle Info), or use the Driver section at the top of the Mods > LLM Drive page.
3. Click **Fly brain** or **LLM**. The fly takes about 10 seconds to load. **Stop** makes the driver brake, hand the car back and write its log. **Rays** toggles the ray display.

The drivers and their commands are listed in `agent\drivers.json`; add your own there and it shows up as a button. Each run's output goes to `runs\service_<driver>_<time>.log`.

Stop also works on a driver you started by hand in a terminal.

**Which car it drives.** The driver takes the car you are in when you press start and keeps that car if you switch to another (Tab), so you can ride along in a second car or watch from outside. The app shows which car is bound. A driver started by hand binds to the car you are in when it first calls; `llm_sense` / `llm_drive` also accept an explicit vehicle `id`. A few seconds after the driver stops, the binding is dropped and the mod follows your current car again. One driver at a time.

## Driving with a local model

```
ollama pull gemma3:12b
python agent\drive.py --log run1.jsonl
```

| Flag | Default | Meaning |
|---|---|---|
| `--model` | `gemma3:12b` | Ollama model |
| `--step-ms` | `500` | Simulated time per decision. The game is paused while the model thinks. `0` = real time |
| `--max-speed` | `50` | Target top speed in km/h, given to the model |
| `--steps` | `0` | Stop after this many decisions (`0` = until Ctrl+C) |
| `--log` | off | JSONL file with every observation, prompt and action |

Ctrl+C brakes the car and resumes physics. If the script is killed while the game is paused, unpause with `J`.

## Sensor output

```json
{
  "rays": [{"angle": -90, "dist": 4.21, "hit": "static"}, {"angle": 0, "dist": 100, "hit": "none"}],
  "rayRange": 100,
  "road": {"available": true, "leftEdge": 2.1, "rightEdge": 4.9, "width": 7, "headingErrorDeg": -3.5, "onRoad": true, "speedLimitKmh": 60},
  "vehicle": {"speedKmh": 42.1, "forwardKmh": 42.0, "lateralKmh": 0.3, "damage": 0, "rpm": 2100, "gear": "D"},
  "control": {"steering": 0, "throttle": 0.4, "brake": 0, "parkingbrake": 0, "reverse": false},
  "settings": {"targetSpeedKmh": 60, "aggression": 0.3, "steerStrength": 1},
  "stepDone": true,
  "physicsRunning": true
}
```

- **rays**: cast from the front bumper in the car's own plane. Negative angles are left, positive right, 0 straight ahead. `hit` is `static` (world or terrain), `vehicle` (another car's bounding box) or `none` (`dist` then equals `rayRange`).
- **road**: from the AI road network. `leftEdge` / `rightEdge` are metres to each edge and go negative once past it. `headingErrorDeg` is positive when the car points right of the road direction. `aheadBearingDeg` is the bearing of the road's centre line `lookahead` metres further on (positive = to the right): steering toward it follows the road. `bendDeg` is how much the road turns before that point, and `bendFarDeg` the same 2.5 times further on. `safeSpeedKmh` is the fastest the car can be going right now and still brake in time for every curve on the route ahead (measured from the curves' actual radii; how much cornering and braking it assumes rises with the Aggression setting); `curveAheadM` and `curveRadiusM` describe the curve that sets it. The cap is timed for brake-then-turn: the car is to be at corner speed by the bend's turn-in point (`turnInM` ahead, 0 once inside the bend), not at its tightest point, and then holds a steady speed through it. With Road edges drawn, the tight point is marked in red and the turn-in with an orange post. In a hairpin the aim point is pulled in to a fraction of the corner's radius so the car does not drive straight across it. At junctions the path takes the straightest way on; once chosen, that way is kept from call to call so the aim point doesn't flicker between branches. A driver can pass `lookahead` (metres) to `llm_sense` / `llm_drive` to use its own distance, e.g. longer at speed, without changing the saved setting.
- **vehicle**: `rpm`, `gear` and the `*Actual` inputs come from the vehicle and lag by about a tenth of a second.

## Control

`llm_drive` takes `steering` (-1 left .. 1 right), `throttle` and `brake` (0..1), optional `parkingbrake`. Inputs left out are set to 0. If no call arrives for `watchdogSec` (default 3 s) the mod releases the throttle and brakes.

Braking only ever stops the car. With the arcade gearbox a held brake backs the car up once it has stopped, so below walking pace the mod sends a brake request as parking brake instead. To drive backwards pass `reverse: true`: throttle then accelerates in reverse and brake stops the car (arcade gearbox only).

An all-zero `llm_drive` call hands the car back to the player and disarms the watchdog.

Pass `duration` (seconds) for step mode: physics runs for that long, then pauses. Poll `llm_sense` until `stepDone` is true.

## Settings page and visuals

Pause menu > **Mods** > **LLM Drive**. The page has a live radar of the ray fan with speed, road-edge and control readouts, plus every setting below. Changes apply immediately and are saved to `settings/llmdrive.json` in the user folder.

| Setting | Default | Meaning |
|---|---|---|
| Draw rays (`debugDraw`) | off | Draw each ray in the world: green = clear, red = world hit, orange = vehicle |
| Distance labels (`drawLabels`) | on | Distance text at each hit point (needs Draw rays) |
| Road edges (`drawRoad`) | on | Blue outline of the road segment the edge distances use (needs Draw rays) |
| Ray count (`rayCount`) | 9 | Rays in the fan |
| Spread (`fovDeg`) | 180 | Total angle, centred straight ahead; 360 = full ring |
| Range (`range`) | 100 | Ray length in metres |
| Height (`height`) | 0.5 | Ray origin above the bottom of the vehicle |
| Hit terrain (`includeTerrain`) | on | Rays stop at terrain as well as objects |
| Ignore drivable ground (`ignoreGround`) | on | A ray that only grazes the surface the car is on counts as clear |
| Target speed (`targetSpeedKmh`) | 60 | Driving style: cruising speed on a straight road. The slider goes to 120; the custom box next to it (and on the HUD app) takes anything from 5 to 400 |
| Aggression (`aggression`) | 0.3 | Driving style: 0 slows well before bends; 1 hardly lifts for them, brakes late and uses full throttle |
| Road influence (`roadInfluence`) | 1 | Driving style: how strongly the road's direction pulls the driver. Raise it if it runs wide on fast open bends; 0 ignores the road |
| Steering strength (`steerStrength`) | 1 | Driving style: multiplier on the driver's steering |
| Racing line (`racingLine`) | 1 | How freely the aim point may cut across curves: 1 = no limit (takes lines, can run off the inside at speed), 0 = keeps the car near the middle |
| Lookahead distance (`lookahead`) | 10 | The aim point behind `aheadBearingDeg` sits this many metres along the road (yellow marker with Road edges on) ... |
| Lookahead time (`lookaheadTime`) | 1.2 | ... plus this many seconds of travel at the current speed |
| Brake when commands stop (`brakeWhenIdle`) | on | Watchdog brakes and holds the car; off = it only lets go of the controls, so you can drive |
| Watchdog (`watchdogSec`) | 3 | Seconds without a drive command before the watchdog acts; 0 = off |

The same keys work through the `llm_config` tool.

The three driving-style values are sent to the running driver in every snapshot (`settings`), so moving a slider changes how it drives straight away. The HUD app has the target speed and aggression sliders too. They override the driver's own config file (`target_speed_kmh`, `bend_slow`, `max_throttle` in the fly's `beamng_rays.yaml`; `--max-speed` for `drive.py`). Aggression 0.3 reproduces the config-file values.

## Driving with a fruit-fly brain

The FlyDrones project (`D:\Code\FruitFlyLLM\FlyDrones`) can drive on this mod's data instead of screen capture:

```
cd D:\Code\FruitFlyLLM\FlyDrones
..\.venv\Scripts\python -m flydrones drive --config configs/beamng_rays.yaml --seconds 90 --log ../runs/run.csv
```

Ray distances, speed and `road.aheadBearingDeg` are turned into the motion and looming signals a fly's eyes would produce (`src/flydrones/senses/rays.py`); the 166,700-neuron brain model does the steering, read out from about 490 groups of its descending neurons (`readout_rays.json`). Tuning and the reasons behind it are in `configs/beamng_rays.yaml`. The default targets 60 km/h.

After changing anything under `rays:` or `brain:` in that config, refit the read-out (offline, about 5 minutes, no game needed):

```
..\.venv\Scripts\python -m flydrones calibrate-rays --config configs/beamng_rays.yaml --out readout_rays.json
```

## Notes

- Don't reload Lua (Ctrl+L or the MCP `reload_lua` tool) while the game is paused or the map is open. The game can then come back stuck in slow motion; `simTimeAuthority.setInstant(1)` in the console fixes it.

- Rays cost a slow engine raycast each. 9 rays per call is fine; hundreds per frame with debug drawing on will cost frame rate.
- The MCP server and its tool loader are new in 0.39 and undocumented. Re-test after game updates (0.40 is expected on 19 Oct 2026).
