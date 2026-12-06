import UIKit
import Social
import MobileCoreServices
import UniformTypeIdentifiers
import AVFoundation
import ImageIO
import ObjectiveC

@objc(ShareViewController)
class ShareViewController: UIViewController {
    private static let maxInlineFileTotalBytes: Int64 = 32 * 1024
    private static let singlePasteboardItemThresholdBytes: Int64 = 2 * 1024 * 1024
    private static let pasteboardChunkBytes: Int = 2 * 1024 * 1024
    private static let maxPasteboardTotalBytes: Int64 = 250 * 1024 * 1024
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
    private var failureDiagnostics: [String] = []
    private var hasStartedProcessing = false
    private var didCompleteExtension = false

    private func recordFailureDiagnostic(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        syncQueue.sync {
            if !failureDiagnostics.contains(trimmed) && failureDiagnostics.count < 6 {
                failureDiagnostics.append(trimmed)
            }
        }
    }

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
        syncQueue.sync { failureDiagnostics.removeAll() }
        cleanupOldSharedFiles()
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
                group.enter()
                loadAttachment(provider: provider) { itemMap in
                    if let itemMap = itemMap {
                        self.syncQueue.sync { extractedItems.append(itemMap) }
                    }
                    group.leave()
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

    private func loadAttachment(
        provider: NSItemProvider,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        let finishWithObjectFallbacks: () -> Void = { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            if provider.canLoadObject(ofClass: UIImage.self) {
                self.loadUIImageObject(
                    provider: provider,
                    typeId: UTType.image.identifier,
                    suggestedName: provider.suggestedName
                ) { imageItem in
                    if let imageItem = imageItem {
                        completion(imageItem)
                        return
                    }
                    self.loadFileURLObject(
                        provider: provider,
                        typeId: UTType.fileURL.identifier,
                        fallbackExtension: nil,
                        suggestedName: provider.suggestedName,
                        completion: completion
                    )
                }
                return
            }
            self.loadFileURLObject(
                provider: provider,
                typeId: UTType.fileURL.identifier,
                fallbackExtension: nil,
                suggestedName: provider.suggestedName,
                completion: completion
            )
        }

        // 1. Video & Movie types (Apple Photos videos, QuickTime, MP4, etc.)
        if isVideoProvider(provider) {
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
                    UTType.data.identifier,
                    UTType.item.identifier,
                ]
            )
            loadFileOrDataFromCandidates(
                provider: provider,
                typeIds: candidates,
                fallbackExtension: "mov",
                suggestedName: provider.suggestedName
            ) { [weak self] itemMap in
                if let itemMap = itemMap {
                    completion(itemMap)
                    return
                }
                guard let self = self else {
                    completion(nil)
                    return
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    let imageCandidates = self.imageCandidateTypeIdentifiers(for: provider)
                    self.loadImageFromCandidates(
                        provider: provider,
                        typeIds: imageCandidates,
                        suggestedName: provider.suggestedName,
                        completion: completion
                    )
                } else {
                    finishWithObjectFallbacks()
                }
            }
            return
        }

        // 2. Image types (Photos, Screenshots, Live Photos, Files images)
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let candidates = imageCandidateTypeIdentifiers(for: provider)
            loadImageFromCandidates(
                provider: provider,
                typeIds: candidates,
                suggestedName: provider.suggestedName,
                completion: completion
            )
            return
        }

        // 3. Explicit File URLs (Files app, third-party document providers)
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let concreteIds = provider.registeredTypeIdentifiers.filter {
                $0 != UTType.fileURL.identifier && $0 != UTType.url.identifier
            }
            let companionExt = concreteIds.lazy
                .compactMap { UTType($0)?.preferredFilenameExtension }
                .first
            var candidateIds = concreteIds + [UTType.fileURL.identifier]
            for genericId in [UTType.data.identifier, UTType.item.identifier] {
                if !candidateIds.contains(genericId) &&
                    (provider.hasItemConformingToTypeIdentifier(genericId) || concreteIds.isEmpty) {
                    candidateIds.append(genericId)
                }
            }
            loadFileOrDataFromCandidates(
                provider: provider,
                typeIds: candidateIds,
                fallbackExtension: companionExt,
                suggestedName: provider.suggestedName
            ) { itemMap in
                if let itemMap = itemMap {
                    completion(itemMap)
                } else {
                    finishWithObjectFallbacks()
                }
            }
            return
        }

        // 4. PDF documents
        if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            let candidates = candidateTypeIdentifiers(
                for: provider,
                matching: [.pdf],
                fallbacks: [
                    UTType.pdf.identifier,
                    UTType.fileURL.identifier,
                    UTType.data.identifier,
                    UTType.item.identifier,
                ]
            )
            loadFileOrDataFromCandidates(
                provider: provider,
                typeIds: candidates,
                fallbackExtension: "pdf",
                suggestedName: provider.suggestedName
            ) { itemMap in
                if let itemMap = itemMap {
                    completion(itemMap)
                } else {
                    finishWithObjectFallbacks()
                }
            }
            return
        }

        // 5. Audio files (Voice Memos, Music, audio messages)
        if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
            let candidates = candidateTypeIdentifiers(
                for: provider,
                matching: [.audio],
                fallbacks: [
                    UTType.audio.identifier,
                    UTType.fileURL.identifier,
                    UTType.data.identifier,
                    UTType.item.identifier,
                ]
            )
            loadFileOrDataFromCandidates(
                provider: provider,
                typeIds: candidates,
                fallbackExtension: "m4a",
                suggestedName: provider.suggestedName
            ) { itemMap in
                if let itemMap = itemMap {
                    completion(itemMap)
                } else {
                    finishWithObjectFallbacks()
                }
            }
            return
        }

        // 6. Web URLs (Safari, Chrome, YouTube, Instagram, etc.)
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            loadURL(provider: provider, completion: completion)
            return
        }

        // 7. Plain text / Rich text / HTML / Text-conforming documents from Files app
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) ||
            provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
            let concreteTextType = provider.registeredTypeIdentifiers.first { identifier in
                guard let type = UTType(identifier) else { return false }
                return type.conforms(to: .text)
            }
            let typeId = concreteTextType ?? (
                provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                    ? UTType.plainText.identifier
                    : UTType.text.identifier
            )
            let hasSuggestedFileName = !(provider.suggestedName ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
            if hasSuggestedFileName {
                var fileCandidates = provider.registeredTypeIdentifiers
                for fallback in [UTType.fileURL.identifier, UTType.data.identifier, UTType.item.identifier] {
                    if !fileCandidates.contains(fallback) && provider.hasItemConformingToTypeIdentifier(fallback) {
                        fileCandidates.append(fallback)
                    }
                }
                let fallbackExt = UTType(typeId)?.preferredFilenameExtension ?? "txt"
                loadFileOrDataFromCandidates(
                    provider: provider,
                    typeIds: fileCandidates,
                    fallbackExtension: fallbackExt,
                    suggestedName: provider.suggestedName
                ) { [weak self] itemMap in
                    if let itemMap = itemMap {
                        completion(itemMap)
                    } else {
                        self?.loadText(provider: provider, typeId: typeId, completion: completion)
                    }
                }
            } else {
                loadText(provider: provider, typeId: typeId, completion: completion)
            }
            return
        }

        // 8. Any other generic file, data, Live Photo bundle, or content type
        if !provider.registeredTypeIdentifiers.isEmpty {
            let firstId = provider.registeredTypeIdentifiers.first!
            let ext = UTType(firstId)?.preferredFilenameExtension
            var candidateIds = provider.registeredTypeIdentifiers
            for genericId in [UTType.fileURL.identifier, UTType.data.identifier, UTType.item.identifier] {
                if !candidateIds.contains(genericId) && provider.hasItemConformingToTypeIdentifier(genericId) {
                    candidateIds.append(genericId)
                }
            }
            loadFileOrDataFromCandidates(
                provider: provider,
                typeIds: candidateIds,
                fallbackExtension: ext,
                suggestedName: provider.suggestedName
            ) { itemMap in
                if let itemMap = itemMap {
                    completion(itemMap)
                } else {
                    finishWithObjectFallbacks()
                }
            }
            return
        }

        recordFailureDiagnostic("NSItemProvider has no registeredTypeIdentifiers")
        finishWithObjectFallbacks()
    }

    private func imageCandidateTypeIdentifiers(for provider: NSItemProvider) -> [String] {
        return candidateTypeIdentifiers(
            for: provider,
            matching: [.image],
            fallbacks: [
                "public.heic",
                UTType.jpeg.identifier,
                UTType.png.identifier,
                UTType.image.identifier,
                UTType.fileURL.identifier,
                UTType.data.identifier,
                UTType.item.identifier,
            ]
        )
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

    private func isURLReferenceTypeIdentifier(_ typeId: String) -> Bool {
        return typeId == UTType.fileURL.identifier || typeId == UTType.url.identifier
    }

    private func loadFileOrDataFromCandidates(
        provider: NSItemProvider,
        typeIds: [String],
        index: Int = 0,
        fallbackExtension: String?,
        suggestedName: String? = nil,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        guard index < typeIds.count else {
            completion(nil)
            return
        }
        loadFileOrData(
            provider: provider,
            typeId: typeIds[index],
            fallbackExtension: fallbackExtension,
            suggestedName: suggestedName
        ) { [weak self] itemMap in
            if let itemMap = itemMap {
                completion(itemMap)
            } else {
                self?.loadFileOrDataFromCandidates(
                    provider: provider,
                    typeIds: typeIds,
                    index: index + 1,
                    fallbackExtension: fallbackExtension,
                    suggestedName: suggestedName,
                    completion: completion
                )
            }
        }
    }

    private func loadFileOrData(
        provider: NSItemProvider,
        typeId: String,
        fallbackExtension: String?,
        suggestedName: String? = nil,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        if isURLReferenceTypeIdentifier(typeId) {
            // Never treat raw bytes from public.file-url / public.url as file contents;
            // only resolve and copy the referenced file URL (or extract a web link).
            let tryFileRefRepresentations = { [weak self] in
                guard let self = self else {
                    completion(nil)
                    return
                }
                guard typeId == UTType.fileURL.identifier else {
                    completion(nil)
                    return
                }
                provider.loadInPlaceFileRepresentation(forTypeIdentifier: typeId) { [weak self] inPlaceURL, _, inPlaceErr in
                    guard let self = self else {
                        completion(nil)
                        return
                    }
                    if let inPlaceErr = inPlaceErr {
                        self.recordFailureDiagnostic("\(typeId) inPlace: \(inPlaceErr.localizedDescription)")
                    }
                    if let inPlaceURL = inPlaceURL,
                       let itemMap = self.copyFileToAppGroup(
                           url: inPlaceURL,
                           typeId: typeId,
                           fallbackExtension: fallbackExtension,
                           suggestedName: suggestedName,
                           coordinateFileAccess: true
                       ) {
                        completion(itemMap)
                        return
                    }
                    provider.loadFileRepresentation(forTypeIdentifier: typeId) { [weak self] tempURL, fileErr in
                        guard let self = self else {
                            completion(nil)
                            return
                        }
                        if let fileErr = fileErr {
                            self.recordFailureDiagnostic("\(typeId) fileRep: \(fileErr.localizedDescription)")
                        }
                        if let tempURL = tempURL,
                           let itemMap = self.copyFileToAppGroup(
                               url: tempURL,
                               typeId: typeId,
                               fallbackExtension: fallbackExtension,
                               suggestedName: suggestedName,
                               coordinateFileAccess: true
                           ) {
                            completion(itemMap)
                            return
                        }
                        self.loadFileURLObject(
                            provider: provider,
                            typeId: typeId,
                            fallbackExtension: fallbackExtension,
                            suggestedName: suggestedName,
                            completion: completion
                        )
                    }
                }
            }

            provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] data, loadErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let loadErr = loadErr {
                    self.recordFailureDiagnostic("\(typeId) item: \(loadErr.localizedDescription)")
                }
                if let url = data as? URL {
                    if url.isFileURL {
                        if let itemMap = self.copyFileToAppGroup(
                            url: url,
                            typeId: typeId,
                            fallbackExtension: fallbackExtension,
                            suggestedName: suggestedName,
                            coordinateFileAccess: true
                        ) {
                            completion(itemMap)
                            return
                        }
                    } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                        completion([
                            "type": "link",
                            "name": url.absoluteString,
                            "url": url.absoluteString
                        ])
                        return
                    }
                } else if let rawData = data as? Data,
                          let parsedUrl = self.parseFileOrWebURL(from: rawData) {
                    if parsedUrl.isFileURL {
                        if let itemMap = self.copyFileToAppGroup(
                            url: parsedUrl,
                            typeId: typeId,
                            fallbackExtension: fallbackExtension,
                            suggestedName: suggestedName,
                            coordinateFileAccess: true
                        ) {
                            completion(itemMap)
                            return
                        }
                    } else if let scheme = parsedUrl.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                        completion([
                            "type": "link",
                            "name": parsedUrl.absoluteString,
                            "url": parsedUrl.absoluteString
                        ])
                        return
                    }
                } else if let text = data as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.lowercased().hasPrefix("file://"),
                       let fileUrl = URL(string: trimmed),
                       fileUrl.isFileURL,
                       let itemMap = self.copyFileToAppGroup(
                           url: fileUrl,
                           typeId: typeId,
                           fallbackExtension: fallbackExtension,
                           suggestedName: suggestedName,
                           coordinateFileAccess: true
                       ) {
                        completion(itemMap)
                        return
                    }
                    if trimmed.hasPrefix("/"),
                       FileManager.default.fileExists(atPath: trimmed),
                       let itemMap = self.copyFileToAppGroup(
                           url: URL(fileURLWithPath: trimmed),
                           typeId: typeId,
                           fallbackExtension: fallbackExtension,
                           suggestedName: suggestedName,
                           coordinateFileAccess: true
                       ) {
                        completion(itemMap)
                        return
                    }
                    if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                        completion(self.makeTextOrLinkItem(trimmed))
                        return
                    }
                }
                tryFileRefRepresentations()
            }
            return
        }

        let tryDataRepresentation = { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            provider.loadDataRepresentation(forTypeIdentifier: typeId) { [weak self] rawData, dataErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let dataErr = dataErr {
                    self.recordFailureDiagnostic("\(typeId) dataRep: \(dataErr.localizedDescription)")
                }
                guard let rawData = rawData, !rawData.isEmpty else {
                    completion(nil)
                    return
                }
                completion(self.writeDataToAppGroup(
                    rawData,
                    typeId: typeId,
                    fallbackExtension: fallbackExtension,
                    suggestedName: suggestedName
                ))
            }
        }

        let tryLoadItem = { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] data, loadErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let loadErr = loadErr {
                    self.recordFailureDiagnostic("\(typeId) item: \(loadErr.localizedDescription)")
                }

                if let url = data as? URL {
                    if url.isFileURL {
                        if let itemMap = self.copyFileToAppGroup(
                            url: url,
                            typeId: typeId,
                            fallbackExtension: fallbackExtension,
                            suggestedName: suggestedName,
                            coordinateFileAccess: true
                        ) {
                            completion(itemMap)
                            return
                        }
                    } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                        completion([
                            "type": "link",
                            "name": url.absoluteString,
                            "url": url.absoluteString
                        ])
                        return
                    } else if let itemMap = self.copyFileToAppGroup(
                        url: url,
                        typeId: typeId,
                        fallbackExtension: fallbackExtension,
                        suggestedName: suggestedName,
                        coordinateFileAccess: true
                    ) {
                        completion(itemMap)
                        return
                    }
                } else if let avAsset = data as? AVURLAsset {
                    if let itemMap = self.copyFileToAppGroup(
                        url: avAsset.url,
                        typeId: typeId,
                        fallbackExtension: fallbackExtension,
                        suggestedName: suggestedName,
                        coordinateFileAccess: true
                    ) {
                        completion(itemMap)
                        return
                    }
                    self.exportAVAssetToAppGroup(
                        avAsset,
                        typeId: typeId,
                        fallbackExtension: fallbackExtension ?? "mov",
                        suggestedName: suggestedName
                    ) { exported in
                        if let exported = exported {
                            completion(exported)
                        } else {
                            tryDataRepresentation()
                        }
                    }
                    return
                } else if let avAsset = data as? AVAsset {
                    self.exportAVAssetToAppGroup(
                        avAsset,
                        typeId: typeId,
                        fallbackExtension: fallbackExtension ?? "mov",
                        suggestedName: suggestedName
                    ) { exported in
                        if let exported = exported {
                            completion(exported)
                        } else {
                            tryDataRepresentation()
                        }
                    }
                    return
                } else if let image = data as? UIImage {
                    if let itemMap = self.encodeUIImageToAppGroup(
                        image,
                        typeId: typeId,
                        suggestedName: suggestedName
                    ) {
                        completion(itemMap)
                        return
                    }
                } else if let rawData = data as? Data {
                    if let parsedUrl = self.parseFileOrWebURL(from: rawData),
                       parsedUrl.isFileURL,
                       let itemMap = self.copyFileToAppGroup(
                           url: parsedUrl,
                           typeId: typeId,
                           fallbackExtension: fallbackExtension,
                           suggestedName: suggestedName,
                           coordinateFileAccess: true
                       ) {
                        completion(itemMap)
                        return
                    }
                    if !rawData.isEmpty,
                       let itemMap = self.writeDataToAppGroup(
                           rawData,
                           typeId: typeId,
                           fallbackExtension: fallbackExtension,
                           suggestedName: suggestedName
                       ) {
                        completion(itemMap)
                        return
                    }
                } else if let text = data as? String {
                    completion(self.makeTextOrLinkItem(text))
                    return
                }

                tryDataRepresentation()
            }
        }

        let tryInPlaceRepresentation = { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: typeId) { [weak self] inPlaceURL, _, inPlaceErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let inPlaceErr = inPlaceErr {
                    self.recordFailureDiagnostic("\(typeId) inPlace: \(inPlaceErr.localizedDescription)")
                }
                if let inPlaceURL = inPlaceURL,
                   let itemMap = self.copyFileToAppGroup(
                       url: inPlaceURL,
                       typeId: typeId,
                       fallbackExtension: fallbackExtension,
                       suggestedName: suggestedName,
                       coordinateFileAccess: true
                   ) {
                    completion(itemMap)
                    return
                }
                tryLoadItem()
            }
        }

        provider.loadFileRepresentation(forTypeIdentifier: typeId) { [weak self] temporaryURL, fileErr in
            guard let self = self else {
                completion(nil)
                return
            }
            if let fileErr = fileErr {
                self.recordFailureDiagnostic("\(typeId) fileRep: \(fileErr.localizedDescription)")
            }

            if let temporaryURL = temporaryURL,
               let itemMap = self.copyFileToAppGroup(
                   url: temporaryURL,
                   typeId: typeId,
                   fallbackExtension: fallbackExtension,
                   suggestedName: suggestedName,
                   coordinateFileAccess: false
               ) {
                completion(itemMap)
                return
            }

            tryInPlaceRepresentation()
        }
    }

    private func loadImageFromCandidates(
        provider: NSItemProvider,
        typeIds: [String],
        index: Int = 0,
        suggestedName: String? = nil,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        guard index < typeIds.count else {
            if provider.canLoadObject(ofClass: UIImage.self) {
                loadUIImageObject(
                    provider: provider,
                    typeId: UTType.image.identifier,
                    suggestedName: suggestedName
                ) { [weak self] itemMap in
                    if let itemMap = itemMap {
                        completion(itemMap)
                    } else {
                        self?.loadFileURLObject(
                            provider: provider,
                            typeId: UTType.fileURL.identifier,
                            fallbackExtension: "jpg",
                            suggestedName: suggestedName,
                            completion: completion
                        )
                    }
                }
            } else {
                loadFileURLObject(
                    provider: provider,
                    typeId: UTType.fileURL.identifier,
                    fallbackExtension: "jpg",
                    suggestedName: suggestedName,
                    completion: completion
                )
            }
            return
        }
        loadImage(
            provider: provider,
            typeId: typeIds[index],
            suggestedName: suggestedName
        ) { [weak self] itemMap in
            if let itemMap = itemMap {
                completion(itemMap)
            } else {
                self?.loadImageFromCandidates(
                    provider: provider,
                    typeIds: typeIds,
                    index: index + 1,
                    suggestedName: suggestedName,
                    completion: completion
                )
            }
        }
    }

    private func loadImage(
        provider: NSItemProvider,
        typeId: String,
        suggestedName: String? = nil,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        if isURLReferenceTypeIdentifier(typeId) {
            loadFileOrData(
                provider: provider,
                typeId: typeId,
                fallbackExtension: "jpg",
                suggestedName: suggestedName,
                completion: completion
            )
            return
        }

        let tryDataRepresentation = { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            provider.loadDataRepresentation(forTypeIdentifier: typeId) { [weak self] rawData, dataErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let dataErr = dataErr {
                    self.recordFailureDiagnostic("\(typeId) dataRep: \(dataErr.localizedDescription)")
                }
                guard let rawData = rawData, !rawData.isEmpty else {
                    completion(nil)
                    return
                }
                let ext = self.inferImageExtension(from: rawData, fallbackTypeId: typeId)
                completion(self.writeDataToAppGroup(
                    rawData,
                    typeId: typeId,
                    fallbackExtension: ext,
                    suggestedName: suggestedName
                ))
            }
        }

        let tryLoadItem = { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] data, loadErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let loadErr = loadErr {
                    self.recordFailureDiagnostic("\(typeId) item: \(loadErr.localizedDescription)")
                }
                if let url = data as? URL,
                   let itemMap = self.copyFileToAppGroup(
                       url: url,
                       typeId: typeId,
                       fallbackExtension: "jpg",
                       suggestedName: suggestedName,
                       coordinateFileAccess: true
                   ) {
                    completion(itemMap)
                    return
                }
                if let avAsset = data as? AVURLAsset,
                   let itemMap = self.copyFileToAppGroup(
                       url: avAsset.url,
                       typeId: typeId,
                       fallbackExtension: "jpg",
                       suggestedName: suggestedName,
                       coordinateFileAccess: true
                   ) {
                    completion(itemMap)
                    return
                }
                if let image = data as? UIImage {
                    if let itemMap = self.encodeUIImageToAppGroup(
                        image,
                        typeId: typeId,
                        suggestedName: suggestedName
                    ) {
                        completion(itemMap)
                        return
                    }
                }
                if let rawData = data as? Data {
                    if let parsedUrl = self.parseFileOrWebURL(from: rawData),
                       parsedUrl.isFileURL,
                       let itemMap = self.copyFileToAppGroup(
                           url: parsedUrl,
                           typeId: typeId,
                           fallbackExtension: "jpg",
                           suggestedName: suggestedName,
                           coordinateFileAccess: true
                       ) {
                        completion(itemMap)
                        return
                    }
                    if !rawData.isEmpty {
                        let ext = self.inferImageExtension(from: rawData, fallbackTypeId: typeId)
                        if let itemMap = self.writeDataToAppGroup(
                            rawData,
                            typeId: typeId,
                            fallbackExtension: ext,
                            suggestedName: suggestedName
                        ) {
                            completion(itemMap)
                            return
                        }
                    }
                }

                tryDataRepresentation()
            }
        }

        let tryInPlaceRepresentation = { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: typeId) { [weak self] inPlaceURL, _, inPlaceErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let inPlaceErr = inPlaceErr {
                    self.recordFailureDiagnostic("\(typeId) inPlace: \(inPlaceErr.localizedDescription)")
                }
                if let url = inPlaceURL,
                   let itemMap = self.copyFileToAppGroup(
                       url: url,
                       typeId: typeId,
                       fallbackExtension: "jpg",
                       suggestedName: suggestedName,
                       coordinateFileAccess: true
                   ) {
                    completion(itemMap)
                    return
                }
                tryLoadItem()
            }
        }

        provider.loadFileRepresentation(forTypeIdentifier: typeId) { [weak self] tempUrl, fileErr in
            guard let self = self else {
                completion(nil)
                return
            }
            if let fileErr = fileErr {
                self.recordFailureDiagnostic("\(typeId) fileRep: \(fileErr.localizedDescription)")
            }
            if let url = tempUrl,
               let itemMap = self.copyFileToAppGroup(
                   url: url,
                   typeId: typeId,
                   fallbackExtension: "jpg",
                   suggestedName: suggestedName,
                   coordinateFileAccess: false
               ) {
                completion(itemMap)
                return
            }

            tryInPlaceRepresentation()
        }
    }

    private func encodeUIImageToAppGroup(
        _ image: UIImage,
        typeId: String,
        suggestedName: String?
    ) -> [String: Any]? {
        let encoded: (Data, String)? = autoreleasepool {
            if let jpeg = image.jpegData(compressionQuality: 0.92) {
                return (jpeg, "jpg")
            }
            if let png = image.pngData() {
                return (png, "png")
            }
            return nil
        }
        guard let (imageData, ext) = encoded else {
            recordFailureDiagnostic("Failed to encode UIImage data")
            return nil
        }
        return writeDataToAppGroup(
            imageData,
            typeId: typeId,
            fallbackExtension: ext,
            suggestedName: suggestedName
        )
    }

    private func loadUIImageObject(
        provider: NSItemProvider,
        typeId: String,
        suggestedName: String?,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            completion(nil)
            return
        }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, objErr in
            guard let self = self else {
                completion(nil)
                return
            }
            if let objErr = objErr {
                self.recordFailureDiagnostic("UIImage loadObject: \(objErr.localizedDescription)")
            }
            guard let image = object as? UIImage else {
                completion(nil)
                return
            }
            completion(self.encodeUIImageToAppGroup(
                image,
                typeId: typeId,
                suggestedName: suggestedName
            ))
        }
    }

    private func loadFileURLObject(
        provider: NSItemProvider,
        typeId: String,
        fallbackExtension: String?,
        suggestedName: String?,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        guard provider.canLoadObject(ofClass: NSURL.self) else {
            completion(nil)
            return
        }
        provider.loadObject(ofClass: NSURL.self) { [weak self] object, urlErr in
            guard let self = self else {
                completion(nil)
                return
            }
            if let urlErr = urlErr {
                self.recordFailureDiagnostic("NSURL loadObject: \(urlErr.localizedDescription)")
            }
            guard let url = (object as? URL) ?? ((object as? NSURL) as URL?) else {
                completion(nil)
                return
            }
            if url.isFileURL {
                completion(self.copyFileToAppGroup(
                    url: url,
                    typeId: typeId,
                    fallbackExtension: fallbackExtension,
                    suggestedName: suggestedName,
                    coordinateFileAccess: true
                ))
            } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                completion([
                    "type": "link",
                    "name": url.absoluteString,
                    "url": url.absoluteString
                ])
            } else {
                completion(nil)
            }
        }
    }

    private func loadURL(
        provider: NSItemProvider,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] data, loadErr in
            guard let self = self else {
                completion(nil)
                return
            }
            if let loadErr = loadErr {
                self.recordFailureDiagnostic("public.url item: \(loadErr.localizedDescription)")
            }

            if let url = data as? URL {
                if url.isFileURL {
                    completion(self.copyFileToAppGroup(
                        url: url,
                        typeId: UTType.fileURL.identifier,
                        suggestedName: provider.suggestedName,
                        coordinateFileAccess: true
                    ))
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

            provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { [weak self] rawData, dataErr in
                guard let self = self else {
                    completion(nil)
                    return
                }
                if let dataErr = dataErr {
                    self.recordFailureDiagnostic("public.url dataRep: \(dataErr.localizedDescription)")
                }
                if let rawData = rawData,
                   let parsed = self.extractUrlOrTextItem(from: rawData) {
                    completion(parsed)
                    return
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    self.loadFileOrDataFromCandidates(
                        provider: provider,
                        typeIds: [UTType.fileURL.identifier, UTType.data.identifier, UTType.item.identifier],
                        fallbackExtension: nil,
                        suggestedName: provider.suggestedName,
                        completion: completion
                    )
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    self.loadText(provider: provider, typeId: UTType.plainText.identifier, completion: completion)
                } else {
                    self.loadFileURLObject(
                        provider: provider,
                        typeId: UTType.url.identifier,
                        fallbackExtension: nil,
                        suggestedName: provider.suggestedName,
                        completion: completion
                    )
                }
            }
        }
    }

    private func extractUrlOrTextItem(from rawData: Data) -> [String: Any]? {
        if let parsedUrl = URL(dataRepresentation: rawData, relativeTo: nil) {
            if parsedUrl.isFileURL {
                return copyFileToAppGroup(
                    url: parsedUrl,
                    typeId: UTType.fileURL.identifier,
                    coordinateFileAccess: true
                )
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
        provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] data, loadErr in
            guard let self = self else {
                completion(nil)
                return
            }
            if let loadErr = loadErr {
                self.recordFailureDiagnostic("\(typeId) text item: \(loadErr.localizedDescription)")
            }
            if let text = data as? String {
                completion(self.makeTextOrLinkItem(text))
            } else if let attributed = data as? NSAttributedString {
                completion(self.makeTextOrLinkItem(attributed.string))
            } else if let url = data as? URL {
                if url.isFileURL {
                    if let copied = self.copyFileToAppGroup(
                        url: url,
                        typeId: typeId,
                        fallbackExtension: UTType(typeId)?.preferredFilenameExtension ?? "txt",
                        suggestedName: provider.suggestedName,
                        coordinateFileAccess: true
                    ) {
                        completion(copied)
                    } else {
                        self.loadFileOrDataFromCandidates(
                            provider: provider,
                            typeIds: provider.registeredTypeIdentifiers + [UTType.data.identifier, UTType.item.identifier],
                            fallbackExtension: UTType(typeId)?.preferredFilenameExtension ?? "txt",
                            suggestedName: provider.suggestedName,
                            completion: completion
                        )
                    }
                } else {
                    completion([
                        "type": "link",
                        "name": url.absoluteString,
                        "url": url.absoluteString
                    ])
                }
            } else if let rawData = data as? Data {
                if let parsedUrl = self.parseFileOrWebURL(from: rawData),
                   parsedUrl.isFileURL,
                   let copied = self.copyFileToAppGroup(
                       url: parsedUrl,
                       typeId: typeId,
                       fallbackExtension: UTType(typeId)?.preferredFilenameExtension ?? "txt",
                       suggestedName: provider.suggestedName,
                       coordinateFileAccess: true
                   ) {
                    completion(copied)
                } else if let text = String(data: rawData, encoding: .utf8) {
                    completion(self.makeTextOrLinkItem(text))
                } else {
                    self.loadFileOrDataFromCandidates(
                        provider: provider,
                        typeIds: provider.registeredTypeIdentifiers + [UTType.data.identifier, UTType.item.identifier],
                        fallbackExtension: UTType(typeId)?.preferredFilenameExtension ?? "txt",
                        suggestedName: provider.suggestedName,
                        completion: completion
                    )
                }
            } else {
                var fallbackIds = provider.registeredTypeIdentifiers
                for genericId in [UTType.fileURL.identifier, UTType.data.identifier, UTType.item.identifier] {
                    if !fallbackIds.contains(genericId) && provider.hasItemConformingToTypeIdentifier(genericId) {
                        fallbackIds.append(genericId)
                    }
                }
                self.loadFileOrDataFromCandidates(
                    provider: provider,
                    typeIds: fallbackIds,
                    fallbackExtension: UTType(typeId)?.preferredFilenameExtension ?? "txt",
                    suggestedName: provider.suggestedName,
                    completion: completion
                )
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

    private func parseFileOrWebURL(from rawData: Data) -> URL? {
        var isStale = false
        if let bookmarkedUrl = try? URL(
            resolvingBookmarkData: rawData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ),
           let scheme = bookmarkedUrl.scheme?.lowercased(),
           scheme == "file" || scheme == "http" || scheme == "https" {
            return bookmarkedUrl
        }
        if let parsedUrl = URL(dataRepresentation: rawData, relativeTo: nil),
           let scheme = parsedUrl.scheme?.lowercased(),
           scheme == "file" || scheme == "http" || scheme == "https" {
            return parsedUrl
        }
        if let str = String(data: rawData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !str.isEmpty {
            if let parsedUrl = URL(string: str),
               let scheme = parsedUrl.scheme?.lowercased(),
               scheme == "file" || scheme == "http" || scheme == "https" {
                return parsedUrl
            }
            if str.hasPrefix("/") {
                return URL(fileURLWithPath: str)
            }
        }
        if let plist = try? PropertyListSerialization.propertyList(
            from: rawData,
            options: [],
            format: nil
        ) {
            if let str = plist as? String,
               let parsedUrl = parseFileOrWebURL(from: Data(str.utf8)) {
                return parsedUrl
            }
            if let arr = plist as? [Any] {
                for element in arr {
                    if let str = element as? String,
                       let parsedUrl = parseFileOrWebURL(from: Data(str.utf8)) {
                        return parsedUrl
                    }
                    if let url = element as? URL,
                       let scheme = url.scheme?.lowercased(),
                       scheme == "file" || scheme == "http" || scheme == "https" {
                        return url
                    }
                }
            }
        }
        return nil
    }

    private func inferImageExtension(from data: Data, fallbackTypeId: String) -> String {
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
            return "gif"
        }
        if bytes.count >= 12 &&
            bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
            bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return "webp"
        }
        if bytes.count >= 12 &&
            bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(brand) {
                return "heic"
            }
        }
        return UTType(fallbackTypeId)?.preferredFilenameExtension ?? "jpg"
    }

    private func sanitizedDisplayFileName(
        from url: URL,
        typeId: String?,
        fallbackExtension: String?,
        suggestedName: String?
    ) -> String {
        let resolvedExt: String? = {
            if let typeId = typeId, !isURLReferenceTypeIdentifier(typeId),
               let utiExt = UTType(typeId)?.preferredFilenameExtension,
               !utiExt.isEmpty {
                return utiExt
            }
            return fallbackExtension
        }()

        let rawUrlName = (url.lastPathComponent as NSString).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSuggested = (suggestedName as NSString?)?.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var fileName: String
        if !rawUrlName.isEmpty && rawUrlName != "/" {
            fileName = rawUrlName
        } else if !rawSuggested.isEmpty && rawSuggested != "/" {
            fileName = rawSuggested
        } else {
            fileName = "shared_file.\(resolvedExt ?? "bin")"
        }

        let currentExt = (fileName as NSString).pathExtension.lowercased()
        if currentExt.isEmpty || currentExt == "bin" || currentExt == "tmp" {
            let base = currentExt.isEmpty ? fileName : (fileName as NSString).deletingPathExtension
            if let ext = resolvedExt, !ext.isEmpty {
                fileName = "\(base.isEmpty ? "shared_file" : base).\(ext)"
            }
        }
        return fileName
    }

    private func resolveUbiquitousTargetIfPlaceholder(_ url: URL) -> URL {
        let name = url.lastPathComponent
        if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
            let trimmed = String(name.dropFirst().dropLast(".icloud".count))
            if !trimmed.isEmpty {
                return url.deletingLastPathComponent().appendingPathComponent(trimmed)
            }
        }
        return url
    }

    private func ensureLocalUbiquitousFileIfNeeded(at url: URL) {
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

    private func resolveReadableSourceFile(at rawUrl: URL, typeId: String?, fallbackExtension: String?) -> URL? {
        let url = resolveUbiquitousTargetIfPlaceholder(rawUrl)
        ensureLocalUbiquitousFileIfNeeded(at: url)

        // Preserve the original URL instance first so any OS sandbox security-scoped token remains intact.
        let directValues = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if directValues?.isSymbolicLink != true,
           FileManager.default.fileExists(atPath: url.path) {
            if directValues?.isDirectory != true {
                return url
            }
            if let extracted = pickBestFileFromBundleDirectory(url, typeId: typeId, fallbackExtension: fallbackExtension) {
                return extracted
            }
        }

        var isDir: ObjCBool = false
        let resolved = url.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                return resolved
            }
            if let extracted = pickBestFileFromBundleDirectory(resolved, typeId: typeId, fallbackExtension: fallbackExtension) {
                return extracted
            }
        }

        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            return url
        }
        return nil
    }

    private func pickBestFileFromBundleDirectory(_ directory: URL, typeId: String?, fallbackExtension: String?) -> URL? {
        // Handle bundle packages such as Apple Live Photo (.pvt) or document packages by picking the media/content file inside.
        var regularFiles: [URL] = []
        if let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let child as URL in enumerator {
                if (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    regularFiles.append(child)
                }
            }
        }
        guard !regularFiles.isEmpty else { return nil }

        let targetExt = (typeId.flatMap { UTType($0)?.preferredFilenameExtension } ?? fallbackExtension)?.lowercased()
        if let targetExt = targetExt,
           let exact = regularFiles.first(where: { $0.pathExtension.lowercased() == targetExt }) {
            return exact
        }

        let prefersImage = typeId.map {
            $0 == "com.apple.live-photo-bundle" ||
                $0 == "com.apple.private.live-photo-bundle" ||
                (UTType($0)?.conforms(to: .image) == true)
        } ?? false
        if prefersImage {
            let imageExts: Set<String> = ["heic", "heif", "jpg", "jpeg", "png", "tiff", "tif", "webp"]
            let imageFiles = regularFiles.filter { imageExts.contains($0.pathExtension.lowercased()) }
            if let bestImage = imageFiles.max(by: { a, b in
                let sa = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let sb = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return sa < sb
            }) {
                return bestImage
            }
        }

        return regularFiles.max { a, b in
            let sa = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let sb = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sa < sb
        }
    }

    private func streamCopyViaFileHandle(from sourceUrl: URL, to destUrl: URL) -> Bool {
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

    private func streamCopyFile(from sourceUrl: URL, to destUrl: URL) -> Bool {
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

    private func copyFileResolvingSymlinksAndPermissions(from sourceUrl: URL, to destUrl: URL) -> Bool {
        let tryCopySingleCandidate: (URL) -> Bool = { candidate in
            if FileManager.default.fileExists(atPath: destUrl.path) {
                try? FileManager.default.removeItem(at: destUrl)
            }
            do {
                try FileManager.default.copyItem(at: candidate, to: destUrl)
                let vals = try? destUrl.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                if vals?.isSymbolicLink != true &&
                    vals?.isDirectory != true &&
                    FileManager.default.isReadableFile(atPath: destUrl.path) {
                    return true
                }
                try? FileManager.default.removeItem(at: destUrl)
            } catch {
                self.recordFailureDiagnostic("copyItem(\(candidate.lastPathComponent)): \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: destUrl)
            }

            if self.streamCopyFile(from: candidate, to: destUrl) &&
                FileManager.default.isReadableFile(atPath: destUrl.path) {
                return true
            }
            try? FileManager.default.removeItem(at: destUrl)

            if self.streamCopyViaFileHandle(from: candidate, to: destUrl) &&
                FileManager.default.isReadableFile(atPath: destUrl.path) {
                return true
            }
            try? FileManager.default.removeItem(at: destUrl)

            let size = (try? candidate.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size <= 32 * 1024 * 1024,
               let data = try? Data(contentsOf: candidate, options: [.mappedIfSafe, .uncached]),
               (try? data.write(to: destUrl, options: .atomic)) != nil,
               FileManager.default.isReadableFile(atPath: destUrl.path) {
                return true
            }
            try? FileManager.default.removeItem(at: destUrl)
            return false
        }

        if tryCopySingleCandidate(sourceUrl) {
            return true
        }
        let resolvedFallback = sourceUrl.resolvingSymlinksInPath()
        if resolvedFallback != sourceUrl {
            let scopedFallback = resolvedFallback.startAccessingSecurityScopedResource()
            defer {
                if scopedFallback { resolvedFallback.stopAccessingSecurityScopedResource() }
            }
            if tryCopySingleCandidate(resolvedFallback) {
                return true
            }
        }
        return false
    }

    private func exportAVAssetToAppGroup(
        _ asset: AVAsset,
        typeId: String,
        fallbackExtension: String,
        suggestedName: String?,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        let staging = stagingDirectoryURL()
        try? FileManager.default.createDirectory(at: staging.directory, withIntermediateDirectories: true, attributes: nil)

        let ext = fallbackExtension.isEmpty ? "mov" : fallbackExtension
        let rawSuggested = (suggestedName as NSString?)?.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var baseName = (!rawSuggested.isEmpty && rawSuggested != "/")
            ? (rawSuggested as NSString).deletingPathExtension
            : "shared_video"
        if baseName.isEmpty { baseName = "shared_video" }
        let fileName = "\(baseName).\(ext)"
        let uniquePrefix = "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
        let destURL = staging.directory.appendingPathComponent("\(uniquePrefix)_\(fileName)")
        try? FileManager.default.removeItem(at: destURL)

        let preset = AVAssetExportSession.exportPresets(compatibleWith: asset).contains(AVAssetExportPresetPassthrough)
            ? AVAssetExportPresetPassthrough
            : AVAssetExportPresetHighestQuality
        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else {
            recordFailureDiagnostic("AVAssetExportSession init failed for \(typeId)")
            completion(nil)
            return
        }
        let targetFileType: AVFileType = ext.lowercased() == "mp4" ? .mp4 : .mov
        if exporter.supportedFileTypes.contains(targetFileType) {
            exporter.outputFileType = targetFileType
        } else if let firstSupported = exporter.supportedFileTypes.first {
            exporter.outputFileType = firstSupported
        } else {
            recordFailureDiagnostic("AVAssetExportSession has no supportedFileTypes")
            completion(nil)
            return
        }
        exporter.outputURL = destURL
        exporter.shouldOptimizeForNetworkUse = true
        exporter.exportAsynchronously { [weak self] in
            guard let self = self else {
                completion(nil)
                return
            }
            guard exporter.status == .completed else {
                self.recordFailureDiagnostic("AVAssetExport failed: \(exporter.error?.localizedDescription ?? String(exporter.status.rawValue))")
                try? FileManager.default.removeItem(at: destURL)
                completion(nil)
                return
            }
            if staging.isTemporary {
                self.syncQueue.sync { self.stagedTempFileURLs.append(destURL) }
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: destURL.path)
            let fileSize = attributes?[.size] as? Int64 ?? 0
            completion([
                "type": "file",
                "name": fileName,
                "localPath": destURL.path,
                "mimeType": destURL.mimeType(fallbackTypeId: typeId),
                "size": fileSize
            ])
        }
    }

    private func copyFileToAppGroup(
        url: URL,
        typeId: String? = nil,
        fallbackExtension: String? = nil,
        suggestedName: String? = nil,
        coordinateFileAccess: Bool = false
    ) -> [String: Any]? {
        let isSecurityScopedOriginal = url.startAccessingSecurityScopedResource()
        defer {
            if isSecurityScopedOriginal {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let staging = stagingDirectoryURL()
        do {
            try FileManager.default.createDirectory(at: staging.directory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            recordFailureDiagnostic("mkdir staging: \(error.localizedDescription)")
            return nil
        }

        let uniquePrefix = "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
        var resolvedFileName = sanitizedDisplayFileName(
            from: url,
            typeId: typeId,
            fallbackExtension: fallbackExtension,
            suggestedName: suggestedName
        )
        var resolvedDestURL = staging.directory.appendingPathComponent("\(uniquePrefix)_\(resolvedFileName)")

        let attemptDirect: (URL) -> Bool = { candidate in
            guard let sourceFile = self.resolveReadableSourceFile(
                at: candidate,
                typeId: typeId,
                fallbackExtension: fallbackExtension
            ) else {
                return false
            }
            let targetName: String
            let targetDestURL: URL
            if sourceFile != candidate {
                targetName = self.sanitizedDisplayFileName(
                    from: sourceFile,
                    typeId: typeId,
                    fallbackExtension: fallbackExtension,
                    suggestedName: suggestedName
                )
                targetDestURL = staging.directory.appendingPathComponent("\(uniquePrefix)_\(targetName)")
            } else {
                targetName = resolvedFileName
                targetDestURL = resolvedDestURL
            }
            guard self.copyFileResolvingSymlinksAndPermissions(from: sourceFile, to: targetDestURL) else {
                return false
            }
            resolvedFileName = targetName
            resolvedDestURL = targetDestURL
            return true
        }

        var copied = false
        let attemptCoordinated: (NSFileCoordinator.ReadingOptions) -> Void = { options in
            var coordError: NSError?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: url, options: options, error: &coordError) { coordinatedURL in
                let scopedCoord = coordinatedURL.startAccessingSecurityScopedResource()
                defer {
                    if scopedCoord { coordinatedURL.stopAccessingSecurityScopedResource() }
                }
                if attemptDirect(coordinatedURL) {
                    copied = true
                }
            }
            if let coordError = coordError {
                self.recordFailureDiagnostic("NSFileCoordinator: \(coordError.localizedDescription)")
            }
        }

        if coordinateFileAccess {
            ensureLocalUbiquitousFileIfNeeded(at: url)
            attemptCoordinated(.withoutChanges)
            if !copied {
                attemptCoordinated([])
            }
            if !copied {
                attemptCoordinated(.forUploading)
            }
            if !copied {
                copied = attemptDirect(url)
            }
        } else {
            copied = attemptDirect(url)
            if !copied {
                ensureLocalUbiquitousFileIfNeeded(at: url)
                attemptCoordinated(.withoutChanges)
            }
            if !copied {
                attemptCoordinated([])
            }
            if !copied {
                attemptCoordinated(.forUploading)
            }
        }

        guard copied else {
            recordFailureDiagnostic("unreadable(\(url.lastPathComponent))")
            return nil
        }

        // copyItem preserves the source file's mtime; refresh it so cleanup checks reflect staging time.
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: resolvedDestURL.path
        )

        if staging.isTemporary {
            syncQueue.sync { stagedTempFileURLs.append(resolvedDestURL) }
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: resolvedDestURL.path)
        let fileSize = attributes?[.size] as? Int64 ?? 0

        return [
            "type": "file",
            "name": resolvedFileName,
            "localPath": resolvedDestURL.path,
            "mimeType": resolvedDestURL.mimeType(fallbackTypeId: typeId),
            "size": fileSize
        ]
    }

    private func writeDataToAppGroup(
        _ data: Data,
        typeId: String,
        fallbackExtension: String?,
        suggestedName: String? = nil
    ) -> [String: Any]? {
        let staging = stagingDirectoryURL()
        try? FileManager.default.createDirectory(at: staging.directory, withIntermediateDirectories: true, attributes: nil)

        let resolvedExt = (!isURLReferenceTypeIdentifier(typeId) ? UTType(typeId)?.preferredFilenameExtension : nil)
            ?? fallbackExtension
            ?? "bin"
        let rawSuggested = (suggestedName as NSString?)?.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var fileName = (!rawSuggested.isEmpty && rawSuggested != "/") ? rawSuggested : "shared_item.\(resolvedExt)"
        let currentExt = (fileName as NSString).pathExtension
        if currentExt.isEmpty {
            fileName = "\(fileName).\(resolvedExt)"
        }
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
            recordFailureDiagnostic("writeData(\(fileName)): \(error.localizedDescription)")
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
        let excludedPaths = syncQueue.sync { Set(stagedTempFileURLs.map(\.path)) }
        if let groupURL = appGroupContainerURL() {
            cleanupDirectory(
                groupURL.appendingPathComponent("shared_incoming", isDirectory: true),
                olderThan: interval,
                excludingPaths: excludedPaths
            )
        }
        cleanupDirectory(
            FileManager.default.temporaryDirectory.appendingPathComponent("ketion_share_staging", isDirectory: true),
            olderThan: 60 * 60,
            excludingPaths: excludedPaths
        )
    }

    private func cleanupDirectory(
        _ directory: URL,
        olderThan interval: TimeInterval,
        excludingPaths: Set<String> = []
    ) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-interval)
        for url in urls {
            if excludingPaths.contains(url.path) {
                continue
            }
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

    private func totalFileSize(of items: [[String: Any]]) -> Int64 {
        var totalBytes: Int64 = 0
        for item in items where (item["type"] as? String) == "file" {
            if let localPath = item["localPath"] as? String,
               let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
               let size = attrs[.size] as? Int64 {
                totalBytes += size
            } else if let reportedSize = item["size"] as? Int64 {
                totalBytes += reportedSize
            }
        }
        return totalBytes
    }

    private func prepareFallbackLaunchUrl(
        for rawItems: [[String: Any]]
    ) -> (url: URL?, oversizedBytes: Int64?) {
        guard !rawItems.isEmpty else { return (nil, nil) }

        let items = shrinkOversizedImagesIfNeeded(rawItems, maxImageBytes: Self.maxPasteboardTotalBytes)
        let hasFiles = items.contains { ($0["type"] as? String) == "file" }
        let totalFileBytes = totalFileSize(of: items)

        if !hasFiles || totalFileBytes <= Self.maxInlineFileTotalBytes {
            if let inlineUrl = buildInlinePayloadUrl(for: items) {
                return (inlineUrl, nil)
            }
        }

        if totalFileBytes > Self.maxPasteboardTotalBytes {
            return (nil, totalFileBytes)
        }

        if let pasteboardUrl = stageItemsToPasteboard(items) {
            return (pasteboardUrl, nil)
        }

        // If multi-chunk pasteboard staging failed for a large image, retry after compressing to single-item threshold.
        if totalFileBytes > Self.singlePasteboardItemThresholdBytes {
            let compacted = shrinkOversizedImagesIfNeeded(
                items,
                maxImageBytes: Self.singlePasteboardItemThresholdBytes
            )
            let compactedFileBytes = totalFileSize(of: compacted)
            if compactedFileBytes < totalFileBytes,
               let retryUrl = stageItemsToPasteboard(compacted) {
                return (retryUrl, nil)
            }
        }

        return (nil, nil)
    }

    private func downsampledImage(from source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private func resizedImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > maxDimension, maxSide > 0 else { return image }
        let scale = maxDimension / maxSide
        let targetSize = CGSize(
            width: max(1, (image.size.width * scale).rounded(.down)),
            height: max(1, (image.size.height * scale).rounded(.down))
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private func compressImageFile(at sourceURL: URL, maxBytes: Int64) -> Data? {
        if let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
            let pixelWidth = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value ?? 0
            let pixelHeight = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value ?? 0
            let totalPixels = pixelWidth * pixelHeight

            // Only decode full bitmap into RAM if <= 16 MP (avoids Jetsam on 48 MP photos).
            if totalPixels > 0 && totalPixels <= 16_000_000 {
                let fullResFit: Data? = autoreleasepool {
                    guard let image = UIImage(contentsOfFile: sourceURL.path) else { return nil }
                    for quality in [CGFloat(0.85), CGFloat(0.72), CGFloat(0.55)] {
                        if let data = image.jpegData(compressionQuality: quality),
                           Int64(data.count) <= maxBytes {
                            return data
                        }
                    }
                    return nil
                }
                if let fit = fullResFit {
                    return fit
                }
            }

            for maxPixels in [2560, 1920, 1280] {
                let scaledFit: Data? = autoreleasepool {
                    guard let thumb = downsampledImage(from: imageSource, maxPixelSize: maxPixels) else {
                        return nil
                    }
                    for quality in [CGFloat(0.82), CGFloat(0.68), CGFloat(0.55)] {
                        if let data = thumb.jpegData(compressionQuality: quality),
                           Int64(data.count) <= maxBytes {
                            return data
                        }
                    }
                    return nil
                }
                if let fit = scaledFit {
                    return fit
                }
            }
            return nil
        }

        // Fallback if ImageIO cannot open the source file directly.
        return autoreleasepool {
            guard let image = UIImage(contentsOfFile: sourceURL.path) else { return nil }
            for quality in [CGFloat(0.85), CGFloat(0.72), CGFloat(0.55)] {
                if let data = image.jpegData(compressionQuality: quality),
                   Int64(data.count) <= maxBytes {
                    return data
                }
            }
            for maxDim in [CGFloat(2560), CGFloat(1920), CGFloat(1280)] {
                let scaled = resizedImage(image, maxDimension: maxDim)
                for quality in [CGFloat(0.82), CGFloat(0.68)] {
                    if let data = scaled.jpegData(compressionQuality: quality),
                       Int64(data.count) <= maxBytes {
                        return data
                    }
                }
            }
            return nil
        }
    }

    private func shrinkOversizedImagesIfNeeded(
        _ items: [[String: Any]],
        maxImageBytes: Int64
    ) -> [[String: Any]] {
        return items.map { item in
            guard (item["type"] as? String) == "file",
                  let localPath = item["localPath"] as? String,
                  let mimeType = item["mimeType"] as? String,
                  mimeType.lowercased().hasPrefix("image/"),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
                  let fileSize = attrs[.size] as? Int64,
                  fileSize > maxImageBytes else {
                return item
            }

            let sourceURL = URL(fileURLWithPath: localPath)
            guard let jpegData = compressImageFile(at: sourceURL, maxBytes: maxImageBytes) else {
                return item
            }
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
                recordFailureDiagnostic("shrinkImage(\(sourceURL.lastPathComponent)): \(error.localizedDescription)")
                return item
            }
        }
    }

    private func buildInlinePayloadUrl(for items: [[String: Any]]) -> URL? {
        var payloadItems: [[String: Any]] = []
        for item in items {
            if (item["type"] as? String) == "file" {
                guard let localPath = item["localPath"] as? String else {
                    recordFailureDiagnostic("Inline payload missing localPath")
                    return nil
                }
                let fileData: Data
                do {
                    fileData = try Data(contentsOf: URL(fileURLWithPath: localPath))
                } catch {
                    recordFailureDiagnostic("Inline payload read failed: \(error.localizedDescription)")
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
            recordFailureDiagnostic("Inline payload JSON serialization failed")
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
        guard let url = components.url else {
            recordFailureDiagnostic("Inline payload URL construction failed")
            return nil
        }
        return url
    }

    private func stageItemsToPasteboard(_ items: [[String: Any]]) -> URL? {
        let totalFileBytes = totalFileSize(of: items)

        let pasteboardOptions: [UIPasteboard.OptionsKey: Any] = [
            .localOnly: true,
            .expirationDate: Date().addingTimeInterval(300)
        ]

        // Fast single-item path for smaller files (<= 2 MB)
        if totalFileBytes <= Self.singlePasteboardItemThresholdBytes {
            var manifestItems: [[String: Any]] = []
            var pasteboardDict: [String: Any] = [:]
            var fileIndex = 0
            var stagedAny = false

            for item in items {
                if (item["type"] as? String) == "file" {
                    guard let localPath = item["localPath"] as? String else { continue }
                    let loaded: Bool = autoreleasepool {
                        let fileData: Data
                        do {
                            fileData = try Data(
                                contentsOf: URL(fileURLWithPath: localPath),
                                options: .mappedIfSafe
                            )
                        } catch {
                            self.recordFailureDiagnostic("Pasteboard read failed: \(error.localizedDescription)")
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
                recordFailureDiagnostic("Pasteboard manifest serialization failed")
                return nil
            }

            let token = UUID().uuidString
            pasteboardDict[Self.pasteboardTokenType] = Data(token.utf8)
            pasteboardDict[Self.pasteboardManifestType] = manifestData

            UIPasteboard.general.setItems([pasteboardDict], options: pasteboardOptions)

            guard UIPasteboard.general.contains(pasteboardTypes: [Self.pasteboardTokenType]) else {
                recordFailureDiagnostic("UIPasteboard rejected single share payload (\(totalFileBytes) bytes)")
                return nil
            }

            var components = URLComponents()
            components.scheme = "ketion"
            components.host = "share"
            components.queryItems = [
                URLQueryItem(name: "source", value: "pasteboard"),
                URLQueryItem(name: "token", value: token)
            ]
            return components.url
        }

        // Chunked streaming path for larger files (> 2 MB, e.g. HEIC/videos/PDFs)
        // Keeps extension peak RAM low and each XPC write small to avoid Jetsam & pasteboardd rejections.
        var manifestItems: [[String: Any]] = []
        var fileIndex = 0
        var stagedAny = false
        var chunkedFiles: [(prefix: String, url: URL, fileSize: Int64, chunkCount: Int)] = []

        for item in items {
            if (item["type"] as? String) == "file" {
                guard let localPath = item["localPath"] as? String else { continue }
                let fileURL = URL(fileURLWithPath: localPath)
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
                      let fileSize = attrs[.size] as? Int64 else {
                    recordFailureDiagnostic("Pasteboard chunk stat failed for \(fileURL.lastPathComponent)")
                    return nil
                }
                let keyPrefix = "\(Self.pasteboardFileTypePrefix)\(fileIndex)"
                fileIndex += 1
                let chunkSizeInt64 = Int64(Self.pasteboardChunkBytes)
                let chunkCount = fileSize == 0
                    ? 1
                    : Int((fileSize + chunkSizeInt64 - 1) / chunkSizeInt64)

                manifestItems.append([
                    "type": "file",
                    "name": (item["name"] as? String) ?? "shared_file.bin",
                    "mimeType": (item["mimeType"] as? String) ?? "application/octet-stream",
                    "size": fileSize,
                    "chunkKeyPrefix": keyPrefix,
                    "chunkCount": chunkCount
                ])
                chunkedFiles.append((prefix: keyPrefix, url: fileURL, fileSize: fileSize, chunkCount: chunkCount))
                stagedAny = true
            } else {
                manifestItems.append(item)
                stagedAny = true
            }
        }

        guard stagedAny,
              let manifestData = try? JSONSerialization.data(withJSONObject: manifestItems, options: []) else {
            recordFailureDiagnostic("Pasteboard chunk manifest serialization failed")
            return nil
        }

        let token = UUID().uuidString
        UIPasteboard.general.setItems(
            [[
                Self.pasteboardTokenType: Data(token.utf8),
                Self.pasteboardManifestType: manifestData
            ]],
            options: pasteboardOptions
        )

        var writtenChunkKeys: [String] = []
        for entry in chunkedFiles {
            guard let handle = try? FileHandle(forReadingFrom: entry.url) else {
                recordFailureDiagnostic("Pasteboard chunk open failed for \(entry.url.lastPathComponent)")
                UIPasteboard.general.items = []
                return nil
            }
            defer {
                if #available(iOS 13.4, *) {
                    try? handle.close()
                } else {
                    handle.closeFile()
                }
            }

            for chunkIndex in 0..<entry.chunkCount {
                let wroteChunk: Bool = autoreleasepool {
                    let chunkData: Data
                    if entry.fileSize == 0 {
                        chunkData = Data()
                    } else if #available(iOS 13.4, *) {
                        guard let readData = try? handle.read(upToCount: Self.pasteboardChunkBytes),
                              !readData.isEmpty else {
                            return false
                        }
                        chunkData = readData
                    } else {
                        chunkData = handle.readData(ofLength: Self.pasteboardChunkBytes)
                        if chunkData.isEmpty {
                            return false
                        }
                    }
                    let chunkKey = "\(entry.prefix).\(chunkIndex)"
                    writtenChunkKeys.append(chunkKey)
                    UIPasteboard.general.addItems([[chunkKey: chunkData]])
                    return true
                }
                if !wroteChunk {
                    recordFailureDiagnostic("Pasteboard chunk read failed at \(entry.url.lastPathComponent)#\(chunkIndex)")
                    UIPasteboard.general.items = []
                    return nil
                }
            }
        }

        // contains(pasteboardTypes:) checks only items[0], whereas chunks live in items[1...]; use inItemSet: nil to inspect all items.
        let hasHeader = UIPasteboard.general.contains(pasteboardTypes: [Self.pasteboardTokenType]) &&
            UIPasteboard.general.contains(pasteboardTypes: [Self.pasteboardManifestType])
        let missingChunkKey = writtenChunkKeys.first { chunkKey in
            !UIPasteboard.general.contains(pasteboardTypes: [chunkKey], inItemSet: nil)
        }
        guard hasHeader, missingChunkKey == nil else {
            let missingDetail = missingChunkKey ?? "header"
            let actualCount = UIPasteboard.general.numberOfItems
            let expectedCount = 1 + writtenChunkKeys.count
            recordFailureDiagnostic(
                "UIPasteboard rejected chunked payload (\(totalFileBytes) bytes; missing=\(missingDetail); items=\(actualCount)/\(expectedCount))"
            )
            UIPasteboard.general.items = []
            return nil
        }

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
        let diagnostics = syncQueue.sync { failureDiagnostics.joined(separator: "; ") }
        let message = diagnostics.isEmpty
            ? "Ketion could not read the selected item. If it is stored in iCloud or another provider, download it first and try again."
            : "Ketion could not read the selected item. If it is stored in iCloud or another provider, download it first and try again.\n\nDetails: \(diagnostics)"
        let alert = UIAlertController(
            title: "Unable to Share File",
            message: message,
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
