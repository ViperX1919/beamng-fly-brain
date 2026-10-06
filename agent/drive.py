"""Let a local model (LM Studio or Ollama) drive the player car in BeamNG.drive through the LLM Drive mod.

Each step: read sensors (llm_sense) -> ask the model for steering/throttle/brake -> apply (llm_drive).
Standard library only. Needs BeamNG running with MCP enabled and the llm_drive mod installed.

    python agent/drive.py                      # step mode, LM Studio, Nemotron Lightning
    python agent/drive.py --step-ms 0          # real time (needs a fast model)
    python agent/drive.py --backend ollama --model gemma3:12b --max-speed 40 --log run1.jsonl
"""
import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.request

SYSTEM_PROMPT = """You are driving a car in a simulator. Each turn you get sensor readings and must answer with the controls to hold until the next turn.

Sensors:
- rays: distances in metres from the front bumper to the nearest obstacle at each angle. Negative angles are to the left, positive to the right, 0 is straight ahead. "clear" means nothing within range. "(vehicle)" marks another car.
- road: metres from the car to the left and right road edge (negative = already past that edge), heading error in degrees (positive = the car points to the right of the road direction, so steer left to correct), and where the road continues: the bearing of a point further along it (positive = to the right). Steering toward that bearing follows the road.
- speed in km/h.

Controls:
- steering: -1 (full left) to 1 (full right). Use small values at speed.
- throttle: 0 to 1.
- brake: 0 to 1. Do not use throttle and brake together. Braking at a standstill just holds the car.
- reverse: true to drive backwards (throttle then accelerates in reverse). Use it only to back away when stopped against an obstacle.

Goals, in order: do not hit anything, stay on the road near its centre, keep moving at or below the target speed. Brake when the rays straight ahead get short for your speed. Answer with JSON only."""

BACKEND_URLS = {"lmstudio": "http://127.0.0.1:1234", "ollama": "http://127.0.0.1:11434"}
DEFAULT_MODELS = {"lmstudio": "nvidia-nemotron-3.5-lightning-30b-a3b", "ollama": "gemma3:12b"}

ACTION_SCHEMA = {
    "type": "object",
    "properties": {
        "reason": {"type": "string"},
        "steering": {"type": "number"},
        "throttle": {"type": "number"},
        "brake": {"type": "number"},
        "reverse": {"type": "boolean"},
    },
    "required": ["reason", "steering", "throttle", "brake", "reverse"],
}


def post_json(url, payload, timeout):
    req = urllib.request.Request(url, json.dumps(payload).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.load(resp)


class Game:
    def __init__(self, url):
        self.url = url
        self.next_id = 0

    def call(self, tool, args=None):
        self.next_id += 1
        reply = post_json(self.url, {"jsonrpc": "2.0", "id": self.next_id, "method": "tools/call",
                                     "params": {"name": tool, "arguments": args or {}}}, timeout=15)
        if "error" in reply:
            raise RuntimeError(f"{tool}: {reply['error'].get('message')}")
        result = reply["result"]
        text = "".join(part.get("text", "") for part in result.get("content", []))
        if result.get("isError"):
            raise RuntimeError(f"{tool}: {text}")
        return text

    def sense(self):
        return json.loads(self.call("llm_sense"))

    def drive(self, steering, throttle, brake, reverse=False, duration=None):
        args = {"steering": steering, "throttle": throttle, "brake": brake, "reverse": reverse}
        if duration:
            args["duration"] = duration
        return json.loads(self.call("llm_drive", args))


def describe(obs, max_speed):
    rays = []
    for ray in obs["rays"]:
        if ray["hit"] == "none":
            rays.append(f"{ray['angle']:+.0f}deg: clear")
        else:
            tag = " (vehicle)" if ray["hit"] == "vehicle" else ""
            rays.append(f"{ray['angle']:+.0f}deg: {ray['dist']:.1f}m{tag}")
    lines = ["rays: " + ", ".join(rays)]

    road = obs["road"]
    if road.get("available"):
        text = (f"road: left edge {road['leftEdge']:.1f}m, right edge {road['rightEdge']:.1f}m, "
                f"heading error {road['headingErrorDeg']:+.0f}deg, "
                f"road continues {road['aheadBearingDeg']:+.0f}deg from straight ahead ({road['aheadDist']:.0f}m on)")
        if not road["onRoad"]:
            text += ", OFF THE ROAD"
        if "speedLimitKmh" in road:
            text += f", speed limit {road['speedLimitKmh']:.0f} km/h"
        if "safeSpeedKmh" in road and road["safeSpeedKmh"] < max_speed:
            text += (f", curve of radius {road['curveRadiusM']:.0f}m in {road['curveAheadM']:.0f}m: "
                     f"be at or below {road['safeSpeedKmh']:.0f} km/h NOW, brake if faster")
        lines.append(text)
    else:
        lines.append("road: no road data here")

    veh = obs["vehicle"]
    speed = f"speed: {veh['speedKmh']:.0f} km/h (target at most {max_speed:.0f})"
    if veh["forwardKmh"] < -1:
        speed += ", rolling backwards"
    lines.append(speed)

    last = obs["control"]
    lines.append(f"current controls: steering {last['steering']:+.2f}, throttle {last['throttle']:.2f}, brake {last['brake']:.2f}")
    return "\n".join(lines)


def ask_model(backend, url, model, prompt):
    messages = [{"role": "system", "content": SYSTEM_PROMPT}, {"role": "user", "content": prompt}]
    if backend == "ollama":
        reply = post_json(url + "/api/chat", {
            "model": model,
            "stream": False,
            "format": ACTION_SCHEMA,
            "options": {"temperature": 0.2},
            "messages": messages,
        }, timeout=300)
        content = reply["message"]["content"]
    else:  # LM Studio (OpenAI-compatible)
        reply = post_json(url + "/v1/chat/completions", {
            "model": model,
            "temperature": 0.2,
            "response_format": {"type": "json_schema",
                                "json_schema": {"name": "action", "strict": True, "schema": ACTION_SCHEMA}},
            "messages": messages,
        }, timeout=300)
        content = reply["choices"][0]["message"]["content"]
    action = json.loads(content)
    clamp = lambda value, low, high: max(low, min(high, float(value)))
    return {
        "reason": str(action.get("reason", "")),
        "steering": clamp(action.get("steering", 0), -1, 1),
        "throttle": clamp(action.get("throttle", 0), 0, 1),
        "brake": clamp(action.get("brake", 0), 0, 1),
        "reverse": action.get("reverse") is True,
    }


def wait_for_step(game, step_s):
    deadline = time.time() + step_s * 4 + 5
    while time.time() < deadline:
        obs = game.sense()
        if obs["stepDone"]:
            return obs
        time.sleep(0.02)
    raise RuntimeError("step did not finish (is the game paused or in a menu?)")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--backend", choices=BACKEND_URLS, default="lmstudio", help="which local server runs the model")
    parser.add_argument("--model", help="model name (default: %s for lmstudio, %s for ollama)"
                        % (DEFAULT_MODELS["lmstudio"], DEFAULT_MODELS["ollama"]))
    parser.add_argument("--llm-url", help="model server URL (default: the backend's standard local port)")
    parser.add_argument("--step-ms", type=int, default=500,
                        help="simulated time per decision; the game is paused while the model thinks. 0 = real time")
    parser.add_argument("--max-speed", type=float, default=50, help="target top speed in km/h")
    parser.add_argument("--steps", type=int, default=0, help="stop after this many decisions (0 = until Ctrl+C)")
    parser.add_argument("--log", help="write every observation and action to this JSONL file")
    parser.add_argument("--mcp-url", default="http://127.0.0.1:29292/mcp")
    args = parser.parse_args()
    model = args.model or DEFAULT_MODELS[args.backend]
    llm_url = args.llm_url or BACKEND_URLS[args.backend]

    game = Game(args.mcp_url)
    step_s = args.step_ms / 1000
    log = None
    if args.log:
        os.makedirs(os.path.dirname(os.path.abspath(args.log)), exist_ok=True)
        log = open(args.log, "a", encoding="utf-8")

    try:
        obs = game.sense()
    except urllib.error.URLError as err:
        sys.exit(f"Cannot reach BeamNG's MCP server at {args.mcp_url} ({err.reason}). "
                 "Start the game, enable MCP in Options, and load a level.")
    except RuntimeError as err:
        sys.exit(f"The game answered but llm_sense failed: {err}. Is the llm_drive mod installed and a car spawned?")

    step = 0
    try:
        while not args.steps or step < args.steps:
            if obs.get("stopRequested"):
                print("Stop requested in game.")
                break
            step += 1
            # the target speed set in the game's LLM Drive menu wins over --max-speed
            prompt = describe(obs, obs.get("settings", {}).get("targetSpeedKmh", args.max_speed))
            started = time.time()
            action = ask_model(args.backend, llm_url, model, prompt)
            think_s = time.time() - started
            print(f"[{step}] {obs['vehicle']['speedKmh']:5.1f} km/h | steer {action['steering']:+.2f} "
                  f"thr {action['throttle']:.2f} brk {action['brake']:.2f}{' REV' if action['reverse'] else ''} "
                  f"| {think_s:.1f}s | {action['reason']}")
            if log:
                log.write(json.dumps({"step": step, "t": time.time(), "thinkSec": round(think_s, 2),
                                      "obs": obs, "prompt": prompt, "action": action}) + "\n")
                log.flush()

            controls = (action["steering"], action["throttle"], action["brake"], action["reverse"])
            if step_s > 0:
                game.drive(*controls, duration=step_s)
                obs = wait_for_step(game, step_s)
            else:
                obs = game.drive(*controls)
    except KeyboardInterrupt:
        print("\nStopping.")
    finally:
        try:
            game.drive(0, 0, 1)
            game.call("resume_physics")
        except Exception as err:  # the game may already be gone
            print(f"Could not stop the car cleanly: {err}")
        if log:
            log.close()


if __name__ == "__main__":
    main()
