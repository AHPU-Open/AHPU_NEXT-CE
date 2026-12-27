import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 按 Apple 规范在 didFinishLaunchingWithOptions 第一时间绑定通知代理，
    // 防止冷启动点击系统通知时丢失目标路由。
    UNUserNotificationCenter.current().delegate = IosNativeBridge.shared
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    IosNativeBridge.shared.attach(messenger: engineBridge.applicationRegistrar.messenger())
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if IosNativeBridge.shared.handleIncomingUrl(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }
}
