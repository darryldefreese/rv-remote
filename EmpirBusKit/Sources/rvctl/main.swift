// rvctl: command-line client using the same EmpirBusKit code as the iOS app.
// Read-only unless you pass a command. Runs on macOS (or Linux) over Tailscale.
//
//   swift run rvctl --host 192.168.1.100:8888 --seconds 20      # watch status
//   swift run rvctl --host ... --toggle 25 on                    # water pump on
//   swift run rvctl --host ... --dim 13 500                      # ceiling lights 50%
//   swift run rvctl --host ... --tap 7                           # momentary press+release
//   swift run rvctl --host ... --hold 36 2.0                     # hold "Slide Door Shade Up" 2 s
import Foundation
import EmpirBusKit

/// Default host: RV_CONTROLLER_HOST from the environment, else RV_DEFAULT_CONTROLLER_HOST from
/// the private Config.local.xcconfig at the repository root (searched from the current
/// directory upwards), else a generic placeholder. --host always wins.
func defaultHost() -> String {
    let placeholder = "192.168.1.100:8888"
    if let env = ProcessInfo.processInfo.environment["RV_CONTROLLER_HOST"]?.trimmingCharacters(in: .whitespaces), !env.isEmpty {
        return env
    }
    var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    for _ in 0..<6 {
        let file = dir.appendingPathComponent("Config.local.xcconfig")
        if let text = try? String(contentsOf: file, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard !t.hasPrefix("//"), let eq = t.firstIndex(of: "=") else { continue }
                let key = t[..<eq].trimmingCharacters(in: .whitespaces)
                let value = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if key == "RV_DEFAULT_CONTROLLER_HOST", !value.isEmpty { return value }
            }
        }
        let parent = dir.deletingLastPathComponent()
        if parent.path == dir.path { break }
        dir = parent
    }
    return placeholder
}

var host = defaultHost()
var seconds = 15.0
var command: (String, [String])?
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--host": host = args.removeFirst()
    case "--seconds": seconds = Double(args.removeFirst()) ?? seconds
    case "--toggle", "--dim", "--hold": command = (a, [args.removeFirst(), args.removeFirst()])
    case "--tap": command = (a, [args.removeFirst()])
    default: print("unknown arg \(a)"); exit(2)
    }
}

let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("rvctl-cache")
let loader = ConfigLoader(baseURL: URL(string: "http://\(host)")!, cacheDirectory: cacheDir)
let config: LoadedConfig
do { config = try await loader.load() } catch { print("config load failed: \(error)"); exit(1) }
print("project \(config.project.projectTitle ?? "?") v\(config.project.empirBusStudioConfigFileVersion ?? "?"): \(config.signals.count) channels (\(config.bytesFetched) bytes fetched\(config.fromCache ? ", from cache" : ""))")
let names = Dictionary(config.signals.map { ($0.signalId, $0.description) }, uniquingKeysWith: { a, _ in a })

let client = EmpirBusClient(url: URL(string: "ws://\(host)/ws")!, signalIDs: config.signals.map(\.signalId))
await client.start()
let deadline = Date().addingTimeInterval(seconds)
var commandSent = false
var bytes = (0, 0)
var reported = Set<Int>()

let watcher = Task {
    for await e in client.events {
        switch e {
        case .state(let s): print("state: \(s)")
        case .status(let u):
            reported.insert(u.id)
            var v = u.flags.on ? "ON" : "off"
            if let l = u.dimLevel { v += " level \(l)/1000" }
            if let r = u.rawValue, let t = u.valueType { v = ValueFormatter.format(raw: r, type: t) }
            if u.flags.unavailable { v += " (unavailable)" }
            print(String(format: "  %4d %-44@ %@", u.id, (names[u.id] ?? "?") as NSString, v))
        case .traffic(let i, let o): bytes = (i, o)
        case .frame: break
        }
    }
}

while Date() < deadline {
    try? await Task.sleep(nanoseconds: 250_000_000)
    if !commandSent, let (name, p) = command, await client.state == .connected {
        commandSent = true
        let id = Int(p[0]) ?? -1
        print(">> \(name) \(p.joined(separator: " ")) [\(names[id] ?? "unknown id")]")
        switch name {
        case "--toggle": await client.send(Commands.toggle(id, on: p[1] == "on"))
        case "--dim": await client.send(Commands.dim(id, level: Int(p[1]) ?? 0))
        case "--tap":
            await client.send(Commands.momentary(id, pressed: true))
            try? await Task.sleep(nanoseconds: 150_000_000)
            await client.send(Commands.momentary(id, pressed: false))
        case "--hold":
            let secs = min(Double(p[1]) ?? 1, 30)
            await client.send(Commands.momentary(id, pressed: true))
            try? await Task.sleep(nanoseconds: UInt64(secs * 1e9))
            await client.send(Commands.momentary(id, pressed: false))
        default: break
        }
    }
}
await client.stop()
watcher.cancel()
print("done: \(reported.count) channels reported; \(bytes.0) bytes in / \(bytes.1) bytes out (WebSocket payload)")
