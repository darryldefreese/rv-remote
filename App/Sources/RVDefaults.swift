import Foundation

/// Built-in defaults that can be set per developer without editing code.
enum RVDefaults {
    /// Generic placeholder used when Info.plist has no usable RVDefaultControllerHost.
    static let placeholderHost = "192.168.1.100:8888"

    /// Default controller address (host:port): RVDefaultControllerHost from Info.plist,
    /// which the build fills in from RV_DEFAULT_CONTROLLER_HOST in Config.xcconfig or
    /// the private Config.local.xcconfig. Falls back to the placeholder.
    static var controllerHost: String {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "RVDefaultControllerHost") as? String else {
            return placeholderHost
        }
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Empty, or an unexpanded build setting when built without the xcconfig.
        if host.isEmpty || host.hasPrefix("$(") { return placeholderHost }
        return host
    }

    /// Optional read-only Solar / Rover API base URL from Info.plist (RVRoverAPIURL),
    /// filled from ROVER_API_URL in Config.xcconfig or Config.local.xcconfig.
    /// Empty string when not configured.
    static var roverAPIURL: String {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "RVRoverAPIURL") as? String else {
            return ""
        }
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.isEmpty || url.hasPrefix("$(") { return "" }
        return url
    }
}
