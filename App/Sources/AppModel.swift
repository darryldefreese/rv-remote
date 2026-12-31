import Foundation
import Observation
#if canImport(Network)
import Network
#endif
import EmpirBusKit

/// All app state and commands. Deliberately free of SwiftUI so it can be
/// typechecked/tested without Xcode.
@MainActor
@Observable
final class AppModel {
    // MARK: settings (persisted)
    var host: String = UserDefaults.standard.string(forKey: "host") ?? RVDefaults.controllerHost {
        didSet { UserDefaults.standard.set(host, forKey: "host") }
    }
    // A saved Settings value wins only if it is a usable address; a broken saved value (for
    // example "http:" from an earlier build's xcconfig "//" truncation) falls back to the build default.
    var roverAPIURL: String = RoverAPIURL.resolvedSetting(
        saved: UserDefaults.standard.string(forKey: "roverAPIURL"),
        buildDefault: RVDefaults.roverAPIURL
    ) {
        didSet { UserDefaults.standard.set(roverAPIURL, forKey: "roverAPIURL") }
    }
    var temperatureUnit: TemperatureUnit =
        TemperatureUnit(rawValue: UserDefaults.standard.string(forKey: "tempUnit") ?? "") ?? .fahrenheit {
        didSet { UserDefaults.standard.set(temperatureUnit.rawValue, forKey: "tempUnit") }
    }
    var hideUninstalled: Bool = UserDefaults.standard.object(forKey: "hideUninstalled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hideUninstalled, forKey: "hideUninstalled") }
    }
    var debugLog = false

    // MARK: UI state
    var tabs: [CatalogTab] = []
    var states: [Int: ChannelState] = [:]
    var connection: ConnectionState = .idle
    var lastStatusAt: Date?
    /// Bumped when the unavailable-hide grace expires so lists refresh without a new frame.
    var hideRefreshTick: Int = 0
    /// Latched from ATS Line 1 Voltage (251). Gates charger AC Input rows 231/232/233.
    var shorePresent = false
    var configNote = ""
    var profileName: String?

    // MARK: Optional Solar / Rover monitor (strictly independent of EmpirBus)
    var roverState: RoverState = .unconfigured
    private let roverClient = RoverClient()
    private var roverPollTask: Task<Void, Never>?
    /// Graceful Pi shutdown (Systems tab, Solar card). Independent of EmpirBus.
    var piShutdownState: PiShutdownState = .idle
    private var piShutdownMonitor = PiShutdownMonitor()
    private var piShutdownTimeoutTask: Task<Void, Never>?
    var bytesIn = 0
    var bytesOut = 0
    var configBytes = 0
    var frameLog: [String] = []
    var lastCommandError: String?
    /// Incremented per command sent / failed; views attach haptics to these.
    var commandCount = 0
    /// Setpoint +/- taps; the Climate header attaches an immediate light haptic to this.
    var setpointTapCount = 0
    /// Optimistic setpoint (user's unit) while taps await confirmation from channel 71.
    private(set) var optimisticSetpoint = OptimisticSetpoint(stepF: UserDefaults.standard.double(forKey: "setpointStepF"))
    var commandErrorCount = 0
    /// Set when a motor start needs confirmation (awning only; blinds start at once). The view shows a confirmationDialog.
    var pendingMotorStart: (item: CatalogItem, action: MotorToggle.Action)?
    /// Ticks once a second while any motor looks busy, so blinking-status "moving"
    /// detection and the Stop button's state stay fresh.
    var motorClock = Date()

    // MARK: internals
    private var client: EmpirBusClient?
    private var eventsTask: Task<Void, Never>?
    private var configTask: Task<Void, Never>?
    private var stuckWatchdog: Task<Void, Never>?
    private var connectionSince = Date()
    private var wentToBackground = false
    private var lifecycle: Task<Void, Never>?
    #if canImport(Network)
    private var pathMonitor: NWPathMonitor?
    private var pathSignature: String?
    #endif
    private var profile: CoachProfile?
    private var gateOf: [Int: Int] = [:]
    private var signalsByID: [Int: Signal] = [:]
    private var itemsByID: [Int: CatalogItem] = [:]
    private var subscribeIDs: [Int] = []
    private var givenIDs: [Int] = []      // ids the live client was last configured with
    private var holdTasks: [Int: Task<Void, Never>] = [:]
    private var heldItems: [Int: CatalogItem] = [:]
    private var lastDimSent: [Int: Date] = [:]
    private var hideRefreshTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var units: [Int: ProfileUnit] = [:]
    /// motor row id -> (direction channel, when) started from this app
    private var lastStarted: [Int: (channel: Int, at: Date)] = [:]
    /// Blinds/awning take well under this to reach the end of travel (assumed).
    private let motorRunMemory: TimeInterval = 120
    private var motorTicker: Task<Void, Never>?
    private var setpointTimeout: Task<Void, Never>?
    let setpointConfirmWindow: TimeInterval = 4

    private let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("RVRemote", isDirectory: true)
    }()
    private var safeHost: String { host.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_") }
    private var stateCache: StateCache { StateCache(file: supportDir.appendingPathComponent("state-\(safeHost).json")) }
    private var configDir: URL { supportDir.appendingPathComponent("config-\(safeHost)", isDirectory: true) }
    private var baseURL: URL? { URL(string: "http://\(host)") }
    private var wsURL: URL? { URL(string: "ws://\(host)/ws") }

    init() {
        profile = Self.loadBundledProfile()
        for (opt, ids) in profile?.optionGates ?? [:] { for id in ids { gateOf[id] = Int(opt) } }
    }

    static func loadBundledProfile() -> CoachProfile? {
        guard let url = Bundle.main.url(forResource: "grech-strada-ion-2026.profile", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CoachProfile.self, from: data)
    }

    // MARK: lifecycle

    /// Run lifecycle work strictly in order (stop → start → …). The old code fired the stop in a
    /// detached Task, which could land after the resume's start and leave the client stopped.
    private func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let previous = lifecycle
        lifecycle = Task { @MainActor in
            await previous?.value
            await op()
        }
    }

    /// Foreground: show cached layout and last-known values at once, open the socket
    /// immediately, and refresh the config over HTTP in parallel (it used to run first, with a
    /// 20 s timeout, delaying the socket after every resume).
    func becameActive() {
        startRoverPolling()
        if states.isEmpty { states = stateCache.load() }     // last-known values, instantly
        guard let baseURL else { configNote = "Invalid controller address"; return }
        let loader = ConfigLoader(baseURL: baseURL, cacheDirectory: configDir, fetcher: URLSessionFetcher(timeout: 8))
        if tabs.isEmpty, let cached = loader.cached() { apply(config: cached) }
        startPathMonitor()
        startStuckWatchdog()
        let afterBackground = wentToBackground
        wentToBackground = false
        let haveLayout = !subscribeIDs.isEmpty
        if haveLayout { enqueue { [weak self] in await self?.startClient(forceFresh: true, afterBackground: afterBackground) } }
        configTask?.cancel()
        configTask = Task { [weak self] in
            guard let self else { return }
            do {
                let cfg = try await loader.load()
                if Task.isCancelled { return }
                let changed = Set(cfg.signals.map(\.signalId)) != Set(self.subscribeIDs)
                self.apply(config: cfg)
                self.configBytes = cfg.bytesFetched
                self.configNote = cfg.fromCache ? "Controller unreachable; showing saved layout" : ""
                // Only reconnect for a new layout (or first-ever launch); otherwise the socket is already up.
                if !haveLayout || changed { self.enqueue { [weak self] in await self?.startClient(forceFresh: true) } }
            } catch {
                if Task.isCancelled { return }
                self.configNote = "Can't reach \(self.host). Is Tailscale on?"
                if !haveLayout { self.enqueue { [weak self] in await self?.startClient(forceFresh: true) } }
            }
        }
    }

    func enteredBackground() {
        stopRoverPolling()
        releaseAllHolds()
        configTask?.cancel()
        stopPathMonitor()
        stuckWatchdog?.cancel(); stuckWatchdog = nil
        wentToBackground = true
        let c = client       // capture now: reconnectWithNewHost() nils `client` right after this
        enqueue { await c?.stop() }
        stateCache.save(states)
    }

    /// Pull-to-refresh: drop the socket and reconnect (fresh full status dump).
    func reconnect() async {
        Task { await refreshRover() }
        forceReconnect()
        await lifecycle?.value
    }

    // MARK: Optional Solar / Rover polling (decoupled from EmpirBus)

    /// Starts (or restarts) independent polling for the read-only Pi Rover API.
    /// Normally every 60 s; faster while a Pi shutdown is in progress or waiting for the Pi to return.
    /// Never blocks EmpirBus or app UI; stops cleanly when the URL is blank.
    func startRoverPolling() {
        roverPollTask?.cancel()
        roverPollTask = nil
        guard let url = RoverAPIURL.normalize(roverAPIURL) else {
            roverState = .unconfigured
            piShutdownTimeoutTask?.cancel()
            piShutdownTimeoutTask = nil
            return
        }
        if case .unconfigured = roverState {
            roverState = .loading(lastKnown: nil, history: [])
        }
        roverPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let generation = self.piShutdownMonitor.pollGeneration
                let state = await self.roverClient.fetchSnapshot(baseURL: url)
                if Task.isCancelled { return }
                self.applyRoverSnapshot(state, generation: generation)
                try? await Task.sleep(nanoseconds: self.piShutdownMonitor.pollIntervalNanoseconds)
            }
        }
        schedulePiShutdownTimeoutIfNeeded()
    }

    func stopRoverPolling() {
        piShutdownMonitor.noteWatchInterrupted()
        roverPollTask?.cancel()
        roverPollTask = nil
        piShutdownTimeoutTask?.cancel()
        piShutdownTimeoutTask = nil
    }

    func refreshRover() async {
        guard let url = RoverAPIURL.normalize(roverAPIURL) else {
            roverState = .unconfigured
            return
        }
        if case .unconfigured = roverState {
            roverState = .loading(lastKnown: nil, history: [])
        }
        let generation = piShutdownMonitor.pollGeneration
        let state = await roverClient.fetchSnapshot(baseURL: url)
        applyRoverSnapshot(state, generation: generation)
    }

    /// Sends the confirmed graceful-shutdown request to the Pi. Only called after the user confirms.
    func shutDownPi() async {
        guard let url = RoverAPIURL.normalize(roverAPIURL) else { return }
        guard piShutdownMonitor.beginSending() else { return }
        publishPiShutdownState()
        switch await roverClient.requestShutdown(baseURL: url) {
        case .accepted:
            piShutdownMonitor.requestAccepted()
            publishPiShutdownState()
            // Poll immediately and faster until the Pi stops answering.
            startRoverPolling()
        case .failed(let message):
            piShutdownMonitor.requestFailed(message)
            publishPiShutdownState()
        }
    }

    func updateRoverAPIURL(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        roverAPIURL = cleaned
        Task {
            await roverClient.resetCache()
            roverState = .unconfigured
            piShutdownMonitor.reset()
            publishPiShutdownState()
            startRoverPolling()
        }
    }

    private func applyRoverSnapshot(_ state: RoverState, generation: Int) {
        roverState = state
        piShutdownMonitor.applyPoll(reachable: state.piIsReachable, generation: generation)
        if piShutdownMonitor.hasTimedOut() {
            piShutdownMonitor.applyTimeout(reachable: state.piIsReachable)
        }
        publishPiShutdownState()
        if case .shuttingDown = piShutdownMonitor.state {
            schedulePiShutdownTimeoutIfNeeded()
        } else {
            piShutdownTimeoutTask?.cancel()
            piShutdownTimeoutTask = nil
        }
    }

    private func publishPiShutdownState() {
        piShutdownState = piShutdownMonitor.state
    }

    private func schedulePiShutdownTimeoutIfNeeded() {
        piShutdownTimeoutTask?.cancel()
        piShutdownTimeoutTask = nil
        guard case .shuttingDown = piShutdownMonitor.state, let acceptedAt = piShutdownMonitor.acceptedAt else { return }
        let remaining = PiShutdownMonitor.offlineTimeout - Date().timeIntervalSince(acceptedAt)
        piShutdownTimeoutTask = Task { [weak self] in
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
            guard let self, !Task.isCancelled else { return }
            guard case .shuttingDown = self.piShutdownMonitor.state else { return }
            guard let url = RoverAPIURL.normalize(self.roverAPIURL) else { return }
            let generation = self.piShutdownMonitor.pollGeneration
            let state = await self.roverClient.fetchSnapshot(baseURL: url)
            if Task.isCancelled { return }
            self.applyRoverSnapshot(state, generation: generation)
        }
    }

    /// Reconnect right now, whatever state the client is in (connecting, hung, waiting, "connected"
    /// but dead). Used by pull-to-refresh, tapping the status pill, path changes and the stuck watchdog.
    func forceReconnect() {
        connectionSince = Date()
        enqueue { [weak self] in await self?.client?.restart() }
    }

    /// Safety net on top of the client's own watchdog: if we have been active for a while and the
    /// connection is still not live after 15 s (stuck connecting, or waiting longer than any backoff),
    /// restart it. Cheap, and means "nothing is scheduled" can't persist at the app level either.
    private func startStuckWatchdog() {
        guard stuckWatchdog == nil else { return }
        connectionSince = Date()
        stuckWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.client != nil, self.connection != .connected,
                   Date().timeIntervalSince(self.connectionSince) > 15 {
                    self.forceReconnect()
                }
            }
        }
    }

    func reconnectWithNewHost() {
        enteredBackground()
        client = nil
        eventsTask?.cancel(); eventsTask = nil
        tabs = []; states = [:]; lastStatusAt = nil; shorePresent = false
        subscribeIDs = []
        becameActive()
    }

    func clearConfigCache() {
        try? FileManager.default.removeItem(at: configDir)
        reconnectWithNewHost()
    }

    private func apply(config: LoadedConfig) {
        let matching = (profile?.matches(config.project) ?? false) ? profile : nil
        profileName = matching?.profileName
        signalsByID = Dictionary(config.signals.map { ($0.signalId, $0) }, uniquingKeysWith: { a, _ in a })
        tabs = Catalog.build(signals: config.signals, profile: matching)
        itemsByID = Dictionary(tabs.flatMap(\.sections).flatMap(\.items).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        dashboard = matching?.dashboard ?? [:]
        units = Dictionary((matching?.units ?? [:]).compactMap { k, v in Int(k).map { ($0, v) } },
                           uniquingKeysWith: { a, _ in a })
        subscribeIDs = config.signals.map(\.signalId)
    }

    private(set) var dashboard: [String: Int] = [:]

    /// Open (or re-open) the socket. `forceFresh` restarts unless a healthy connection is already up,
    /// which also resets the retry backoff. Always runs inside the ordered lifecycle queue.
    private func startClient(forceFresh: Bool, afterBackground: Bool = false) async {
        guard let wsURL else { return }
        if let client {
            let idsChanged = givenIDs != subscribeIDs
            givenIDs = subscribeIDs
            await client.update(url: wsURL, signalIDs: subscribeIDs)
            // Coming back from the background the socket can look "connected" while iOS has frozen or
            // killed it, so never trust the state there: always reconnect. Only a brief inactive→active
            // blip (no background) with fresh traffic keeps the live connection.
            if !afterBackground, !idsChanged, await client.state == .connected,
               let age = await client.secondsSinceLastReceive(), age < 5 { return }
            if forceFresh { await client.restart() } else { await client.start() }
            return
        }
        let c = EmpirBusClient(url: wsURL, signalIDs: subscribeIDs)
        givenIDs = subscribeIDs
        client = c
        eventsTask = Task { [weak self] in
            for await e in c.events { self?.handle(e) }
        }
        await c.start()
    }

    // MARK: network path (optional extra: reconnect promptly when Wi-Fi/cellular/Tailscale path changes)

    private func startPathMonitor() {
        #if canImport(Network)
        guard pathMonitor == nil else { return }
        let m = NWPathMonitor()
        pathMonitor = m
        pathSignature = nil
        m.pathUpdateHandler = { [weak self] path in
            let sig = "\(path.status)-" + path.availableInterfaces.map { "\($0.type)" }.sorted().joined(separator: ",")
            let usable = path.status == .satisfied
            Task { @MainActor [weak self] in self?.pathChanged(signature: sig, usable: usable) }
        }
        m.start(queue: DispatchQueue(label: "rvremote.path"))
        #endif
    }

    private func stopPathMonitor() {
        #if canImport(Network)
        pathMonitor?.cancel()
        pathMonitor = nil
        pathSignature = nil
        #endif
    }

    #if canImport(Network)
    private func pathChanged(signature: String, usable: Bool) {
        defer { pathSignature = signature }
        guard let previous = pathSignature, previous != signature, usable, pathMonitor != nil else { return }  // first callback is just the baseline
        forceReconnect()          // regardless of the current state (connecting/hung/"connected")
    }
    #endif

    private func handle(_ e: ClientEvent) {
        switch e {
        case .state(let s):
            if s != connection { connectionSince = Date() }
            connection = s
            if s != .connected { releaseAllHolds(sendRelease: false) }
        case .status(let u):
            var st = states[u.id] ?? ChannelState(id: u.id)
            st.apply(u)
            states[u.id] = st
            if st.unavailable, st.lastAvailableAt != nil, isSensorChannel(u.id) { scheduleHideRefresh() }
            updateShorePresent()
            if u.id == dashboard["setpoint"] { setpointStatusArrived() }
            if st.onChangedAt != nil, motorItem(containing: u.id) != nil { startMotorTicker() }
            lastStatusAt = Date()
            scheduleSave()
        case .traffic(let i, let o):
            bytesIn = i; bytesOut = o
        case .frame(let out, let text):
            guard debugLog else { return }
            frameLog.append((out ? "→ " : "← ") + text)
            if frameLog.count > 300 { frameLog.removeFirst(frameLog.count - 300) }
        }
    }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self else { return }
            self.stateCache.save(self.states)
            self.saveTask = nil
        }
    }

    /// After a channel that had been available goes unavailable, refresh the lists when the
    /// grace period ends so the row actually hides if the 0x80 bit stayed set. The deadline is
    /// `lastAvailableAt + grace`, not "now + grace", so a stream of unavailable frames does
    /// not keep pushing the hide out.
    private func scheduleHideRefresh() {
        hideRefreshTask?.cancel()
        let grace = ChannelState.unavailableHideGrace
        let now = Date()
        var wait = grace
        for st in states.values {
            guard st.unavailable, let t = st.lastAvailableAt else { continue }
            wait = min(wait, max(0, grace - now.timeIntervalSince(t)))
        }
        hideRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((wait + 0.05) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.hideRefreshTick += 1
        }
    }

    private func updateShorePresent() {
        let shoreID = id("shoreVoltage") ?? ShorePowerDisplay.atsVoltageChannel
        let atsUnavailable = states[shoreID]?.unavailable == true
        let v = atsUnavailable ? nil : number(shoreID)
        let next = ShorePresence.isPresent(voltage: v, previously: shorePresent,
                                           atsUnavailable: atsUnavailable,
                                           acInputVoltage: number(ShorePowerDisplay.acInputVoltageChannel),
                                           shoreFlagOn: shoreFlagOn)
        if next != shorePresent { shorePresent = next }
    }

    /// Shore indicator 245: true/false when the channel is available, otherwise unknown.
    var shoreFlagOn: Bool? {
        guard let st = states[ShorePowerDisplay.shoreFlagChannel], !st.unavailable else { return nil }
        return st.on
    }

    // MARK: queries

    var isConnected: Bool { connection == .connected }

    /// Visibility, mirroring what the Garmin screen shows (capture 2026-11-30):
    /// - OEM option flag OFF = not installed (142 "D/S Front Shade" OFF and its 44/45 report unavailable).
    /// - A channel reporting the 0x80 "unavailable" bit is hidden by the Garmin screen
    ///   (e.g. A/C fan buttons while the A/C is off). Channel 90 is 30 A shore availability;
    ///   Timberline Electric / Diesel + Electric stay listed either way.
    ///   Sensor readings that were available hide only after 60 s of continuous
    ///   unavailability (tanks, battery, time remaining, voltages). Controls, modes,
    ///   cycles, and fan-speed layers follow the 0x80 bit immediately.
    /// - `requiresShore`: charger AC Input 231/232/233 and AC Passthrough 241 follow ATS
    ///   line voltage 251 (shore present), ignoring their own 0x80 flap when unplugged.
    /// - `alwaysVisible`: Calling for Cool/Heat (184/185) stay listed and show as off
    ///   when the 0x80 bit is set or the A/C is off.
    /// - `requires`: hide unless that channel is available (Turbo needs 72). Instant, no
    ///   sensor grace. Timberline Electric / Diesel + Electric do not require 90.
    /// - Sensors with a placeholder value (water temperature 3.7 K) are hidden.
    func isVisible(_ item: CatalogItem) -> Bool {
        RowVisibility.isVisible(
            hideUninstalled: hideUninstalled,
            optionOff: gateOf[item.id].map { states[$0]?.on == false } ?? false,
            requiredState: item.requires.flatMap { states[$0] },
            requiresShore: item.requiresShore,
            shorePresent: shorePresent,
            alwaysVisible: item.alwaysVisible,
            activeWhenAvailable: item.activeWhenAvailable,
            role: item.role,
            state: states[item.id],
            displayText: item.role == .sensor ? text(item.id) : nil
        )
    }

    func visibleItems(_ section: CatalogSection) -> [CatalogItem] { section.items.filter(isVisible) }

    /// Row title. MultiPlus 205/206 switch to their unplugged label when shore is absent.
    func displayLabel(_ item: CatalogItem) -> String { item.displayLabel(shorePresent: shorePresent) }

    func tab(_ id: String) -> CatalogTab? { tabs.first { $0.id == id } }

    func id(_ key: String) -> Int? { dashboard[key] }

    func isOn(_ id: Int?) -> Bool {
        guard let id, let st = states[id] else { return false }
        return st.on == true && !st.unavailable
    }

    func isActive(_ item: CatalogItem) -> Bool { states[item.statusChannel]?.on == true }

    /// Indicator lamp: normally the on-bit; unavailable counts as off (Calling for Cool/Heat).
    /// `active: "available"` lamps light when available (MaxxAir lid transition).
    func indicatorOn(_ item: CatalogItem) -> Bool {
        guard let st = states[item.id] else { return false }
        if item.activeWhenAvailable { return !st.unavailable }
        return st.on == true && !st.unavailable
    }

    /// Cycle rows: the current option is the one display channel that is available.
    func currentOption(_ item: CatalogItem) -> ProfileOption? {
        item.currentOption(in: states)
    }

    private func formatType(_ id: Int) -> Int { signalsByID[id]?.dataItemFormatType ?? 0 }

    private func isSensorChannel(_ id: Int) -> Bool {
        if let item = tabs.flatMap(\.sections).flatMap(\.items).first(where: { $0.id == id }) {
            return item.role == .sensor
        }
        return signalsByID[id]?.family == .scalar
    }

    /// Garmin-only secondary alternator snapshot (channel 104 RPM + house battery 218/219/225).
    /// Independent of the optional Raspberry Pi / Rover API.
    var alternator: AlternatorSnapshot {
        let rpmID = id("engineRPM") ?? AlternatorSnapshot.engineRPMChannel
        return AlternatorSnapshot.assemble(
            rpm: AlternatorSnapshot.engineRPM(from: states[rpmID]),
            houseVoltage: number(id("batteryVoltage")),
            houseCurrent: number(id("batteryCurrent")),
            reportedPowerW: number(id("batteryPower")),
            shorePresent: shorePresent
        )
    }

    /// Converted numeric value: °C for temperatures, % for tank/SOC, volts, amps.
    func number(_ id: Int?) -> Double? {
        guard let id, let st = states[id] else { return nil }
        if let u = units[id] {
            guard let raw = st.rawValue, !st.isEffectivelyUnavailable() else { return nil }
            return u.value(raw: raw)
        }
        return st.converted(fallbackType: formatType(id))
    }

    /// Display string for any sensor ("72.0 °F", "88 %", "13.28 V"; raw integer if unscaled).
    func text(_ id: Int?) -> String {
        guard let id, let st = states[id] else { return "—" }
        // Systems ▸ Battery ▸ Power: signed net watts from EmpirBus V × I (225 fallback).
        if id == (dashboard["batteryPower"] ?? AlternatorSnapshot.housePowerChannel) {
            if st.isEffectivelyUnavailable() { return "—" }
            return alternator.powerText
        }
        if let u = units[id] {
            guard let raw = st.rawValue, !st.isEffectivelyUnavailable() else { return "—" }
            return u.format(raw: raw, temperature: temperatureUnit)
        }
        return st.formatted(fallbackType: formatType(id), temperature: temperatureUnit) ?? "—"
    }

    func hasKnownUnit(_ id: Int) -> Bool {
        if units[id] != nil { return true }
        return states[id]?.hasKnownUnit(fallbackType: formatType(id)) ?? (formatType(id) != 0)
    }

    /// Temperature in the user's unit, for the big readouts.
    func temperature(_ id: Int?) -> Double? {
        guard let id, let st = states[id] else { return nil }
        if let u = units[id] {
            guard let raw = st.rawValue, !st.isEffectivelyUnavailable(), u.unit.hasPrefix("°") else { return nil }
            return u.display(raw: raw, temperature: temperatureUnit)?.0
        }
        guard (st.valueType ?? formatType(id)) == 22, let c = number(id) else { return nil }
        return temperatureUnit == .fahrenheit ? ValueFormatter.celsiusToFahrenheit(c) : c
    }

    var temperatureSymbol: String { temperatureUnit == .fahrenheit ? "°F" : "°C" }

    // MARK: commands

    private func family(_ id: Int) -> ChannelFamily? {
        states[id]?.family ?? signalsByID[id]?.family     // live family beats the catalogue
    }

    private func send(_ f: Frame, haptic: Bool = true) async {
        guard let client else { return }
        if await client.send(f) {
            lastCommandError = nil
            if haptic { commandCount += 1 }
        } else {
            lastCommandError = "Not connected. Command not sent."
            commandErrorCount += 1
        }
    }

    private func pressRelease(_ id: Int, haptic: Bool = true) async {
        await send(Commands.momentary(id, pressed: true), haptic: haptic)
        try? await Task.sleep(nanoseconds: 150_000_000)
        await send(Commands.momentary(id, pressed: false), haptic: haptic)
    }

    func setSwitch(_ id: Int, on: Bool) {
        let fam = family(id)
        Task {
            if fam == .momentary {
                guard states[id]?.on != on else { return }    // one press toggles (inferred)
                await pressRelease(id)
            } else {
                await send(Commands.toggle(id, on: on))
            }
        }
    }

    /// Tap action for buttons and modes (and dashboard shortcuts).
    func tap(_ id: Int, haptic: Bool = true) {
        let fam = family(id)
        Task {
            if fam == .toggle { await send(Commands.toggleAction(id), haptic: haptic) }   // as the Garmin client does
            else { await pressRelease(id, haptic: haptic) }
        }
    }

    // MARK: Setpoint (optimistic)

    /// Confirmed setpoint (channel 71) in the user's unit.
    var setpointValue: Double? { temperature(id("setpoint")) }

    /// What the Climate header shows: the pending (dimmed) value while taps await confirmation,
    /// otherwise the controller's value.
    var setpointDisplay: (text: String, pending: Bool) {
        if let p = optimisticSetpoint.pending { return (Self.temperatureText(p, unit: temperatureUnit), true) }
        return (text(id("setpoint")), false)
    }

    static func temperatureText(_ v: Double, unit: TemperatureUnit) -> String {
        unit == .fahrenheit ? String(format: "%.0f °F", v) : String(format: "%.1f °C", v)
    }

    /// One tap of the setpoint +/-. Updates the UI at once (dimmed pending value, haptic trigger),
    /// sends the real press, and starts/extends a ~4 s confirmation window. Quick taps accumulate on
    /// the pending value: 72 → 73 → 74, each also sent to the controller.
    func nudgeSetpoint(up: Bool) {
        guard id("setpoint") != nil, let button = id(up ? "setpointUp" : "setpointDown") else { return }
        setpointTapCount += 1
        if optimisticSetpoint.tap(up: up, current: setpointValue, unit: temperatureUnit) { armSetpointTimeout() }
        tap(button, haptic: false)
    }

    private func armSetpointTimeout() {
        setpointTimeout?.cancel()
        setpointTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.setpointConfirmWindow ?? 4) * 1e9))
            guard !Task.isCancelled else { return }
            self?.optimisticSetpoint.clear()      // no confirmation: revert to the real value
            self?.setpointTimeout = nil
        }
    }

    /// Called for each status update of the setpoint channel.
    private func setpointStatusArrived() {
        guard let cur = setpointValue else { return }
        switch optimisticSetpoint.statusArrived(current: cur, unit: temperatureUnit) {
        case .confirmed:
            setpointTimeout?.cancel(); setpointTimeout = nil
            UserDefaults.standard.set(optimisticSetpoint.stepF, forKey: "setpointStepF")
        case .progress: armSetpointTimeout()
        case .none: break
        }
    }

    // Dimmers
    func dimmerOn(_ item: CatalogItem) -> Bool {
        if let b = item.pairedButton, let on = states[b]?.on { return on }
        return states[item.id]?.on ?? false
    }

    func dimPercent(_ item: CatalogItem) -> Double? {
        states[item.id]?.dimLevel.map { Double($0) / 10 }
    }

    func setDimmerPower(_ item: CatalogItem, on: Bool) {
        if let b = item.pairedButton { setSwitch(b, on: on) }
        else { Task { await send(Commands.dim(item.id, level: on ? 1000 : 0)) } }
    }

    func dim(_ item: CatalogItem, percent: Double, final: Bool) {
        let now = Date()
        if !final, let last = lastDimSent[item.id], now.timeIntervalSince(last) < 0.4 { return }
        lastDimSent[item.id] = now
        let level = Int((percent * 10).rounded())
        Task { await send(Commands.dim(item.id, level: level)) }
    }

    // Tap-to-start / tap-to-stop motors: awning (toggle family) and blinds (momentary).
    // One row per motor: item.id = first direction, item.pairedButton = second.

    func motorItem(containing id: Int) -> CatalogItem? {
        itemsByID.values.first { $0.role == .motorToggle && $0.motorChannels.contains(id) }
    }

    private func remembered(_ item: CatalogItem) -> Int? {
        if let l = lastStarted[item.id] {
            return Date().timeIntervalSince(l.at) < motorRunMemory ? l.channel : nil
        }
        return MotorMemory().recent(item: item.id)      // e.g. started by a Shortcut
    }

    /// Direction this app started recently (status may not show movement).
    func lastStartedDirection(_ item: CatalogItem) -> Int? { _ = motorClock; return remembered(item) }

    /// Direction that status says is moving (on, or blinking), if any.
    func runningDirection(_ item: CatalogItem) -> Int? {
        _ = motorClock
        return MotorToggle.runningChannel(in: item.motorChannels, states: states)
    }

    /// Moving per status, or started from this app recently (status not confirmed yet).
    func motorBusy(_ item: CatalogItem) -> Bool { runningDirection(item) != nil || remembered(item) != nil }

    func motorIsRunning(id: Int?) -> Bool { id.flatMap(motorItem(containing:)).map(runningDirection) != nil }

    func directionLabel(_ item: CatalogItem, _ channel: Int) -> String {
        let i = item.motorChannels.firstIndex(of: channel) ?? 0
        let l = item.labels ?? ["Extend", "Retract"]
        return i < l.count ? l[i] : "Direction \(i + 1)"
    }

    func motorActionTitle(_ item: CatalogItem, _ action: MotorToggle.Action) -> String {
        "\(directionLabel(item, action.channel)) \(displayLabel(item))"
    }

    func motorTap(_ item: CatalogItem, direction: Int) {
        let action = MotorToggle.action(tapped: direction, group: item.motorChannels, states: states,
                                        lastStarted: remembered(item))
        if action.needsConfirmation(family: family(action.channel)) {
            pendingMotorStart = (item, action)            // view confirms, then confirmMotorStart()
        } else {
            sendMotor(item, action)                       // stop is immediate
        }
    }

    /// Dashboard: tap a direction channel by id.
    func motorTap(id: Int) { if let item = motorItem(containing: id) { motorTap(item, direction: id) } }

    func confirmMotorStart() {
        guard let p = pendingMotorStart else { return }
        pendingMotorStart = nil
        // Re-evaluate in case status changed while the dialog was up.
        let action = MotorToggle.action(tapped: p.action.channel, group: p.item.motorChannels, states: states,
                                        lastStarted: remembered(p.item))
        sendMotor(p.item, action)
    }

    private func sendMotor(_ item: CatalogItem, _ action: MotorToggle.Action) {
        let frames = recordMotor(item, action)
        Task { await sendFrames(frames) }
    }

    /// Bookkeeping for a start/stop; returns the frames to send.
    private func recordMotor(_ item: CatalogItem, _ action: MotorToggle.Action) -> [Frame] {
        switch action {
        case .start(let ch): lastStarted[item.id] = (ch, Date()); MotorMemory().record(item: item.id, channel: ch); startMotorTicker()
        case .stop: lastStarted[item.id] = nil; MotorMemory().record(item: item.id, channel: nil)
        }
        return action.frames(family: family(action.channel))
    }

    private func sendFrames(_ frames: [Frame]) async {
        for (i, f) in frames.enumerated() {
            if i > 0 { try? await Task.sleep(nanoseconds: 150_000_000) }   // press → release
            await send(f)
        }
    }

    // MARK: Raise All / Lower All (Blinds; tap the same one again to stop)
    // The controller's Master Blinds channels (111 up / 112 down) move every blind at once,
    // exactly like the Garmin web app. Do not fan out per-blind taps: each individual blind
    // command stops the blind started before it (confirmed on the coach, 2026-11-30).

    /// The section offering all-buttons (Blinds), for Home.
    var allButtonsSection: CatalogSection? { tabs.flatMap(\.sections).first { $0.allButtons } }

    /// The Seating section (press-and-hold sofa & ottomans), for Home.
    var seatingSection: CatalogSection? {
        tabs.flatMap(\.sections).first { $0.name.caseInsensitiveCompare("Seating") == .orderedSame }
    }

    /// The Master Blinds row (hidden if Motorized Blinds is not installed).
    func groupMaster(_ section: CatalogSection) -> CatalogItem? {
        visibleItems(section).first { $0.isMaster && $0.role == .motorToggle }
    }

    /// Per-blind rows (the master row is shown as the all-buttons instead).
    func rowItems(_ section: CatalogSection) -> [CatalogItem] {
        visibleItems(section).filter { !$0.isMaster }
    }

    /// Visible individual blinds (not the master, not the door Power Screen), for "N blinds".
    func groupMembers(_ section: CatalogSection) -> [CatalogItem] {
        rowItems(section).filter { $0.role == .motorToggle && !$0.excludeFromAll }
    }

    func groupBusy(_ section: CatalogSection) -> Bool {
        (groupMaster(section).map(motorBusy) ?? false) || groupMembers(section).contains(where: motorBusy)
    }

    // MARK: Timberline (Home + Climate). Logic lives in EmpirBusKit (shared with Shortcuts).

    /// nil when the Timberline is off (81) and nothing is burning or heating.
    var timberline: TimberlineStatus? { TimberlineStatus.from(states: states, dashboard: dashboard) }

    // MARK: Interior lights (Home)
    // Channels 1 (All Interior ON) and 2 (All Interior OFF) never report "on" (capture
    // 2026-11-30), so the real state comes from the lights themselves: switches by their
    // own bit, dimmers by their paired on/off button.

    func interiorLights() -> [CatalogItem] {
        (tab("lights")?.sections ?? []).filter(\.interior).flatMap(visibleItems)
            .filter { $0.role == .switch || $0.role == .dimmer }
    }

    func lightIsOn(_ item: CatalogItem) -> Bool {
        item.role == .dimmer ? dimmerOn(item) : isOn(item.id)
    }

    var interiorLightsOnCount: Int { interiorLights().filter(lightIsOn).count }

    /// true -> All Interior ON (1), false -> All Interior OFF (2)
    func setAllInteriorLights(on: Bool) {
        if let id = id(on ? "allInteriorOn" : "allInteriorOff") { tap(id) }
    }

    private func startMotorTicker() {
        guard motorTicker == nil else { return }
        motorTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.motorClock = Date()
                let busy = self.itemsByID.values.contains { $0.role == .motorToggle && self.motorBusy($0) }
                if !busy { self.motorTicker = nil; return }
            }
        }
    }

    // Press-and-hold motors (seating). Release on touch-up, row disappear,
    // backgrounding, or after holdMaxSeconds.
    func holdBegan(_ item: CatalogItem) {
        guard heldItems[item.id] == nil else { return }
        heldItems[item.id] = item
        let fam = family(item.id)
        Task { await send(fam == .toggle ? Commands.toggle(item.id, on: true) : Commands.momentary(item.id, pressed: true)) }
        let maxHold = profile?.holdMaxSeconds ?? 30
        holdTasks[item.id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(maxHold * 1e9))
            if !Task.isCancelled { self?.holdEnded(item) }
        }
    }

    func holdEnded(_ item: CatalogItem) {
        guard heldItems.removeValue(forKey: item.id) != nil else { return }
        holdTasks.removeValue(forKey: item.id)?.cancel()
        let fam = family(item.id)
        Task { await send(fam == .toggle ? Commands.toggle(item.id, on: false) : Commands.momentary(item.id, pressed: false)) }
    }

    func isHeld(_ item: CatalogItem) -> Bool { isHeld(id: item.id) }

    func isHeld(id: Int) -> Bool { heldItems[id] != nil }

    func releaseAllHolds(sendRelease: Bool = true) {
        for item in heldItems.values {
            if sendRelease { holdEnded(item) }
            else { heldItems[item.id] = nil; holdTasks.removeValue(forKey: item.id)?.cancel() }
        }
    }
}

