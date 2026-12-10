import Flutter
import UIKit
import UniformTypeIdentifiers

class SceneDelegate: FlutterSceneDelegate {
  private static let shareChannelName = "com.example.ketion/share_target"
  private static let pasteboardTokenType = "com.example.ketion.share.token"
  private static let pasteboardManifestType = "com.example.ketion.share.manifest"

  static func resolveAppGroupIds() -> [String] {
    var candidates: [String] = []

    func appendUnique(_ value: String?) {
      guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            !raw.contains("$("),
            !candidates.contains(raw) else {
        return
      }
      candidates.append(raw)
    }

    func collect(fromInfoDictionary dict: [String: Any]?) {
      guard let dict = dict else { return }
      if let altGroups = dict["ALTAppGroups"] as? [String] {
        altGroups.forEach { appendUnique($0) }
      }
      appendUnique(dict["AppGroupId"] as? String)
    }

    var bundles: [Bundle] = [Bundle.main]
    let mainURL = Bundle.main.bundleURL
    if mainURL.pathExtension == "appex" {
      let hostURL = mainURL.deletingLastPathComponent().deletingLastPathComponent()
      if hostURL.pathExtension == "app", let hostBundle = Bundle(url: hostURL) {
        bundles.append(hostBundle)
      }
    }

    // 1. Entitlements from installed provisioning profile (covers rewritten group IDs / Team prefixes).
    for bundle in bundles {
      if let groups = extractAppGroupsFromProvisioningProfile(in: bundle) {
        groups.forEach { appendUnique($0) }
      }
    }

    // 2. Info.plist metadata (AltStore / SideStore ALTAppGroups and AppGroupId).
    for bundle in bundles {
      collect(fromInfoDictionary: bundle.infoDictionary)
    }

    // 3. Derived group.<hostBundleIdentifier> if a signer rewrote bundle identifiers.
    if let mainId = Bundle.main.bundleIdentifier, !mainId.isEmpty {
      let hostId = mainId.hasSuffix(".KetionShareExtension")
        ? String(mainId.dropLast(".KetionShareExtension".count))
        : mainId
      appendUnique("group.\(hostId)")
    }

    appendUnique("group.com.example.ketion")
    return candidates
  }

  private static func extractAppGroupsFromProvisioningProfile(in bundle: Bundle) -> [String]? {
    guard let provisionURL = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
          let data = try? Data(contentsOf: provisionURL),
          let startRange = data.range(of: Data("<?xml".utf8)),
          let endRange = data.range(of: Data("</plist>".utf8)),
          startRange.lowerBound < endRange.upperBound else {
      return nil
    }
    let plistData = data[startRange.lowerBound..<endRange.upperBound]
    guard let plist = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
          ) as? [String: Any],
          let entitlements = plist["Entitlements"] as? [String: Any],
          let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
      return nil
    }
    return groups
  }

  static func resolveAppGroupId() -> String {
    let candidates = resolveAppGroupIds()
    for candidate in candidates {
      if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
        return candidate
      }
    }
    return candidates.first ?? "group.com.example.ketion"
  }

  private static func resolveAppGroupContainerURL() -> URL? {
    for candidate in resolveAppGroupIds() {
      if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) {
        return url
      }
    }
    return nil
  }

  private static var appGroupId: String { resolveAppGroupId() }
  private static var pendingShares: [[String: Any]] = []
  private static var pendingPasteboardTokens: [String] = []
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
    Self.consumePendingPasteboardTokensIfReady(presenter: window?.rootViewController)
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

    return materializeTransferredItems(json)
  }

  private static func materializeTransferredItems(_ items: [[String: Any]]) -> [[String: Any]] {
    var materialized: [[String: Any]] = []
    for item in items {
      let type = item["type"] as? String
      if type == "file",
         let base64Str = item["base64Data"] as? String,
         let fileData = Data(base64Encoded: base64Str) {
        let name = (item["name"] as? String) ?? "shared_file.bin"
        let mimeType = (item["mimeType"] as? String) ?? "application/octet-stream"
        if let saved = persistIncomingFileData(fileData, fileName: name, mimeType: mimeType) {
          materialized.append(saved)
        }
      } else {
        materialized.append(item)
      }
    }
    return materialized
  }

  private static func incomingCacheDirectory() -> URL? {
    let fileManager = FileManager.default
    guard let cacheDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      return nil
    }
    let incomingDir = cacheDir.appendingPathComponent("shared_incoming", isDirectory: true)
    try? fileManager.createDirectory(at: incomingDir, withIntermediateDirectories: true)
    return incomingDir
  }

  private static func cleanupOldIncomingCache(olderThan interval: TimeInterval = 24 * 60 * 60) {
    guard let incomingDir = incomingCacheDirectory(),
          let urls = try? FileManager.default.contentsOfDirectory(
            at: incomingDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
          ) else {
      return
    }
    let cutoff = Date().addingTimeInterval(-interval)
    for url in urls {
      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
      if let modified = values?.contentModificationDate, modified < cutoff {
        try? FileManager.default.removeItem(at: url)
      }
    }
  }

  private static func sanitizeFileName(_ rawName: String, fallbackMimeType: String) -> String {
    var fileName = (rawName as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
    if fileName.isEmpty || fileName == "/" {
      fileName = "shared_file"
    }
    if (fileName as NSString).pathExtension.isEmpty {
      if #available(iOS 14.0, *),
         let uti = UTType(mimeType: fallbackMimeType),
         let ext = uti.preferredFilenameExtension,
         !ext.isEmpty {
        fileName = "\(fileName).\(ext)"
      } else if fallbackMimeType == "image/jpeg" {
        fileName = "\(fileName).jpg"
      } else if fallbackMimeType == "video/mp4" {
        fileName = "\(fileName).mp4"
      } else if fallbackMimeType == "application/pdf" {
        fileName = "\(fileName).pdf"
      }
    }
    return fileName
  }

  private static func persistIncomingFileData(
    _ data: Data,
    fileName rawName: String,
    mimeType: String
  ) -> [String: Any]? {
    cleanupOldIncomingCache()
    guard let incomingDir = incomingCacheDirectory() else { return nil }
    let fileName = sanitizeFileName(rawName, fallbackMimeType: mimeType)
    let destUrl = incomingDir.appendingPathComponent(
      "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))_\(fileName)"
    )
    do {
      try data.write(to: destUrl, options: .atomic)
      return [
        "type": "file",
        "name": fileName,
        "localPath": destUrl.path,
        "mimeType": mimeType,
        "size": Int64(data.count)
      ]
    } catch {
      return nil
    }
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
    guard let groupURL = resolveAppGroupContainerURL() else {
      return []
    }
    let manifestURL = groupURL.appendingPathComponent("pending_shares.json")
    guard let data = try? Data(contentsOf: manifestURL),
          let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]] else {
      return []
    }
    return json.map { item in
      guard (item["type"] as? String) == "file",
            let localPath = item["localPath"] as? String,
            let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
            let diskSize = attrs[.size] as? Int64,
            diskSize > 0 else {
        return item
      }
      let reported = (item["size"] as? NSNumber)?.int64Value ?? 0
      if reported > 0 {
        return item
      }
      var updated = item
      updated["size"] = diskSize
      return updated
    }
  }

  private static func clearAppGroupPendingShares() {
    guard let groupURL = resolveAppGroupContainerURL() else {
      return
    }
    let manifestURL = groupURL.appendingPathComponent("pending_shares.json")
    try? FileManager.default.removeItem(at: manifestURL)
  }

  private func setupShareChannelIfNeeded() {
    guard let controller = window?.rootViewController as? FlutterViewController else { return }
    Self.configureShareChannel(with: controller)
    AlarmKitBridge.configureChannel(with: controller)
  }

  static func configureShareChannel(with controller: FlutterViewController) {
    guard shareMethodChannel == nil else { return }

    let channel = FlutterMethodChannel(name: shareChannelName, binaryMessenger: controller.binaryMessenger)
    shareMethodChannel = channel

    channel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      if call.method == "getPendingShares" {
        isShareChannelReady = true
        let pasteboardItems = consumePendingPasteboardTokensSync(
          onlyIfActive: true,
          presenter: nil
        )
        result(drainAllPendingShares(including: pasteboardItems))
      } else if call.method == "clearPendingShares" {
        _ = consumePendingPasteboardTokensSync(onlyIfActive: true, presenter: nil)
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
    var pasteboardTokens: [String] = []
    var triggeredByShareUrl = false

    for url in urls {
      if isInternalShareUrl(url) {
        triggeredByShareUrl = true
        if let token = pasteboardTokenFromUrl(url) {
          pasteboardTokens.append(token)
        }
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

    if !pasteboardTokens.isEmpty {
      sharesLock.lock()
      for token in pasteboardTokens where !pendingPasteboardTokens.contains(token) {
        pendingPasteboardTokens.append(token)
      }
      sharesLock.unlock()
      let consumed = consumePendingPasteboardTokensSync(onlyIfActive: true, presenter: nil)
      receivedItems.append(contentsOf: consumed)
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

  private static func pasteboardTokenFromUrl(_ url: URL) -> String? {
    guard isInternalShareUrl(url),
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let source = components.queryItems?.first(where: { $0.name == "source" })?.value,
          source == "pasteboard",
          let token = components.queryItems?.first(where: { $0.name == "token" })?.value,
          !token.isEmpty else {
      return nil
    }
    return token
  }

  static func consumePendingPasteboardTokensIfReady(presenter: UIViewController?) {
    // Called from sceneDidBecomeActive where the scene is active even if UIApplicationState is still transitioning.
    let items = consumePendingPasteboardTokensSync(onlyIfActive: false, presenter: presenter)
    guard !items.isEmpty else { return }

    if let channel = shareMethodChannel, isShareChannelReady {
      let allItems = drainAllPendingShares(including: items)
      if !allItems.isEmpty {
        channel.invokeMethod("onShareReceived", arguments: allItems)
      }
    } else {
      sharesLock.lock()
      pendingShares.append(contentsOf: items)
      sharesLock.unlock()
    }
  }

  private static func consumePendingPasteboardTokensSync(
    onlyIfActive: Bool,
    presenter: UIViewController?
  ) -> [[String: Any]] {
    if onlyIfActive && UIApplication.shared.applicationState != .active {
      return []
    }

    sharesLock.lock()
    let tokens = pendingPasteboardTokens
    pendingPasteboardTokens.removeAll()
    sharesLock.unlock()

    guard !tokens.isEmpty else { return [] }

    var allItems: [[String: Any]] = []
    var failedTokens: [String] = []

    for expectedToken in tokens {
      if let items = readPasteboardShare(expectedToken: expectedToken) {
        allItems.append(contentsOf: items)
      } else {
        failedTokens.append(expectedToken)
      }
    }

    if allItems.isEmpty && !failedTokens.isEmpty {
      sharesLock.lock()
      for token in failedTokens where !pendingPasteboardTokens.contains(token) {
        pendingPasteboardTokens.append(token)
      }
      sharesLock.unlock()

      if let presenter = presenter, presenter.presentedViewController == nil {
        let alert = UIAlertController(
          title: "Paste Permission Needed",
          message: "Tap \"Allow Paste\" when prompted so Ketion can attach shared files without App Groups.",
          preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Retry", style: .default) { _ in
          consumePendingPasteboardTokensIfReady(presenter: presenter)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
          sharesLock.lock()
          pendingPasteboardTokens.removeAll { failedTokens.contains($0) }
          sharesLock.unlock()
        })
        presenter.present(alert, animated: true)
      }
    }

    return allItems
  }

  private static func readPasteboardChunkData(
    from pasteboard: UIPasteboard,
    type: String
  ) -> Data? {
    // Only read via itemSet index so we never issue a duplicate pasteboard access when paste permission is denied.
    guard let itemSet = pasteboard.itemSet(withPasteboardTypes: [type]) else {
      return nil
    }
    return pasteboard.data(forPasteboardType: type, inItemSet: itemSet)?.first
  }

  private static func readPasteboardShare(expectedToken: String) -> [[String: Any]]? {
    let pasteboard = UIPasteboard.general
    guard let tokenData = readPasteboardChunkData(from: pasteboard, type: pasteboardTokenType),
          let actualToken = String(data: tokenData, encoding: .utf8),
          actualToken == expectedToken,
          let manifestData = readPasteboardChunkData(from: pasteboard, type: pasteboardManifestType),
          let manifest = try? JSONSerialization.jsonObject(with: manifestData, options: []) as? [[String: Any]] else {
      return nil
    }

    var results: [[String: Any]] = []
    var createdLocalPaths: [String] = []
    let cleanupPartialFiles: () -> Void = {
      for path in createdLocalPaths {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    for entry in manifest {
      let type = entry["type"] as? String
      if type == "file",
         let chunkPrefix = entry["chunkKeyPrefix"] as? String,
         let chunkCount = (entry["chunkCount"] as? NSNumber)?.intValue,
         chunkCount > 0 {
        let name = (entry["name"] as? String) ?? "shared_file.bin"
        let mimeType = (entry["mimeType"] as? String) ?? "application/octet-stream"
        guard let saved = persistChunkedPasteboardFile(
          from: pasteboard,
          chunkPrefix: chunkPrefix,
          chunkCount: chunkCount,
          fileName: name,
          mimeType: mimeType
        ) else {
          cleanupPartialFiles()
          return nil
        }
        if let localPath = saved["localPath"] as? String {
          createdLocalPaths.append(localPath)
        }
        results.append(saved)
      } else if type == "file", let fileKey = entry["pasteboardFileKey"] as? String {
        guard let fileData = readPasteboardChunkData(from: pasteboard, type: fileKey) else {
          cleanupPartialFiles()
          return nil
        }
        let name = (entry["name"] as? String) ?? "shared_file.bin"
        let mimeType = (entry["mimeType"] as? String) ?? "application/octet-stream"
        guard let saved = persistIncomingFileData(fileData, fileName: name, mimeType: mimeType) else {
          cleanupPartialFiles()
          return nil
        }
        if let localPath = saved["localPath"] as? String {
          createdLocalPaths.append(localPath)
        }
        results.append(saved)
      } else {
        results.append(entry)
      }
    }

    // Clear Ketion's temporary share items from the clipboard once consumed.
    pasteboard.items = []
    return results
  }

  private static func persistChunkedPasteboardFile(
    from pasteboard: UIPasteboard,
    chunkPrefix: String,
    chunkCount: Int,
    fileName rawName: String,
    mimeType: String
  ) -> [String: Any]? {
    cleanupOldIncomingCache()
    guard let incomingDir = incomingCacheDirectory() else { return nil }
    let fileName = sanitizeFileName(rawName, fallbackMimeType: mimeType)
    let destUrl = incomingDir.appendingPathComponent(
      "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))_\(fileName)"
    )

    try? FileManager.default.removeItem(at: destUrl)
    guard FileManager.default.createFile(atPath: destUrl.path, contents: nil),
          let handle = try? FileHandle(forWritingTo: destUrl) else {
      return nil
    }

    var writeSucceeded = true
    for chunkIndex in 0..<chunkCount {
      let chunkKey = "\(chunkPrefix).\(chunkIndex)"
      let ok: Bool = autoreleasepool {
        guard let chunkData = readPasteboardChunkData(from: pasteboard, type: chunkKey) else {
          return false
        }
        if #available(iOS 13.4, *) {
          do {
            try handle.write(contentsOf: chunkData)
          } catch {
            return false
          }
        } else {
          handle.write(chunkData)
        }
        return true
      }
      if !ok {
        writeSucceeded = false
        break
      }
    }

    if #available(iOS 13.4, *) {
      try? handle.close()
    } else {
      handle.closeFile()
    }

    guard writeSucceeded else {
      try? FileManager.default.removeItem(at: destUrl)
      return nil
    }

    let attrs = try? FileManager.default.attributesOfItem(atPath: destUrl.path)
    let fileSize = attrs?[.size] as? Int64 ?? 0
    return [
      "type": "file",
      "name": fileName,
      "localPath": destUrl.path,
      "mimeType": mimeType,
      "size": fileSize
    ]
  }

  private static func streamCopyIncomingFile(from sourceUrl: URL, to destUrl: URL) -> Bool {
    guard let input = InputStream(url: sourceUrl),
          let output = OutputStream(url: destUrl, append: false) else {
      return false
    }
    input.open()
    output.open()
    defer {
      input.close()
      output.close()
    }

    let bufferSize = 1024 * 1024
    var buffer = [UInt8](repeating: 0, count: bufferSize)
    while input.hasBytesAvailable {
      let bytesRead = input.read(&buffer, maxLength: bufferSize)
      if bytesRead < 0 {
        return false
      }
      if bytesRead == 0 {
        break
      }
      var totalWritten = 0
      while totalWritten < bytesRead {
        let written = buffer.withUnsafeBytes { rawPtr -> Int in
          guard let base = rawPtr.bindMemory(to: UInt8.self).baseAddress else { return -1 }
          return output.write(base.advanced(by: totalWritten), maxLength: bytesRead - totalWritten)
        }
        if written <= 0 {
          return false
        }
        totalWritten += written
      }
    }
    return input.streamError == nil && output.streamError == nil
  }

  private static func streamCopyViaFileHandle(from sourceUrl: URL, to destUrl: URL) -> Bool {
    try? FileManager.default.removeItem(at: destUrl)
    guard FileManager.default.createFile(atPath: destUrl.path, contents: nil),
          let reader = try? FileHandle(forReadingFrom: sourceUrl),
          let writer = try? FileHandle(forWritingTo: destUrl) else {
      try? FileManager.default.removeItem(at: destUrl)
      return false
    }
    defer {
      if #available(iOS 13.4, *) {
        try? reader.close()
        try? writer.close()
      } else {
        reader.closeFile()
        writer.closeFile()
      }
    }

    let chunkSize = 1024 * 1024
    while true {
      let ok: Bool? = autoreleasepool {
        if #available(iOS 13.4, *) {
          do {
            guard let data = try reader.read(upToCount: chunkSize), !data.isEmpty else {
              return nil
            }
            try writer.write(contentsOf: data)
            return true
          } catch {
            return false
          }
        } else {
          let data = reader.readData(ofLength: chunkSize)
          if data.isEmpty {
            return nil
          }
          writer.write(data)
          return true
        }
      }
      if ok == false {
        try? FileManager.default.removeItem(at: destUrl)
        return false
      }
      if ok == nil {
        break
      }
    }
    return true
  }

  private static func resolveUbiquitousTargetIfPlaceholder(_ url: URL) -> URL {
    let name = url.lastPathComponent
    if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
      let trimmed = String(name.dropFirst().dropLast(".icloud".count))
      if !trimmed.isEmpty {
        return url.deletingLastPathComponent().appendingPathComponent(trimmed)
      }
    }
    return url
  }

  private static func ensureLocalUbiquitousFileIfNeeded(at url: URL) {
    let targetURL = resolveUbiquitousTargetIfPlaceholder(url)
    let values = try? targetURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
    let needsDownload = values?.isUbiquitousItem == true &&
      values?.ubiquitousItemDownloadingStatus == .notDownloaded
    guard needsDownload || targetURL != url else { return }

    try? FileManager.default.startDownloadingUbiquitousItem(at: targetURL)
    guard !Thread.isMainThread else { return }

    for _ in 0..<15 {
      if FileManager.default.fileExists(atPath: targetURL.path) {
        let updated = try? targetURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        if updated?.ubiquitousItemDownloadingStatus != .notDownloaded {
          break
        }
      }
      Thread.sleep(forTimeInterval: 0.1)
    }
  }

  private static func processIncomingFileUrl(_ rawUrl: URL) -> [String: Any]? {
    cleanupOldIncomingCache()
    let url = resolveUbiquitousTargetIfPlaceholder(rawUrl)
    let accessingOriginal = url.startAccessingSecurityScopedResource()
    defer {
      if accessingOriginal {
        url.stopAccessingSecurityScopedResource()
      }
    }
    ensureLocalUbiquitousFileIfNeeded(at: url)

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
    guard let incomingDir = incomingCacheDirectory() else {
      return nil
    }

    let sanitizedName = sanitizeFileName(fileName, fallbackMimeType: mimeType)
    let destinationUrl = incomingDir.appendingPathComponent(
      "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))_\(sanitizedName)"
    )
    try? fileManager.removeItem(at: destinationUrl)

    let tryCopySource: (URL) -> Bool = { sourceFile in
      do {
        try fileManager.copyItem(at: sourceFile, to: destinationUrl)
        let vals = try? destinationUrl.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if vals?.isSymbolicLink != true &&
           vals?.isDirectory != true &&
           fileManager.isReadableFile(atPath: destinationUrl.path) {
          return true
        }
        try? fileManager.removeItem(at: destinationUrl)
      } catch {
        try? fileManager.removeItem(at: destinationUrl)
      }
      if streamCopyIncomingFile(from: sourceFile, to: destinationUrl) &&
         fileManager.isReadableFile(atPath: destinationUrl.path) {
        return true
      }
      try? fileManager.removeItem(at: destinationUrl)
      if streamCopyViaFileHandle(from: sourceFile, to: destinationUrl) &&
         fileManager.isReadableFile(atPath: destinationUrl.path) {
        return true
      }
      try? fileManager.removeItem(at: destinationUrl)
      return false
    }

    var copied = false
    let coordinateCopy: (NSFileCoordinator.ReadingOptions) -> Void = { options in
      var coordError: NSError?
      let coordinator = NSFileCoordinator(filePresenter: nil)
      coordinator.coordinate(readingItemAt: url, options: options, error: &coordError) { coordinatedURL in
        let scopedCoord = coordinatedURL.startAccessingSecurityScopedResource()
        defer {
          if scopedCoord { coordinatedURL.stopAccessingSecurityScopedResource() }
        }
        // Preserve coordinatedURL's security scope first before resolving any symlink.
        if tryCopySource(coordinatedURL) {
          copied = true
          return
        }
        let resolved = coordinatedURL.resolvingSymlinksInPath()
        if resolved != coordinatedURL && tryCopySource(resolved) {
          copied = true
        }
      }
    }

    coordinateCopy(.withoutChanges)
    if !copied {
      coordinateCopy([])
    }
    if !copied {
      coordinateCopy(.forUploading)
    }
    if !copied {
      copied = tryCopySource(url)
      if !copied {
        let resolved = url.resolvingSymlinksInPath()
        if resolved != url {
          let scopedResolved = resolved.startAccessingSecurityScopedResource()
          defer {
            if scopedResolved { resolved.stopAccessingSecurityScopedResource() }
          }
          copied = tryCopySource(resolved)
        }
      }
    }

    guard copied else {
      try? fileManager.removeItem(at: destinationUrl)
      return nil
    }

    // copyItem preserves the source file's mtime; refresh it so cache pruning only removes stale copies.
    try? fileManager.setAttributes(
      [.modificationDate: Date()],
      ofItemAtPath: destinationUrl.path
    )

    let attributes = try? fileManager.attributesOfItem(atPath: destinationUrl.path)
    let fileSize = attributes?[.size] as? Int64 ?? 0

    return [
      "type": "file",
      "name": sanitizedName,
      "localPath": destinationUrl.path,
      "mimeType": mimeType,
      "size": fileSize
    ]
  }
}
