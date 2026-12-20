#!/usr/bin/env python3
"""
On-demand RDP gateway switch - Cloudflare Tunnel edition.

Runs on the always-on Linux device at home, next to cloudflared.
It exposes a small HTTP API on loopback (default 127.0.0.1:9393). An always-on
Cloudflare Tunnel ("cloudflared-switch") publishes it as an HTTPS hostname, and
a Cloudflare Access application protects that hostname.

Turning the switch ON starts the on-demand tunnel connector
(default: cloudflared-rdp). That connector is the only one that routes RDP
traffic to the Windows host. Turning the switch OFF (or TTL expiry) stops the
connector, so the RDP hostname has no live origin on Cloudflare's edge.

Configuration is read from a simple KEY=VALUE file (default:
/etc/rdp-gateway-cf/config.env). Override its path with RDP_SWITCH_CONFIG.
"""

import json
import os
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONFIG_PATH = os.environ.get("RDP_SWITCH_CONFIG", "/etc/rdp-gateway-cf/config.env")

DEFAULTS = {
    "CONNECTOR_MANAGER": "systemd",  # systemd | openrc | command
    "CONNECTOR_SERVICE": "cloudflared-rdp",
    "STATE_DIR": "/var/lib/rdp-gateway-cf",
    "SWITCH_HTML": "/var/www/rdp-gateway-cf/rdp-switch.html",
    "CONTROL_HOST": "127.0.0.1",
    "CONTROL_PORT": "9393",
    "TTL_SECONDS": "3600",
    "RDP_HOSTNAME": "rdp.example.com",
    "REMOTE_USER": "WIN-HOST\\Administrator",
    "LAN_ADDR": "192.168.1.20:3389",
    "LOCAL_ACCESS_PORT": "13389",
    "BROWSER_RDP": "0",
    "ACCESS_TEAM_DOMAIN": "",
    "CONNECTOR_START_CMD": "",
    "CONNECTOR_STOP_CMD": "",
    "CONNECTOR_STATUS_CMD": "",
    "AGENT_TOKEN": "",
}


def load_config(path):
    cfg = dict(DEFAULTS)
    try:
        with open(path, encoding="utf-8") as f:
            for raw in f:
                line = raw.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, val = line.split("=", 1)
                key = key.strip()
                val = val.strip()
                if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
                    val = val[1:-1]
                if key:
                    cfg[key] = val
    except FileNotFoundError:
        print("config file not found, using defaults:", path, flush=True)
    return cfg


CFG = load_config(CONFIG_PATH)

MANAGER = CFG["CONNECTOR_MANAGER"].strip().lower()
CONNECTOR_SERVICE = CFG["CONNECTOR_SERVICE"].strip()
STATE_DIR = CFG["STATE_DIR"].strip()
STATE_PATH = os.path.join(STATE_DIR, "state.json")
HTML_PATH = CFG["SWITCH_HTML"].strip()
CONTROL_HOST = CFG["CONTROL_HOST"].strip()
CONTROL_PORT = int(CFG["CONTROL_PORT"])
TTL = int(CFG["TTL_SECONDS"])
RDP_HOSTNAME = CFG["RDP_HOSTNAME"].strip()
REMOTE_USER = CFG["REMOTE_USER"].strip()
LAN_ADDR = CFG["LAN_ADDR"].strip()
LOCAL_ACCESS_PORT = int(CFG["LOCAL_ACCESS_PORT"])
BROWSER_RDP = CFG["BROWSER_RDP"].strip().lower() in ("1", "true", "yes", "on")
ACCESS_TEAM_DOMAIN = CFG["ACCESS_TEAM_DOMAIN"].strip()
AGENT_TOKEN = CFG.get("AGENT_TOKEN", "").strip()
AGENT_STATE_PATH = os.path.join(STATE_DIR, "agent.json")
AGENT_STALE_SECONDS = 120

lock = threading.Lock()


def run(cmd, timeout=30):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def _run_connector_action(action):
    """action: start | stop | active. Returns CompletedProcess or raises."""
    if MANAGER == "systemd":
        if action == "active":
            return run(["systemctl", "is-active", CONNECTOR_SERVICE])
        return run(["systemctl", action, CONNECTOR_SERVICE])
    if MANAGER == "openrc":
        if action == "active":
            return run(["rc-service", CONNECTOR_SERVICE, "status"])
        return run(["rc-service", CONNECTOR_SERVICE, action])
    if MANAGER == "command":
        key = {
            "start": "CONNECTOR_START_CMD",
            "stop": "CONNECTOR_STOP_CMD",
            "active": "CONNECTOR_STATUS_CMD",
        }[action]
        cmd = CFG.get(key, "").strip()
        if not cmd:
            raise RuntimeError("%s is empty for command manager" % key)
        return run(["sh", "-c", cmd])
    raise RuntimeError("unsupported CONNECTOR_MANAGER: " + MANAGER)


def connector_active():
    try:
        return _run_connector_action("active").returncode == 0
    except Exception:
        return False


def connector_start():
    r = _run_connector_action("start")
    if r.returncode != 0:
        raise RuntimeError(
            "failed to start connector %s: %s"
            % (CONNECTOR_SERVICE, (r.stderr or r.stdout).strip())
        )


def connector_stop():
    r = _run_connector_action("stop")
    if r.returncode != 0:
        raise RuntimeError(
            "failed to stop connector %s: %s"
            % (CONNECTOR_SERVICE, (r.stderr or r.stdout).strip())
        )


def ensure_connector_running():
    if connector_active():
        return
    connector_start()
    deadline = time.time() + 10
    while time.time() < deadline:
        if connector_active():
            # A simple Type=simple unit reports active as soon as the process
            # is spawned; wait a moment to catch immediate config errors.
            time.sleep(1.0)
            if connector_active():
                return
        time.sleep(0.5)
    try:
        connector_stop()
    except Exception:
        pass
    raise RuntimeError(
        "connector %s did not stay active; check its logs" % CONNECTOR_SERVICE
    )


def read_state():
    try:
        with open(STATE_PATH, encoding="utf-8") as f:
            d = json.load(f)
        return {"enabled": bool(d.get("enabled")), "expires_at": int(d.get("expires_at", 0))}
    except Exception:
        return {"enabled": False, "expires_at": 0}


def save_state(st):
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = STATE_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(
            {"enabled": bool(st.get("enabled")), "expires_at": int(st.get("expires_at", 0))},
            f,
        )
    os.replace(tmp, STATE_PATH)


def read_agent_state():
    try:
        with open(AGENT_STATE_PATH, encoding="utf-8") as f:
            d = json.load(f)
    except Exception:
        return {"running": False, "pid": 0, "started_at": 0, "updated_at": 0, "detail": ""}
    return {
        "running": bool(d.get("running")),
        "pid": int(d.get("pid", 0) or 0),
        "started_at": int(d.get("started_at", 0) or 0),
        "updated_at": int(d.get("updated_at", 0) or 0),
        "detail": str(d.get("detail", "") or ""),
    }


def save_agent_state(payload):
    os.makedirs(STATE_DIR, exist_ok=True)
    now = int(time.time())
    data = {
        "running": bool(payload.get("running")),
        "pid": int(payload.get("pid", 0) or 0),
        "started_at": int(payload.get("started_at", 0) or now),
        "updated_at": now,
        "detail": str(payload.get("detail", "") or ""),
    }
    tmp = AGENT_STATE_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f)
    os.replace(tmp, AGENT_STATE_PATH)


def agent_status_for_page():
    a = read_agent_state()
    now = int(time.time())
    fresh = a["updated_at"] > 0 and (now - a["updated_at"]) <= AGENT_STALE_SECONDS
    running = bool(a["running"] and fresh)
    return {
        "running": running,
        "pid": a["pid"] if running else 0,
        "started_at": a["started_at"] if running else 0,
        "updated_at": a["updated_at"],
        "fresh": fresh,
        "detail": "" if running else (a["detail"] or ("心跳超时" if a["running"] and not fresh else "")),
    }


def status_locked():
    st = read_state()
    now = int(time.time())
    if st["enabled"] and now >= st["expires_at"]:
        try:
            disable_locked()
            print("RDP switch auto-disabled at", now, flush=True)
        except Exception as e:
            print("auto-disable error:", e, flush=True)
        st = read_state()
        now = int(time.time())
    return {
        "enabled": bool(st["enabled"]),
        "expires_at": int(st["expires_at"]),
        "now": now,
        "ttl": TTL,
        "connector": connector_active(),
        "host": RDP_HOSTNAME,
        "user": REMOTE_USER,
        "lan": LAN_ADDR,
        "local_port": LOCAL_ACCESS_PORT,
        "browser_rdp": BROWSER_RDP,
        "access_team": ACCESS_TEAM_DOMAIN,
        "agent": agent_status_for_page(),
    }


def enable_locked():
    ensure_connector_running()
    save_state({"enabled": True, "expires_at": int(time.time()) + TTL})


def extend_locked():
    ensure_connector_running()
    save_state({"enabled": True, "expires_at": int(time.time()) + TTL})


def disable_locked():
    connector_stop()
    save_state({"enabled": False, "expires_at": 0})


def expiry_worker():
    while True:
        time.sleep(2)
        try:
            with lock:
                st = read_state()
                if st["enabled"] and time.time() >= st["expires_at"]:
                    disable_locked()
                    print("RDP switch auto-disabled at", int(time.time()), flush=True)
        except Exception as e:
            print("expiry worker error:", e, flush=True)


class Handler(BaseHTTPRequestHandler):
    server_version = "RdpSwitchCF/1.2"

    def log_message(self, fmt, *args):
        print("%s - %s" % (self.address_string(), fmt % args), flush=True)

    def send_json(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_html(self):
        with open(HTML_PATH, "rb") as f:
            body = f.read()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_rdp_file(self):
        lines = [
            "full address:s:localhost:%d" % LOCAL_ACCESS_PORT,
            "username:s:%s" % REMOTE_USER,
            "prompt for credentials:i:1",
            "screen mode id:i:2",
            "use multimon:i:1",
            "",
        ]
        body = "\r\n".join(lines).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/x-rdp")
        self.send_header("Content-Disposition", 'attachment; filename="win7.rdp"')
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        try:
            if path in ("/", "/index.html", "/rdp-switch", "/rdp-switch/"):
                self.send_html()
            elif path in ("/win7.rdp", "/win7-rdp.rdp"):
                self.send_rdp_file()
            elif path == "/api/status":
                with lock:
                    self.send_json(200, status_locked())
            elif path == "/health":
                self.send_json(200, {"status": "pass", "service": "rdp-gate-cf"})
            elif path == "/favicon.ico":
                self.send_response(204)
                self.end_headers()
            else:
                self.send_json(404, {"ok": False, "error": "not found"})
        except Exception as e:
            self.send_json(500, {"ok": False, "error": str(e)})

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        if path == "/api/agent-status":
            if AGENT_TOKEN and self.headers.get("X-Agent-Token") != AGENT_TOKEN:
                self.send_json(403, {"ok": False, "error": "bad agent token"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if length < 0 or length > 2048:
                    self.send_json(413, {"ok": False, "error": "payload too large"})
                    return
                raw = self.rfile.read(length) if length else b"{}"
                data = json.loads(raw.decode("utf-8") or "{}")
                with lock:
                    save_agent_state(data)
                self.send_json(200, {"ok": True, "agent": agent_status_for_page()})
            except Exception as e:
                self.send_json(500, {"ok": False, "error": str(e)})
            return
        if path != "/api/switch":
            self.send_json(404, {"ok": False, "error": "not found"})
            return
        if self.headers.get("X-Requested-With") != "rdp-switch":
            self.send_json(403, {"ok": False, "error": "missing request header"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length < 0 or length > 2048:
                self.send_json(413, {"ok": False, "error": "payload too large"})
                return
            raw = self.rfile.read(length) if length else b"{}"
            data = json.loads(raw.decode("utf-8") or "{}")
            action = data.get("action")
            with lock:
                if action == "on":
                    enable_locked()
                    msg = "通路已开启，%d 分钟后自动关闭" % (TTL // 60)
                elif action == "extend":
                    extend_locked()
                    msg = "已延长 %d 分钟" % (TTL // 60)
                elif action == "off":
                    disable_locked()
                    msg = "通路已关闭"
                else:
                    self.send_json(400, {"ok": False, "error": "invalid action"})
                    return
                st = status_locked()
                self.send_json(200, {"ok": True, "message": msg, **st})
        except Exception as e:
            self.send_json(500, {"ok": False, "error": str(e)})


def main():
    os.makedirs(STATE_DIR, exist_ok=True)
    with lock:
        save_state({"enabled": False, "expires_at": 0})
        try:
            if connector_active():
                connector_stop()
        except Exception as e:
            print("startup disable error:", e, flush=True)
    t = threading.Thread(target=expiry_worker, daemon=True)
    t.start()
    print("rdp-switch-cf listening on http://%s:%d" % (CONTROL_HOST, CONTROL_PORT), flush=True)
    ThreadingHTTPServer((CONTROL_HOST, CONTROL_PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
