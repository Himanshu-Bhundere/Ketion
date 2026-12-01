import Flutter
import UIKit
import UniformTypeIdentifiers

class SceneDelegate: FlutterSceneDelegate {
  private static let shareChannelName = "com.example.ketion/share_target"
  static func resolveAppGroupId() -> String {
    if let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
       let firstGroup = altGroups.first,
       !firstGroup.isEmpty {
      return firstGroup
    }
    if let configuredGroup = Bundle.main.object(forInfoDictionaryKey: "AppGroupId") as? String,
       !configuredGroup.isEmpty,
       !configuredGroup.contains("$(") {
      return configuredGroup
    }
    return "group.com.example.ketion"
  }
  private static var appGroupId: String { resolveAppGroupId() }
  private static var pendingShares: [[String: Any]] = []
  private static let sharesLock = NSLock()
  private static var shareMethodChannel: FlutterMethodChannel?
  private static var isShareChannelReady = false

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)

    setupShareChannelIfNeeded()

    if !connectionOptions.urlContexts.isEmpty {
      handleIncomingUrls(connectionOptions.urlContexts)
    }
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    setupShareChannelIfNeeded()
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    // Only forward non-file, non-internal-share URLs to Flutter engine so GoRouter does not
    // replace an open editor note or treat file paths as routes.
    let forwardableUrls = URLContexts.filter {
      !$0.url.isFileURL && !Self.isInternalShareUrl($0.url)
    }
    if !forwardableUrls.isEmpty {
      super.scene(scene, openURLContexts: Set(forwardableUrls))
    }
    setupShareChannelIfNeeded()
    handleIncomingUrls(URLContexts)
  }

  private static func isInternalShareUrl(_ url: URL) -> Bool {
    return url.scheme?.lowercased() == "ketion"
  }

  private static func decodeSharePayloadFromUrl(_ url: URL) -> [[String: Any]] {
    guard isInternalShareUrl(url),
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let rawPayload = components.queryItems?.first(where: { $0.name == "payload" })?.value,
          !rawPayload.isEmpty else {
      return []
    }

    var base64 = rawPayload
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let remainder = base64.count % 4
    if remainder > 0 {
      base64 += String(repeating: "=", count: 4 - remainder)
    }

    guard let data = Data(base64Encoded: base64),
          let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]] else {
      return []
    }
    return json
  }

  private static func drainAllPendingShares(including extra: [[String: Any]] = []) -> [[String: Any]] {
    sharesLock.lock()
    defer { sharesLock.unlock() }

    var shares = pendingShares
    pendingShares.removeAll()
    shares.append(contentsOf: readAppGroupPendingShares())
    clearAppGroupPendingShares()
    shares.append(contentsOf: extra)
    return shares
  }

  private static func readAppGroupPendingShares() -> [[String: Any]] {
    guard let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) else {
      return []
    }
    let manifestURL = groupURL.appendingPathComponent("pending_shares.json")
    guard let data = try? Data(contentsOf: manifestURL),
          let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]] else {
      return []
    }
    return json
  }

  private static func clearAppGroupPendingShares() {
    guard let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) else {
      return
    }
    let manifestURL = groupURL.appendingPathComponent("pending_shares.json")
    try? FileManager.default.removeItem(at: manifestURL)
  }

  private func setupShareChannelIfNeeded() {
    guard let controller = window?.rootViewController as? FlutterViewController else { return }
    Self.configureShareChannel(with: controller)
  }

  static func configureShareChannel(with controller: FlutterViewController) {
    guard shareMethodChannel == nil else { return }

    let channel = FlutterMethodChannel(name: shareChannelName, binaryMessenger: controller.binaryMessenger)
    shareMethodChannel = channel

    channel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      if call.method == "getPendingShares" {
        isShareChannelReady = true
        result(drainAllPendingShares())
      } else if call.method == "clearPendingShares" {
        _ = drainAllPendingShares()
        result(nil)
      } else if call.method == "setActiveNoteId" {
        let args = call.arguments as? [String: Any]
        let noteId = args?["noteId"] as? String
        let defaults = UserDefaults(suiteName: appGroupId)
        if let noteId = noteId, !noteId.isEmpty {
          defaults?.set(noteId, forKey: "last_opened_note_id")
        } else {
          defaults?.removeObject(forKey: "last_opened_note_id")
        }
        result(nil)
      } else if call.method == "getLastOpenedNoteId" {
        let defaults = UserDefaults(suiteName: appGroupId)
        result(defaults?.string(forKey: "last_opened_note_id"))
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handleIncomingUrls(_ urlContexts: Set<UIOpenURLContext>) {
    Self.processIncomingUrls(urlContexts.map(\.url))
  }

  static func shouldForwardUrlToFlutter(_ url: URL) -> Bool {
    return !url.isFileURL && !isInternalShareUrl(url)
  }

  static func processIncomingUrls(_ urls: [URL]) {
    var receivedItems: [[String: Any]] = []
    var triggeredByShareUrl = false

    for url in urls {
      if isInternalShareUrl(url) {
        triggeredByShareUrl = true
        receivedItems.append(contentsOf: decodeSharePayloadFromUrl(url))
      } else if url.isFileURL {
        if let item = processIncomingFileUrl(url) {
          receivedItems.append(item)
        }
      } else if let scheme = url.scheme, scheme == "http" || scheme == "https" {
        receivedItems.append([
          "type": "link",
          "name": url.absoluteString,
          "url": url.absoluteString,
        ])
      }
    }

    guard triggeredByShareUrl || !receivedItems.isEmpty else { return }

    if let channel = shareMethodChannel, isShareChannelReady {
      let allItems = drainAllPendingShares(including: receivedItems)
      if !allItems.isEmpty {
        channel.invokeMethod("onShareReceived", arguments: allItems)
      }
    } else if !receivedItems.isEmpty {
      sharesLock.lock()
      pendingShares.append(contentsOf: receivedItems)
      sharesLock.unlock()
    }
  }

  private static func processIncomingFileUrl(_ url: URL) -> [String: Any]? {
    let accessing = url.startAccessingSecurityScopedResource()
    defer {
      if accessing {
        url.stopAccessingSecurityScopedResource()
      }
    }

    let fileName = url.lastPathComponent
    let fileExtension = url.pathExtension.lowercased()

    var mimeType = "application/octet-stream"
    if #available(iOS 14.0, *) {
      if let utType = UTType(filenameExtension: fileExtension),
         let preferredMime = utType.preferredMIMEType {
        mimeType = preferredMime
      }
    } else {
      if ["jpg", "jpeg", "png", "gif", "webp"].contains(fileExtension) {
        mimeType = "image/\(fileExtension == "jpg" ? "jpeg" : fileExtension)"
      } else if ["mp4", "mov", "m4v"].contains(fileExtension) {
        mimeType = "video/\(fileExtension)"
      } else if ["mp3", "m4a", "wav", "aac"].contains(fileExtension) {
        mimeType = "audio/\(fileExtension)"
      } else if fileExtension == "pdf" {
        mimeType = "application/pdf"
      }
    }

    let fileManager = FileManager.default
    guard let cacheDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      return nil
    }

    let incomingDir = cacheDir.appendingPathComponent("shared_incoming")
    try? fileManager.createDirectory(at: incomingDir, withIntermediateDirectories: true)

    let destinationUrl = incomingDir.appendingPathComponent("\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))_\(fileName)")
    try? fileManager.removeItem(at: destinationUrl)

    do {
      try fileManager.copyItem(at: url, to: destinationUrl)
      let attributes = try fileManager.attributesOfItem(atPath: destinationUrl.path)
      let fileSize = attributes[.size] as? Int64 ?? 0

      return [
        "type": "file",
        "name": fileName,
        "localPath": destinationUrl.path,
        "mimeType": mimeType,
        "size": fileSize
      ]
    } catch {
      return [
        "type": "file",
        "name": fileName,
        "localPath": url.path,
        "mimeType": mimeType,
        "size": 0
      ]
    }
  }
}
