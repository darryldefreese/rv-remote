import XCTest
@testable import EmpirBusKit

final class FakeFetcher: HTTPFetching, @unchecked Sendable {
    var files: [String: Data] = [:]
    var offline = false
    var requests: [String] = []
    let lock = NSLock()
    func get(_ url: URL) async throws -> Data {
        lock.withLock { requests.append(url.lastPathComponent) }
        if offline { throw URLError(.notConnectedToInternet) }
        guard let d = files[url.lastPathComponent] else { throw HTTPStatusError(code: 404) }
        return d
    }
}

func fixture(_ name: String) throws -> Data {
    let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
    return try Data(contentsOf: url)
}

final class ConfigTests: XCTestCase {
    func testProjectInfoTolerantDecoding() throws {
        let p = try JSONDecoder().decode(ProjectInfo.self, from: fixture("projectinfo"))
        XCTAssertEqual(p.empirBusStudioConfigFileVersion, "9")
        let eura = try JSONDecoder().decode(ProjectInfo.self, from: Data(#"{"empirBusStudioConfigFileId":"x","empirBusStudioConfigFileVersion":2}"#.utf8))
        XCTAssertEqual(eura.empirBusStudioConfigFileVersion, "2")
    }

    func testLoaderCachesAndRefetchesOnVersionChange() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let f = FakeFetcher()
        f.files["projectinfo.json"] = try fixture("projectinfo")
        f.files["signal-info.json"] = try fixture("signal-info")
        let loader = ConfigLoader(baseURL: URL(string: "http://192.168.1.100:8888")!, cacheDirectory: dir, fetcher: f)

        let a = try await loader.load()
        XCTAssertEqual(a.signals.count, 298); XCTAssertFalse(a.fromCache)
        XCTAssertEqual(f.requests, ["projectinfo.json", "signal-info.json"])

        f.requests = []
        let b = try await loader.load()
        XCTAssertEqual(b.signals.count, 298)
        XCTAssertEqual(f.requests, ["projectinfo.json"])           // signal-info not refetched
        XCTAssertLessThan(b.bytesFetched, 2000)

        f.requests = []
        f.files["projectinfo.json"] = Data(String(data: try fixture("projectinfo"), encoding: .utf8)!
            .replacingOccurrences(of: #""empirBusStudioConfigFileVersion":"9""#, with: #""empirBusStudioConfigFileVersion":"10""#).utf8)
        _ = try await loader.load()
        XCTAssertEqual(f.requests, ["projectinfo.json", "signal-info.json"]) // config changed

        f.offline = true
        let c = try await loader.load()
        XCTAssertTrue(c.fromCache); XCTAssertEqual(c.signals.count, 298)

        let empty = ConfigLoader(baseURL: URL(string: "http://x")!, cacheDirectory: dir.appendingPathComponent("none"), fetcher: f)
        do { _ = try await empty.load(); XCTFail() } catch {}
    }

    func testStateCacheRoundTrip() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/state.json")
        var s = ChannelState(id: 21)
        s.apply(StatusUpdate(id: 21, family: .scalar, flags: StatusFlags(byte: 0), valueType: 14, rawValue: 50_000))
        StateCache(file: file).save([21: s])
        XCTAssertEqual(StateCache(file: file).load()[21]?.rawValue, 50_000)
    }

    func testCatalogWithGrechProfile() throws {
        let signals = try JSONDecoder().decode([Signal].self, from: fixture("signal-info"))
        let profile = try JSONDecoder().decode(CoachProfile.self, from: fixture("profile"))
        let project = try JSONDecoder().decode(ProjectInfo.self, from: fixture("projectinfo"))
        XCTAssertTrue(profile.matches(project))
        let tabs = Catalog.build(signals: signals, profile: profile)
        XCTAssertEqual(tabs.map(\.id), ["lights", "climate", "systems", "more"])
        let items = tabs.flatMap(\.sections).flatMap(\.items)
        // every signal is shown, paired, used on the dashboard, or deliberately hidden
        var covered = Set(items.map(\.id)).union(profile.hidden).union(profile.dashboard!.values)
        covered.formUnion(items.compactMap(\.pairedButton))
        covered.formUnion(items.map(\.statusChannel))
        covered.formUnion(items.flatMap { ($0.options ?? []).map(\.id) })
        XCTAssertEqual(covered, Set(signals.map(\.signalId)))
        XCTAssertFalse(tabs.flatMap(\.sections).contains { $0.name == "Other" }, "profile covers every channel")
        XCTAssertEqual(Set(items.map(\.id)).count, items.count, "no channel listed twice")
        // lights grouped by room with friendly names
        let lights = tabs[0].sections.map(\.name)
        XCTAssertEqual(lights, ["All Lights", "Living Area", "Galley", "Bathroom", "Outside"])
        let ceiling = items.first { $0.id == 13 }!
        XCTAssertEqual(ceiling.label, "Ceiling"); XCTAssertEqual(ceiling.role, .dimmer); XCTAssertEqual(ceiling.pairedButton, 14)
        // awning and blinds are tap-to-start / tap-to-stop motors, one row per motor
        let awning = items.first { $0.id == 34 }!
        XCTAssertEqual(awning.role, .motorToggle); XCTAssertEqual(awning.motorChannels, [34, 35])
        XCTAssertEqual(awning.labels, ["Extend", "Retract"])
        let blindsSection = tabs[3].sections.first { $0.name == "Blinds" }!
        XCTAssertTrue(blindsSection.allButtons)
        XCTAssertEqual(tabs.flatMap(\.sections).filter(\.allButtons).count, 1)
        XCTAssertFalse(tabs.flatMap(\.sections).contains { $0.name.lowercased().contains("shade") })
        // Master Blinds 111/112 drive Raise/Lower All; they are not a per-blind row
        let masters = blindsSection.items.filter(\.isMaster)
        XCTAssertEqual(masters.map(\.motorChannels), [[111, 112]])
        XCTAssertEqual(masters.first?.label, "All Blinds")
        XCTAssertEqual(masters.first?.labels, ["Raise", "Lower"])
        let blinds = blindsSection.items.filter { !$0.isMaster }
        XCTAssertEqual(blinds.map(\.motorChannels), [[36, 37], [40, 41], [42, 43], [38, 39], [44, 45], [109, 110], [30, 31]])
        XCTAssertTrue(blinds.allSatisfy { $0.role == .motorToggle && $0.labels == ["Up", "Down"] })
        XCTAssertEqual(blinds.filter(\.excludeFromAll).map(\.id), [30])      // door Power Screen
        XCTAssertFalse(items.map(\.label).joined().lowercased().contains("shade"))
        // no other all-blinds channel exists: only Master Blinds
        XCTAssertEqual(signals.filter { $0.description.lowercased().contains("master") }.map(\.signalId), [111, 112])
        // Home interior lights: real state from the lights, commands via 1 / 2
        XCTAssertEqual(profile.dashboard?["allInteriorOn"], 1)
        XCTAssertEqual(profile.dashboard?["allInteriorOff"], 2)
        let interior = tabs[0].sections.filter(\.interior).flatMap(\.items).map(\.id).sorted()
        XCTAssertEqual(interior, [5, 7, 8, 9, 11, 13, 17, 26])   // + pair buttons 6/12/14/18/27
        // seating stays press-and-hold, one row per motor with paired directions
        let seating = tabs[3].sections.first { $0.name == "Seating" }!
        XCTAssertEqual(seating.items.map(\.label), ["Sofa", "Driver Ottoman", "Passenger Ottoman"])
        XCTAssertEqual(seating.items.map(\.role), [.hold, .hold, .hold])
        XCTAssertEqual(seating.items.map(\.pairedButton), [108, 47, 49])
        XCTAssertEqual(seating.items.map(\.labels), [["Up", "Down"], ["Out", "In"], ["Out", "In"]])
        XCTAssertEqual(items.first { $0.id == 107 }?.role, .hold)
        // fan speeds are cycle rows; Timberline electric modes stay available off 30 A shore
        XCTAssertEqual(items.first { $0.id == 50 }?.options?.map(\.id), [54, 51, 52, 53])
        XCTAssertEqual(items.first { $0.id == 72 }?.options?.map(\.name), ["Auto", "Low", "High"])
        XCTAssertNil(items.first { $0.id == 78 }?.requires)
        XCTAssertNil(items.first { $0.id == 79 }?.requires)
        XCTAssertTrue(items.first { $0.id == 60 }!.activeWhenAvailable)
        XCTAssertEqual(profile.units?["71"], ProfileUnit(scale: 1000, unit: "°F"))
        // Timberline modes read their feedback channels
        XCTAssertEqual(items.first { $0.id == 78 }?.statusChannel, 83)
        // interior temperature is surfaced
        XCTAssertEqual(profile.dashboard?["interiorTemp"], 94)
        XCTAssertEqual(profile.dashboard?["shoreVoltage"], 251)
        XCTAssertEqual(profile.dashboard?["shoreLimit"], 237)
        XCTAssertEqual(items.first { $0.id == 231 }?.label, "AC Input Voltage")
        XCTAssertEqual(items.first { $0.id == 245 }?.label, "Shore")
        XCTAssertEqual(ShorePowerDisplay.atsVoltageChannel, 251)
        XCTAssertEqual(ShorePowerDisplay.acInputVoltageChannel, 231)
        XCTAssertEqual(ShorePowerDisplay.shoreFlagChannel, 245)
        XCTAssertEqual(profile.dashboard?["engineRPM"], 104)
        XCTAssertNil(profile.dashboard?["solarWatts"])
        XCTAssertEqual(items.first { $0.id == 87 }?.label, "Heater")
        XCTAssertEqual(signals.first { $0.signalId == 94 }?.dataItemFormatType, 22)
        // no Garmin plumbing visible
        let labels = items.map(\.label).joined(separator: "|").lowercased()
        for w in ["oem option", "hide", "global selection", "nav button"] { XCTAssertFalse(labels.contains(w), w) }
    }

    func testCatalogHeuristicWithoutProfile() throws {
        let signals = try JSONDecoder().decode([Signal].self, from: fixture("signal-info"))
        let tabs = Catalog.build(signals: signals, profile: nil)
        XCTAssertEqual(tabs.map(\.id), ["all"])
        let items = tabs[0].sections[0].items
        XCTAssertNil(items.first { $0.id == 135 })                       // OEM option hidden
        XCTAssertEqual(items.first { $0.id == 37 }?.role, .hold)
        XCTAssertEqual(items.first { $0.id == 184 }?.role, .indicator)
    }
}
