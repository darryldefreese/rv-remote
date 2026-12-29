import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Transport abstraction so RoverClient can be tested offline without real sockets.
public protocol RoverTransport: Sendable {
    func get(url: URL) async throws -> (Data, Int)
    /// POST a small JSON body. Default: unsupported, so read-only test transports keep working.
    func post(url: URL, jsonBody: Data) async throws -> (Data, Int)
}

extension RoverTransport {
    public func post(url: URL, jsonBody: Data) async throws -> (Data, Int) {
        throw URLError(.unsupportedURL)
    }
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

    public func post(url: URL, jsonBody: Data) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = jsonBody
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }
}

/// Outcome of asking the Pi logger to shut down cleanly.
public enum PiShutdownResult: Equatable, Sendable {
    /// The Pi accepted the request (HTTP 202) and will power off in a couple of seconds.
    case accepted
    /// The request did not go through; the message is safe to show.
    case failed(String)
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

/// Client for the Pi Rover Boost HTTP API. Reads telemetry; its only write is the
/// user-confirmed graceful Pi shutdown (POST /system/shutdown), which powers off the Pi itself.
/// Completely independent of EmpirBusClient.
public actor RoverClient {
    private let transport: RoverTransport
    private let decoder = JSONDecoder()
    private var lastKnown: RoverLatest?
    private var lastHistory: [RoverHistoryPoint] = []

    public init(transport: RoverTransport = URLSessionRoverTransport()) {
        self.transport = transport
    }

    /// Asks the Pi logger to record a planned shutdown and power off cleanly.
    /// Only call after the user confirms. Never throws; an offline Pi returns .failed.
    public func requestShutdown(baseURL: URL) async -> PiShutdownResult {
        let request = PiShutdownRequest.build(baseURL: baseURL)
        do {
            let (data, status) = try await transport.post(url: request.url, jsonBody: request.body)
            return PiShutdownRequest.interpret(status: status, data: data)
        } catch {
            return .failed("Pi logger not reachable")
        }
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
