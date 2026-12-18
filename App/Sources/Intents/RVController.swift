import Foundation
import EmpirBusKit

/// What App Intents use to talk to the RV: the same host setting, WebSocket, bootstrap and
/// command frames as the app, but one short connection per run:
/// connect → subscribe to only the channels needed → wait for their status → send → close.
/// Nothing stays connected afterwards, and the app's own (foreground-only) connection is
/// untouched.
enum RVController {
    static var defaultHost: String { RVDefaults.controllerHost }

    static var host: String { UserDefaults.standard.string(forKey: "host") ?? defaultHost }

    static var temperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: UserDefaults.standard.string(forKey: "tempUnit") ?? "") ?? .fahrenheit
    }

    /// Bundled coach profile (channel ids for lights, pump, blinds, awning, sensors).
    static let profile: CoachProfile? = {
        guard let url = Bundle.main.url(forResource: "grech-strada-ion-2026.profile", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CoachProfile.self, from: data)
    }()

    static func id(_ key: String) throws -> Int {
        guard let id = profile?.dashboard?[key] else { throw RemoteError.noReading("channel \"\(key)\" (profile missing)") }
        return id
    }

    /// Open a session subscribed to `ids`, wait for their first status, run `body`, always close.
    static func withSession<T>(ids: [Int], statusTimeout: TimeInterval = 4,
                               _ body: (RemoteSession, [Int: ChannelState]) async throws -> T) async throws -> T {
        guard let url = URL(string: "ws://\(host)/ws"), url.host != nil else { throw RemoteError.badHost(host) }
        let session = RemoteSession(wsURL: url, ids: ids)
        try await session.connect(timeout: 10)
        do {
            let states = await session.waitForStatus(ids, timeout: statusTimeout)
            let result = try await body(session, states)
            await session.close()
            return result
        } catch {
            await session.close()
            throw error
        }
    }

    /// Read-only status snapshot.
    static func status() async throws -> RVStatus {
        guard let profile else { throw RemoteError.noReading("its channel list (profile missing)") }
        return try await withSession(ids: profile.statusChannelIDs) { _, states in
            RVStatus.from(states: states, profile: profile)
        }
    }
}
