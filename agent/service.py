"""Companion service for the LLM Drive mod: starts and stops drivers when asked from inside the game.

BeamNG cannot launch programs, so this small process waits outside the game. The in-game LLM Drive
app sets which driver it wants; this service polls the mod (the `llm_driver` MCP tool), starts that
driver's command from drivers.json, and reports the driver's last output line back for the app to show.
Stopping is cooperative: the mod tells the driver to stop in its next sensor snapshot, and this
service only kills it if it has not exited after a grace period.

    python agent/service.py            # leave it running; it idles until the game asks for a driver

Standard library only.
"""
import argparse
import json
import os
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
STOP_GRACE_S = 12  # a driver brakes to a stop and writes its log before exiting


def call_mod(url, args):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                       "params": {"name": "llm_driver", "arguments": args}}).encode()
    req = urllib.request.Request(url, body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=3) as resp:
        reply = json.load(resp)
    result = reply.get("result") or {}
    text = "".join(part.get("text", "") for part in result.get("content", []))
    if "error" in reply or result.get("isError"):
        raise RuntimeError(text or str(reply.get("error")))
    return json.loads(text)


class Driver:
    """One running driver process, with its output captured to a log file and its last line kept."""

    def __init__(self, name, spec, log_dir):
        self.name = name
        stamp = time.strftime("%Y%m%d_%H%M%S")
        cmd = [part.replace("{time}", stamp) for part in spec["cmd"]]
        os.makedirs(log_dir, exist_ok=True)
        self.log_path = os.path.join(log_dir, f"service_{name}_{stamp}.log")
        self.last_line = "starting"
        self.stop_asked_at = None
        flags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
        self.proc = subprocess.Popen(cmd, cwd=spec.get("cwd") or None, env={**os.environ, **spec.get("env", {})},
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
                                     creationflags=flags)
        threading.Thread(target=self._pump, daemon=True).start()

    def _pump(self):
        with open(self.log_path, "w", encoding="utf-8") as log:
            for line in self.proc.stdout:
                log.write(line)
                log.flush()
                if line.strip():
                    self.last_line = line.strip()[:160]

    @property
    def running(self):
        return self.proc.poll() is None

    def stop_if_overdue(self):
        if self.stop_asked_at is None:
            self.stop_asked_at = time.monotonic()
        elif self.running and time.monotonic() - self.stop_asked_at > STOP_GRACE_S:
            self.proc.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--mcp-url", default="http://127.0.0.1:29292/mcp")
    parser.add_argument("--drivers", default=os.path.join(HERE, "drivers.json"), help="driver commands")
    parser.add_argument("--log-dir", default=os.path.join(os.path.dirname(HERE), "runs"))
    args = parser.parse_args()

    with open(args.drivers, encoding="utf-8") as f:
        specs = json.load(f)
    labels = {name: spec.get("label", name) for name, spec in specs.items()}
    print(f"LLM Drive service: {', '.join(labels.values())}. Waiting for the game at {args.mcp_url}")

    driver = None
    ended = None      # name of a driver whose exit the mod has not been told about yet
    message = ""
    connected = False
    while True:
        if driver and not driver.running:
            code = driver.proc.returncode
            message = f"{labels[driver.name]} stopped" if code == 0 else f"{labels[driver.name]} exited with code {code}: {driver.last_line}"
            print(message, f"(log: {driver.log_path})")
            ended, driver = driver.name, None

        state = "idle"
        if driver:
            state = "stopping" if driver.stop_asked_at else "running"
            message = driver.last_line
        try:
            report = {"state": state, "message": message, "drivers": labels}
            if ended:
                report["ended"] = ended
            want = call_mod(args.mcp_url, report).get("want")
            ended = None
            if not connected:
                print("connected to the game")
                connected = True
        except (urllib.error.URLError, OSError, RuntimeError, ValueError):
            if connected:
                print("lost the game (closed, loading, or the mod is not installed); waiting")
                connected = False
            if driver:  # the game is gone: nothing left to drive
                driver.stop_if_overdue()
            time.sleep(2.0)
            continue

        if driver and want != driver.name:
            driver.stop_if_overdue()  # the mod is already telling it to stop; kill only if it lingers
        elif not driver and want:
            if want not in specs:
                message = f"unknown driver '{want}' (see drivers.json)"
                ended = want
            else:
                try:
                    driver = Driver(want, specs[want], args.log_dir)
                    print(f"started {labels[want]} (log: {driver.log_path})")
                except OSError as err:
                    message = f"could not start {labels[want]}: {err}"
                    print(message)
                    ended = want
        time.sleep(0.5)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
