import Foundation

/// One Garmin WDU WebSocket text frame. Every frame on `ws://<host>/ws` is JSON
/// `{"messagetype":N,"messagecmd":N,"size":N,"data":[bytes]}` (source-confirmed
/// from the Garmin WDU web client, see docs/PROTOCOL.md). Some system frames
/// also carry an `extradata` object, which we keep as raw JSON for logging.
public struct Frame: Equatable, Sendable {
    public var messageType: Int
    public var messageCmd: Int
    public var size: Int
    public var data: [Int]

    public init(_ messageType: Int, _ messageCmd: Int, _ data: [Int]) {
        self.messageType = messageType
        self.messageCmd = messageCmd
        self.size = data.count
        self.data = data
    }

    public init(messageType: Int, messageCmd: Int, size: Int, data: [Int]) {
        self.messageType = messageType
        self.messageCmd = messageCmd
        self.size = size
        self.data = data
    }
}

public enum MessageType {
    public static let mfdStatus = 16          // controller -> client: channel status
    public static let mfdControl = 17         // client -> controller: channel command
    public static let channelInfo = 32        // telemetry / touch events (not names)
    public static let channelCmd = 33
    public static let systemCmd = 48          // cmd 5 = WDU heartbeat (needs ack)
    public static let systemReq = 49
    public static let systemWrite = 50
    public static let syncCmd = 64
    public static let alertManagement = 81
    public static let nmeaMsg = 82
    public static let subscriptionRequest = 96
    public static let clientControlCommand = 112
    public static let acknowledgement = 128
}

public enum FrameCodecError: Error, Equatable {
    case notJSONObject
    case missingField(String)
}

public enum FrameCodec {
    /// Parse a text frame. Tolerates extra keys (e.g. `extradata`).
    public static func decode(_ text: String) throws -> Frame {
        guard let raw = text.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw FrameCodecError.notJSONObject
        }
        func int(_ key: String) throws -> Int {
            if let n = obj[key] as? NSNumber { return n.intValue }
            if let s = obj[key] as? String, let n = Int(s) { return n }
            throw FrameCodecError.missingField(key)
        }
        let type = try int("messagetype")
        let cmd = try int("messagecmd")
        let arr = (obj["data"] as? [Any]) ?? []
        let bytes = arr.compactMap { ($0 as? NSNumber)?.intValue }
        let size = (try? int("size")) ?? bytes.count
        return Frame(messageType: type, messageCmd: cmd, size: size, data: bytes)
    }

    /// Serialize in the same field order the Garmin web client uses.
    public static func encode(_ f: Frame) -> String {
        let bytes = f.data.map(String.init).joined(separator: ",")
        return "{\"messagetype\":\(f.messageType),\"messagecmd\":\(f.messageCmd),\"size\":\(f.size),\"data\":[\(bytes)]}"
    }
}

// MARK: - little-endian helpers

public enum LE {
    public static func u16(_ v: Int) -> [Int] { [v & 0xFF, (v >> 8) & 0xFF] }

    public static func readU16(_ d: [Int], _ at: Int) -> Int? {
        guard d.count >= at + 2 else { return nil }
        return (d[at] & 0xFF) | ((d[at + 1] & 0xFF) << 8)
    }

    public static func readI32(_ d: [Int], _ at: Int) -> Int32? {
        guard d.count >= at + 4 else { return nil }
        let u = UInt32(d[at] & 0xFF) | (UInt32(d[at + 1] & 0xFF) << 8)
            | (UInt32(d[at + 2] & 0xFF) << 16) | (UInt32(d[at + 3] & 0xFF) << 24)
        return Int32(bitPattern: u)
    }
}
