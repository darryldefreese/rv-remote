# RV Remote: lightweight iOS control for a Garmin EmpirBus RV (Grech Strada-ion)

A small native SwiftUI app that talks **directly** to the Garmin SERV/WDU controller at
`http://192.168.1.100:8888` over Tailscale. No Garmin web app download (~1.4 MB) and no
broadcast discovery.

Per launch it downloads `/projectinfo.json` (<1 KB). It downloads `/signal-info.json`
(~55 KB) only the first time, or when Grech/Garmin change the config. Then it opens
`ws://192.168.1.100:8888/ws`, subscribes to every channel, gets the current status of
everything (about 10–25 KB), and then receives only small change messages plus a 54-byte
heartbeat every 4 s. That fits Starlink Standby Mode (up to 500 kbps) easily.

> Status: **untested against the real controller**. The protocol comes from public reverse
> engineering of the same Garmin WDU web client on a EuraMobil coach. The coach capture
> (see "Step 1") confirms or corrects it before any control is trusted.

## What's in here

| Path | What |
|---|---|
| `EmpirBusKit/` | Swift package with all protocol logic (frames, commands, status decoding, session/heartbeat, reconnect, config loader + cache, state cache, catalog). Unit-tested: `cd EmpirBusKit && swift test` (145 tests). |
| `EmpirBusKit/Sources/rvctl` | Command-line client built on the same code: `swift run rvctl --host 192.168.1.100:8888` |
| `App/` | Native SwiftUI iOS 17 / Mac Catalyst app (tabs, Home dashboard, Info.plist, entitlements, bundled Grech profile) |
| `project.yml` | XcodeGen spec that generates `RVRemote.xcodeproj` |
| `tools/probe.py` | **Start here.** Read-only Python probe (no installs) that prints live status with names and logs raw frames |
| `App/Resources/grech-strada-ion-2026.profile.json` | **Hand-editable layout**: tabs, rooms, friendly names, roles, dashboard channels (one channel per line) |
| `tools/check_profile.py` | Validates the profile against signal-info.json and regenerates `docs/CHANNELS.md` |
| `tools/mock_controller.py` | Fake controller for offline development (`pip install websockets`) |
| `docs/CHANNELS.md` | The coach's 298 channels, grouped, with roles and what's still unconfirmed |
| `docs/PROTOCOL.md` | Wire protocol summary and evidence level for each piece |

## Private / local configuration

Coach-specific and personal build values live in one optional, gitignored file,
`Config.local.xcconfig`, in the repository root. It is never committed; share it separately.

```
cp Config.local.xcconfig.example Config.local.xcconfig
```

Then edit `Config.local.xcconfig`:

| Setting | What |
|---|---|
| `DEVELOPMENT_TEAM` | Your Apple Developer Team ID (or leave it unset and pick the team in Xcode > Signing & Capabilities) |
| `PRODUCT_BUNDLE_IDENTIFIER` | Your unique bundle identifier (default `com.example.rvremote.app`) |
| `RV_DEFAULT_CONTROLLER_HOST` | Your controller's address, `host:port` (placeholder `192.168.1.100:8888`) |

How it is used:

* `project.yml` attaches the committed `Config.xcconfig` to the Debug and Release builds.
  `Config.xcconfig` sets generic defaults and ends with `#include? "Config.local.xcconfig"`,
  so the project generates and builds even if the local file doesn't exist.
* `RV_DEFAULT_CONTROLLER_HOST` is written into `Info.plist` as `RVDefaultControllerHost`.
  The app (and its Shortcuts / App Intents) use it as the default controller address until
  you save a different one in More > Settings. Without the local file the placeholder is used.
* The command-line tools `rvctl` and `tools/probe.py` use the same value when you don't pass
  `--host` (the environment variable `RV_CONTROLLER_HOST` overrides it).

`192.168.1.100` below is only a placeholder: replace it with your controller's address, or
create `Config.local.xcconfig` and omit `--host`.

## Step 1: capture (laptop, Tailscale on, about 5 minutes)

```
python3 tools/probe.py --host 192.168.1.100:8888 --seconds 180
```

It sends **no control commands**. While it runs, use the Garmin touchscreen (or the
Garmin app on the RV Wi-Fi) to do each of these once, slowly, and type a short note +
Enter before each one (e.g. `awning extend`):

1. a plain light on/off (Galley), then a dimmed light: on, slide to ~50 %, off
2. "All Interior Lights" ON then OFF
3. water pump on/off
4. one blind: tap Down, tap Down again to stop, then tap Up and let it finish; ottoman or sofa; awning: tap Extend, tap again to stop, then retract fully
5. A/C mode + fan buttons, setpoint +/–
6. MaxxAir fan speed, lid open/close
7. Timberline: Diesel/Electric/Off, hot water priority
8. open the tanks, battery, solar, charger and audio pages

Send back the `probe-YYYYMMDD-HHMMSS.ndjson` file it writes. (A Chrome DevTools HAR
"with content", including WebSocket messages, also works, but it can't record which
buttons the Garmin screen itself pressed. The probe sees all status changes.)

## Step 2: build the app (needs a Mac)

1. Install **Xcode 15 or newer** from the Mac App Store, then `brew install xcodegen`.
2. `cd rv-remote && xcodegen generate && open RVRemote.xcodeproj`
3. In Xcode: select the **RVRemote** target → *Signing & Capabilities* → tick *Automatically
   manage signing*, pick your **Team** (sign in with your Apple ID under Xcode ▸ Settings ▸
   Accounts), and change the bundle identifier to something unique (e.g. `com.yourname.rvremote`).
4. Plug in the iPhone, enable **Developer Mode** on it (Settings ▸ Privacy & Security), select
   it as the run destination, press ▶︎.

Re-run `xcodegen generate` after you change `project.yml` (or replace the app icon folder) so
Xcode picks up the new project settings. The generated `RVRemote.xcodeproj` is gitignored and
is not committed; you always generate it on the Mac.

The app icon (house with a Class B van) is already in `App/Assets.xcassets/AppIcon.appiconset`.

### Install on a Mac (Mac Catalyst)

Designed-for-iPad copies from the Xcode build folder will not launch as a normal Mac app.
Use the **Mac Catalyst** destination and Archive ▸ Copy App:

1. `cd rv-remote && xcodegen generate && open RVRemote.xcodeproj` (skip if the project is already open).
2. Select the **RVRemote** scheme. In the destination menu pick **My Mac (Mac Catalyst)** —
   not **My Mac (Designed for iPad)**.
3. *Signing & Capabilities*: same Team as the iPhone build, *Automatically manage signing*
   on. The Mac bundle identifier is derived automatically (`maccatalyst.` + your iOS
   identifier). Xcode may ask to register that App ID the first time; allow it.
4. Product ▸ **Archive**. When it finishes, the Organizer opens.
5. Select the archive ▸ **Distribute App** ▸ **Custom** ▸ **Copy App**. Choose a folder.
6. Drag the resulting `RV Remote.app` into **/Applications**.

Turn **Tailscale on** on the Mac (it is a system VPN, so `192.168.1.100` works the same as
on the iPhone). The first launch may ask to allow local network or outgoing connections;
allow them.

The Mac window opens at 430×800 points (about phone-sized) and will not shrink below
390×640. You can still make it taller or wider.

**Free Apple ID:** works, but the app expires after **7 days** (re-run from Xcode to renew).
**Paid Apple Developer Program ($99/yr):** 1-year installs and **TestFlight** (Product ▸
Archive ▸ Distribute ▸ TestFlight), easy for family devices.

Without XcodeGen you can create a new iOS App project in Xcode, delete its template files,
drag in `App/Sources` and `App/Resources`, add the local package `EmpirBusKit`
(File ▸ Add Package Dependencies ▸ Add Local…), set *Info.plist File* to `App/Info.plist`,
add `App/RVRemote.entitlements` as the Code Signing Entitlements file, and in the target's
*General* / *Deployment Info* enable **Mac** (Catalyst).

## Using it

* Turn **Tailscale on** on the iPhone or Mac (the Apple TV subnet router must advertise the RV LAN). On a Mac, Tailscale is a system VPN, so the same controller address works.
* Tabs: **Home** (dashboard), **Lights** (by room), **Climate**, **Systems** (water, battery,
  charger/inverter, shore, solar), **More** (Awning, Blinds, Seating, Audio, Diagnostics, Settings).
  Systems starts with a **Secondary Alternator** card fed only by Garmin EmpirBus: Engine RPM
  (channel 104, ×1000 on the wire), plus net house-battery power and current from the BMS
  (218/219/225). It stays up when the optional Raspberry Pi / Rover API is offline or unset.
  Status is **Charging** when RPM > 0, shore is unplugged, and net battery current is positive;
  **Running** when the engine is on and shore is also connected (or the bank is not net charging);
  **Engine Off** / **Standby** when RPM is 0 or unavailable. Channels 105/106 (Charge Current /
  Charge Voltage) stay hidden: they reported placeholder 1059.9 A / 2634.2 V even while charging.
  On Systems, the MultiPlus DC rows are labelled **Charger Output Voltage / Current** when
  shore is connected, and **Inverter Draw Voltage / Current** when it is not (same shore
  gate as the AC Input rows: ATS Line 1 Voltage, channel 251). The readings stay visible either way.
* **Home** shows inside temperature (channel 94), battery state of charge + voltage/current/net watts,
  fresh/grey/black tanks, Shore (voltage and the current limit when connected; **Unplugged** and **On battery** when unplugged, with house-battery net watts; "—" when the reading is unknown), optional Solar PV watts from the same Pi Rover API as Systems (hidden when the Pi has no reading), and quick actions: water pump, **Interior
  Lights** (on when any interior light is actually on, "3 on"; switching it sends All Interior
  ON or OFF), **Raise All Blinds / Lower All Blinds**, and the awning. When the Timberline is
  on, the Inside card adds e.g. "Timberline · Diesel · Burner on" (flame turns orange only
  when the burner or element is actually on). Electric / Diesel + Electric count as running
  from status 83 / 84 even when 30 A shore (channel 90) is unavailable; off shore the card
  adds "Burns diesel until on 30 A". The Climate tab header shows the same plus Heater /
  Hot water priority. Tap a card to jump to its tab. Pull down to reconnect.
* The app connects when opened and **disconnects when backgrounded** (no background traffic).
  Last-known values show immediately; a small capsule at the bottom says when you're offline
  and how old the values are.
* Settings (More ▸ Settings): controller IP:port, °F/°C, "Hide Uninstalled Options", data
  used, raw-frame log.

### Awning and blinds (tap to start, tap to stop)

Each motor is one row: **[Extend] [Retract]** for the awning, **[Up] [Down]** for each blind
(and the door Power Screen), matching the Garmin screen. There are no Stop buttons. Tap a
direction to start (the awning asks you to confirm first; blinds start right away). While it
moves, that button turns orange with a stop icon; **tap the same button again to stop**.
Otherwise it runs to the end of travel. Stopping never asks for confirmation, and tapping the
other direction while it's known to be moving stops it rather than reversing. On Home, the
Awning button turns into an orange **Extending** / **Retracting** button while the awning
moves; tapping it again stops it.

**Raise All Blinds / Lower All Blinds** sit at the top of More ▸ Blinds and in Home's Quick
Actions, above the Awning button. They use the controller's own
**Master Blinds** command (channel 111 up, 112 down), which moves every blind at once, like
the Garmin web app. It works like one blind: tap to start (no prompt), tap the same button
again to stop. (Tapping each blind in turn does not work: the controller stops the previous
blind when the next one starts.) The door Power Screen has its own row and isn't counted as
a blind.

What's not confirmed yet: no capture has shown a blind or the awning moving, so we don't
know whether their channels report movement. The app counts a motor as moving if its status
is *on* or *blinking*, or if the app started it in the last 2 minutes. Tapping the same
direction again then sends the stop: OFF to that awning direction, or the same press again
for blinds (at worst that nudges them toward the end they're already at). If a motor was
started from the wall panel or the Garmin screen and its status doesn't show movement, the
app can't tell it's moving, so a tap counts as a start (the awning asks to confirm). For a
blind that press should still stop it, as a second tap does on the Garmin screen, but this
hasn't been tested.

The Driver Front Blind is hidden: its OEM option flag (142) is off and the controller reports
it unavailable. 109/110 is labelled "Mid Blind".

### Seating (press and hold)

Each seating item is one row like a blind: **Sofa** with **[Up] [Down]**, and each ottoman
with **[Out] [In]** side by side. The sofa and ottomans move only while you hold the button:
press is sent on touch-down and release on touch-up. Release is also sent if the row scrolls
away, the app backgrounds, or after 30 s. **Over a slow or lossy link a release can arrive
late or be lost** if the connection drops mid-hold, and what the controller does then is
unknown. Keep holds short. The same rows appear on the Home Seating card and under More ▸ Seating.

### What gets hidden

Like the Garmin screen, the app hides a control when the controller marks it *unavailable*
(status bit 0x80). Examples: the A/C fan speed and swing while the A/C is off, solar readings
with no sun. Timberline **Electric** and **Diesel + Electric** stay listed off 30 A shore
power: the heater accepts those modes anytime and burns diesel until 30 A is present. It also
hides options whose OEM flag is off and sensors with placeholder readings (water heater
temperature 3.7 K, charger temperature 255). Turn off Settings ▸ Hide Uninstalled Options to
see everything.

### Renaming and regrouping

Everything you see (tab, room, name, icon, control type) comes from
`App/Resources/grech-strada-ion-2026.profile.json`, one channel per line, e.g.
`{"id": 13, "name": "Ceiling", "role": "dimmer", "pair": 14}`. Edit names or move lines
between sections, run `python3 tools/check_profile.py`, and rebuild. Channels not mentioned
show up under More ▸ Other, so a Garmin config update never hides a new control.

### Possible later additions (not built)

* **Home-screen / Lock Screen widget** with temperature, battery and tanks. Widgets can't
  hold a WebSocket open; they'd show the app's last saved values, refreshed when the app runs.
* **Live Activity** while the awning moves.

## Shortcuts, Siri and automations

RV Remote adds actions to the **Shortcuts** app. Open Shortcuts ▸ **+** ▸ *Add Action* ▸ search
"RV" (or tap *Apps* ▸ **RV Remote**). Siri phrases work as soon as the app is installed (open
it once after installing); no setup is needed. They also show up in Spotlight and can be put
on the Action button (Settings ▸ Action Button ▸ Shortcut).

**Controls**

| Action | What it sends | Returns |
|---|---|---|
| Set RV Interior Lights (On/Off) | All Interior ON (ch 1) / OFF (ch 2), as Quick Actions | number of interior lights on afterwards |
| Set RV Water Pump (On/Off) | water pump (ch 25); nothing if it's already in that state | true/false, on afterwards |
| Raise or Lower All RV Blinds | one press of Master Blinds 111 / 112 | (message) |
| Extend or Retract RV Awning | awning 34 / 35 | (message) |

* **Blinds:** running the same direction again while they move stops them. It's the same press
  the controller treats as "stop", exactly like tapping twice on the Garmin screen or in the app.
* **Awning still confirms.** Before it starts, Shortcuts asks "Extend the RV awning? Make sure
  the area is clear." Turn on *Start Without Asking* only if you really want it to skip that.
  Running it again while the awning moves (or within 2 minutes of starting it from the app or
  a Shortcut) stops it, without asking.

**Status (typed values you can test in *If*)**

| Action | Value |
|---|---|
| Get RV Interior Temperature (°F / °C) | Number, e.g. 65.7 |
| Get RV Battery Charge | Number, 0–100 (%) |
| Get RV Battery Voltage | Number, e.g. 53.9 |
| Is RV Timberline On | Boolean (true when a mode or the burner/element is on) |
| Get RV Timberline Mode | Text: Off, Diesel, Electric, Diesel + Electric (plus e.g. "· Burner on") |
| Get RV Interior Lights On | Number (0 = all off) |
| Is RV Water Pump On | Boolean |
| Get RV Status | Text, e.g. "Inside 65.7 °F · Battery 100 % (53.9 V) · Timberline off · Lights off · Pump off" |

**Siri phrases** (say the app name as shown under its icon, "RV Remote"):
"Turn on the RV lights in RV Remote", "Turn off the lights in RV Remote", "Raise the blinds
in RV Remote", "Lower the RV blinds in RV Remote", "Extend the awning in RV Remote",
"Retract the RV awning in RV Remote", "Turn on the water pump in RV Remote", "What's the RV
temperature in RV Remote", "How warm is the RV in RV Remote", "How's the RV in RV Remote",
"What's the RV battery in RV Remote".

**How it connects:** each run opens its own short connection to the controller (the same
address as in Settings, over Tailscale). It subscribes only to the channels that action needs,
waits up to a few seconds for their status, sends, and disconnects. The app doesn't have to
be open and nothing stays connected afterwards. If the controller can't be reached, the action
stops with a message such as "Can't reach the RV controller (Controller refused the
connection). Is Tailscale on?" (Tailscale must be connected on the phone, or use On Demand.)

### Example shortcuts

* **Morning check:** *Get RV Status* → *Show Notification* (Status).
* **Leaving the RV:** *Set RV Interior Lights* Off → *Set RV Water Pump* Off → *Raise or
  Lower All RV Blinds* Lower.
* **"Is the heat working?":** *Is RV Timberline On* → *If* false → *Show Notification* "Timberline
  is off".

### Automations: e.g. warn when the RV gets cold

The app does **not** stay connected in the background (iOS doesn't allow an app to hold a
socket open, and there's no push from the controller), so nothing can fire *the moment* the
RV temperature changes. Instead, let an iOS trigger run a shortcut that reads the live value
each time:

1. Shortcuts ▸ **Automation** ▸ **+** ▸ pick a trigger, e.g. **Time of Day** (say 6:00 AM and
   10:00 PM, or several times a day), **Arrive/Leave**, **Charger**, or **Wi-Fi**.
2. Choose **Run Immediately** (and turn off *Notify When Run* if you like).
3. Add **Get RV Interior Temperature** (°F).
4. Add **If** ▸ *Interior Temperature* ▸ **is less than** ▸ 45.
5. Inside *If*: **Show Notification** "RV is cold: [Interior Temperature] °F", or text
   someone, or run another RV action. (Starting the awning from an automation will still ask
   to confirm unless *Start Without Asking* is on.)
6. End If. Use *Otherwise* for a "too hot" check (e.g. greater than 85 °F) if you want.

For more frequent checks, add several Time of Day automations. Each run uses only a few KB
over Starlink, and the connection is closed straight away.

## ATS / networking

The controller only serves plain `http://` / `ws://` on an IP address. Since iOS 17, ATS
blocks bare IPs unless they're listed, so `App/Info.plist` sets `NSAllowsLocalNetworking`
plus `NSExceptionDomains` entries (insecure HTTP allowed) for `192.168.1.100`,
`192.168.0.0/16` and the Tailscale range `100.64.0.0/10`. `NSAllowsArbitraryLoads` is
**not** used. If you change the controller to an address outside those ranges, add it there.

Security: the controller's WebSocket has no authentication (and Garmin WDU firmware had
CVE-2025-27851, cross-site WebSocket hijacking). Keep the Tailscale subnet route limited to
your own devices with Tailscale ACLs.

## Developer notes

```
cd EmpirBusKit && swift test                               # protocol unit tests (macOS or Linux)
python3 tools/mock_controller.py --port 18888 &            # fake controller
cd EmpirBusKit && swift run rvctl --host 127.0.0.1:18888 --seconds 5 --dim 13 250
python3 tools/probe.py --host 127.0.0.1:18888 --seconds 5
python3 tools/check_profile.py                             # after editing the profile
```

Shortcuts code: `App/Sources/Intents/` (`RVIntents.swift` = App Intents + Siri phrases,
`RVController.swift` = one-shot connection). The connection, status snapshot, command frames
and the shared "started recently" memory live in `EmpirBusKit/Sources/EmpirBusKit/Remote.swift`
and are unit-tested. No background modes are used.

Connection (foreground only, no background modes): coming back from the background the app
shows its saved layout and last values immediately and always opens a fresh connection (a socket
that looks connected after a suspension is never trusted). The config refreshes over HTTP in
parallel. `EmpirBusClient` is timer-driven: every attempt has a watchdog that gives up after 5 s
without a first frame (or 20 s of silence once live; failed pings drop it at once), closes that
transport and schedules the retry on a plain timer (0.5 s, 1, 2, 4, then every 8 s), so a socket
that hangs in connect/send/receive can never leave nothing scheduled. Each attempt uses a fresh
URLSession and WebSocket task; generation and attempt counters make late callbacks harmless.
Foreground, a network path change, pull-to-refresh, tapping the status pill, and a 15 s app-level
stuck check all force an immediate reconnect. Climate's setpoint +/- shows the new value dimmed at
once and turns solid when the controller confirms (reverts after about 4 s without confirmation).
