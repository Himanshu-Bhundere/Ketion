import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    }
    if let controller = window?.rootViewController as? FlutterViewController {
      SceneDelegate.configureShareChannel(with: controller)
      AlarmKitBridge.configureChannel(with: controller)
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if let controller = window?.rootViewController as? FlutterViewController {
      SceneDelegate.configureShareChannel(with: controller)
      AlarmKitBridge.configureChannel(with: controller)
    }
    SceneDelegate.processIncomingUrls([url])
    if SceneDelegate.shouldForwardUrlToFlutter(url) {
      return super.application(app, open: url, options: options)
    }
    return true
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
