import Flutter
import Foundation
import ValhallaObjc

/// Flutter bridge to the on-device Valhalla engine.
///
/// Methods (channel "gps_lzrs/valhalla"):
/// - `open` {path?}: opens the tile extract (defaults to `valhalla_tiles.tar`
///   in the app bundle). Returns true when the engine is ready, false when no
///   tiles are installed.
/// - `route` {request}: Valhalla `route` action, JSON in, JSON out.
/// - `traceAttributes` {request}: Valhalla `trace_attributes` action.
/// - `close`: releases the engine and its memory-mapped tiles.
///
/// Requests run on a serial background queue: the engine is not thread safe
/// and a route can take a few hundred milliseconds. Valhalla reports request
/// errors as a JSON document (`error_code`, `error`), which the Dart side
/// handles.
public class ValhallaRouterPlugin: NSObject, FlutterPlugin {
    private let queue = DispatchQueue(label: "gps_lzrs.valhalla", qos: .userInitiated)
    private var engine: ValhallaWrapper?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "gps_lzrs/valhalla", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(ValhallaRouterPlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        queue.async { [weak self] in
            guard let self else { return }
            let reply: Any?
            do {
                switch call.method {
                case "open":
                    reply = try self.open(path: args["path"] as? String)
                case "route":
                    reply = try self.ready().route(try Self.request(args))
                case "traceAttributes":
                    reply = try self.ready().traceAttributes(try Self.request(args))
                case "close":
                    self.engine?.close()
                    self.engine = nil
                    reply = nil
                default:
                    DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
                    return
                }
            } catch {
                let message = String(describing: error)
                DispatchQueue.main.async {
                    result(FlutterError(code: "valhalla", message: message, details: nil))
                }
                return
            }
            DispatchQueue.main.async { result(reply) }
        }
    }

    private func open(path: String?) throws -> Bool {
        if engine != nil { return true }
        guard let tar = path ?? Bundle.main.path(forResource: "valhalla_tiles", ofType: "tar"),
              FileManager.default.fileExists(atPath: tar) else {
            return false
        }
        try Self.installTzdata()
        let configPath = try Self.writeConfig(tileExtract: tar)
        engine = try ValhallaWrapper(configPath: configPath)
        return true
    }

    private func ready() throws -> ValhallaWrapper {
        if let engine { return engine }
        guard try open(path: nil), let engine else {
            throw Self.failure("No routing tiles installed")
        }
        return engine
    }

    private static func request(_ args: [String: Any]) throws -> String {
        guard let request = args["request"] as? String else { throw failure("Missing request") }
        return request
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "valhalla_router", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// Valhalla's default config with our tile extract, written to
    /// Application Support.
    private static func writeConfig(tileExtract: String) throws -> String {
        guard let url = Bundle.module.url(forResource: "default", withExtension: "json"),
              var config = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              var mjolnir = config["mjolnir"] as? [String: Any] else {
            throw failure("Bad default Valhalla config")
        }
        mjolnir["tile_extract"] = tileExtract
        mjolnir["tile_dir"] = ""
        mjolnir["traffic_extract"] = ""
        // Tiles are memory-mapped from the extract; keep the cache small on a phone.
        mjolnir["max_cache_size"] = 100_000_000
        config["mjolnir"] = mjolnir
        // Per-trip "sans péage / autoroute / ferry" are hard exclusions.
        if var limits = config["service_limits"] as? [String: Any] {
            limits["allow_hard_exclusions"] = true
            config["service_limits"] = limits
        }

        let dir = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let out = dir.appendingPathComponent("valhalla-config.json")
        try JSONSerialization.data(withJSONObject: config).write(to: out, options: .atomic)
        return out.path
    }

    /// Valhalla's date library reads the IANA database from Library/tzdata.
    /// Extracts the bundled tzdata.tar there once.
    private static func installTzdata() throws {
        let library = try FileManager.default.url(
            for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let target = library.appendingPathComponent("tzdata")
        let marker = target.appendingPathComponent(".installed")
        if FileManager.default.fileExists(atPath: marker.path) { return }
        guard let tar = Bundle.module.url(forResource: "tzdata", withExtension: "tar") else {
            throw failure("tzdata.tar missing")
        }
        try untar(Data(contentsOf: tar), into: target)
        FileManager.default.createFile(atPath: marker.path, contents: Data())
    }

    /// Minimal ustar extractor (regular files and directories only).
    static func untar(_ data: Data, into dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let bytes = [UInt8](data)
        func field(_ offset: Int, _ length: Int) -> String {
            let slice = bytes[offset..<offset + length].prefix { $0 != 0 }
            return String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        var pos = 0
        while pos + 512 <= bytes.count {
            let name = field(pos, 100)
            if name.isEmpty { break } // end-of-archive blocks
            let prefix = field(pos + 345, 155)
            let size = Int(field(pos + 124, 12), radix: 8) ?? 0
            let type = bytes[pos + 156]
            var path = prefix.isEmpty ? name : prefix + "/" + name
            while path.hasPrefix("./") { path.removeFirst(2) }
            let start = pos + 512
            if !path.isEmpty, !path.contains(".."), !path.split(separator: "/").contains(where: { $0.hasPrefix("._") }) {
                let url = dir.appendingPathComponent(path)
                if type == UInt8(ascii: "5") {
                    try fm.createDirectory(at: url, withIntermediateDirectories: true)
                } else if type == 0 || type == UInt8(ascii: "0") {
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(bytes[start..<min(start + size, bytes.count)]).write(to: url)
                }
            }
            pos = start + ((size + 511) / 512) * 512
        }
    }
}
