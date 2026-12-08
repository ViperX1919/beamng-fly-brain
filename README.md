# BeamNG Fly Brain (LLM Drive)

**A simulated fruit-fly brain drives a car in BeamNG.drive.** 166,700 neurons from the real MaleCNS connectome read distance rays and steer, and a HUD app shows them firing live.

The mod, LLM Drive, gives any program a distance sensor and a steering wheel through the game's built-in MCP server, so you can also plug in your own driver or a local language model. Built for BeamNG.drive 0.39 (no BeamNG.tech licence needed).

> **Built with AI:** Claude, Anthropic's AI model, wrote most of the code and this README. The project's author directed it and tested the driving in game.

## Requirements

- Windows and BeamNG.drive 0.39
- Python 3.11
- For the fly driver: an NVIDIA GPU (developed on an RTX 5060 Ti 16 GB), about 1.2 GB of connectome download, plus several GB for the Python packages

## Quick start

1. [Install the mod](#setup).
2. [Install the fly brain](#installing-the-fly-brain).
3. [Start a driver from inside the game](#starting-a-driver-from-inside-the-game).

## What the mod provides

The mod adds these tools to the MCP server that ships with the game:

| Tool | What it does |
|---|---|
| `llm_sense` | Returns ray distances, road-edge distances and vehicle state as JSON |
| `llm_drive` | Sets steering, throttle and brake in one call, returns the same JSON |
| `llm_config` | Reads or changes ray count, spread, range, height, debug drawing, watchdog |

It also adds an **LLM Drive** page to the pause menu's Mods tab.

## Setup

1. In BeamNG, turn on the MCP server in Options (setting `enableMcp`). The game log shows `MCP listening on http://127.0.0.1:29292/mcp`.
2. Clone this repository and run the installer with your BeamNG user folder (the folder that contains `mods`; the launcher's "Open user folder" shows it):

   ```powershell
   .\install.ps1 -UserFolder "C:\path\to\BeamNG\user\folder\current"
   ```

   It links `mod\` into `mods\unpacked\llm_drive`. Create `mods\unpacked` first if it doesn't exist.
3. Start BeamNG, load a level and spawn a car.

## Installing the fly brain

The brain is a separate project, [FlyDrones](https://github.com/SpikeCalls/FlyDrones) by SpikeCalls. Driving needs the `beamng-ray-driving` branch of [this fork](https://github.com/ViperX1919/FlyDrones). From an empty working folder (these steps have not been tried on a clean machine):

```powershell
git clone -b beamng-ray-driving https://github.com/ViperX1919/FlyDrones.git
python -m venv .venv
.venv\Scripts\pip install torch --index-url https://download.pytorch.org/whl/cu128
.venv\Scripts\pip install "cupy-cuda12x[ctk]" -e ".\FlyDrones[data]"
.venv\Scripts\python -m flydrones download malecns --dir data\malecns_v1
.venv\Scripts\python -m flydrones build-brain --data-dir data\malecns_v1 --min-synapses 3 --out data\malecns_brain.npz
```

Then change the paths, which are set for the author's PC:

- `agent\drivers.json` in this repository: `cwd` (your `FlyDrones` folder), the first entry of `cmd` (your `.venv\Scripts\python.exe`) and `CUPY_CACHE_DIR`.
- `FlyDrones\configs\beamng_rays.yaml`: `brain_view`, which points to `mod\ui\modules\apps\FlyBrain\layout.json` in this repository.

## Starting a driver from inside the game

BeamNG can't launch programs, so a small companion service waits outside the game and starts the driver you pick in game.

1. Start the service and leave it running: `python agent\service.py`. To have it start with Windows instead: `.\install.ps1 -Autostart` (undo with `-RemoveAutostart`).
2. In game, add the **LLM Drive** app to your HUD (Esc > UI Apps > add app, under Vehicle Info), or use the Driver section at the top of the Mods > LLM Drive page.
3. Click **Fly brain**. It takes about 10 seconds to load, then drives. **Pause** makes it let go of the car while staying loaded, so you can drive or reposition it; **Resume** hands the car straight back. **Stop** makes it brake, hand the car back, write its log and unload. **Rays** toggles the ray display.

The HUD app starts the `fly` entry of `agent\drivers.json`. Other entries added there appear as buttons on the Mods > LLM Drive page. Each run's output goes to `runs\service_<driver>_<time>.log`. The LLM driver (`agent\drive.py`) is no longer listed; run it by hand if wanted.

Stop also works on a driver you started by hand in a terminal.

**Which car it drives.** The driver takes the car you are in when you press start and keeps that car if you switch to another (Tab), so you can ride along in a second car or watch from outside. The app shows which car is bound. A driver started by hand binds to the car you are in when it first calls; `llm_sense` / `llm_drive` also accept an explicit vehicle `id`. A few seconds after the driver stops, the binding is dropped and the mod follows your current car again. One driver at a time.

## Watching the brain

A second HUD app, **Fly Brain** (Esc > UI Apps > add app, under Vehicle Info), shows the fly's brain live while it drives:

- About 8,000 of the model's 166,700 neurons, drawn at their real cell-body positions from the MaleCNS data: the brain seen from behind (the fly's left is on your left), with the nerve cord drawn below it. Colours are regions: optic lobes blue, visual projection yellow, central brain purple, output (descending) neurons orange, nerve cord green, motor neurons pink.
- A dot flashes when that neuron fires in the simulation. Labels light up with their group: motion, looming, output neurons, nerve cord; a white ring flares at the giant fibres when the escape reflex fires.
- Pulses run in from each "eye" to its optic lobe as ray data is read, and from the output neurons down the cord as commands are sent.
- Bottom left, **Reads**: the ray fan and speed. Bottom right, **Sends**: steering, throttle and brake.

How it gets there: the fly attaches "which of these neurons fired this tick" (one bit each, about 1.4 KB) to every `llm_drive` call as `viz`; the mod keeps the newest 12 frames; the app polls `extensions.llmdrive.vizState(since)` ten times a second. The neuron layout is `mod\ui\modules\apps\FlyBrain\layout.json`, written by `flydrones export-brain-view --out <that path>` (rerun it if the brain file changes).

The positions are real anatomy; the firing is the simulation's, not a recording of a living fly.

## Driving with a local model

This part is experimental: it has not yet driven in the game. A large model next to BeamNG can overflow the GPU, so pick a small one.

```
ollama pull gemma3:12b
python agent\drive.py --backend ollama --log run1.jsonl
```

| Flag | Default | Meaning |
|---|---|---|
| `--backend` | `lmstudio` | `lmstudio` or `ollama` |
| `--model` | per backend | Model name (`gemma3:12b` on Ollama) |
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

FlyDrones drives on this mod's data instead of screen capture. To run it by hand:

```
cd FlyDrones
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
- The MCP server and its tool loader are new in 0.39 and undocumented. Re-test after game updates (this was built and tested on 0.39.4).

## Known limits

- It leaves the road in sharp corners when the target speed is far above what the corner allows.
- Ramps and drop-offs are invisible to the rays.
- No lanes, traffic rules or route planning.

## Credits

- Brain simulation: [FlyDrones](https://github.com/SpikeCalls/FlyDrones) by SpikeCalls and contributors (MIT).
- Connectome and neuron positions: **MaleCNS v1.0** by HHMI Janelia FlyEM, University of Cambridge, MRC Laboratory of Molecular Biology and Google Research, [CC-BY 4.0](https://male-cns.janelia.org/). `FlyBrain\layout.json` is derived from it.

## Licence

MIT, see [LICENSE](LICENSE).
