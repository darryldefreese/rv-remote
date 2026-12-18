#!/usr/bin/env python3
"""probe.py: read-only check of a Garmin EmpirBus controller (SERV/WDU).

Standard library only (Python 3.8+); no pip install needed. Run on a laptop
with Tailscale on:

    python3 probe.py                       # defaults to 192.168.1.100:8888, 30 s
    python3 probe.py --host 192.168.1.100:8888 --seconds 60 --out capture.ndjson

The default host is RV_CONTROLLER_HOST from the environment, else
RV_DEFAULT_CONTROLLER_HOST from the private Config.local.xcconfig in the
repository root, else the placeholder 192.168.1.100:8888. --host always wins.

What it does:
  1. GET /projectinfo.json and /signal-info.json (channel names)
  2. opens ws://HOST/ws, sends the same subscribe frames as the Garmin web app
     (explicit id list, then n2k subscribe), answers heartbeats
  3. prints every decoded status change with its channel name
  4. logs every raw frame (both directions) to NDJSON for us to analyse
It SENDS NO CONTROL COMMANDS. While it runs, operate controls on the Garmin
touchscreen or phone app and type a note + Enter (e.g. "awning extend") so we
can line frames up with what you pressed. Notes go into the NDJSON too.
"""
import argparse, base64, json, os, select, socket, struct, sys, time, urllib.request
from pathlib import Path

PLACEHOLDER_HOST = "192.168.1.100:8888"

def default_host():
    env = os.environ.get("RV_CONTROLLER_HOST", "").strip()
    if env:
        return env
    local = Path(__file__).resolve().parent.parent / "Config.local.xcconfig"
    try:
        for line in local.read_text().splitlines():
            t = line.strip()
            if t.startswith("//") or "=" not in t:
                continue
            key, _, value = t.partition("=")
            if key.strip() == "RV_DEFAULT_CONTROLLER_HOST" and value.strip():
                return value.strip()
    except OSError:
        pass
    return PLACEHOLDER_HOST

def http_get(host, path, timeout=20):
    with urllib.request.urlopen("http://%s%s" % (host, path), timeout=timeout) as r:
        return r.read()

class WS:
    """Minimal RFC 6455 text-frame client (no TLS, no extensions)."""
    def __init__(self, host, path="/ws", timeout=15):
        h, _, p = host.partition(":")
        self.sock = socket.create_connection((h, int(p or 80)), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        req = ("GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
               "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\nOrigin: http://%s\r\n\r\n") % (path, host, key, host)
        self.sock.sendall(req.encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk: raise ConnectionError("closed during handshake")
            buf += chunk
        head, _, self.buf = buf.partition(b"\r\n\r\n")
        if b" 101 " not in head.split(b"\r\n")[0]:
            raise ConnectionError("handshake failed: %r" % head[:200])
        self.bytes_in = len(buf); self.bytes_out = len(req)

    def send(self, text):
        payload = text.encode()
        mask = os.urandom(4)
        n = len(payload)
        hdr = bytes([0x81])
        if n < 126: hdr += bytes([0x80 | n])
        elif n < 65536: hdr += bytes([0x80 | 126]) + struct.pack(">H", n)
        else: hdr += bytes([0x80 | 127]) + struct.pack(">Q", n)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(hdr + mask + masked)
        self.bytes_out += len(hdr) + 4 + n

    def close(self):
        try:
            m = os.urandom(4)
            self.sock.sendall(bytes([0x88, 0x82]) + m + bytes(x ^ m[i % 4] for i, x in enumerate(b"\x03\xe8")))
            self.sock.close()
        except OSError:
            pass

    def _read(self, n):
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk: raise ConnectionError("socket closed")
            self.buf += chunk; self.bytes_in += len(chunk)
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def pending(self): return len(self.buf) > 0

    def recv(self):
        """Return next text message (handles fragmentation, ping, close)."""
        parts = []
        while True:
            b0, b1 = self._read(2)
            op, n = b0 & 0x0F, b1 & 0x7F
            if n == 126: n = struct.unpack(">H", self._read(2))[0]
            elif n == 127: n = struct.unpack(">Q", self._read(8))[0]
            mask = self._read(4) if b1 & 0x80 else None
            data = self._read(n)
            if mask: data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
            if op == 0x8: raise ConnectionError("server closed websocket")
            if op == 0x9:  # ping -> pong
                m = os.urandom(4)
                self.sock.sendall(bytes([0x8A, 0x80 | len(data)]) + m + bytes(x ^ m[i % 4] for i, x in enumerate(data)))
                continue
            if op in (0x1, 0x2, 0x0): parts.append(data)
            if b0 & 0x80 and op != 0xA: return b"".join(parts).decode("utf-8", "replace")

def frame(t, c, data):
    return json.dumps({"messagetype": t, "messagecmd": c, "size": len(data), "data": data}, separators=(",", ":"))

def le16(v): return [v & 0xFF, (v >> 8) & 0xFF]

def fmt_scalar(raw, vt):
    if vt == 22: c = raw / 1000 - 273.15; return "%.1f F (%.1f C)" % (c * 9 / 5 + 32, c)
    if vt == 14: return "%.1f %%" % (raw / 1000)
    if vt == 6: return "%.2f A" % (raw / 1000)
    if vt == 27: return "%.2f V?" % (raw / 1000)
    if vt == 11: return "%.2f Hz?" % (raw / 1000)
    return "raw %d (type %d)" % (raw, vt)

def decode_status(f):
    d, cmd = f.get("data") or [], f.get("messagecmd")
    if f.get("messagetype") != 16 or len(d) < 3: return None
    sid, flags = d[0] | (d[1] << 8), d[2]
    fl = ("ON" if flags & 1 else "off") + (" ERR1" if flags & 2 else "") + (" ERR2" if flags & 8 else "") + (" UNAVAIL" if flags & 0x80 else "")
    if cmd in (0, 1): return sid, ("toggle" if cmd == 0 else "momentary"), fl
    if cmd == 3 and len(d) >= 5: return sid, "dimmer", "%s level %d/1000" % (fl, d[3] | (d[4] << 8))
    if cmd == 5 and len(d) >= 8:
        raw = struct.unpack("<i", bytes(x & 0xFF for x in d[4:8]))[0]
        return sid, "scalar", fmt_scalar(raw, d[3] & 0xFF) + (" UNAVAIL" if flags & 0x80 else "")
    return sid, "cmd%s" % cmd, str(d)

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default=default_host())
    ap.add_argument("--seconds", type=float, default=30)
    ap.add_argument("--out", default="probe-%s.ndjson" % time.strftime("%Y%m%d-%H%M%S"))
    ap.add_argument("--empty-subscribe", action="store_true", help="send the empty subscribe-all frame instead of the id list")
    ap.add_argument("--quiet-heartbeat", action="store_true", help="only ack WDU heartbeats; no 4 s timer")
    a = ap.parse_args()

    log = open(a.out, "w")
    t0 = time.time()
    def rec(kind, **kw):
        kw.update(t=round(time.time() - t0, 3), kind=kind); log.write(json.dumps(kw) + "\n"); log.flush()

    print("Fetching config from http://%s ..." % a.host)
    try:
        pi = json.loads(http_get(a.host, "/projectinfo.json"))
        print("  project: %s  config %s v%s" % (pi.get("projectTitle"), pi.get("empirBusStudioConfigFileId"), pi.get("empirBusStudioConfigFileVersion")))
        rec("projectinfo", body=pi)
    except Exception as e:
        print("  projectinfo.json failed: %s" % e); rec("error", what="projectinfo", error=str(e))
    names, ids = {}, []
    try:
        raw = http_get(a.host, "/signal-info.json")
        sigs = json.loads(raw)
        names = {s["signalId"]: s.get("description", "") for s in sigs}
        ids = sorted(names)
        print("  signal-info.json: %d channels, %d bytes" % (len(ids), len(raw)))
        rec("signal-info", channels=len(ids), bytes=len(raw))
    except Exception as e:
        print("  signal-info.json failed: %s (will subscribe to all)" % e); rec("error", what="signal-info", error=str(e))

    print("Connecting ws://%s/ws ..." % a.host)
    ws = WS(a.host)
    def send(text):
        ws.send(text); rec("tx", message=text)
    if ids and not a.empty_subscribe:
        data = le16(len(ids))
        for i in ids: data += le16(i)
        send(frame(96, 0, data))
    else:
        send(frame(96, 0, []))
    send(frame(96, 1, [0, 0]))
    print("Connected. Listening %.0f s. Operate controls on the Garmin screen; type a note + Enter to mark it." % a.seconds)

    first, last_hb, states, counts = True, time.time(), {}, {}
    ws.sock.settimeout(None)
    end = time.time() + a.seconds
    stdin_ok = sys.stdin.isatty()
    try:
        while time.time() < end:
            rlist = [ws.sock] + ([sys.stdin] if stdin_ok else [])
            r = [ws.sock] if ws.pending() else select.select(rlist, [], [], 0.5)[0]
            if sys.stdin in r:
                note = sys.stdin.readline().strip()
                if note: rec("note", note=note); print("  [note] %s" % note)
            if ws.sock in r:
                text = ws.recv()
                rec("rx", message=text)
                try: f = json.loads(text)
                except ValueError: continue
                key = (f.get("messagetype"), f.get("messagecmd")); counts[key] = counts.get(key, 0) + 1
                if first:
                    first = False
                    send(frame(49, 1, [0, 0, 0])); send(frame(49, 1, [0, 0, 0]))
                if key == (48, 5):
                    send(frame(128, 0, [0])); last_hb = time.time()
                st = decode_status(f)
                if st:
                    sid, kind, val = st
                    if states.get(sid) != (kind, val):
                        states[sid] = (kind, val)
                        print("  %6.1fs  %4d  %-45s %-9s %s" % (time.time() - t0, sid, names.get(sid, "?")[:45], kind, val))
            if not a.quiet_heartbeat and time.time() - last_hb >= 4:
                send(frame(128, 0, [0])); last_hb = time.time()
    except KeyboardInterrupt:
        pass
    except ConnectionError as e:
        print("Connection ended: %s" % e); rec("error", what="ws", error=str(e))
    ws.close()
    dur = time.time() - t0
    print("\nDone. %d channels reported status. Traffic: %d bytes in, %d bytes out over %.0f s (%.2f kbit/s in)." % (
        len(states), ws.bytes_in, ws.bytes_out, dur, ws.bytes_in * 8 / 1000 / max(dur, 1)))
    print("Frame types seen (type,cmd)=count:", ", ".join("%s=%d" % (k, v) for k, v in sorted(counts.items(), key=str)))
    silent = [i for i in ids if i not in states]
    print("%d subscribed channels never reported (normal for unused/UI-only ones)." % len(silent))
    rec("summary", seconds=round(dur, 1), bytes_in=ws.bytes_in, bytes_out=ws.bytes_out,
        reported=sorted(states), never_reported=silent, frame_counts={str(k): v for k, v in counts.items()})
    print("Raw log written to %s. Please send it back." % a.out)

if __name__ == "__main__":
    main()
