import Flutter
import Foundation
import Valhalla
import ValhallaConfigModels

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
/// and a route can take a few hundred milliseconds.
public class ValhallaRouterPlugin: NSObject, FlutterPlugin {
    private let queue = DispatchQueue(label: "gps_lzrs.valhalla", qos: .userInitiated)
    private var engine: Valhalla?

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
                    reply = try self.ready().route(rawRequest: Self.request(args))
                case "traceAttributes":
                    reply = try self.ready().traceAttributes(rawRequest: Self.request(args))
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
        let config = try ValhallaConfig(tileExtractTar: URL(fileURLWithPath: tar))
        engine = try Valhalla(config)
        return true
    }

    private func ready() throws -> Valhalla {
        if let engine { return engine }
        guard try open(path: nil), let engine else {
            throw NSError(domain: "valhalla_router", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No routing tiles installed"])
        }
        return engine
    }

    private static func request(_ args: [String: Any]) throws -> String {
        guard let request = args["request"] as? String else {
            throw NSError(domain: "valhalla_router", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Missing request"])
        }
        return request
    }
}
