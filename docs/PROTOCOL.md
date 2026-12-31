# Garmin WDU WebSocket protocol, as implemented

Sources: the `rogernolan/garmin-empirebus-tools` docs and HARs (EuraMobil Xtura; includes notes from the
Garmin WDU web client source map) https://github.com/rogernolan/garmin-empirebus-tools, and the
`garmin-empirbus-ts` npm package https://www.npmjs.com/package/garmin-empirbus-ts.
**None of this has been observed on the Grech yet.**

| Piece | Frame | Evidence |
|---|---|---|
| Endpoint | `ws://<host>:8888/ws`, JSON text frames `{"messagetype","messagecmd","size","data":[bytes]}` | source + browser |
| Config | `GET /signal-info.json` (names), `GET /projectinfo.json` (config id/version) | browser HAR + the coach's files |
| Subscribe | `96/0 [count LE16, id LE16 …]` | browser HAR (152 ids) |
| Subscribe fallback | `96/0 []` (sent only if no status arrives within 6 s) | npm lib only |
| N2K subscribe | `96/1 [0,0]` | browser HAR |
| After first rx | `49/1 [0,0,0]` ×2 | browser HAR |
| Heartbeat | `128/0 [0]` in reply to rx `48/5`, and every 4 s | source (reply) + browser (timer) |
| Status | `16/0` toggle, `16/1` momentary: `[id LE16, flags]`; `16/3` dimmer: `[id, flags, level LE16]`; `16/5` scalar: `[id, flags, valueType, int32 LE]` | source |
| Flags | bit0 on, bit1 error1, bit3 error2, bit7 unavailable | source |
| Toggle write | `17/0 [id LE16, 3]` on/set, `[id, 5]` off/reset | source + browser |
| Momentary write | `17/1 [id LE16, 1]` press … `[id, 0]` release | browser |
| Dimmer write | `17/3 [id LE16, 0, level LE16]`, level 0–1000 | source (npm); not browser-seen |
| Value types | 22 mK → °C; 14 %×1000; 6 mA; 27 mV (inferred); 11 Hz×1000 (inferred) | source / inferred |
| channelType → family | 0→toggle, 1→momentary, 3→dimmer, 5→scalar | EuraMobil cross-check: 0/3/5 100 %, 1 at 72/78 |

The app prefers the family it learns from live status frames over the catalogue's `channelType`.

## Tap-to-start motors (awning 34/35)

Confirmed on the Garmin screen: tap to start, tap again to stop, and it stops by itself at
the end of travel. Both channels are toggle family (channelType 0). The app sends `17/0 [id, 3]` to
start and `17/0 [id, 5]` to stop, and treats status bit 0 = moving (inferred). Logic: `MotorToggle`
in EmpirBusKit (unit-tested).

## Confirmed by the probe capture (2026-11-30, 181 s, 298 channels)

- Subscribe list (type 96 cmd 0, all ids) → full status dump; every id reported once, then changes only. Heartbeat ack every ~4 s kept it open. ~120 KB in / 5 KB out over 3 minutes, mostly charger/inverter scalars.
- Status flag 0x80 = "unavailable": the Garmin screen uses it to hide controls (e.g. 90 Timberline Electric availability off 30 A shore; 72/75 A/C fan + swing while the A/C is off; 44/45 with OEM option 142 off). Multi-state displays (fan speeds) are sets of channels where exactly one is available. The app still lists Timberline Electric / Diesel + Electric when 90 is unavailable.
- Value types 27 (mV) and 11 (×1000 Hz) confirmed; 23 = ms, 24 = s. Format-0 channels need per-channel scaling (profile `units`).
- Format 19 Engine RPM (channel 104) is rpm ×1000 on the wire (engine-on capture: raw 716250–729875 ≈ 716–730 rpm). Channels 105/106 stayed at unused placeholders and are not used for the Alternator card.
- Blinking status (MaxxAir lid 56/57, ~3 Hz) marks a moving actuator. Awning/blind movement was not captured.
- Master Blinds 111/112 (momentary) move every blind at once; Raise/Lower All Blinds use them. Individual blind commands are one-at-a-time: starting another blind stops the previous one.
