#!/usr/bin/env python3
"""
On-demand RDP gateway switch.

This service exposes a small HTTP API on loopback (default 127.0.0.1:9393).
Nginx should protect /rdp-switch/ with HTTPS and Basic Auth, then proxy to it.

When the switch is ON, the service writes a temporary Nginx stream config that
listens on PUBLIC_PORT and forwards to UPSTREAM_HOST:TUNNEL_PORT.
When OFF (default, or after TTL), the file is removed and Nginx is reloaded.

Configuration is read from environment variables (see /etc/rdp-gateway/config.env).
"""

import json
import os
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def env(name, default):
    return os.environ.get(name, default)


NGINX_BIN = env("NGINX_BIN", "/usr/sbin/nginx")
CONF_PATH = env("NGINX_STREAM_CONF", "/etc/nginx/stream.d/rdp-tunnel.conf")
HTML_PATH = env("SWITCH_HTML", "/var/www/rdp-gateway/rdp-switch.html")
STATE_DIR = env("STATE_DIR", "/var/lib/rdp-gateway")
STATE_PATH = os.path.join(STATE_DIR, "state.json")
PUBLIC_HOST = env("PUBLIC_HOST", "203.0.113.10")
PUBLIC_PORT = int(env("PUBLIC_PORT", "33890"))
UPSTREAM_HOST = env("UPSTREAM_HOST", "127.0.0.1")
TUNNEL_PORT = int(env("TUNNEL_PORT", "23389"))
CONTROL_HOST = env("CONTROL_HOST", "127.0.0.1")
CONTROL_PORT = int(env("CONTROL_PORT", "9393"))
TTL = int(env("TTL_SECONDS", "3600"))

STREAM_CONF = """server {{
    listen {public_port};
    proxy_pass {upstream_host}:{tunnel_port};
    proxy_connect_timeout 10s;
    proxy_timeout 12h;
}}
""".format(public_port=PUBLIC_PORT, upstream_host=UPSTREAM_HOST, tunnel_port=TUNNEL_PORT)

lock = threading.Lock()


def run(cmd, timeout=15):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def nginx_test():
    return run([NGINX_BIN, "-t"])


def nginx_reload():
    return run([NGINX_BIN, "-s", "reload"])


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


def apply_conf(enabled):
    exists = os.path.exists(CONF_PATH)
    if enabled:
        tmp = CONF_PATH + ".tmp"
        os.makedirs(os.path.dirname(CONF_PATH), exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(STREAM_CONF)
        os.replace(tmp, CONF_PATH)
        r = nginx_test()
        if r.returncode != 0:
            try:
                os.remove(CONF_PATH)
            except FileNotFoundError:
                pass
            raise RuntimeError("nginx -t failed: " + (r.stderr or r.stdout).strip())
        r = nginx_reload()
        if r.returncode != 0:
            try:
                os.remove(CONF_PATH)
            except FileNotFoundError:
                pass
            nginx_test()
            nginx_reload()
            raise RuntimeError("nginx reload failed: " + (r.stderr or r.stdout).strip())
    else:
        if exists:
            os.remove(CONF_PATH)
            r = nginx_test()
            if r.returncode != 0:
                raise RuntimeError("nginx -t failed after disable: " + (r.stderr or r.stdout).strip())
            r = nginx_reload()
            if r.returncode != 0:
                raise RuntimeError("nginx reload failed after disable: " + (r.stderr or r.stdout).strip())


def is_listening(port):
    hexport = (":%04X" % port).upper()
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(path, encoding="utf-8") as f:
                lines = f.read().splitlines()[1:]
            for line in lines:
                cols = line.split()
                if len(cols) > 3 and cols[1].upper().endswith(hexport) and cols[3].upper() == "0A":
                    return True
        except Exception:
            pass
    return False


def status_locked():
    st = read_state()
    now = int(time.time())
    if st["enabled"] and now >= st["expires_at"]:
        try:
            apply_conf(False)
        except Exception as e:
            print("auto-disable error:", e, flush=True)
        st = {"enabled": False, "expires_at": 0}
        save_state(st)
    return {
        "enabled": bool(st["enabled"]),
        "expires_at": int(st["expires_at"]),
        "now": now,
        "ttl": TTL,
        "listening": is_listening(PUBLIC_PORT),
        "port": PUBLIC_PORT,
        "host": PUBLIC_HOST,
    }


def enable_locked():
    if not os.path.exists(CONF_PATH):
        apply_conf(True)
    st = {"enabled": True, "expires_at": int(time.time()) + TTL}
    save_state(st)


def extend_locked():
    if not os.path.exists(CONF_PATH):
        apply_conf(True)
    st = {"enabled": True, "expires_at": int(time.time()) + TTL}
    save_state(st)


def disable_locked():
    apply_conf(False)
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
    server_version = "RdpSwitch/1.0"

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

    def do_GET(self):
        try:
            if self.path in ("/", "/index.html"):
                with open(HTML_PATH, "rb") as f:
                    body = f.read()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            elif self.path == "/api/status":
                with lock:
                    self.send_json(200, status_locked())
            elif self.path == "/favicon.ico":
                self.send_response(204)
                self.end_headers()
            else:
                self.send_json(404, {"ok": False, "error": "not found"})
        except Exception as e:
            self.send_json(500, {"ok": False, "error": str(e)})

    def do_POST(self):
        if self.path != "/api/switch":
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
        if os.path.exists(CONF_PATH):
            try:
                apply_conf(False)
            except Exception as e:
                print("startup disable error:", e, flush=True)
                try:
                    os.remove(CONF_PATH)
                except Exception:
                    pass
    t = threading.Thread(target=expiry_worker, daemon=True)
    t.start()
    print("rdp-switch listening on http://%s:%d" % (CONTROL_HOST, CONTROL_PORT), flush=True)
    ThreadingHTTPServer((CONTROL_HOST, CONTROL_PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
