#!/usr/bin/env python3
"""SquachWatch-PC -- run SquachWatch on a Windows PC, no ESP32 needed.

This is the same firmware as the device, compiled natively for Windows:

  * squachwatch-pc.exe = firmware src/main.cpp (UI, touch, settings, walkthrough)
    + firmware src/detection.cpp (signature matching, dedupe, MY ALERTS, log,
    TYPE FILTER, raw scan, watch/hunt, SquachMesh receive).
  * radio_helper.exe = a small .NET helper that reads the PC's real Bluetooth
    LE advertisements (WinRT) and Wi-Fi scan results (WLAN / WinRT).

The Python process glues the two together and serves a local browser UI on
127.0.0.1. Stdlib only.

Run:  python squachwatch_pc.py [--port 8420] [--no-browser] [--no-build]
"""

import argparse
import collections
import http.server
import json
import os
import re
import shutil
import socketserver
import subprocess
import sys
import threading
import time
import urllib.parse
import webbrowser

HERE = os.path.dirname(os.path.abspath(__file__))
SIM_DIR = os.path.dirname(HERE)
SQUACHWATCH = os.path.dirname(SIM_DIR)
EXE = ".exe" if os.name == "nt" else ""

BINARY = os.path.join(SIM_DIR, "squachwatch-pc" + EXE)
HELPER_DIR = os.path.join(HERE, "radio_helper")
HELPER_EXE = os.path.join(HELPER_DIR, "publish", "radio_helper.exe")

PORT = int(os.environ.get("SQUACHWATCH_PORT", "8420"))
CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)

FALLBACK_TYPES = [
    (1, "FLOCK"), (2, "AXON"), (3, "META"), (4, "SKIMMER"), (5, "RAVEN"),
    (6, "AIRTAG"), (7, "DRONE"), (8, "ALPR"), (9, "CAMERA"),
    (10, "SAMSUNG_TAG"), (11, "GOOGLE_TAG"), (12, "TILE"), (13, "RING"),
    (14, "DEAUTH"),
]


def detection_types():
    try:
        path = os.path.join(SQUACHWATCH, "include", "state.h")
        with open(path, encoding="utf-8", errors="replace") as f:
            src = f.read()
        block = re.search(r"enum class DetectionType\s*:[^{]*\{(.*?)\}", src, re.S).group(1)
        found = [[int(v), n] for n, v in re.findall(r"(\w+)\s*=\s*(\d+)", block)
                 if n not in ("UNKNOWN", "COUNT")]
        if found:
            return sorted(found)
    except Exception:
        pass
    return [list(t) for t in FALLBACK_TYPES]


TYPES = detection_types()

# ------------------------------------------------------------------ storage

def data_dir():
    env = os.environ.get("SQUACHWATCH_PC_DATA")
    if env:
        return env
    lad = os.environ.get("LOCALAPPDATA")
    if lad:
        return os.path.join(lad, "SquachWatch-PC")
    return os.path.join(HERE, "pc-data")


DATA_DIR = data_dir()
NVS_DIR = os.environ.get("SQUACHSIM_NVS") or os.path.join(DATA_DIR, "nvs")
LOG_DIR = os.environ.get("SQUACHSIM_SD") or os.path.join(DATA_DIR, "logs")


# ------------------------------------------------------------------ building

def _run_build(cmd, cwd, timeout=900):
    try:
        out = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    except FileNotFoundError:
        return False, f"{cmd[0]} was not found. Install it and try again."
    except Exception as e:
        return False, str(e)
    log = (out.stdout or "") + (out.stderr or "")
    return out.returncode == 0, log


def ensure_helper():
    if not os.path.isdir(HELPER_DIR):
        return False, "radio_helper source folder is missing."
    newest_src = 0.0
    for root, _dirs, files in os.walk(HELPER_DIR):
        if os.sep + "bin" in root or os.sep + "obj" in root:
            continue
        for name in files:
            if name.endswith((".cs", ".csproj")):
                newest_src = max(newest_src, os.path.getmtime(os.path.join(root, name)))
    if os.path.exists(HELPER_EXE) and os.path.getmtime(HELPER_EXE) >= newest_src:
        return True, ""
    dotnet = shutil.which("dotnet")
    if not dotnet:
        if os.path.exists(HELPER_EXE):
            return True, ""
        return False, "The radio helper is not built and dotnet (.NET 8 SDK) was not found."
    # Self-contained single file: the app then runs without a .NET install.
    ok, log = _run_build(
        [dotnet, "publish", "-c", "Release", "-r", "win-x64", "--self-contained", "true",
         "-p:PublishSingleFile=true", "-p:IncludeNativeLibrariesForSelfExtract=true",
         "-o", "publish", "--nologo", "-v", "q"],
        HELPER_DIR, timeout=300)
    if not ok:
        return False, "radio_helper build failed:\n" + log[-2500:]
    return True, ""


def ensure_built():
    """Build the native firmware harness and the radio helper when needed."""
    if not os.path.exists(BINARY):
        make = shutil.which("make") or shutil.which("mingw32-make")
        if not make:
            return False, "make was not found. Install MinGW/MSYS make and g++."
        ok, log = _run_build([make, "-j4", "pc"], SIM_DIR, timeout=900)
        if not ok:
            return False, "C++ build failed:\n" + log[-3000:]
    ok, msg = ensure_helper()
    if not ok:
        # The UI still runs with demo input if the helper could not be built.
        print("[pc] " + msg, file=sys.stderr)
    return True, ""


# ------------------------------------------------------------ radio hub

class RadioHub:
    """Owns radio_helper.exe and turns its observations into engine commands.

    Every observation is queued instead of written straight to the C++ stdin:
    the HTTP step loop is the only writer of frame protocol and the queue
    guarantees the C++ command stream stays in order. Wi-Fi beacons are paced
    (six per loop() step) so the engine's 8-entry Wi-Fi queue never floods;
    BLE adverts go straight into the real NimBLE callback path.
    """

    WIFI_PER_STEP = 6
    BLE_PER_STEP = 40

    def __init__(self):
        self.lock = threading.RLock()
        self.proc = None
        self.generation = 0
        self.listening = True
        self.ble_q = collections.deque(maxlen=800)
        self.wifi_q = collections.deque(maxlen=400)
        self.latest_aps = []
        self.counts = {"ble": 0, "sweeps": 0, "aps": 0, "ble_at": 0.0, "sweep_at": 0.0}
        self.scan_dirty = False
        self.events = collections.deque(maxlen=12)
        self.helper_err = collections.deque(maxlen=10)
        self.helper_ok = True
        self._scan_request = threading.Event()

    # ---- lifecycle
    def start(self):
        with self.lock:
            self.stop_locked()
            self.generation += 1
            gen = self.generation
            self.state = {"wifi": "starting", "ble": "starting",
                          "wifi_error": "", "ble_error": "", "adapter": ""}
            self.scan_dirty = bool(self.latest_aps)
            self.helper_ok = os.path.exists(HELPER_EXE)
            if not self.helper_ok:
                msg = "Radio helper is not built. Run the app once with .NET 8 SDK or use Demo trigger."
                self.state.update(wifi="error", ble="error", wifi_error=msg, ble_error=msg)
                self._event(msg)
                return
            try:
                self.proc = subprocess.Popen(
                    [HELPER_EXE], cwd=HELPER_DIR,
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE, creationflags=CREATE_NO_WINDOW)
            except Exception as e:
                msg = "Could not start radio helper: " + str(e)
                self.state.update(wifi="error", ble="error", wifi_error=msg, ble_error=msg)
                self._event(msg)
                return
            threading.Thread(target=self._drain_stdout, args=(self.proc, gen),
                             daemon=True).start()
            threading.Thread(target=self._drain_stderr, args=(self.proc, gen),
                             daemon=True).start()

    def stop_locked(self):
        p = self.proc
        self.proc = None
        if not p:
            return
        try:
            p.stdin.write(b"quit\n")
            p.stdin.flush()
        except Exception:
            pass
        try:
            p.wait(timeout=1.5)
        except Exception:
            try:
                p.kill()
            except Exception:
                pass

    def stop(self):
        with self.lock:
            self.stop_locked()

    def restart(self):
        self._event("Restarting radio helper...")
        self.start()

    def _send(self, text):
        with self.lock:
            if self.proc and self.proc.poll() is None:
                try:
                    self.proc.stdin.write((text + "\n").encode())
                    self.proc.stdin.flush()
                    return True
                except Exception:
                    pass
        return False

    def set_listening(self, on):
        with self.lock:
            self.listening = bool(on)
            if not self.listening:
                self.ble_q.clear()
                self.wifi_q.clear()
        if self.proc and self.proc.poll() is None:
            self._send("ble on" if on else "ble off")
            self._send("wifi on" if on else "wifi off")
            self._event("Radio listening " + ("resumed" if on else "paused"))

    def rescan(self):
        self._scan_request.set()
        self._send("wifi")

    def request_scan(self):
        self._scan_request.set()
        with self.lock:
            self.scan_dirty = True   # resend the raw-scan table at the next step
        self._send("wifi")

    def _event(self, msg):
        stamp = time.strftime("%H:%M:%S")
        self.events.appendleft(f"{stamp}  {msg}")

    # ---- helper output
    def _drain_stderr(self, proc, gen):
        for raw in iter(proc.stderr.readline, b""):
            if gen != self.generation:
                return
            line = raw.decode("utf-8", "replace").rstrip("\r\n")
            if line:
                self.helper_err.appendleft(line)
                if not line.startswith("[radio_helper"):
                    line = "[radio_helper] " + line
                print(line, file=sys.stderr)

    def _drain_stdout(self, proc, gen):
        for raw in iter(proc.stdout.readline, b""):
            if gen != self.generation:
                return
            line = raw.decode("utf-8", "replace").strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except Exception:
                continue
            self.on_helper_message(msg)
        # Helper exited on its own.
        with self.lock:
            if gen != self.generation:
                return
            self._event("Radio helper exited; press Retry radios to restart.")
            for k in ("wifi", "ble"):
                if self.state.get(k) == "ok":
                    self.state[k] = "error"
                    self.state[k + "_error"] = "Radio helper stopped. Press Retry radios."

    def on_helper_message(self, msg):
        """Process one JSON object from radio_helper (also used by tests)."""
        t = msg.get("t")
        with self.lock:
            if t == "status":
                changed = []
                for k in ("wifi", "ble"):
                    if k not in msg:
                        continue
                    val = msg.get(k)
                    err = msg.get("error", "") if val == "error" else ""
                    if self.state.get(k) != val or (val == "error" and self.state.get(k + "_error") != err):
                        changed.append((k, val, err))
                    self.state[k] = val
                    self.state[k + "_error"] = err
                if "adapter" in msg:
                    self.state["adapter"] = msg.get("adapter") or ""
                for k, val, err in changed:
                    name = "Wi-Fi" if k == "wifi" else "Bluetooth LE"
                    if val == "ok":
                        extra = ""
                        if k == "wifi" and self.state.get("adapter"):
                            extra = " adapter " + self.state["adapter"][:8]
                        self._event(f"{name} ready{extra}")
                    elif val == "error":
                        self._event(f"{name}: {err}")
                    elif val == "off":
                        self._event(f"{name} paused")
                return

            if not self.listening:
                return

            if t == "ble":
                addr = str(msg.get("addr", "")).lower()
                data = str(msg.get("data", "")).lower()
                if not re.fullmatch(r"[0-9a-f]{12}", addr) or not re.fullmatch(r"(?:[0-9a-f]{2}){2,62}", data):
                    return
                try:
                    at = 1 if int(msg.get("at", 0)) else 0
                    adv = int(msg.get("adv", 0))
                    rssi = max(-127, min(20, int(msg.get("rssi", -127))))
                except Exception:
                    return
                if adv < 0 or adv > 7:
                    adv = 0
                self.ble_q.append(f"B {addr} {at} {rssi} {adv} {data[:124]}")
                self.counts["ble"] += 1
                self.counts["ble_at"] = time.time()
                return

            if t == "wifi":
                nets = msg.get("net")
                if not isinstance(nets, list):
                    return
                clean = []
                seen = set()
                for n in nets:
                    if not isinstance(n, dict):
                        continue
                    bssid = re.sub(r"[^0-9a-f]", "", str(n.get("bssid", "")).lower())
                    if not re.fullmatch(r"[0-9a-f]{12}", bssid) or bssid in seen:
                        continue
                    seen.add(bssid)
                    try:
                        rssi = max(-127, min(20, int(n.get("rssi", -127))))
                        ch = int(n.get("ch", 0))
                    except Exception:
                        continue
                    if ch < 1 or ch > 196:
                        ch = 1
                    ssid = str(n.get("ssid", ""))
                    ssid_hex = ssid.encode("utf-8", "replace")[:32].hex()
                    enc = 1 if n.get("enc") else 0
                    clean.append({"bssid": bssid, "ssid": ssid, "rssi": rssi,
                                  "ch": ch, "enc": enc, "ssid_hex": ssid_hex})
                # Keep the strongest copy of each BSSID for raw scan.
                clean.sort(key=lambda a: a["rssi"], reverse=True)
                self.latest_aps = clean[:64]
                self.scan_dirty = True
                self.counts["sweeps"] += 1
                self.counts["aps"] = len(self.latest_aps)
                self.counts["sweep_at"] = time.time()
                for ap in self.latest_aps:
                    if ap["ssid_hex"]:
                        self.wifi_q.append(f"W {ap['bssid']} {ap['rssi']} {ap['ch']} {ap['enc']} {ap['ssid_hex']}")
                    else:
                        self.wifi_q.append(f"W {ap['bssid']} {ap['rssi']} {ap['ch']} {ap['enc']}")
                if clean:
                    self._event(f"Wi-Fi sweep: {len(self.latest_aps)} AP(s)")
                else:
                    self._event("Wi-Fi sweep: no APs reported")
                return

    # ---- commands for the C++ engine
    def _raw_scan_locked(self):
        out = ["C"]
        for ap in self.latest_aps[:48]:
            if ap["ssid_hex"]:
                out.append(f"L {ap['bssid']} {ap['rssi']} {ap['ch']} {ap['enc']} {ap['ssid_hex']}")
            else:
                out.append(f"L {ap['bssid']} {ap['rssi']} {ap['ch']} {ap['enc']} 00")
        return out

    def take_for_step(self):
        """Radio commands to send before one loop() iteration.

        BLE adverts are direct callbacks and Wi-Fi beacons are paced at six
        per step so the engine's 8-entry Wi-Fi queue never overflows. The raw
        scan AP table is kept in sync on every sweep (C + L commands, which
        do not touch the sniffing queue), so opening RAW SCAN always shows
        the latest real WLAN scan instead of waiting for a new sweep.
        """
        out = []
        with self.lock:
            if self.scan_dirty:
                out += self._raw_scan_locked()
                self.scan_dirty = False
            for _ in range(self.BLE_PER_STEP):
                if not self.ble_q:
                    break
                out.append(self.ble_q.popleft())
            for _ in range(self.WIFI_PER_STEP):
                if not self.wifi_q:
                    break
                out.append(self.wifi_q.popleft())
        return out

    def snapshot(self):
        with self.lock:
            running = bool(self.proc and self.proc.poll() is None)
            return {
                "listening": self.listening,
                "helper_running": running,
                "wifi": self.state["wifi"],
                "wifi_error": self.state["wifi_error"],
                "ble": self.state["ble"],
                "ble_error": self.state["ble_error"],
                "adapter": self.state["adapter"],
                "counts": dict(self.counts),
                "queued": len(self.ble_q) + len(self.wifi_q),
                "events": list(self.events)[:8],
                "helper_err": list(self.helper_err)[:2],
                "logs_dir": LOG_DIR,
                "nvs_dir": NVS_DIR,
            }


HUB = RadioHub()


# ------------------------------------------------------------------- live

class LiveDevice:
    """The persistent squachwatch-pc process (real firmware setup()/loop())."""

    def __init__(self):
        self.lock = threading.RLock()
        self.proc = None
        self.log = collections.deque(maxlen=700)
        self.log_seq = 0
        self.generation = 0
        self.state = "?"
        self.scan_requested = False

    def start(self, wipe=False):
        with self.lock:
            self.stop_locked()
            if wipe:
                shutil.rmtree(NVS_DIR, ignore_errors=True)
            os.makedirs(NVS_DIR, exist_ok=True)
            os.makedirs(LOG_DIR, exist_ok=True)
            self.log.clear()
            self.log_seq = 0
            self.scan_requested = False
            self.state = "?"
            self.generation += 1
            gen = self.generation
            env = dict(os.environ, SQUACHSIM_NVS=NVS_DIR, SQUACHSIM_SD=LOG_DIR)
            self.proc = subprocess.Popen(
                [BINARY], cwd=SIM_DIR, env=env,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, creationflags=CREATE_NO_WINDOW)
            threading.Thread(target=self._drain, args=(self.proc, gen),
                             daemon=True).start()

    def stop_locked(self):
        if not self.proc:
            return
        try:
            self.proc.stdin.write(b"Q\n")
            self.proc.stdin.flush()
            self.proc.wait(timeout=2)
        except Exception:
            try:
                self.proc.kill()
            except Exception:
                pass
        self.proc = None

    def stop(self):
        with self.lock:
            self.stop_locked()

    def _drain(self, proc, gen):
        for raw in iter(proc.stderr.readline, b""):
            if gen != self.generation:
                return
            line = raw.decode("utf-8", "replace").rstrip("\r\n")
            self.log.append(line)
            self.log_seq += 1
            if line.strip() == "[pc] WIFI_SCAN_REQUEST":
                self.scan_requested = True
                HUB.request_scan()

    def tail(self, since):
        first = self.log_seq - len(self.log)
        start = max(0, since - first)
        return list(self.log)[start:], self.log_seq

    def _readexact(self, n):
        buf = bytearray()
        while len(buf) < n:
            chunk = self.proc.stdout.read(n - len(buf))
            if not chunk:
                raise RuntimeError("squachwatch-pc exited: " + " | ".join(list(self.log)[-3:]))
            buf += chunk
        return bytes(buf)

    def detcatalog(self):
        with self.lock:
            if not self.proc or self.proc.poll() is not None:
                self.start()
            self.proc.stdin.write(b"Y\n")
            self.proc.stdin.flush()
            line = self.proc.stdout.readline().decode("utf-8", "replace")
            if not line.startswith("DETS "):
                raise RuntimeError(f"bad detection catalog reply {line!r}")
            return line[5:].strip()

    def exchange(self, cmds):
        steps = sum(1 for c in cmds if c[:1] == "S")
        if steps == 0:
            raise ValueError("no step command")
        with self.lock:
            if not self.proc or self.proc.poll() is not None:
                self.start()
            self.proc.stdin.write("".join(c + "\n" for c in cmds).encode())
            self.proc.stdin.flush()
            result = None
            for _ in range(steps):
                header = self.proc.stdout.readline()
                if not header:
                    raise RuntimeError("squachwatch-pc exited: " + " | ".join(list(self.log)[-3:]))
                parts = header.decode("ascii", "replace").rstrip("\r\n").split()
                if len(parts) < 5 or parts[0] != "FRM":
                    raise RuntimeError(f"bad frame header {header!r}")
                w, h, nbytes = int(parts[1]), int(parts[2]), int(parts[3])
                self.state = parts[4]
                result = (w, h, self.state, self._readexact(nbytes))
            return result


DEVICE = LiveDevice()


def rebuild():
    DEVICE.stop()
    make = shutil.which("make") or shutil.which("mingw32-make")
    if not make:
        return False, "make was not found in PATH"
    ok, log = _run_build([make, "-j4", "pc"], SIM_DIR, timeout=900)
    if not ok:
        return False, log[-4000:]
    ok2, log2 = ensure_helper()
    if not ok2:
        return False, log2[-4000:]
    DEVICE.start()
    return True, log[-2000:]


def live_step(params):
    """Translate /live/step into C++ commands, including queued radio input."""
    cmds = []
    with DEVICE.lock:
        if DEVICE.scan_requested:
            DEVICE.scan_requested = False
            HUB.request_scan()
        cmds += HUB.take_for_step()

        trig = params.get("trig", [""])[0]
        if trig != "":
            rssi = params.get("rssi", [""])[0]
            cmds.append("T %s %s" % (int(trig), int(rssi) if rssi else 0))

        ev = params.get("ev", [""])[0]
        if ev in ("down", "move"):
            x = int(params.get("x", ["0"])[0])
            y = int(params.get("y", ["0"])[0])
            cmds += ["%s %d %d" % ("D" if ev == "down" else "M", x, y), "S 1"]
        elif ev == "up":
            cmds += ["U", "S 1"]
        n = max(1, min(240, int(params.get("n", ["1"])[0])))
        cmds.append("S %d" % n)
        return DEVICE.exchange(cmds)


def open_settings(which):
    if os.name != "nt":
        return False
    targets = {
        "location": "ms-settings:privacy-location",
        "bluetooth": "ms-settings:bluetooth",
        "logs": LOG_DIR,
    }
    target = targets.get(which)
    if not target:
        return False
    try:
        os.startfile(target)   # opens the Settings page or Explorer on request
        return True
    except Exception:
        return False


# ---------------------------------------------------------------------- page

PAGE = r"""<!doctype html>
<meta charset="utf-8">
<title>SquachWatch PC</title>
<style>
  :root { color-scheme: dark; }
  body { margin:0; background:#08040d; color:#e8e8ff;
         font-family:'Consolas','Cascadia Mono',monospace; }
  header { padding:12px 18px; border-bottom:1px solid #b400ff44;
           display:flex; align-items:baseline; gap:14px; flex-wrap:wrap; }
  h1 { margin:0; font-size:1.15rem; letter-spacing:.14em; color:#00fff5; font-weight:600; }
  .sub { font-size:.82rem; color:#8a7aa8; }
  .tabs { margin-left:auto; display:flex; gap:6px; }
  .tabs button { padding:6px 14px; font-size:.74rem; letter-spacing:.1em; }
  .tabs button:not(.on) { background:transparent; border:1px solid #b400ff66; color:#a98fd0; }
  main { display:flex; gap:18px; padding:16px; flex-wrap:wrap; align-items:flex-start; }
  .stage { background:#000; border:1px solid #b400ff55; border-radius:8px;
           padding:12px; display:flex; flex-direction:column; align-items:center; gap:9px; }
  canvas { image-rendering:pixelated; border:1px solid #ffffff18; display:block; }
  canvas.live { cursor:crosshair; }
  .panel { display:flex; flex-direction:column; gap:11px; min-width:300px; flex:1; }
  .card { border:1px solid #b400ff44; border-radius:8px; padding:11px 12px;
          background:#0f0618; display:flex; flex-direction:column; gap:8px; }
  .card h2 { margin:0; font-size:.8rem; letter-spacing:.13em; color:#00fff5;
             font-weight:600; text-transform:uppercase; }
  label { display:flex; flex-direction:column; gap:4px;
          font-size:.7rem; letter-spacing:.08em; color:#8fd; text-transform:uppercase; }
  select, input[type=number], input[type=text] { background:#150022; color:#fff;
          border:1px solid #b400ff66; border-radius:5px; padding:6px 8px; font:inherit; }
  .row { display:flex; gap:8px; align-items:center; flex-wrap:wrap; }
  button { background:linear-gradient(90deg,#b400ff,#ff71ce); color:#fff; border:0;
           border-radius:6px; padding:7px 12px; font:inherit; cursor:pointer; letter-spacing:.05em; font-size:.78rem; }
  button.ghost { background:transparent; border:1px solid #00fff566; color:#00fff5; }
  button.small { padding:4px 9px; font-size:.7rem; }
  button:disabled { opacity:.4; cursor:default; }
  .check { flex-direction:row; align-items:center; gap:7px; text-transform:none; font-size:.78rem; }
  #status, #liveStatus { font-size:.72rem; color:#8a7aa8; min-height:1.1em; }
  #status.err, #liveStatus.err { color:#ff5f8f; }
  .zoom { font-size:.7rem; color:#8a7aa8; }
  .state { font-size:.86rem; letter-spacing:.12em; color:#8a7aa8; }
  .state b { color:#00fff5; }
  .rad { display:flex; align-items:flex-start; gap:8px; font-size:.83rem; line-height:1.45; }
  .dot { width:9px; height:9px; border-radius:50%; margin-top:4px; flex:none; background:#665; }
  .dot.ok { background:#2dff8a; box-shadow:0 0 6px #2dff8a; }
  .dot.err { background:#ff4f7b; box-shadow:0 0 6px #ff4f7b; }
  .dot.wait { background:#ffc84a; }
  .rad b { color:#dfe; font-weight:600; }
  .rad .detail { color:#9485ad; font-size:.76rem; display:block; }
  .rad.muted { opacity:.55; }
  .stats { font-size:.7rem; color:#8a7aa8; }
  #radioEvents { font-size:.74rem; line-height:1.5; color:#a99ac2; min-height:2.8em;
                 max-height:92px; overflow:auto; border-top:1px dashed #b400ff33; padding-top:6px; white-space:pre-wrap; }
  #serial { height:210px; overflow:auto; background:#08000d;
            border:1px solid #b400ff33; border-radius:6px; padding:8px;
            font-size:.76rem; line-height:1.45; color:#7fd9a0; white-space:pre-wrap; }
  .hint { font-size:.76rem; color:#74638f; line-height:1.55; margin:0; }
  .hide { display:none; }
  details summary { cursor:pointer; color:#00fff5; font-size:.74rem; letter-spacing:.08em; text-transform:uppercase; }
  .helpbox { max-width:860px; margin:0 auto; padding:8px 18px 30px; font-size:.8rem; line-height:1.65; color:#c9bfe0; }
  .helpbox h2 { color:#00fff5; font-size:.95rem; letter-spacing:.08em; margin-top:22px; }
  .helpbox code { color:#ffd37a; }
  .helpbox li { margin-bottom:5px; }
  .pill { display:inline-block; padding:1px 7px; border:1px solid #b400ff66; border-radius:10px; font-size:.65rem; color:#b9a8d8; }
</style>

<header>
  <h1>SQUACHWATCH PC</h1>
  <span class="sub">the firmware's screen, controls and detection engine &mdash; running on your PC's radios</span>
  <span class="tabs">
    <button id="tabLive" class="on">Live</button>
    <button id="tabHelp">Read me</button>
  </span>
</header>

<!-- ============================= LIVE ============================= -->
<main id="liveView">
  <div class="stage">
    <canvas id="liveScreen" class="live" width="320" height="240"></canvas>
    <div class="state">state <b id="stateOut">--</b></div>
    <div class="row">
      <button id="liveRunBtn">Pause</button>
      <button id="rebuildBtn" class="ghost">Rebuild</button>
      <button id="rebootBtn" class="ghost">Reboot</button>
      <button id="wipeBtn" class="ghost">Factory reset</button>
      <span class="zoom">zoom
        <select id="liveZoom">
          <option value="1">1x</option>
          <option value="2" selected>2x</option>
          <option value="3">3x</option>
        </select>
      </span>
    </div>
    <div id="liveStatus">&nbsp;</div>
  </div>

  <div class="panel">
    <div class="card">
      <h2>PC Radios &mdash; live input</h2>
      <div class="rad" id="rowWifi">
        <span class="dot wait" id="dotWifi"></span>
        <span><b>Wi-Fi</b><span class="detail" id="txtWifi">starting...</span></span>
      </div>
      <div class="rad" id="rowBle">
        <span class="dot wait" id="dotBle"></span>
        <span><b>Bluetooth LE</b><span class="detail" id="txtBle">starting...</span></span>
      </div>
      <div class="stats" id="radioStats">sweeps 0 &middot; APs 0 &middot; BLE adverts 0 &middot; queued 0</div>
      <div class="row">
        <button id="listenBtn">Pause listening</button>
        <button id="rescanBtn" class="ghost small">Rescan Wi-Fi</button>
        <button id="retryRadioBtn" class="ghost small">Retry radios</button>
      </div>
      <div class="row">
        <button class="ghost small" onclick="post('/radio/open?page=location')">Location settings</button>
        <button class="ghost small" onclick="post('/radio/open?page=bluetooth')">Bluetooth settings</button>
        <button class="ghost small" onclick="post('/radio/open?page=logs')">Logs folder</button>
      </div>
      <div id="radioEvents"></div>
    </div>

    <details class="card" id="demoCard">
      <summary>Demo trigger (synthetic, for testing)</summary>
      <p class="hint">Posts a fake detection directly into the firmware engine. It tests the alert screens,
      counters and log without using a radio. Real PC radios are used automatically when available.</p>
      <div class="row">
        <select id="detType" style="flex:1"></select>
        <input type="number" id="detRssi" placeholder="RSSI" style="width:78px"
               min="-110" max="-20" step="1">
        <button id="trigBtn">Trigger</button>
      </div>
    </details>

    <div class="card">
      <label>Firmware serial monitor</label>
      <div id="serial"></div>
      <p class="hint">
        Click the screen to tap it. Press, drag and release go through the firmware's own touch
        mapping, so long-presses and drag-scroll work as on the ESP32. Settings persist across
        Reboot. Factory reset wipes settings and brings back the colour check and walkthrough.
        Log rows are written to the PC logs folder as CSV.
      </p>
    </div>
  </div>
</main>

<!-- ============================ HELP ============================== -->
<div id="helpView" class="helpbox hide">
  <h2>What this is</h2>
  <p>This is the SquachWatch-CYD firmware compiled for Windows. The screen, touch handling,
  settings, first-boot walkthrough, detection matching, deduplication, alert list, TYPE FILTER,
  CSV logging, raw scan, watch and hunt run the real firmware code. No ESP32 is needed.</p>

  <h2>What comes from your PC's radios</h2>
  <ul>
    <li><b>Bluetooth LE</b> &mdash; real advertisements from Windows Bluetooth LE scanning.
    Windows delivers an advertisement and its scan response separately; the helper pairs them by
    address and merges their AD payloads, as an ESP32 active scan does, before the firmware's
    matcher sees them. AirTags, Tile, Samsung/Google tags, skimmers, cameras, meshtastic and
    other BLE signatures use the device's full advertisement path.</li>
    <li><b>Wi-Fi</b> &mdash; real AP scan results (BSSID, SSID, RSSI, channel, security) are
    turned into 802.11 beacon frames and fed into the firmware's real Wi-Fi parser. OUI matching,
    Flock/Axon/ALPR/camera detection, SSID rules, evil-twin tracking, MY ALERTS, logging, raw scan
    and watch/hunt work from these scans.</li>
  </ul>

  <h2>What cannot work with a normal Windows Wi-Fi adapter</h2>
  <p>Windows WLAN scanning returns access points, not raw 802.11 frames or vendor information
  elements. These parts of the firmware need a monitor-mode radio and are not fed on a PC:</p>
  <ul>
    <li>Deauthentication-flood detection (DEAUTH)</li>
    <li>Pwnagotchi detection</li>
    <li>Wi-Fi Remote ID / drone frames that are only visible in raw 802.11 frames</li>
  </ul>
  <p>BLE receives raw advertisement bytes, so BLE Remote ID and BLE signatures are unaffected.
  SquachMesh runs in receive-only mode: the PC can see and decode mesh adverts, but does not
  transmit mesh messages. LoRa and GPS hardware features need hardware that a PC lacks; the
  firmware handles their absence as it does on a board without those modules.</p>

  <h2>Windows requirements</h2>
  <ul>
    <li><b>Wi-Fi:</b> Windows Location services must be on (Settings &rarr; Privacy &amp; security
    &rarr; Location). Without it Windows blocks Wi-Fi scans for desktop apps.</li>
    <li><b>Bluetooth LE:</b> Bluetooth must be turned on in Windows Settings and the Bluetooth
    service must be running. If the service is disabled, BLE reports an error.</li>
  </ul>
  <p>The PC Radios card shows the real state. When a permission or service is off, use its
  settings button, fix it in Windows, then press <b>Retry radios</b>. The firmware UI and demo
  trigger still work while radios are unavailable.</p>

  <h2>Logs and settings</h2>
  <p>Settings live in <code>SquachWatch-PC\nvs</code> under your local app data folder. Daily CSV
  logs live in <code>SquachWatch-PC\logs</code>; use <b>Logs folder</b> to open them. Reboot keeps
  settings; Factory reset clears them.</p>
</div>

<script>
const $ = id => document.getElementById(id);

function toImage(ctx, w, h, buf, off) {
  const img = ctx.createImageData(w, h);
  const px = w * h;
  for (let i = 0; i < px; i++) {
    img.data[i*4]   = buf[off + i*3];
    img.data[i*4+1] = buf[off + i*3+1];
    img.data[i*4+2] = buf[off + i*3+2];
    img.data[i*4+3] = 255;
  }
  return img;
}

async function post(url) {
  try { await fetch(url, {method: 'POST'}); } catch (e) {}
  pollRadio();
}

/* ------------------------------ live ------------------------------ */
const lc = $('liveScreen'), lctx = lc.getContext('2d');
let liveRunning = true, liveBusy = false, liveSince = 0;
let pending = [], mouseDown = false;

function liveZoom() {
  const z = +$('liveZoom').value;
  lc.style.width = (lc.width * z) + 'px';
  lc.style.height = (lc.height * z) + 'px';
}
function canvasXY(e) {
  const r = lc.getBoundingClientRect();
  return {
    x: Math.max(0, Math.min(lc.width - 1,  Math.floor((e.clientX - r.left) * lc.width  / r.width))),
    y: Math.max(0, Math.min(lc.height - 1, Math.floor((e.clientY - r.top)  * lc.height / r.height)))
  };
}
lc.addEventListener('mousedown', e => {
  e.preventDefault();
  mouseDown = true;
  const p = canvasXY(e);
  pending.push({ev: 'down', x: p.x, y: p.y});
});
lc.addEventListener('mousemove', e => {
  if (!mouseDown) return;
  const p = canvasXY(e);
  const last = pending[pending.length - 1];
  if (last && last.ev === 'move') { last.x = p.x; last.y = p.y; return; }
  pending.push({ev: 'move', x: p.x, y: p.y});
});
window.addEventListener('mouseup', () => {
  if (!mouseDown) return;
  mouseDown = false;
  pending.push({ev: 'up'});
});

async function liveTick() {
  if (liveBusy || (!liveRunning && !pending.length)) return;
  liveBusy = true;
  try {
    const q = new URLSearchParams({n: '1'});
    const ev = pending.shift();
    if (ev && ev.trig !== undefined) {
      q.set('trig', ev.trig);
      if (ev.rssi) q.set('rssi', ev.rssi);
    } else if (ev) {
      q.set('ev', ev.ev);
      if (ev.x !== undefined) { q.set('x', ev.x); q.set('y', ev.y); }
    }
    const res = await fetch('/live/step?' + q);
    if (!res.ok) throw new Error((await res.text()) || res.statusText);
    const w = +res.headers.get('X-Width'), h = +res.headers.get('X-Height');
    const buf = new Uint8Array(await res.arrayBuffer());
    if (lc.width !== w || lc.height !== h) { lc.width = w; lc.height = h; liveZoom(); }
    lctx.putImageData(toImage(lctx, w, h, buf, 0), 0, 0);
    $('stateOut').textContent = res.headers.get('X-State') || '?';
    $('liveStatus').className = '';
    $('liveStatus').textContent = w + 'x' + h;
  } catch (e) {
    $('liveStatus').className = 'err';
    $('liveStatus').textContent = 'error: ' + e.message;
    liveRunning = false;
    $('liveRunBtn').textContent = 'Play';
  } finally {
    liveBusy = false;
  }
}

async function pollSerial() {
  try {
    const res = await fetch('/live/log?since=' + liveSince);
    if (!res.ok) return;
    const data = await res.json();
    liveSince = data.seq;
    if (data.lines.length) {
      const el = $('serial');
      const atBottom = el.scrollTop + el.clientHeight >= el.scrollHeight - 24;
      el.textContent += data.lines.join('\n') + '\n';
      if (atBottom) el.scrollTop = el.scrollHeight;
    }
  } catch (e) {}
}

function setRadioRow(dot, text, state, detail) {
  const d = $(dot);
  d.className = 'dot ' + (state === 'ok' ? 'ok' : state === 'error' ? 'err' : 'wait');
  $(text).textContent = detail || '...';
  $(dot).parentElement.classList.toggle('muted', state === 'off');
}
let radioSnap = null, lastQueued = -1;

async function pollRadio() {
  try {
    const res = await fetch('/live/radio');
    if (!res.ok) return;
    const r = await res.json();
    radioSnap = r;
    const c = r.counts;
    const listen = r.listening;
    const wifiBase = r.wifi === 'ok' ? 'Live via Windows WLAN scanning'
                    : r.wifi === 'off' ? 'Paused'
                    : r.wifi === 'starting' ? 'Starting...'
                    : (r.wifi_error || 'Unavailable');
    const bleBase = r.ble === 'ok' ? 'Live via Windows Bluetooth LE'
                    : r.ble === 'off' ? 'Paused'
                    : r.ble === 'starting' ? 'Starting...'
                    : (r.ble_error || 'Unavailable');
    const wifiDetail = !listen ? 'Listening paused' :
      r.wifi === 'ok' ? `${wifiBase} - ${c.aps} AP(s) from ${c.sweeps} sweep(s)` : wifiBase;
    const bleDetail = !listen ? 'Listening paused' :
      r.ble === 'ok' ? `${bleBase} - ${c.ble} advert(s) received` : bleBase;
    setRadioRow('dotWifi', 'txtWifi', listen ? r.wifi : 'off', wifiDetail);
    setRadioRow('dotBle', 'txtBle', listen ? r.ble : 'off', bleDetail);
    $('radioStats').textContent =
      `sweeps ${c.sweeps} - APs ${c.aps} - BLE adverts ${c.ble} - queued ${r.queued}`;
    $('listenBtn').textContent = listen ? 'Pause listening' : 'Resume listening';
    $('radioEvents').textContent = (r.events || []).join('\n');
    if (r.queued !== lastQueued) lastQueued = r.queued;
  } catch (e) {}
}

async function liveReset(wipe) {
  pending = []; mouseDown = false;
  $('serial').textContent = '';
  liveSince = 0;
  try {
    await fetch('/live/reset?wipe=' + (wipe ? 1 : 0), {method: 'POST'});
  } catch (e) {}
  liveRunning = true;
  $('liveRunBtn').textContent = 'Pause';
}

setInterval(liveTick, 33);
setInterval(pollSerial, 400);
setInterval(pollRadio, 800);
pollRadio();

$('liveRunBtn').onclick = () => {
  liveRunning = !liveRunning;
  $('liveRunBtn').textContent = liveRunning ? 'Pause' : 'Play';
};
$('rebuildBtn').onclick = async () => {
  const btn = $('rebuildBtn');
  const wasRunning = liveRunning;
  liveRunning = false;
  btn.disabled = true;
  btn.textContent = 'Building...';
  $('liveStatus').className = '';
  $('liveStatus').textContent = 'rebuilding from source...';
  try {
    const res = await fetch('/rebuild', {method: 'POST'});
    const data = await res.json();
    if (data.ok) {
      pending = []; mouseDown = false;
      $('serial').textContent = '';
      liveSince = 0;
      $('liveStatus').textContent = 'rebuilt';
      liveRunning = true;
      $('liveRunBtn').textContent = 'Pause';
    } else {
      $('serial').textContent = data.log || '(no output)';
      $('liveStatus').className = 'err';
      $('liveStatus').textContent = 'build failed - device left stopped';
    }
  } catch (e) {
    $('liveStatus').className = 'err';
    $('liveStatus').textContent = 'rebuild error: ' + e.message;
    liveRunning = wasRunning;
  } finally {
    btn.disabled = false;
    btn.textContent = 'Rebuild';
  }
};
$('rebootBtn').onclick = () => liveReset(false);
$('wipeBtn').onclick = () => liveReset(true);
$('liveZoom').onchange = liveZoom;
$('listenBtn').onclick = () => post('/radio/listen?on=' + (radioSnap && radioSnap.listening ? '0' : '1'));
$('rescanBtn').onclick = () => post('/radio/rescan');
$('retryRadioBtn').onclick = () => post('/radio/retry');
$('trigBtn').onclick = () => pending.push({trig: $('detType').value, rssi: $('detRssi').value});

(async () => {
  try {
    const groups = {};
    for (const [i, type, label] of await (await fetch('/live/detcat')).json()) {
      if (!groups[type]) {
        groups[type] = document.createElement('optgroup');
        groups[type].label = type;
        $('detType').add(groups[type]);
      }
      groups[type].appendChild(new Option(label, i));
      if (label === 'Apple AirTag') $('detType').value = i;
    }
  } catch (e) { console.error('detection list', e); }
})();
liveZoom();

/* ------------------------------ tabs ------------------------------ */
function showTab(which) {
  for (const [id, name] of [['liveView','live'], ['helpView','help']]) {
    $(id).classList.toggle('hide', name !== which);
    $('tab' + name[0].toUpperCase() + name.slice(1)).classList.toggle('on', name === which);
  }
}
$('tabLive').onclick = () => showTab('live');
$('tabHelp').onclick = () => showTab('help');
</script>
"""


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send(self, code, ctype, body, extra=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _json(self, obj, code=200):
        self._send(code, "application/json; charset=utf-8", json.dumps(obj).encode())

    def _fail(self, e):
        self._send(500, "text/plain; charset=utf-8", str(e).encode())

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(parsed.query)
        try:
            if parsed.path == "/rebuild":
                ok, log = rebuild()
                return self._json({"ok": ok, "log": log})
            if parsed.path == "/live/reset":
                DEVICE.start(wipe=q.get("wipe", ["0"])[0] == "1")
                return self._send(200, "text/plain; charset=utf-8", b"ok")
            if parsed.path == "/radio/listen":
                HUB.set_listening(q.get("on", ["1"])[0] != "0")
                return self._json(HUB.snapshot())
            if parsed.path == "/radio/rescan":
                HUB.rescan()
                return self._json(HUB.snapshot())
            if parsed.path == "/radio/retry":
                HUB.restart()
                return self._json(HUB.snapshot())
            if parsed.path == "/radio/open":
                opened = open_settings(q.get("page", [""])[0])
                return self._json({"ok": opened})
        except Exception as e:
            return self._fail(e)
        self.send_error(404)

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        params = urllib.parse.parse_qs(parsed.query)
        try:
            if parsed.path == "/":
                return self._send(200, "text/html; charset=utf-8", PAGE.encode())
            if parsed.path == "/live/step":
                w, h, state, raw = live_step(params)
                return self._send(200, "application/octet-stream", raw,
                                  [("X-Width", str(w)), ("X-Height", str(h)),
                                   ("X-State", state)])
            if parsed.path == "/live/detcat":
                return self._send(200, "application/json", DEVICE.detcatalog().encode())
            if parsed.path == "/live/log":
                since = int(params.get("since", ["0"])[0])
                lines, seq = DEVICE.tail(since)
                return self._json({"lines": lines, "seq": seq})
            if parsed.path == "/live/radio":
                return self._json(HUB.snapshot())
        except Exception as e:
            return self._fail(e)
        self.send_error(404)


class Server(socketserver.ThreadingTCPServer):
    # On Windows SO_REUSEADDR lets two copies bind the same port; disallow it
    # so a second launch fails cleanly instead of running a duplicate engine.
    allow_reuse_address = os.name != "nt"
    daemon_threads = True


def main():
    global PORT
    ap = argparse.ArgumentParser(description="SquachWatch on a Windows PC")
    ap.add_argument("--port", type=int, default=PORT)
    ap.add_argument("--no-browser", action="store_true")
    ap.add_argument("--no-build", action="store_true")
    args = ap.parse_args()
    PORT = args.port

    if not args.no_build:
        ok, msg = ensure_built()
        if not ok:
            print(msg, file=sys.stderr)
            return 1
    if not os.path.exists(BINARY):
        print(f"{BINARY} not found. Build it with: cd {SIM_DIR} && make pc",
              file=sys.stderr)
        return 1

    # Bind first: if another copy already owns the port, fail before starting
    # any child processes that would be left behind.
    try:
        server = Server(("127.0.0.1", PORT), Handler)
    except OSError as e:
        print(f"Cannot listen on 127.0.0.1:{PORT} ({e}). Is SquachWatch PC already running? "
              f"Use --port to pick another port.", file=sys.stderr)
        return 1
    try:
        DEVICE.start()
        HUB.start()
        url = f"http://127.0.0.1:{PORT}/"
        print(f"SquachWatch PC on {url}  (Ctrl+C to stop)")
        if not args.no_browser:
            threading.Timer(0.7, lambda: webbrowser.open(url)).start()
        server.serve_forever()
    except KeyboardInterrupt:
        print()
    finally:
        DEVICE.stop()
        HUB.stop()
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
