import Foundation

public enum ChannelRole: String, Codable, Sendable {
    case `switch`       // on/off toggle (toggle family: cmd 0 action 3/5; momentary family: one press)
    case button         // tap: toggle family -> action 3 once; momentary family -> press+release
    case mode           // like button, but shows a checkmark when its (status) channel is on
    case hold           // press-and-hold motor (press on touch-down, release on touch-up)
    case motorToggle    // tap to start, tap again to stop; runs to end of travel (awning, blinds).
                        // `id` = first direction, `pair` = second direction, `labels` = their names
    case cycle          // one button that steps through `options`; the current option is the one
                        // whose status is *available* (Garmin hides the others with the 0x80 bit)
    case dimmer         // slider 0...1000 plus on/off via `pair`
    case sensor         // read-only scalar
    case indicator      // read-only on/off
    case hidden
}

/// One channel entry in the hand-editable coach profile
/// (App/Resources/grech-strada-ion-2026.profile.json).
public struct ProfileChannel: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String
    public var role: ChannelRole
    /// dimmer: the on/off button channel
    public var pair: Int?
    /// mode: channel whose on-state means "this mode is active" (defaults to `id`)
    public var status: Int?
    /// motorToggle: channels sharing one motor (e.g. awning extend + retract)
    public var group: String?
    /// SF Symbol name
    public var symbol: String?
    /// motorToggle: names for `id` and `pair`, e.g. ["Up", "Down"]
    public var labels: [String]?
    /// cycle: the display channels, in order
    public var options: [ProfileOption]?
    /// Hide this row unless that channel reports *available* (no 0x80 bit). E.g. the
    /// Timberline "Electric" modes require 90, which is unavailable off 30 A shore power.
    public var requires: Int?
    /// Alternate `name` shown when shore is not present (ATS line voltage, channel 251).
    /// The row stays visible; only the label changes. Used for MultiPlus 205/206
    /// ("Charger Output …" plugged in, "Inverter Draw …" unplugged).
    public var unpluggedName: String?
    /// Hide this row unless shore is present (ATS line voltage, channel 251). Used for
    /// charger AC Input 231/232/233, whose own 0x80 bit flaps when unplugged.
    public var requiresShore: Bool?
    /// Keep the row visible even when the 0x80 bit is set (shown as off). Used for
    /// Calling for Cool/Heat (184/185).
    public var alwaysVisible: Bool?
    /// indicator: "available" = lit when the channel is available rather than when on
    /// (Garmin's MaxxAir "transition" indicator works this way).
    public var active: String?
    /// motorToggle: not one of the blinds the Master channel moves (the door Power Screen).
    /// Informational; only used for the "N blinds" count.
    public var excludeFromAll: Bool?
    /// motorToggle: the controller's own all-blinds channel pair (Master Blinds 111/112).
    /// Drives the section's Raise All / Lower All (tap again to stop); not shown as a per-blind row.
    public var master: Bool?
}

public struct ProfileOption: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String
}

/// Scaling for a scalar whose value type byte is 0 (unscaled), learned from a capture.
public struct ProfileUnit: Codable, Equatable, Sendable {
    /// raw / scale = value
    public var scale: Double
    /// "°F", "°C" (converted to the user's unit), "%", "Ah", "W", "h", "min", "" ...
    public var unit: String
    public var decimals: Int?
    /// Raw values meaning "no reading" (e.g. 255000 from the charger temperature)
    public var invalid: [Int32]?

    public init(scale: Double, unit: String, decimals: Int? = nil, invalid: [Int32]? = nil) {
        self.scale = scale; self.unit = unit; self.decimals = decimals; self.invalid = invalid
    }
}

public struct ProfileSection: Codable, Equatable, Sendable {
    public var name: String
    public var symbol: String?
    public var footer: String?
    /// Show "Raise All / Lower All" at the top, driven by the `master` row
    public var allButtons: Bool?
    /// Lights sections inside the coach (for Home's "Interior Lights" state)
    public var interior: Bool?
    /// Hide the whole section when the only visible rows are these channels (e.g. Solar showing
    /// just the "Charging" lamp with no readings).
    public var hideIfOnly: [Int]?
    public var channels: [ProfileChannel]
}

public struct ProfileTab: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String
    public var sections: [ProfileSection]
}

public struct CoachProfile: Codable, Equatable, Sendable {
    public struct Match: Codable, Equatable, Sendable {
        public var projectTitle: String?
        public var empirBusStudioConfigFileId: String?
    }
    public var profileName: String
    public var match: Match
    public var holdMaxSeconds: Double?
    /// Named channels for the Home dashboard, e.g. "interiorTemp": 94
    public var dashboard: [String: Int]?
    public var tabs: [ProfileTab]
    /// Channels deliberately not listed (Garmin UI plumbing). Still subscribed.
    public var hidden: [Int]
    public var optionGates: [String: [Int]]?
    /// Per-channel scaling for unscaled (format 0) scalars, keyed by channel id.
    public var units: [String: ProfileUnit]?

    public func matches(_ p: ProjectInfo) -> Bool {
        if let id = match.empirBusStudioConfigFileId { return id == p.empirBusStudioConfigFileId }
        if let t = match.projectTitle { return t == p.projectTitle }
        return false
    }
}

public struct CatalogItem: Identifiable, Equatable, Sendable {
    public var id: Int
    public var label: String
    /// Shown instead of `label` when shore is absent. Nil keeps `label` in both modes.
    public var unpluggedLabel: String? = nil
    public var role: ChannelRole
    public var family: ChannelFamily?
    public var pairedButton: Int?
    public var statusChannel: Int
    public var group: String?
    public var symbol: String?
    public var formatType: Int
    public var labels: [String]? = nil
    public var options: [ProfileOption]? = nil
    public var requires: Int? = nil
    public var requiresShore: Bool = false
    public var alwaysVisible: Bool = false
    public var activeWhenAvailable: Bool = false
    public var excludeFromAll: Bool = false
    public var isMaster: Bool = false

    /// motorToggle: the direction channels ([id] or [id, pair])
    public var motorChannels: [Int] { [id] + (pairedButton.map { [$0] } ?? []) }

    /// Cycle rows: the current option is the one display channel that is available
    /// (raw 0x80 bit, no hide-grace — fan speed layers must switch immediately).
    public func currentOption(in states: [Int: ChannelState]) -> ProfileOption? {
        (options ?? []).first { o in states[o.id].map { !$0.unavailable } ?? false }
    }

    /// Row title. When `unpluggedLabel` is set, it is used while shore is absent
    /// (same 251 gate / hysteresis as `requiresShore`); otherwise `label`.
    public func displayLabel(shorePresent: Bool) -> String {
        if !shorePresent, let unpluggedLabel, !unpluggedLabel.isEmpty { return unpluggedLabel }
        return label
    }
}

public struct CatalogSection: Identifiable, Equatable, Sendable {
    public var name: String
    public var symbol: String?
    public var footer: String?
    public var items: [CatalogItem]
    public var allButtons: Bool = false
    public var interior: Bool = false
    public var hideIfOnly: [Int] = []
    public var id: String { name }
}

extension CatalogSection {
    /// A section whose only visible rows are its `hideIfOnly` channels is not shown at all.
    public func isHidden(visibleIDs: [Int]) -> Bool {
        visibleIDs.isEmpty || (!hideIfOnly.isEmpty && Set(visibleIDs).isSubset(of: Set(hideIfOnly)))
    }
}

public struct CatalogTab: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String
    public var sections: [CatalogSection]
}

public enum Catalog {
    /// Build the tabbed UI model. With a matching profile, use its layout; any signal
    /// it doesn't mention (and doesn't hide or use on the dashboard) lands in
    /// More ▸ "Other". Without a profile, one "All Channels" tab using heuristics.
    public static func build(signals: [Signal], profile: CoachProfile?) -> [CatalogTab] {
        let byId = Dictionary(signals.map { ($0.signalId, $0) }, uniquingKeysWith: { a, _ in a })
        var tabs: [CatalogTab] = []
        var used = Set<Int>()
        if let profile {
            used.formUnion(profile.hidden)
            used.formUnion(profile.dashboard?.values.map { $0 } ?? [])
            for t in profile.tabs {
                var sections: [CatalogSection] = []
                for sec in t.sections {
                    var items: [CatalogItem] = []
                    for c in sec.channels {
                        guard let s = byId[c.id] else { continue }   // removed in a newer config
                        used.insert(c.id)
                        if let p = c.pair { used.insert(p) }
                        if let st = c.status { used.insert(st) }
                        for o in c.options ?? [] { used.insert(o.id) }
                        if c.role == .hidden { continue }
                        items.append(CatalogItem(id: c.id, label: c.name, unpluggedLabel: c.unpluggedName, role: c.role, family: s.family,
                                                 pairedButton: c.pair.flatMap { byId[$0] != nil ? $0 : nil },
                                                 statusChannel: c.status ?? c.id, group: c.group,
                                                 symbol: c.symbol, formatType: s.dataItemFormatType,
                                                 labels: c.labels,
                                                 options: c.options?.filter { byId[$0.id] != nil },
                                                 requires: c.requires,
                                                 requiresShore: c.requiresShore ?? false,
                                                 alwaysVisible: c.alwaysVisible ?? false,
                                                 activeWhenAvailable: c.active == "available",
                                                 excludeFromAll: c.excludeFromAll ?? false,
                                                 isMaster: c.master ?? false))
                    }
                    if !items.isEmpty {
                        sections.append(CatalogSection(name: sec.name, symbol: sec.symbol, footer: sec.footer, items: items,
                                                       allButtons: sec.allButtons ?? false,
                                                       interior: sec.interior ?? false,
                                                       hideIfOnly: sec.hideIfOnly ?? []))
                    }
                }
                tabs.append(CatalogTab(id: t.id, title: t.title, symbol: t.symbol, sections: sections))
            }
        }
        let rest = signals.filter { !used.contains($0.signalId) }.sorted { $0.signalId < $1.signalId }
        let items = rest.map { s in
            CatalogItem(id: s.signalId, label: s.description, role: heuristicRole(s), family: s.family,
                        pairedButton: nil, statusChannel: s.signalId, group: nil, symbol: nil,
                        formatType: s.dataItemFormatType)
        }.filter { $0.role != .hidden }
        if !items.isEmpty {
            if profile == nil {
                tabs.append(CatalogTab(id: "all", title: "Controls", symbol: "switch.2",
                                       sections: [CatalogSection(name: "All Channels", items: items)]))
            } else {
                let other = CatalogSection(name: "Other", footer: "Channels not in this coach profile yet.", items: items)
                if let i = tabs.firstIndex(where: { $0.id == "more" }) { tabs[i].sections.append(other) }
                else { tabs.append(CatalogTab(id: "more", title: "More", symbol: "ellipsis.circle", sections: [other])) }
            }
        }
        return tabs
    }

    public static func heuristicRole(_ s: Signal) -> ChannelRole {
        let d = s.description.lowercased()
        let hideWords = ["hide", "oem option", "nav button", "global selection", "gfx"]
        if hideWords.contains(where: { d.contains($0) }) { return .hidden }
        switch s.channelType {
        case 5: return .sensor
        case 3: return .dimmer
        case 1:
            let readOnly = ["indicator", "feedback", "status", "warning", "error"]
            if readOnly.contains(where: { d.contains($0) }) { return .indicator }
            let words = Set(d.split(whereSeparator: { !$0.isLetter }).map(String.init))
            if !words.isDisjoint(with: ["up", "down", "extend", "retract", "open", "close"]) { return .hold }
            return .button
        default:
            return .switch
        }
    }
}
