#!/usr/bin/env python3
"""Fake SERV/WDU for offline testing of probe.py and the app (dev only; needs `pip install websockets`).
Serves /projectinfo.json + /signal-info.json and a /ws that answers subscriptions with status
frames, sends WDU heartbeats (48/5), and echoes control commands as status changes.
    python3 tools/mock_controller.py --port 8888
"""
import argparse, asyncio, json, pathlib, random, struct
from http import HTTPStatus
import websockets
from websockets.asyncio.server import serve
from websockets.http11 import Response
from websockets.datastructures import Headers

HERE = pathlib.Path(__file__).parent
SIG = (HERE / "signal-info.grech-strada-ion-2026.json").read_bytes()
PI = (HERE / "projectinfo.grech-strada-ion-2026.json").read_bytes()
signals = {s["signalId"]: s for s in json.loads(SIG)}
state = {}

def fr(t, c, d): return json.dumps({"data": d, "messagecmd": c, "messagetype": t, "size": len(d)})
def le16(v): return [v & 255, (v >> 8) & 255]
def i32(v): return list(struct.pack("<i", v))

def status(sid):
    s = signals[sid]; ct = s["channelType"]
    if ct == 5:
        vt = s["dataItemFormatType"]
        raw = {22: 294150, 14: random.randint(10000, 95000), 27: 13280, 6: -4200}.get(vt, 42)
        return fr(16, 5, le16(sid) + [0, vt] + i32(raw))
    if ct == 3:
        lvl = state.get(sid, 600); return fr(16, 3, le16(sid) + [1 if lvl else 0] + le16(lvl))
    return fr(16, 0 if ct == 0 else 1, le16(sid) + [1 if state.get(sid) else 0])

def http(conn, req):
    if req.path in ("/projectinfo.json", "/signal-info.json"):
        body = PI if "project" in req.path else SIG
        return Response(200, "OK", Headers({"Content-Type": "application/json", "Content-Length": str(len(body))}), body)
    if req.path != "/ws":
        return conn.respond(HTTPStatus.NOT_FOUND, "not found\n")

async def handler(ws):
    await ws.send(fr(48, 0, [1, 155, 78, 19, 227]))
    async def hb():
        while True:
            await asyncio.sleep(3); await ws.send(fr(48, 5, []))
    t = asyncio.create_task(hb())
    try:
        async for msg in ws:
            f = json.loads(msg); d = f["data"]
            if f["messagetype"] == 96 and f["messagecmd"] == 0:
                ids = [d[i] | (d[i + 1] << 8) for i in range(2, len(d), 2)] if d else list(signals)
                for sid in ids:
                    if sid in signals: await ws.send(status(sid))
            elif f["messagetype"] == 17:
                sid = d[0] | (d[1] << 8)
                if f["messagecmd"] == 0: state[sid] = d[2] == 3
                elif f["messagecmd"] == 1: state[sid] = bool(d[2])
                elif f["messagecmd"] == 3: state[sid] = d[3] | (d[4] << 8)
                if sid in signals: await ws.send(status(sid))
    finally:
        t.cancel()

async def main(port):
    async with serve(handler, "127.0.0.1", port, process_request=http):
        print("mock controller on 127.0.0.1:%d" % port); await asyncio.Future()

if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("--port", type=int, default=8888)
    asyncio.run(main(ap.parse_args().port))
