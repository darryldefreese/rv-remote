import Foundation

/// Builders for every frame the app sends. Shapes and evidence:
/// - subscribe list: browser-confirmed (EuraMobil HAR): type 96 cmd 0, data = [count LE16, id LE16...]
/// - n2k subscribe:  browser-confirmed: type 96 cmd 1 data [0,0]
/// - system request: browser-confirmed: type 49 cmd 1 data [0,0,0], sent twice after first rx frame
/// - heartbeat ack:  source-confirmed reply to rx type 48 cmd 5; browser also sends it periodically
/// - toggle:         source+browser-confirmed: type 17 cmd 0 [id LE16, action] 3 = on/set, 5 = off/reset
/// - momentary:      browser-confirmed: type 17 cmd 1 [id LE16, 1] press then [id LE16, 0] release
/// - dimmer:         source-confirmed: type 17 cmd 3 [id LE16, 0, level LE16], level 0...1000
public enum Commands {
    public static let toggleOn = 3
    public static let toggleOff = 5

    public static func subscribe(ids: [Int]) -> Frame {
        var data = LE.u16(ids.count)
        for id in ids { data += LE.u16(id) }
        return Frame(MessageType.subscriptionRequest, 0, data)
    }

    /// Fallback used by garmin-empirbus-ts: empty list. Not seen from the Garmin client.
    public static func subscribeAllEmpty() -> Frame { Frame(MessageType.subscriptionRequest, 0, []) }

    public static func subscribeN2K() -> Frame { Frame(MessageType.subscriptionRequest, 1, [0, 0]) }

    public static func systemRequest() -> Frame { Frame(MessageType.systemReq, 1, [0, 0, 0]) }

    public static func heartbeatAck() -> Frame { Frame(MessageType.acknowledgement, 0, [0]) }

    public static func toggle(_ id: Int, on: Bool) -> Frame {
        Frame(MessageType.mfdControl, 0, LE.u16(id) + [on ? toggleOn : toggleOff])
    }

    /// Single action on a toggle-family channel (e.g. "All Exterior Lights Off"),
    /// as the Garmin client does: send action 3 only.
    public static func toggleAction(_ id: Int) -> Frame { toggle(id, on: true) }

    public static func momentary(_ id: Int, pressed: Bool) -> Frame {
        Frame(MessageType.mfdControl, 1, LE.u16(id) + [pressed ? 1 : 0])
    }

    public static func dim(_ id: Int, level: Int) -> Frame {
        let l = max(0, min(1000, level))
        return Frame(MessageType.mfdControl, 3, LE.u16(id) + [0] + LE.u16(l))
    }
}
