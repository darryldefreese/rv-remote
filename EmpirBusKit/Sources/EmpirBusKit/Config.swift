import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One entry of the controller's `/signal-info.json`.
public struct Signal: Codable, Equatable, Sendable, Identifiable {
    public var signalId: Int
    public var description: String
    public var type: Int
    public var channelType: Int
    public var dataItemFormatType: Int
    public var dataType: Int
    public var channelSettingType: Int
    public var id: Int { signalId }

    public init(signalId: Int, description: String, type: Int = 0, channelType: Int,
                dataItemFormatType: Int = 0, dataType: Int = 0, channelSettingType: Int = 0) {
        self.signalId = signalId; self.description = description; self.type = type
        self.channelType = channelType; self.dataItemFormatType = dataItemFormatType
        self.dataType = dataType; self.channelSettingType = channelSettingType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signalId = try c.decode(Int.self, forKey: .signalId)
        description = (try? c.decode(String.self, forKey: .description)) ?? "Channel \(signalId)"
        type = (try? c.decode(Int.self, forKey: .type)) ?? 0
        channelType = (try? c.decode(Int.self, forKey: .channelType)) ?? 0
        dataItemFormatType = (try? c.decode(Int.self, forKey: .dataItemFormatType)) ?? 0
        dataType = (try? c.decode(Int.self, forKey: .dataType)) ?? 0
        channelSettingType = (try? c.decode(Int.self, forKey: .channelSettingType)) ?? 0
    }

    public var family: ChannelFamily? { ChannelFamily(channelType: channelType) }
}

/// `/projectinfo.json`. Field types vary between firmware (the Grech controller's has
/// `empirBusStudioConfigFileVersion` as a string, EuraMobil's as a number),
/// so everything is decoded as an optional string.
public struct ProjectInfo: Codable, Equatable, Sendable {
    public var projectTitle: String?
    public var netlistChecksum: String?
    public var empirBusStudioConfigFileId: String?
    public var empirBusStudioConfigFileVersion: String?
    public var projectFileVersion: String?
    public var wduWebVersion: String?

    public init(projectTitle: String? = nil, netlistChecksum: String? = nil,
                empirBusStudioConfigFileId: String? = nil, empirBusStudioConfigFileVersion: String? = nil,
                projectFileVersion: String? = nil, wduWebVersion: String? = nil) {
        self.projectTitle = projectTitle; self.netlistChecksum = netlistChecksum
        self.empirBusStudioConfigFileId = empirBusStudioConfigFileId
        self.empirBusStudioConfigFileVersion = empirBusStudioConfigFileVersion
        self.projectFileVersion = projectFileVersion; self.wduWebVersion = wduWebVersion
    }

    enum CodingKeys: String, CodingKey {
        case projectTitle, netlistChecksum, empirBusStudioConfigFileId,
             empirBusStudioConfigFileVersion, projectFileVersion, wduWebVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func s(_ k: CodingKeys) -> String? {
            if let v = try? c.decode(String.self, forKey: k) { return v }
            if let v = try? c.decode(Int.self, forKey: k) { return String(v) }
            if let v = try? c.decode(Double.self, forKey: k) { return String(v) }
            return nil
        }
        projectTitle = s(.projectTitle); netlistChecksum = s(.netlistChecksum)
        empirBusStudioConfigFileId = s(.empirBusStudioConfigFileId)
        empirBusStudioConfigFileVersion = s(.empirBusStudioConfigFileVersion)
        projectFileVersion = s(.projectFileVersion); wduWebVersion = s(.wduWebVersion)
    }

    /// Two configs are the same if the EmpirBus Studio file id+version, project
    /// file version and netlist checksum all match.
    public var cacheKey: String {
        [empirBusStudioConfigFileId, empirBusStudioConfigFileVersion, projectFileVersion, netlistChecksum]
            .map { $0 ?? "-" }.joined(separator: "|")
    }
}

// MARK: - HTTP fetch abstraction (injectable for tests)

public protocol HTTPFetching: Sendable {
    func get(_ url: URL) async throws -> Data
}

public struct HTTPStatusError: Error { public let code: Int }

public struct URLSessionFetcher: HTTPFetching {
    public var timeout: TimeInterval
    public init(timeout: TimeInterval = 20) { self.timeout = timeout }
    public func get(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw HTTPStatusError(code: h.statusCode)
        }
        return data
    }
}

public struct LoadedConfig: Sendable {
    public var project: ProjectInfo
    public var signals: [Signal]
    /// true when the controller couldn't be reached and the disk cache was used.
    public var fromCache: Bool
    /// bytes downloaded this load (for the bandwidth display)
    public var bytesFetched: Int
}

public enum ConfigError: Error { case unreachableAndNoCache(Error) }

/// Fetches `/projectinfo.json` (~0.6 KB) every launch and `/signal-info.json`
/// (~55 KB on the Grech) only when the project's config id/version changes.
public struct ConfigLoader: Sendable {
    public var baseURL: URL
    public var cacheDirectory: URL
    public var fetcher: HTTPFetching

    public init(baseURL: URL, cacheDirectory: URL, fetcher: HTTPFetching = URLSessionFetcher()) {
        self.baseURL = baseURL; self.cacheDirectory = cacheDirectory; self.fetcher = fetcher
    }

    var projectFile: URL { cacheDirectory.appendingPathComponent("projectinfo.json") }
    var signalsFile: URL { cacheDirectory.appendingPathComponent("signal-info.json") }

    public func cached() -> LoadedConfig? {
        guard let p = try? Data(contentsOf: projectFile), let s = try? Data(contentsOf: signalsFile),
              let project = try? JSONDecoder().decode(ProjectInfo.self, from: p),
              let signals = try? JSONDecoder().decode([Signal].self, from: s) else { return nil }
        return LoadedConfig(project: project, signals: signals, fromCache: true, bytesFetched: 0)
    }

    public func load() async throws -> LoadedConfig {
        let cache = cached()
        let projectData: Data
        do {
            projectData = try await fetcher.get(baseURL.appendingPathComponent("projectinfo.json"))
        } catch {
            if let cache { return cache }
            throw ConfigError.unreachableAndNoCache(error)
        }
        let project = try JSONDecoder().decode(ProjectInfo.self, from: projectData)
        if let cache, cache.project.cacheKey == project.cacheKey {
            return LoadedConfig(project: project, signals: cache.signals, fromCache: false,
                                bytesFetched: projectData.count)
        }
        let sigData = try await fetcher.get(baseURL.appendingPathComponent("signal-info.json"))
        let signals = try JSONDecoder().decode([Signal].self, from: sigData)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try sigData.write(to: signalsFile, options: .atomic)
        try projectData.write(to: projectFile, options: .atomic)
        return LoadedConfig(project: project, signals: signals, fromCache: false,
                            bytesFetched: projectData.count + sigData.count)
    }
}

/// Persists last-known channel states so the UI shows something instantly on a slow link.
public struct StateCache: Sendable {
    public var file: URL
    public init(file: URL) { self.file = file }

    public func load() -> [Int: ChannelState] {
        guard let d = try? Data(contentsOf: file),
              let arr = try? JSONDecoder().decode([ChannelState].self, from: d) else { return [:] }
        return Dictionary(arr.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    }

    public func save(_ states: [Int: ChannelState]) {
        let arr = states.values.sorted { $0.id < $1.id }
        guard let d = try? JSONEncoder().encode(arr) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file, options: .atomic)
    }
}
