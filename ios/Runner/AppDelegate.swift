import Flutter
import UIKit
import UserNotifications
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let periodicSyncTaskIdentifier = "ketion.sync.periodic"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Under UIScene, Flutter registers plugins after didFinishLaunching returns.
    // Register BGTaskScheduler handlers here so Workmanager never throws
    // NSInternalInconsistencyException on sign-in or subsequent cold launches.
    WorkmanagerPlugin.registerLaunchHandlers()
    WorkmanagerPlugin.registerPeriodicTask(withIdentifier: Self.periodicSyncTaskIdentifier)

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
