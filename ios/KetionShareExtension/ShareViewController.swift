import UIKit
import Social
import MobileCoreServices
import UniformTypeIdentifiers
import AVFoundation
import ObjectiveC

@objc(ShareViewController)
class ShareViewController: UIViewController {
    private static let maxInlineFileTotalBytes: Int64 = 256 * 1024
    private static let maxPasteboardTotalBytes: Int64 = 40 * 1024 * 1024
    private static let pasteboardTokenType = "com.example.ketion.share.token"
    private static let pasteboardManifestType = "com.example.ketion.share.manifest"
    private static let pasteboardFileTypePrefix = "com.example.ketion.share.file."

    private var appGroupId: String {
        let candidates = resolveAppGroupIds()
        for candidate in candidates {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
                return candidate
            }
        }
        return candidates.first ?? "group.com.example.ketion"
    }
    private var activityIndicator: UIActivityIndicatorView!
    private let syncQueue = DispatchQueue(label: "com.example.ketion.share_sync")
    private var stagedTempFileURLs: [URL] = []
    private var hasStartedProcessing = false
    private var didCompleteExtension = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.9)

        activityIndicator = UIActivityIndicatorView(style: .large)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.startAnimating()
        view.addSubview(activityIndicator)

        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStartedProcessing else { return }
        hasStartedProcessing = true
        processIncomingShare()
    }

    private func processIncomingShare() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            completeExtension()
            return
        }

        let group = DispatchGroup()
        var extractedItems: [[String: Any]] = []
        var fallbackTexts: [String] = []

        for item in items {
            let attachments = item.attachments ?? []
            var itemHandledAttachment = false

            for provider in attachments {
                itemHandledAttachment = true

                // 1. Video & Movie types (Apple Photos videos, QuickTime, MP4, etc.)
                if isVideoProvider(provider) {
                    group.enter()
                    let candidates = candidateTypeIdentifiers(
                        for: provider,
                        matching: [.movie, .video, .audiovisualContent],
                        fallbacks: [
                            "com.apple.quicktime-movie",
                            "public.mpeg-4",
                            UTType.movie.identifier,
                            UTType.video.identifier,
                            UTType.audiovisualContent.identifier,
                            UTType.fileURL.identifier,
                        ]
                    )
                    loadFileOrDataFromCandidates(
                        provider: provider,
                        typeIds: candidates,
                        fallbackExtension: "mov"
                    ) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
                // 2. Image types (Photos, Screenshots, Live Photos, third-party apps)
                else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    group.enter()
                    let candidates = candidateTypeIdentifiers(
                        for: provider,
                        matching: [.image],
                        fallbacks: [UTType.image.identifier, UTType.fileURL.identifier]
                    )
                    loadImageFromCandidates(provider: provider, typeIds: candidates) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
                // 3. Explicit File URLs (Files app, third-party document providers)
                else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    group.enter()
                    let companionId = provider.registeredTypeIdentifiers.first {
                        $0 != UTType.fileURL.identifier
                    }
                    let companionExt = companionId.flatMap { UTType($0)?.preferredFilenameExtension }
                    let candidateIds = [UTType.fileURL.identifier] +
                        provider.registeredTypeIdentifiers.filter { $0 != UTType.fileURL.identifier }
                    loadFileOrDataFromCandidates(
                        provider: provider,
                        typeIds: candidateIds,
                        fallbackExtension: companionExt
                    ) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
                // 4. PDF documents
                else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                    group.enter()
                    loadFileOrDataFromCandidates(
                        provider: provider,
                        typeIds: [UTType.pdf.identifier, UTType.fileURL.identifier],
                        fallbackExtension: "pdf"
                    ) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
                // 5. Audio files (Voice Memos, Music, audio messages)
                else if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
                    group.enter()
                    let candidates = candidateTypeIdentifiers(
                        for: provider,
                        matching: [.audio],
                        fallbacks: [UTType.audio.identifier, UTType.fileURL.identifier]
                    )
                    loadFileOrDataFromCandidates(
                        provider: provider,
                        typeIds: candidates,
                        fallbackExtension: "m4a"
                    ) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
                // 6. Web URLs (Safari, Chrome, YouTube, Instagram, etc.)
                else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    group.enter()
                    loadURL(provider: provider) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
                // 7. Plain text / Rich text / HTML
                else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) ||
                        provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
                    group.enter()
                    let typeId = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                        ? UTType.plainText.identifier
                        : UTType.text.identifier
                    loadText(provider: provider, typeId: typeId) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
                // 8. Any other generic file, data, or content type
                else if !provider.registeredTypeIdentifiers.isEmpty {
                    group.enter()
                    let firstId = provider.registeredTypeIdentifiers.first!
                    let ext = UTType(firstId)?.preferredFilenameExtension
                    loadFileOrDataFromCandidates(
                        provider: provider,
                        typeIds: provider.registeredTypeIdentifiers,
                        fallbackExtension: ext
                    ) { itemMap in
                        if let itemMap = itemMap {
                            self.syncQueue.sync { extractedItems.append(itemMap) }
                        }
                        group.leave()
                    }
                }
            }

            if let text = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                if !itemHandledAttachment {
                    syncQueue.sync {
                        extractedItems.append(makeTextOrLinkItem(text))
                    }
                } else {
                    syncQueue.sync {
                        fallbackTexts.append(text)
                    }
                }
            }
        }

        let hadAnyAttachment = items.contains { !($0.attachments ?? []).isEmpty }

        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            let finalItems: [[String: Any]] = self.syncQueue.sync {
                if extractedItems.isEmpty && !fallbackTexts.isEmpty {
                    return fallbackTexts.map { self.makeTextOrLinkItem($0) }
                }
                return extractedItems
            }

            self.cleanupOldSharedFiles()
            let savedToAppGroup = self.savePendingShares(finalItems)
            if savedToAppGroup, let launchUrl = URL(string: "ketion://share") {
                self.openHostAppAndComplete(with: launchUrl)
                return
            }

            let fallbackResult = self.prepareFallbackLaunchUrl(for: finalItems)
            if let launchUrl = fallbackResult.url {
                self.openHostAppAndComplete(with: launchUrl)
            } else if let oversizedBytes = fallbackResult.oversizedBytes {
                self.presentTransferLimitAlert(totalBytes: oversizedBytes)
            } else if hadAnyAttachment {
                self.presentUnreadableAttachmentAlert()
            } else {
                self.completeExtension()
            }
        }
    }

    private func isVideoProvider(_ provider: NSItemProvider) -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) ||
           provider.hasItemConformingToTypeIdentifier(UTType.video.identifier) ||
           provider.hasItemConformingToTypeIdentifier("com.apple.quicktime-movie") ||
           provider.hasItemConformingToTypeIdentifier("public.mpeg-4") {
            return true
        }
        // Only treat audiovisualContent as video when it is not purely audio.
        if provider.hasItemConformingToTypeIdentifier(UTType.audiovisualContent.identifier) &&
           !provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
            return true
        }
        return false
    }

    private func candidateTypeIdentifiers(
        for provider: NSItemProvider,
        matching targets: [UTType],
        fallbacks: [String]
    ) -> [String] {
        var result: [String] = []
        for identifier in provider.registeredTypeIdentifiers {
            if let type = UTType(identifier), targets.contains(where: { type.conforms(to: $0) }) {
                result.append(identifier)
            }
        }
        for fallback in fallbacks {
            if provider.hasItemConformingToTypeIdentifier(fallback) && !result.contains(fallback) {
                result.append(fallback)
            }
        }
        if result.isEmpty {
            result = fallbacks
        }
        return result
    }

    private func preferredTypeIdentifier(for provider: NSItemProvider, matching targets: [UTType]) -> String? {
        return provider.registeredTypeIdentifiers.first { identifier in
            guard let type = UTType(identifier) else { return false }
            return targets.contains { type.conforms(to: $0) }
        }
    }

    private func loadFileOrDataFromCandidates(
        provider: NSItemProvider,
        typeIds: [String],
        index: Int = 0,
        fallbackExtension: String?,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        guard index < typeIds.count else {
            completion(nil)
            return
        }
        loadFileOrData(
            provider: provider,
            typeId: typeIds[index],
            fallbackExtension: fallbackExtension
        ) { [weak self] itemMap in
            if let itemMap = itemMap {
                completion(itemMap)
            } else {
                self?.loadFileOrDataFromCandidates(
                    provider: provider,
                    typeIds: typeIds,
                    index: index + 1,
                    fallbackExtension: fallbackExtension,
                    completion: completion
                )
            }
        }
    }

    private func loadFileOrData(
        provider: NSItemProvider,
        typeId: String,
        fallbackExtension: String?,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        provider.loadFileRepresentation(forTypeIdentifier: typeId) { [weak self] temporaryURL, _ in
            guard let self = self else {
                completion(nil)
                return
            }

            if let temporaryURL = temporaryURL,
               let itemMap = self.copyFileToAppGroup(
                   url: temporaryURL,
                   typeId: typeId,
                   fallbackExtension: fallbackExtension
               ) {
                completion(itemMap)
                return
            }

            // Fallback 1: loadItem (URL, Data, or String)
            provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] data, _ in
                guard let self = self else {
                    completion(nil)
                    return
                }

                if let url = data as? URL {
                    if url.isFileURL {
                        completion(self.copyFileToAppGroup(
                            url: url,
                            typeId: typeId,
                            fallbackExtension: fallbackExtension
                        ))
                    } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                        completion([
                            "type": "link",
                            "name": url.absoluteString,
                            "url": url.absoluteString
                        ])
                    } else {
                        completion(self.copyFileToAppGroup(
                            url: url,
                            typeId: typeId,
                            fallbackExtension: fallbackExtension
                        ))
                    }
                    return
                }

                if let rawData = data as? Data {
                    if let parsedUrl = URL(dataRepresentation: rawData, relativeTo: nil),
                       parsedUrl.isFileURL,
                       let itemMap = self.copyFileToAppGroup(
                           url: parsedUrl,
                           typeId: typeId,
                           fallbackExtension: fallbackExtension
                       ) {
                        completion(itemMap)
                        return
                    }
                    completion(self.writeDataToAppGroup(rawData, typeId: typeId, fallbackExtension: fallbackExtension))
                    return
                }

                if let text = data as? String {
                    completion(self.makeTextOrLinkItem(text))
                    return
                }

                // Fallback 2: loadDataRepresentation
                provider.loadDataRepresentation(forTypeIdentifier: typeId) { [weak self] rawData, _ in
                    guard let self = self, let rawData = rawData else {
                        completion(nil)
                        return
                    }
                    completion(self.writeDataToAppGroup(rawData, typeId: typeId, fallbackExtension: fallbackExtension))
                }
            }
        }
    }

    private func loadImageFromCandidates(
        provider: NSItemProvider,
        typeIds: [String],
        index: Int = 0,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        guard index < typeIds.count else {
            completion(nil)
            return
        }
        loadImage(provider: provider, typeId: typeIds[index]) { [weak self] itemMap in
            if let itemMap = itemMap {
                completion(itemMap)
            } else {
                self?.loadImageFromCandidates(
                    provider: provider,
                    typeIds: typeIds,
                    index: index + 1,
                    completion: completion
                )
            }
        }
    }

    private func loadImage(
        provider: NSItemProvider,
        typeId: String,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        provider.loadFileRepresentation(forTypeIdentifier: typeId) { [weak self] tempUrl, _ in
            guard let self = self else {
                completion(nil)
                return
            }
            if let url = tempUrl,
               let itemMap = self.copyFileToAppGroup(url: url, typeId: typeId, fallbackExtension: "jpg") {
                completion(itemMap)
                return
            }

            provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] data, _ in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let url = data as? URL {
                    completion(self.copyFileToAppGroup(url: url, typeId: typeId, fallbackExtension: "jpg"))
                } else if let image = data as? UIImage,
                          let imageData = image.jpegData(compressionQuality: 0.95) ?? image.pngData() {
                    let ext = image.jpegData(compressionQuality: 0.95) != nil ? "jpg" : "png"
                    completion(self.writeDataToAppGroup(imageData, typeId: typeId, fallbackExtension: ext))
                } else if let rawData = data as? Data {
                    completion(self.writeDataToAppGroup(rawData, typeId: typeId, fallbackExtension: "jpg"))
                } else {
                    provider.loadDataRepresentation(forTypeIdentifier: typeId) { [weak self] rawData, _ in
                        guard let self = self, let rawData = rawData else {
                            completion(nil)
                            return
                        }
                        completion(self.writeDataToAppGroup(rawData, typeId: typeId, fallbackExtension: "jpg"))
                    }
                }
            }
        }
    }

    private func loadURL(
        provider: NSItemProvider,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] data, _ in
            guard let self = self else {
                completion(nil)
                return
            }

            if let url = data as? URL {
                if url.isFileURL {
                    completion(self.copyFileToAppGroup(url: url, typeId: UTType.fileURL.identifier))
                } else {
                    completion([
                        "type": "link",
                        "name": url.absoluteString,
                        "url": url.absoluteString
                    ])
                }
                return
            }

            if let rawData = data as? Data,
               let parsed = self.extractUrlOrTextItem(from: rawData) {
                completion(parsed)
                return
            }

            if let text = data as? String {
                completion(self.makeTextOrLinkItem(text))
                return
            }

            provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { [weak self] rawData, _ in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let rawData = rawData,
                   let parsed = self.extractUrlOrTextItem(from: rawData) {
                    completion(parsed)
                    return
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    self.loadText(provider: provider, typeId: UTType.plainText.identifier, completion: completion)
                } else {
                    completion(nil)
                }
            }
        }
    }

    private func extractUrlOrTextItem(from rawData: Data) -> [String: Any]? {
        if let parsedUrl = URL(dataRepresentation: rawData, relativeTo: nil) {
            if parsedUrl.isFileURL {
                return copyFileToAppGroup(url: parsedUrl, typeId: UTType.fileURL.identifier)
            }
            if let scheme = parsedUrl.scheme, !scheme.isEmpty {
                return [
                    "type": "link",
                    "name": parsedUrl.absoluteString,
                    "url": parsedUrl.absoluteString
                ]
            }
        }
        if let str = String(data: rawData, encoding: .utf8),
           !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return makeTextOrLinkItem(str)
        }
        return nil
    }

    private func loadText(
        provider: NSItemProvider,
        typeId: String,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] data, _ in
            guard let self = self else {
                completion(nil)
                return
            }
            if let text = data as? String {
                completion(self.makeTextOrLinkItem(text))
            } else if let attributed = data as? NSAttributedString {
                completion(self.makeTextOrLinkItem(attributed.string))
            } else if let rawData = data as? Data,
                      let text = String(data: rawData, encoding: .utf8) {
                completion(self.makeTextOrLinkItem(text))
            } else if let url = data as? URL {
                if url.isFileURL {
                    completion(self.copyFileToAppGroup(url: url, typeId: typeId))
                } else {
                    completion([
                        "type": "link",
                        "name": url.absoluteString,
                        "url": url.absoluteString
                    ])
                }
            } else {
                completion(nil)
            }
        }
    }

    private func makeTextOrLinkItem(_ rawText: String) -> [String: Any] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isUrl = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) &&
            !trimmed.contains(where: { $0.isWhitespace })
        if isUrl {
            return [
                "type": "link",
                "name": trimmed,
                "url": trimmed
            ]
        }
        return [
            "type": "text",
            "name": "Shared Text",
            "text": rawText
        ]
    }

    private func copyFileToAppGroup(
        url: URL,
        typeId: String? = nil,
        fallbackExtension: String? = nil
    ) -> [String: Any]? {
        let isSecurityScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isSecurityScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let staging = stagingDirectoryURL()
        try? FileManager.default.createDirectory(at: staging.directory, withIntermediateDirectories: true, attributes: nil)

        var fileName = (url.lastPathComponent as NSString).lastPathComponent
        let resolvedExt = typeId.flatMap { UTType($0)?.preferredFilenameExtension } ?? fallbackExtension
        if fileName.isEmpty || fileName == "/" {
            fileName = "shared_file.\(resolvedExt ?? "bin")"
        } else if (fileName as NSString).pathExtension.isEmpty, let ext = resolvedExt, !ext.isEmpty {
            fileName = "\(fileName).\(ext)"
        }
        let uniquePrefix = "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
        let destURL = staging.directory.appendingPathComponent("\(uniquePrefix)_\(fileName)")

        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: url, to: destURL)
            if staging.isTemporary {
                syncQueue.sync { stagedTempFileURLs.append(destURL) }
            }

            let attributes = try? FileManager.default.attributesOfItem(atPath: destURL.path)
            let fileSize = attributes?[.size] as? Int64 ?? 0

            return [
                "type": "file",
                "name": fileName,
                "localPath": destURL.path,
                "mimeType": destURL.mimeType(fallbackTypeId: typeId),
                "size": fileSize
            ]
        } catch {
            return nil
        }
    }

    private func writeDataToAppGroup(_ data: Data, typeId: String, fallbackExtension: String?) -> [String: Any]? {
        let staging = stagingDirectoryURL()
        try? FileManager.default.createDirectory(at: staging.directory, withIntermediateDirectories: true, attributes: nil)

        let ext = UTType(typeId)?.preferredFilenameExtension ?? fallbackExtension ?? "bin"
        let fileName = "shared_item.\(ext)"
        let uniquePrefix = "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
        let destURL = staging.directory.appendingPathComponent("\(uniquePrefix)_\(fileName)")

        do {
            try data.write(to: destURL, options: .atomic)
            if staging.isTemporary {
                syncQueue.sync { stagedTempFileURLs.append(destURL) }
            }
            return [
                "type": "file",
                "name": fileName,
                "localPath": destURL.path,
                "mimeType": destURL.mimeType(fallbackTypeId: typeId),
                "size": Int64(data.count)
            ]
        } catch {
            return nil
        }
    }

    private func resolveAppGroupIds() -> [String] {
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
        let hostURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        if hostURL.pathExtension == "app", let hostBundle = Bundle(url: hostURL) {
            bundles.append(hostBundle)
        }

        for bundle in bundles {
            if let provisionURL = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
               let data = try? Data(contentsOf: provisionURL),
               let startRange = data.range(of: Data("<?xml".utf8)),
               let endRange = data.range(of: Data("</plist>".utf8)),
               startRange.lowerBound < endRange.upperBound {
                let plistData = data[startRange.lowerBound..<endRange.upperBound]
                if let plist = try? PropertyListSerialization.propertyList(
                    from: plistData,
                    options: [],
                    format: nil
                ) as? [String: Any],
                   let entitlements = plist["Entitlements"] as? [String: Any],
                   let groups = entitlements["com.apple.security.application-groups"] as? [String] {
                    groups.forEach { appendUnique($0) }
                }
            }
        }

        for bundle in bundles {
            collect(fromInfoDictionary: bundle.infoDictionary)
        }

        if let mainId = Bundle.main.bundleIdentifier, !mainId.isEmpty {
            let hostId = mainId.hasSuffix(".KetionShareExtension")
                ? String(mainId.dropLast(".KetionShareExtension".count))
                : mainId
            appendUnique("group.\(hostId)")
        }

        appendUnique("group.com.example.ketion")
        return candidates
    }

    private func appGroupContainerURL() -> URL? {
        for candidate in resolveAppGroupIds() {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) {
                return url
            }
        }
        return nil
    }

    private func stagingDirectoryURL() -> (directory: URL, isTemporary: Bool) {
        if let groupURL = appGroupContainerURL() {
            return (groupURL.appendingPathComponent("shared_incoming", isDirectory: true), false)
        }
        return (
            FileManager.default.temporaryDirectory.appendingPathComponent("ketion_share_staging", isDirectory: true),
            true
        )
    }

    private func cleanupOldSharedFiles(olderThan interval: TimeInterval = 24 * 60 * 60) {
        if let groupURL = appGroupContainerURL() {
            cleanupDirectory(
                groupURL.appendingPathComponent("shared_incoming", isDirectory: true),
                olderThan: interval
            )
        }
        cleanupDirectory(
            FileManager.default.temporaryDirectory.appendingPathComponent("ketion_share_staging", isDirectory: true),
            olderThan: 60 * 60
        )
    }

    private func cleanupDirectory(_ directory: URL, olderThan interval: TimeInterval) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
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

    @discardableResult
    private func savePendingShares(_ items: [[String: Any]]) -> Bool {
        guard !items.isEmpty, let groupURL = appGroupContainerURL() else {
            return false
        }

        let manifestURL = groupURL.appendingPathComponent("pending_shares.json")
        var existingList: [[String: Any]] = []

        if let data = try? Data(contentsOf: manifestURL),
           let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]] {
            existingList = json
        }

        existingList.append(contentsOf: items)

        guard let updatedData = try? JSONSerialization.data(withJSONObject: existingList, options: .prettyPrinted) else {
            return false
        }
        do {
            try updatedData.write(to: manifestURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func prepareFallbackLaunchUrl(
        for rawItems: [[String: Any]]
    ) -> (url: URL?, oversizedBytes: Int64?) {
        guard !rawItems.isEmpty else { return (nil, nil) }

        let items = shrinkOversizedImagesIfNeeded(rawItems)
        var totalFileBytes: Int64 = 0
        var hasFiles = false

        for item in items where (item["type"] as? String) == "file" {
            hasFiles = true
            if let localPath = item["localPath"] as? String,
               let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
               let size = attrs[.size] as? Int64 {
                totalFileBytes += size
            } else if let reportedSize = item["size"] as? Int64 {
                totalFileBytes += reportedSize
            }
        }

        if !hasFiles || totalFileBytes <= Self.maxInlineFileTotalBytes {
            if let inlineUrl = buildInlinePayloadUrl(for: items) {
                return (inlineUrl, nil)
            }
        }

        if totalFileBytes > Self.maxPasteboardTotalBytes {
            return (nil, totalFileBytes)
        }

        return (stageItemsToPasteboard(items), nil)
    }

    private func shrinkOversizedImagesIfNeeded(_ items: [[String: Any]]) -> [[String: Any]] {
        return items.map { item in
            guard (item["type"] as? String) == "file",
                  let localPath = item["localPath"] as? String,
                  let mimeType = item["mimeType"] as? String,
                  mimeType.lowercased().hasPrefix("image/"),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
                  let fileSize = attrs[.size] as? Int64,
                  fileSize > Self.maxPasteboardTotalBytes,
                  let image = UIImage(contentsOfFile: localPath),
                  let jpegData = image.jpegData(compressionQuality: 0.85),
                  Int64(jpegData.count) <= Self.maxPasteboardTotalBytes else {
                return item
            }

            let sourceURL = URL(fileURLWithPath: localPath)
            let baseName = (sourceURL.lastPathComponent as NSString).deletingPathExtension
            let destURL = sourceURL.deletingLastPathComponent().appendingPathComponent("\(baseName).jpg")
            do {
                try jpegData.write(to: destURL, options: .atomic)
                if destURL != sourceURL {
                    try? FileManager.default.removeItem(at: sourceURL)
                    syncQueue.sync { stagedTempFileURLs.append(destURL) }
                }
                var updated = item
                let rawName = (item["name"] as? String) ?? "shared_image.jpg"
                let baseDisplay = (rawName as NSString).deletingPathExtension
                updated["name"] = baseDisplay.isEmpty ? "shared_image.jpg" : "\(baseDisplay).jpg"
                updated["localPath"] = destURL.path
                updated["mimeType"] = "image/jpeg"
                updated["size"] = Int64(jpegData.count)
                return updated
            } catch {
                return item
            }
        }
    }

    private func buildInlinePayloadUrl(for items: [[String: Any]]) -> URL? {
        var payloadItems: [[String: Any]] = []
        for item in items {
            if (item["type"] as? String) == "file" {
                guard let localPath = item["localPath"] as? String,
                      let fileData = try? Data(contentsOf: URL(fileURLWithPath: localPath)) else {
                    return nil
                }
                var encodedItem: [String: Any] = [
                    "type": "file",
                    "name": (item["name"] as? String) ?? "shared_file.bin",
                    "mimeType": (item["mimeType"] as? String) ?? "application/octet-stream",
                    "size": Int64(fileData.count),
                    "base64Data": fileData.base64EncodedString()
                ]
                if let size = item["size"] as? Int64, size > 0 {
                    encodedItem["size"] = size
                }
                payloadItems.append(encodedItem)
            } else {
                payloadItems.append(item)
            }
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: payloadItems, options: []) else {
            return nil
        }
        let base64Url = jsonData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        var components = URLComponents()
        components.scheme = "ketion"
        components.host = "share"
        components.queryItems = [URLQueryItem(name: "payload", value: base64Url)]
        return components.url
    }

    private func stageItemsToPasteboard(_ items: [[String: Any]]) -> URL? {
        var manifestItems: [[String: Any]] = []
        var pasteboardDict: [String: Any] = [:]
        var fileIndex = 0
        var stagedAny = false

        for item in items {
            if (item["type"] as? String) == "file" {
                guard let localPath = item["localPath"] as? String else { continue }
                let loaded: Bool = autoreleasepool {
                    guard let fileData = try? Data(
                        contentsOf: URL(fileURLWithPath: localPath),
                        options: .mappedIfSafe
                    ) else {
                        return false
                    }
                    let key = "\(Self.pasteboardFileTypePrefix)\(fileIndex)"
                    fileIndex += 1
                    pasteboardDict[key] = fileData
                    manifestItems.append([
                        "type": "file",
                        "name": (item["name"] as? String) ?? "shared_file.bin",
                        "mimeType": (item["mimeType"] as? String) ?? "application/octet-stream",
                        "size": Int64(fileData.count),
                        "pasteboardFileKey": key
                    ])
                    stagedAny = true
                    return true
                }
                if !loaded { return nil }
            } else {
                manifestItems.append(item)
                stagedAny = true
            }
        }

        guard stagedAny,
              let manifestData = try? JSONSerialization.data(withJSONObject: manifestItems, options: []) else {
            return nil
        }

        let token = UUID().uuidString
        pasteboardDict[Self.pasteboardTokenType] = Data(token.utf8)
        pasteboardDict[Self.pasteboardManifestType] = manifestData

        UIPasteboard.general.setItems(
            [pasteboardDict],
            options: [.expirationDate: Date().addingTimeInterval(300)]
        )

        var components = URLComponents()
        components.scheme = "ketion"
        components.host = "share"
        components.queryItems = [
            URLQueryItem(name: "source", value: "pasteboard"),
            URLQueryItem(name: "token", value: token)
        ]
        return components.url
    }

    private func openHostAppAndComplete(with url: URL) {
        if openURLUsingResponderChain(url) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.completeExtension()
            }
            return
        }

        if let context = extensionContext {
            context.open(url) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.completeExtension()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.completeExtension()
            }
        } else {
            completeExtension()
        }
    }

    @discardableResult
    private func openURLUsingResponderChain(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        let selectorOpenWithOptions = sel_registerName("openURL:options:completionHandler:")
        let selectorLegacyOpenURL = sel_registerName("openURL:")

        while let current = responder {
            if let application = current as? UIApplication {
                if application.responds(to: selectorOpenWithOptions),
                   let method = class_getInstanceMethod(
                       object_getClass(application),
                       selectorOpenWithOptions
                   ) {
                    let imp = method_getImplementation(method)
                    typealias OpenURLWithOptionsIMP = @convention(c) (
                        AnyObject,
                        Selector,
                        NSURL,
                        NSDictionary,
                        (@convention(block) (Bool) -> Void)?
                    ) -> Void
                    let openURLFunc = unsafeBitCast(imp, to: OpenURLWithOptionsIMP.self)
                    let completion: @convention(block) (Bool) -> Void = { [weak self] success in
                        DispatchQueue.main.async {
                            guard let self = self else { return }
                            if success {
                                self.completeExtension()
                            } else if let context = self.extensionContext {
                                context.open(url) { _ in
                                    DispatchQueue.main.async {
                                        self.completeExtension()
                                    }
                                }
                            } else {
                                self.completeExtension()
                            }
                        }
                    }
                    openURLFunc(
                        application,
                        selectorOpenWithOptions,
                        url as NSURL,
                        NSDictionary(),
                        completion
                    )
                    return true
                }

                if application.responds(to: selectorLegacyOpenURL) {
                    _ = application.perform(selectorLegacyOpenURL, with: url)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                        self?.completeExtension()
                    }
                    return true
                }
            }
            responder = current.next
        }
        return false
    }

    private func presentTransferLimitAlert(totalBytes: Int64) {
        activityIndicator.stopAnimating()
        let totalMB = String(format: "%.1f", Double(totalBytes) / (1024.0 * 1024.0))
        let limitMB = Self.maxPasteboardTotalBytes / (1024 * 1024)
        let alert = UIAlertController(
            title: "File Too Large Without App Groups",
            message: "This selection (\(totalMB) MB) exceeds the \(limitMB) MB transfer limit when App Groups are unavailable (\(appGroupId)). Reinstall with App Groups enabled for larger files.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.completeExtension()
        })
        present(alert, animated: true)
    }

    private func presentUnreadableAttachmentAlert() {
        activityIndicator.stopAnimating()
        let alert = UIAlertController(
            title: "Unable to Share File",
            message: "Ketion could not read the selected item. If it is stored in iCloud or another provider, download it first and try again.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.completeExtension()
        })
        present(alert, animated: true)
    }

    private func completeExtension() {
        guard !didCompleteExtension else { return }
        didCompleteExtension = true
        let tempURLs = syncQueue.sync { () -> [URL] in
            let urls = stagedTempFileURLs
            stagedTempFileURLs.removeAll()
            return urls
        }
        for tempURL in tempURLs {
            try? FileManager.default.removeItem(at: tempURL)
        }
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }
}

extension URL {
    func mimeType(fallbackTypeId: String? = nil) -> String {
        if !pathExtension.isEmpty,
           let uti = UTType(filenameExtension: pathExtension),
           let preferred = uti.preferredMIMEType {
            return preferred
        }
        if let typeId = fallbackTypeId,
           let uti = UTType(typeId),
           let preferred = uti.preferredMIMEType {
            return preferred
        }
        return "application/octet-stream"
    }
}
