import AVFoundation
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let tripNotification = "trip-interrupted"
  /// Main thread only. False once the trip is over, so that a permission
  /// answered late does not schedule anything.
  private var tripWatched = false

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
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LzrsTripWatch") {
      let channel = FlutterMethodChannel(
        name: "gps_lzrs/trip_watch", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [weak self] call, result in
        switch call.method {
        case "arm":
          let args = call.arguments as? [String: Any]
          self?.watchTrip(
            title: args?["title"] as? String ?? "",
            body: args?["body"] as? String ?? "",
            seconds: args?["seconds"] as? Double ?? 120)
          result(nil)
        case "disarm":
          self?.stopWatchingTrip()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }

  /// Schedules the "trip interrupted" notification, replacing the previous
  /// one. The app calls this again and again during a trip, so iOS only shows
  /// it when the app no longer runs. iOS asks for the permission once.
  private func watchTrip(title: String, body: String, seconds: Double) {
    tripWatched = true
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
      DispatchQueue.main.async {
        guard granted, self?.tripWatched == true else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        center.add(
          UNNotificationRequest(
            identifier: AppDelegate.tripNotification,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
      }
    }
  }

  private func stopWatchingTrip() {
    tripWatched = false
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: [AppDelegate.tripNotification])
    center.removeDeliveredNotifications(withIdentifiers: [AppDelegate.tripNotification])
  }
}
