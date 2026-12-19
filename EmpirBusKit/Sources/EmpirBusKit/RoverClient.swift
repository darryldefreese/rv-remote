import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Transport abstraction so RoverClient can be tested offline without real sockets.
public protocol RoverTransport: Sendable {
    func get(url: URL) async throws -> (Data, Int)
}

/// Dedicated ephemeral URLSession with short, non-blocking timeouts so an offline Pi
/// never delays EmpirBus or app UI.
public final class URLSessionRoverTransport: RoverTransport, @unchecked Sendable {
    private let session: URLSession

    public init(requestTimeout: TimeInterval = 4, resourceTimeout: TimeInterval = 8) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        #if !os(Linux)
        config.waitsForConnectivity = false
        #endif
        self.session = URLSession(configuration: config)
    }

    public func get(url: URL) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }
}

/// High-level UI state for the optional Solar / Rover card.
public enum RoverState: Equatable, Sendable {
    case unconfigured
    case loading(lastKnown: RoverLatest?, history: [RoverHistoryPoint])
    case loaded(latest: RoverLatest, history: [RoverHistoryPoint], fetchedAt: Date)
    case offline(lastKnown: RoverLatest?, history: [RoverHistoryPoint], message: String)

    public var latest: RoverLatest? {
        switch self {
        case .unconfigured: return nil
        case .loading(let latest, _): return latest
        case .loaded(let latest, _, _): return latest
        case .offline(let latest, _, _): return latest
        }
    }

    public var history: [RoverHistoryPoint] {
        switch self {
        case .unconfigured: return []
        case .loading(_, let history): return history
        case .loaded(_, let history, _): return history
        case .offline(_, let history, _): return history
        }
    }
}

/// Strictly read-only client for the Pi Rover Boost HTTP API.
/// Completely independent of EmpirBusClient.
public actor RoverClient {
    private let transport: RoverTransport
    private let decoder = JSONDecoder()
    private var lastKnown: RoverLatest?
    private var lastHistory: [RoverHistoryPoint] = []

    public init(transport: RoverTransport = URLSessionRoverTransport()) {
        self.transport = transport
    }

    public func resetCache() {
        lastKnown = nil
        lastHistory = []
    }

    public func fetchSnapshot(baseURL: URL, hours: Int = 24, now: Date = Date()) async -> RoverState {
        let latestURL = RoverAPIURL.latestURL(from: baseURL)
        let historyURL = RoverAPIURL.historyURL(from: baseURL, hours: hours)

        async let latestResult = fetchLatest(url: latestURL)
        async let historyResult = fetchHistory(url: historyURL)

        let latestOutcome = await latestResult
        let historyOutcome = await historyResult

        if case .success(let points) = historyOutcome {
            lastHistory = points
        }

        switch latestOutcome {
        case .success(let latest):
            lastKnown = latest
            return .loaded(latest: latest, history: lastHistory, fetchedAt: now)
        case .failure(let message):
            return .offline(lastKnown: lastKnown, history: lastHistory, message: message)
        }
    }

    private enum FetchOutcome<T> {
        case success(T)
        case failure(String)
    }

    private func fetchLatest(url: URL) async -> FetchOutcome<RoverLatest> {
        do {
            let (data, status) = try await transport.get(url: url)
            guard (200...299).contains(status) else {
                return .failure("Monitor returned HTTP \(status)")
            }
            let decoded = try decoder.decode(RoverLatest.self, from: data)
            guard decoded.ok else {
                return .failure("Monitor reported no readings")
            }
            return .success(decoded)
        } catch {
            return .failure("Solar monitor offline")
        }
    }

    private func fetchHistory(url: URL) async -> FetchOutcome<[RoverHistoryPoint]> {
        do {
            let (data, status) = try await transport.get(url: url)
            guard (200...299).contains(status) else {
                return .failure("HTTP \(status)")
            }
            let decoded = try decoder.decode(RoverHistoryResponse.self, from: data)
            guard decoded.ok else {
                return .failure("History unavailable")
            }
            return .success(decoded.points)
        } catch {
            return .failure("History unavailable")
        }
    }
}
