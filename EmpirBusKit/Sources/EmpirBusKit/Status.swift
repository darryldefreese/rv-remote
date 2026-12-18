import Foundation

public enum ChannelFamily: String, Codable, Sendable {
    case toggle, momentary, dimmer, scalar

    /// Status `messagecmd` for type 16 frames.
    public init?(statusCmd: Int) {
        switch statusCmd {
        case 0: self = .toggle
        case 1: self = .momentary
        case 3: self = .dimmer
        case 5: self = .scalar
        default: return nil
        }
    }

    /// From signal-info `channelType`. Cross-checked on EuraMobil HARs:
    /// 0/3/5 matched 100%, 1 matched 72/78 (6 reported cmd 0). The app prefers the
    /// family learned from live status frames over this.
    public init?(channelType: Int) {
        switch channelType {
        case 0: self = .toggle
        case 1: self = .momentary
        case 3: self = .dimmer
        case 5: self = .scalar
        default: return nil
        }
    }
}

public struct StatusFlags: Equatable, Codable, Sendable {
    public var on: Bool
    public var error1: Bool
    public var error2: Bool
    public var unavailable: Bool

    public init(byte: Int) {
        let b = byte & 0xFF
        on = b & 0x01 != 0
        error1 = b & 0x02 != 0
        error2 = b & 0x08 != 0
        unavailable = b & 0x80 != 0
    }
}

public struct StatusUpdate: Equatable, Sendable {
    public var id: Int
    public var family: ChannelFamily
    public var flags: StatusFlags
    /// Dimmer level 0...1000 (family .dimmer)
    public var dimLevel: Int?
    /// Value type byte from the frame (family .scalar)
    public var valueType: Int?
    /// Signed 32-bit raw value (family .scalar)
    public var rawValue: Int32?
}

public enum StatusDecoder {
    /// Decode a type-16 status frame; returns nil for anything else or malformed frames.
    public static func decode(_ f: Frame) -> StatusUpdate? {
        guard f.messageType == MessageType.mfdStatus,
              let family = ChannelFamily(statusCmd: f.messageCmd),
              let id = LE.readU16(f.data, 0), f.data.count >= 3 else { return nil }
        let flags = StatusFlags(byte: f.data[2])
        switch family {
        case .toggle, .momentary:
            return StatusUpdate(id: id, family: family, flags: flags)
        case .dimmer:
            guard let lvl = LE.readU16(f.data, 3) else { return nil }
            return StatusUpdate(id: id, family: family, flags: flags, dimLevel: lvl)
        case .scalar:
            guard f.data.count >= 8, let v = LE.readI32(f.data, 4) else { return nil }
            return StatusUpdate(id: id, family: family, flags: flags,
                                valueType: f.data[3] & 0xFF, rawValue: v)
        }
    }
}

/// Last known state of one channel. Codable so it can be cached to disk.
public struct ChannelState: Equatable, Codable, Sendable {
    public var id: Int
    public var family: ChannelFamily?
    public var on: Bool?
    public var error: Bool
    public var unavailable: Bool
    public var dimLevel: Int?
    public var valueType: Int?
    public var rawValue: Int32?
    public var updatedAt: Date?
    /// When the on-bit last flipped. Used to spot blinking "moving" indicators
    /// (the MaxxAir lid buttons blink ~3 Hz while the lid moves; capture 2026-11-30).
    public var onChangedAt: Date?
    /// The flip before that; two quick flips = blinking.
    public var priorOnChangedAt: Date?
    /// Last time a status frame arrived *without* the 0x80 unavailable bit. Used to debounce
    /// hide/show so a channel that flaps available/unavailable (charger AC input 231/232/233
    /// when shore is unplugged) does not flicker on the Systems list.
    public var lastAvailableAt: Date?

    /// Hide only after the unavailable bit has been on this long, and only if the channel was
    /// previously available. A first report of unavailable still hides immediately.
    /// 60 s is long enough that a multi-second 0x80 flap (build 7: 3 s on / 1 s off after a
    /// 3 s grace, i.e. a ~4 s cycle) never blinks a row.
    public static let unavailableHideGrace: TimeInterval = 60

    public init(id: Int) {
        self.id = id
        self.error = false
        self.unavailable = false
    }

    public mutating func apply(_ u: StatusUpdate, at date: Date = Date()) {
        family = u.family
        error = u.flags.error1 || u.flags.error2
        unavailable = u.flags.unavailable
        if !u.flags.unavailable { lastAvailableAt = date }
        switch u.family {
        case .toggle, .momentary:
            if let old = on, old != u.flags.on { priorOnChangedAt = onChangedAt; onChangedAt = date }
            on = u.flags.on
        case .dimmer:
            on = u.flags.on
            dimLevel = u.dimLevel
        case .scalar:
            // Keep the last available reading during an unavailable flap so a stale raw on
            // the unavailable frame (seen on time-remaining) is not shown for the grace period.
            if !u.flags.unavailable || rawValue == nil {
                valueType = u.valueType
                rawValue = u.rawValue
            }
        }
        updatedAt = date
    }

    /// The 0x80 bit is set *and* it is time to treat a *sensor* as hidden / no reading.
    /// `grace` applies only when `applyGrace` is true (sensor values). Controls and
    /// display-layer channels must pass `applyGrace: false` so they hide immediately.
    /// Never-available sensors still hide immediately (`lastAvailableAt` is nil).
    public func isEffectivelyUnavailable(now: Date = Date(), grace: TimeInterval = ChannelState.unavailableHideGrace, applyGrace: Bool = true) -> Bool {
        guard unavailable else { return false }
        guard applyGrace, let lastAvailableAt else { return true }
        return now.timeIntervalSince(lastAvailableAt) >= grace
    }
}

/// Row hide/show policy used by the Systems / Lights / Climate lists (and tests).
public enum RowVisibility {
    public static func isVisible(
        hideUninstalled: Bool = true,
        optionOff: Bool = false,
        requiredState: ChannelState? = nil,
        requiresShore: Bool = false,
        shorePresent: Bool = false,
        alwaysVisible: Bool = false,
        activeWhenAvailable: Bool = false,
        role: ChannelRole,
        state: ChannelState?,
        displayText: String? = nil,
        now: Date = Date()
    ) -> Bool {
        guard hideUninstalled else { return true }
        if optionOff { return false }
        // `requires` (e.g. Turbo needs 72, Electric needs 90) follows the raw 0x80 bit.
        if requiredState?.unavailable == true { return false }
        // Charger AC Input: follow shore (251), ignore the row's own flapping 0x80 bit.
        if requiresShore { return shorePresent }
        // Calling for Cool/Heat: always listed; unavailable is shown as off, not hidden.
        if alwaysVisible { return true }
        if activeWhenAvailable { return true }
        if let state {
            if role == .sensor {
                if state.isEffectivelyUnavailable(now: now, applyGrace: true) { return false }
            } else if state.unavailable {
                return false
            }
        }
        if role == .sensor, state?.rawValue != nil, displayText == "—" { return false }
        return true
    }
}
