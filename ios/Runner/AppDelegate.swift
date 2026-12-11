import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LzrsAudioSession") {
      let channel = FlutterMethodChannel(
        name: "gps_lzrs/audio_session", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "release" else {
          result(FlutterMethodNotImplemented)
          return
        }
        // audioplayers keeps the session active after a short sound (it
        // checks "is playing" before marking the sound as finished), so the
        // driver's music stayed ducked for minutes. Deactivating with
        // notifyOthersOnDeactivation tells the music app to come back to
        // full volume right away (iOS fades it in).
        do {
          try AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
          result(true)
        } catch {
          result(false)
        }
      }
    }
  }
}
