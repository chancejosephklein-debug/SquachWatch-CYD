#!/usr/bin/env python3
"""Squatcher v20 Wi-Fi sensor for a laptop.

iPhone apps cannot list nearby Wi-Fi networks (Apple TN3111). This script runs
on a laptop joined to the same Wi-Fi, scans with the laptop's own Wi-Fi
adapter, and answers GET /networks with a small JSON list. Squatcher on the
iPhone polls that URL every 15 seconds while it is in front and shows the
networks with the firmware's name rules attached.

It never connects to anything and never sends the list anywhere except to the
caller on your own network.

Run:
    python tools/wifi_sensor.py                 # serve on 0.0.0.0:8787
    python tools/wifi_sensor.py --port 8787
    python tools/wifi_sensor.py --once          # one scan, print JSON, exit
    python tools/wifi_sensor.py --selftest      # check the parsers only
    python tools/wifi_sensor.py --source windows|macos|linux|auto

Then on the iPhone: Settings > Nearby Wi-Fi > laptop sensor, enter
    http://<laptop-ip>:8787
and tap Save, then Test now.

Platform notes:
  Windows  netsh wlan show networks mode=bssid. No admin needed. Windows 11
           may ask for Location access for Wi-Fi scanning (Settings >
           Privacy & security > Location).
  macOS    Uses the legacy airport tool. macOS 15 removed it; on macOS 15 or
           later run this script on Windows or Linux instead.
  Linux    nmcli (NetworkManager). Wi-Fi scanning may need the adapter not be
           blocked by rfkill; no root is usually needed for listing.

The laptop's adapter must scan while it is associated; most adapters do this
on request, some only on the channel they are joined to. A missing network
means the adapter did not report it, not that it is absent.

RSSI is approximate: Windows and Linux report a quality percentage, which is
mapped to dBm with dBm = quality / 2 - 100. That mapping is a rule of thumb,
not a measurement.
"""

import argparse
import json
import locale
import platform
import re
import socket
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

VERSION = "1.0"
CACHE_SECONDS = 3.0
DEFAULT_PORT = 8787

_lock = threading.Lock()
_cache = {"at": 0.0, "payload": None}


# ---------------------------------------------------------------------------
# Shared helpers


def quality_to_dbm(quality: int) -> int:
    """Rule of thumb used for Windows and Linux quality percentages."""
    quality = max(0, min(100, int(quality)))
    return int(round(quality / 2.0 - 100.0))


def ip_band_from_channel(channel: int) -> str:
    """Band guess from a channel number when the tool does not report a band."""
    if channel <= 0:
        return ""
    if channel <= 14:
        return "2.4 GHz"
    if channel < 180:
        return "5 GHz"
    return "6 GHz"


def band_from_freq(mhz: float) -> str:
    if mhz <= 0:
        return ""
    if mhz < 3000:
        return "2.4 GHz"
    if mhz < 5925:
        return "5 GHz"
    return "6 GHz"


def clean_bssid(raw: str) -> str:
    value = raw.strip().replace("\\:", ":").replace("-", ":").lower()
    value = re.sub(r"[^0-9a-f:]", "", value)
    return value


def network(ssid: str, bssid: str, rssi: int, channel: int, band: str, security: str, vendor: str = "") -> dict:
    return {
        "ssid": ssid.strip(),
        "bssid": bssid,
        "rssi": int(rssi),
        "channel": int(channel),
        "band": band,
        "security": security.strip(),
        "vendor": vendor,
    }


def payload(interface: str, networks: list, source: str) -> dict:
    return {
        "sensor": socket.gethostname(),
        "interface": interface,
        "scanned_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "source": source,
        "tool_version": VERSION,
        "networks": sorted(networks, key=lambda n: n["rssi"], reverse=True),
    }


# ---------------------------------------------------------------------------
# Windows: netsh wlan show networks mode=bssid


def parse_netsh(text: str) -> list:
    """Parse `netsh wlan show networks mode=bssid` output (English)."""
    out = []
    ssid = None
    security = ""
    current = None
    pending_auth = ""

    def flush():
        nonlocal current
        if current is not None and ssid is not None:
            out.append(network(
                ssid,
                current["bssid"],
                current["rssi"],
                current["channel"],
                current["band"],
                current["security"],
            ))
        current = None

    for raw in text.splitlines():
        line = raw.rstrip()
        m = re.match(r"^\s*SSID\s+\d+\s*:\s*(.*)$", line)
        if m:
            flush()
            ssid = m.group(1).strip()
            security = ""
            pending_auth = ""
            continue
        m = re.match(r"^\s*Authentication\s*:\s*(.*)$", line)
        if m and current is None:
            pending_auth = m.group(1).strip()
            security = pending_auth
            continue
        m = re.match(r"^\s*BSSID\s+\d+\s*:\s*([0-9A-Fa-f:\-]+)\s*$", line)
        if m:
            flush()
            current = {
                "bssid": clean_bssid(m.group(1)),
                "rssi": -100,
                "channel": 0,
                "band": "",
                "security": security,
            }
            continue
        if current is None:
            continue
        m = re.match(r"^\s*Signal\s*:\s*(\d+)\s*%", line)
        if m:
            current["rssi"] = quality_to_dbm(int(m.group(1)))
            continue
        m = re.match(r"^\s*Channel\s*:\s*(\d+)", line)
        if m:
            current["channel"] = int(m.group(1))
            continue
        m = re.match(r"^\s*Band\s*(?:\d+\s*)?:\s*(.*)$", line)
        if m:
            band_text = m.group(1).strip()
            if "2.4" in band_text:
                current["band"] = "2.4 GHz"
            elif "5" in band_text:
                current["band"] = "5 GHz"
            elif "6" in band_text:
                current["band"] = "6 GHz"
            continue
    flush()
    for n in out:
        if not n["band"]:
            n["band"] = ip_band_from_channel(n["channel"])
    return out


def scan_windows():
    proc = subprocess.run(
        ["netsh", "wlan", "show", "networks", "mode=bssid"],
        capture_output=True,
        timeout=20,
    )
    enc = locale.getpreferredencoding(False) or "utf-8"
    text = proc.stdout.decode(enc, errors="replace")
    err = proc.stderr.decode(enc, errors="replace").strip()
    if "Access is denied" in text or "Access is denied" in err:
        raise RuntimeError("Windows denied Wi-Fi access. Turn on Location services (Settings > Privacy & security > Location) and try again.")
    if proc.returncode != 0 or not text.strip():
        raise RuntimeError("netsh failed: " + ((err or text.strip() or "no output")[:200]))
    try:
        iface_proc = subprocess.run(
            ["netsh", "wlan", "show", "interfaces"],
            capture_output=True,
            timeout=10,
        )
        iface_text = iface_proc.stdout.decode(enc, errors="replace")
        m = re.search(r"^\s*Name\s*:\s*(.+)$", iface_text, re.MULTILINE)
        interface = m.group(1).strip() if m else "Wi-Fi"
    except Exception:
        interface = "Wi-Fi"
    return interface, parse_netsh(text)


# ---------------------------------------------------------------------------
# macOS: legacy airport -s


AIRPORT_PATHS = [
    "/System/Library/PrivateFrameworks/Apple80211.framework/Versions/Current/Resources/airport",
    "/System/Library/PrivateFrameworks/Apple80211.framework/Versions/A/Resources/airport",
]


def parse_airport(text: str) -> list:
    """Parse `airport -s` output.

    Columns: SSID BSSID RSSI CHANNEL HT CC SECURITY (the SSID may hold spaces,
    so parse from the right: security is the tail, BSSID is a MAC token, RSSI
    is a negative integer, channel is a number optionally followed by ,N).
    """
    out = []
    mac = re.compile(r"\b([0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5})\b")
    for raw in text.splitlines()[1:]:
        line = raw.rstrip()
        m = mac.search(line)
        if not m:
            continue
        ssid = line[: m.start()].strip()
        rest = line[m.end():].strip()
        parts = rest.split(None, 1)
        if len(parts) < 2:
            continue
        try:
            rssi = int(parts[0])
        except ValueError:
            continue
        tail = parts[1]
        cm = re.match(r"^(\d+)(?:,[+\-]?\d+)?\s+(.*)$", tail)
        if not cm:
            continue
        channel = int(cm.group(1))
        after = cm.group(2)
        tokens = after.split()
        # Drop the HT token (Y/N), keep the country code and then the security.
        if tokens and tokens[0] in ("Y", "N"):
            tokens = tokens[1:]
        security = ""
        if len(tokens) >= 2:
            security = " ".join(tokens[1:]).strip()
        elif len(tokens) == 1:
            security = tokens[0]
        out.append(network(ssid, clean_bssid(m.group(1)), rssi, channel, ip_band_from_channel(channel), security))
    return out


def scan_macos():
    tool = next((p for p in AIRPORT_PATHS if __import__("os").path.exists(p)), None)
    if tool is None:
        raise RuntimeError("airport tool not found. macOS 15 removed it; run this script on Windows or Linux.")
    proc = subprocess.run([tool, "-s"], capture_output=True, timeout=20)
    text = proc.stdout.decode("utf-8", errors="replace")
    if proc.returncode != 0 and not text.strip():
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError("airport failed: " + (err or "no output"))
    return "en0", parse_airport(text)


# ---------------------------------------------------------------------------
# Linux: nmcli


def parse_nmcli(text: str) -> list:
    """Parse `nmcli -t -f SSID,BSSID,CHAN,FREQ,SIGNAL,SECURITY dev wifi list`."""
    out = []
    for raw in text.splitlines():
        line = raw.rstrip("\n")
        if not line:
            continue
        fields = split_nmcli_terse(line)
        if len(fields) < 6:
            continue
        ssid = fields[0]
        bssid = clean_bssid(fields[1])
        try:
            channel = int(fields[2])
        except ValueError:
            channel = 0
        freq = 0.0
        try:
            freq = float(re.sub(r"[^0-9.]", "", fields[3]) or "0")
        except ValueError:
            freq = 0.0
        try:
            quality = int(re.sub(r"[^0-9]", "", fields[4]) or "0")
        except ValueError:
            quality = 0
        security = fields[5].strip()
        if security == "--":
            security = ""
        band = band_from_freq(freq) or ip_band_from_channel(channel)
        out.append(network(ssid, bssid, quality_to_dbm(quality), channel, band, security))
    return out


def split_nmcli_terse(line: str) -> list:
    """Split an nmcli terse line on unescaped colons, then unescape."""
    fields = []
    buf = []
    i = 0
    while i < len(line):
        ch = line[i]
        if ch == "\\" and i + 1 < len(line):
            buf.append(line[i + 1])
            i += 2
            continue
        if ch == ":":
            fields.append("".join(buf))
            buf = []
            i += 1
            continue
        buf.append(ch)
        i += 1
    fields.append("".join(buf))
    return fields


def scan_linux():
    proc = subprocess.run(
        ["nmcli", "-t", "-f", "SSID,BSSID,CHAN,FREQ,SIGNAL,SECURITY", "dev", "wifi", "list", "--rescan", "yes"],
        capture_output=True,
        timeout=25,
    )
    text = proc.stdout.decode("utf-8", errors="replace")
    if proc.returncode != 0 and not text.strip():
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError("nmcli failed: " + (err or "no output"))
    try:
        dev = subprocess.run(
            ["nmcli", "-t", "-f", "DEVICE,TYPE,STATE", "device"],
            capture_output=True,
            timeout=10,
        )
        iface = "wlan0"
        for row in dev.stdout.decode("utf-8", errors="replace").splitlines():
            parts = row.split(":")
            if len(parts) >= 3 and parts[1] == "wifi":
                iface = parts[0]
                break
    except Exception:
        iface = "wlan0"
    return iface, parse_nmcli(text)


# ---------------------------------------------------------------------------
# Scan dispatch


def detect_source() -> str:
    system = platform.system().lower()
    if system == "windows":
        return "windows"
    if system == "darwin":
        return "macos"
    return "linux"


def scan(source: str = "auto") -> dict:
    src = detect_source() if source in ("", "auto") else source
    try:
        if src == "windows":
            iface, nets = scan_windows()
        elif src == "macos":
            iface, nets = scan_macos()
        elif src == "linux":
            iface, nets = scan_linux()
        else:
            raise RuntimeError("unknown source: " + src)
    except FileNotFoundError:
        raise RuntimeError("The scan tool for %s was not found on this laptop." % src)
    except subprocess.TimeoutExpired:
        raise RuntimeError("The Wi-Fi scan took too long. Try again.")
    result = payload(iface, nets, src)
    # Never fail the whole answer because the adapter returned no rows; the
    # iPhone shows the empty list and the status line says 0 networks.
    return result


# ---------------------------------------------------------------------------
# HTTP server


class Handler(BaseHTTPRequestHandler):
    server_version = "SquatcherWifiSensor/" + VERSION
    source = "auto"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (time.strftime("%H:%M:%S"), fmt % args))

    def send_json(self, code: int, obj: dict):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlparse(self.path).path.rstrip("/") or "/"
        if path == "/networks":
            with _lock:
                now = time.time()
                cached = _cache["payload"]
                if cached is not None and now - _cache["at"] < CACHE_SECONDS:
                    self.send_json(200, cached)
                    return
                try:
                    result = scan(self.source)
                except Exception as exc:
                    self.send_json(503, {"error": str(exc), "networks": []})
                    return
                _cache["at"] = now
                _cache["payload"] = result
                self.send_json(200, result)
            return
        if path == "/":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            text = (
                "Squatcher Wi-Fi sensor %s\n"
                "GET /networks returns the latest scan as JSON.\n"
                "Sensor: %s\n"
            ) % (VERSION, socket.gethostname())
            self.wfile.write(text.encode("utf-8"))
            return
        self.send_json(404, {"error": "not found"})

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.end_headers()


def local_ips() -> list:
    ips = []
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            # No packet is sent for a UDP connect; it only picks the interface.
            s.connect(("192.0.2.1", 9))
            ips.append(s.getsockname()[0])
        finally:
            s.close()
    except Exception:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    return ips


# ---------------------------------------------------------------------------
# Self-test (parsers only, no network calls)


def selftest() -> int:
    netsh_sample = """
Interface name : Wi-Fi
There are 3 networks currently visible.

SSID 1 : CoffeeShop Guest
    Network type            : Infrastructure
    Authentication          : Open
    Encryption              : None
    BSSID 1                 : aa:bb:cc:11:22:33
         Signal             : 80%
         Radio type         : 802.11ac
         Channel            : 36
         Band               : 5 GHz

SSID 2 :
    Network type            : Infrastructure
    Authentication          : WPA2-Personal
    Encryption              : CCMP
    BSSID 1                 : 02:00:00:00:00:01
         Signal             : 40%
         Channel            : 6

SSID 3 : Flock-Cam-7F
    Network type            : Infrastructure
    Authentication          : WPA2-Personal
    Encryption              : CCMP
    BSSID 1                 : 02:00:00:00:00:02
         Signal             : 60%
         Channel            : 149
         BSSID 2                 : 02:00:00:00:00:03
         Signal             : 30%
         Channel            : 149
"""
    netsh = parse_netsh(netsh_sample)
    ok = True

    def check(name, cond, detail=""):
        nonlocal ok
        print(("PASS " if cond else "FAIL ") + name + ((" · " + detail) if detail else ""))
        if not cond:
            ok = False

    check("netsh: 4 radios parsed", len(netsh) == 4, str(len(netsh)))
    check("netsh: first SSID and RSSI", netsh[0]["ssid"] == "CoffeeShop Guest" and netsh[0]["rssi"] == -60, json.dumps(netsh[0]))
    check("netsh: 5 GHz band kept", netsh[0]["band"] == "5 GHz" and netsh[0]["channel"] == 36)
    check("netsh: hidden SSID kept empty", netsh[1]["ssid"] == "" and netsh[1]["band"] == "2.4 GHz" and netsh[1]["rssi"] == -80)
    check("netsh: second BSSID of one SSID", netsh[3]["ssid"] == "Flock-Cam-7F" and netsh[3]["bssid"] == "02:00:00:00:00:03" and netsh[3]["rssi"] == -85)
    check("netsh: security carried to each BSSID", netsh[2]["security"] == "WPA2-Personal")

    airport_sample = """                            SSID BSSID             RSSI CHANNEL HT CC SECURITY (auth/unicast/group)
                    CoffeeShop Guest aa:bb:cc:11:22:33 -58  36,+1  Y  US WPA2(PSK/AES/AES)
                     Flock-Cam-7F 02:00:00:00:00:02 -71  6       Y  US WPA2(PSK/AES/AES)
"""
    airport = parse_airport(airport_sample)
    check("airport: 2 networks parsed", len(airport) == 2, str(len(airport)))
    check("airport: SSID with space", airport[0]["ssid"] == "CoffeeShop Guest" and airport[0]["rssi"] == -58 and airport[0]["channel"] == 36)
    check("airport: 2.4 GHz from channel", airport[1]["band"] == "2.4 GHz" and airport[1]["security"].startswith("WPA2"), json.dumps(airport[1]))

    nmcli_sample = (
        "CoffeeShop Guest:AA\\:BB\\:CC\\:11\\:22\\:33:36:5180:78:WPA2\n"
        ":02\\:00\\:00\\:00\\:00\\:01:6:2437:40:WPA2\n"
        "Flock-Cam-7F:02\\:00\\:00\\:00\\:00\\:02:149:5745:60:WPA2\n"
    )
    nmcli = parse_nmcli(nmcli_sample)
    check("nmcli: 3 networks parsed", len(nmcli) == 3, str(len(nmcli)))
    check("nmcli: escaped BSSID colons", nmcli[0]["bssid"] == "aa:bb:cc:11:22:33" and nmcli[0]["rssi"] == -61, json.dumps(nmcli[0]))
    check("nmcli: 5 GHz from frequency", nmcli[2]["band"] == "5 GHz" and nmcli[2]["channel"] == 149)
    check("nmcli: hidden SSID and 2.4 GHz", nmcli[1]["ssid"] == "" and nmcli[1]["band"] == "2.4 GHz")
    check("quality mapping", quality_to_dbm(100) == -50 and quality_to_dbm(0) == -100 and quality_to_dbm(80) == -60)

    if ok:
        print("SELFTEST PASS")
        return 0
    print("SELFTEST FAIL")
    return 1


# ---------------------------------------------------------------------------
# Entry point


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Squatcher Wi-Fi sensor: list nearby Wi-Fi networks for the iPhone app over your local network.")
    parser.add_argument("--host", default="0.0.0.0", help="address to listen on (default 0.0.0.0, your local network)")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="port (default 8787)")
    parser.add_argument("--source", default="auto", choices=["auto", "windows", "macos", "linux"], help="scan tool to use")
    parser.add_argument("--once", action="store_true", help="scan once, print JSON and exit")
    parser.add_argument("--selftest", action="store_true", help="run the parser checks and exit")
    args = parser.parse_args(argv)

    if args.selftest:
        return selftest()

    if args.once:
        try:
            result = scan(args.source)
        except Exception as exc:
            print(json.dumps({"error": str(exc), "networks": []}, indent=2))
            return 1
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0

    Handler.source = args.source
    if args.host == "0.0.0.0":
        try:
            test = scan(args.source)
            print("First scan: %d networks." % len(test["networks"]))
        except Exception as exc:
            print("Warning: first scan failed: %s" % exc)
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print("Squatcher Wi-Fi sensor %s on http://%s:%d" % (VERSION, args.host, args.port))
    for ip in local_ips():
        print("  iPhone URL: http://%s:%d" % (ip, args.port))
    print("  Endpoint:   GET /networks   (JSON, cached %d s)" % int(CACHE_SECONDS))
    print("  Keep this window open while Squatcher is in front. Ctrl+C stops it.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
