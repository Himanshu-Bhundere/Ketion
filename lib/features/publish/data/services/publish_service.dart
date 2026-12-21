import 'dart:convert';
import 'dart:io' as io;
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../../../../core/database/app_database.dart' hide Page;
import '../../../../core/utils/result.dart';
import '../../../blocks/domain/repositories/block_repository.dart';
import '../../../editor/domain/models/block_data_models.dart';
import '../../../editor/domain/services/block_tree_service.dart';
import '../../../media/domain/repositories/attachment_repository.dart';
import '../../../pages/domain/entities/page.dart';
import '../../../pages/domain/repositories/page_repository.dart';
import '../../../settings/domain/repositories/settings_repository.dart';
import '../../domain/models/publish_models.dart';
import 'publish_api_client.dart';
import 'publish_config_service.dart';
import 'publish_drive_helper.dart';

class PublishService {
  final AppDatabase _db;
  final PageRepository _pageRepository;
  final BlockRepository _blockRepository;
  final AttachmentRepository _attachmentRepository;
  final SettingsRepository _settingsRepository;
  final PublishConfigService _configService;
  final PublishApiClient _apiClient;
  final PublishDriveHelper _driveHelper;

  PublishService({
    required AppDatabase db,
    required PageRepository pageRepository,
    required BlockRepository blockRepository,
    required AttachmentRepository attachmentRepository,
    required SettingsRepository settingsRepository,
    required PublishConfigService configService,
    required PublishApiClient apiClient,
    required PublishDriveHelper driveHelper,
  })  : _db = db,
        _pageRepository = pageRepository,
        _blockRepository = blockRepository,
        _attachmentRepository = attachmentRepository,
        _settingsRepository = settingsRepository,
        _configService = configService,
        _apiClient = apiClient,
        _driveHelper = driveHelper;

  Future<PublishedPageResult> publishPage(
    String pageId, {
    void Function(String id, String label, double? progress)? onTransferProgress,
  }) async {
    final config = await _configService.loadConfig();
    if (!config.isConfigured) {
      throw const PublishApiException(
        400,
        'Configure your Oracle Publish Server URL and API Key in Settings first.',
      );
    }

    final pageResult = await _pageRepository.getPage(pageId);
    final page = switch (pageResult) {
      Success(:final value) => value,
      Error(:final failure) => throw StateError(failure.message),
    };

    final blocksResult = await _blockRepository.getBlocksForPage(pageId);
    final blocks = switch (blocksResult) {
      Success(:final value) => value,
      Error(:final failure) => throw StateError(failure.message),
    };

    final settings = await _settingsRepository.getSettings();
    final coverOffset = await _loadCoverOffset(pageId);

    // Fetch live Oracle quota so we know whether to fall back to Google Drive.
    final quota = await _apiClient.getQuota(config);
    var runningPercent = quota.percentUsed;
    var runningUsedBytes = quota.usedBytes;
    final limitBytes = quota.limitBytes;

    // Collect referenced attachments and upload/dedup/route them.
    final visibleTree = BlockTreeService.buildVisibleTree(blocks);
    final mediaIdByAttachmentId = <String, String>{};
    final shaCache = <String, String>{};

    Future<String?> ensureMediaUploaded(
      String attachmentId, {
      String? caption,
    }) async {
      final existingMapped = mediaIdByAttachmentId[attachmentId];
      if (existingMapped != null) return existingMapped;

      final attachment = await _attachmentRepository.getAttachment(attachmentId);
      String? localPath;
      if (attachment != null && !kIsWeb) {
        try {
          final resolved =
              await _attachmentRepository.resolveAttachmentPath(attachment);
          if (resolved.isNotEmpty && await io.File(resolved).exists()) {
            localPath = resolved;
          }
        } catch (_) {}
      }
      if (localPath == null && !kIsWeb) {
        try {
          final direct = io.File(attachmentId);
          if (await direct.exists()) {
            localPath = attachmentId;
          }
        } catch (_) {}
      }

      final fileName = (caption != null && caption.trim().isNotEmpty)
          ? caption.trim()
          : (localPath != null
              ? p.basename(localPath)
              : (attachment?.localPath != null
                  ? p.basename(attachment!.localPath!)
                  : 'file'));
      final mimeType = attachment?.mimeType ?? 'application/octet-stream';
      int fileSize = attachment?.fileSize ?? 0;
      if (localPath != null && !kIsWeb) {
        try {
          fileSize = await io.File(localPath).length();
        } catch (_) {}
      }

      String? sha256Hex = attachment?.checksumSha256;
      if ((sha256Hex == null || sha256Hex.isEmpty) &&
          localPath != null &&
          !kIsWeb) {
        sha256Hex = shaCache[localPath];
        if (sha256Hex == null) {
          final digest = await sha256.bind(io.File(localPath).openRead()).first;
          sha256Hex = digest.toString();
          shaCache[localPath] = sha256Hex;
        }
      }

      // Check server deduplication first so edits never re-upload unchanged media.
      if (sha256Hex != null && sha256Hex.isNotEmpty) {
        final found = await _apiClient.checkMediaChecksums(config, [sha256Hex]);
        final match = found[sha256Hex.toLowerCase()];
        if (match != null) {
          mediaIdByAttachmentId[attachmentId] = match.mediaId;
          return match.mediaId;
        }
      }

      final overSizeThreshold =
          fileSize >= config.driveFallbackFileBytes && fileSize > 0;
      final projectedPercent = limitBytes > 0
          ? ((runningUsedBytes + fileSize) / limitBytes) * 100
          : 100.0;
      final shouldUseDriveFallback = overSizeThreshold ||
          runningPercent >= config.driveFallbackPercent ||
          projectedPercent >= config.driveFallbackPercent;

      Future<String> uploadViaDrive() async {
        final label = 'Sharing $fileName via Google Drive';
        onTransferProgress?.call(attachmentId, label, 0.0);
        try {
          final driveFileId = await _driveHelper.ensurePublicOnDrive(
            existingDriveFileId: attachment?.driveFileId,
            localPath: localPath ?? '',
            fileName: fileName,
            mimeType: mimeType,
            checksumSha256: sha256Hex ?? '',
            onProgress: (prog) =>
                onTransferProgress?.call(attachmentId, label, prog),
          );
          final mediaId = await _apiClient.registerGoogleDriveMedia(
            config,
            driveFileId: driveFileId,
            mimeType: mimeType,
            fileName: fileName,
            sizeBytes: fileSize,
            sha256: sha256Hex,
          );
          mediaIdByAttachmentId[attachmentId] = mediaId;
          return mediaId;
        } finally {
          onTransferProgress?.call(attachmentId, label, null);
        }
      }

      if (shouldUseDriveFallback) {
        if (localPath == null &&
            (attachment?.driveFileId == null ||
                attachment!.driveFileId!.isEmpty)) {
          return null;
        }
        return uploadViaDrive();
      }

      if (localPath == null) {
        if (attachment?.driveFileId != null &&
            attachment!.driveFileId!.isNotEmpty) {
          return uploadViaDrive();
        }
        return null;
      }

      final label = 'Publishing $fileName';
      onTransferProgress?.call(attachmentId, label, 0.0);
      try {
        final mediaId = await _apiClient.uploadLocalFile(
          config,
          localPath: localPath,
          fileName: fileName,
          mimeType: mimeType,
          sha256: sha256Hex ?? '',
          onProgress: (prog) =>
              onTransferProgress?.call(attachmentId, label, prog),
        );
        runningUsedBytes += fileSize;
        if (limitBytes > 0) {
          runningPercent = (runningUsedBytes / limitBytes) * 100;
        }
        mediaIdByAttachmentId[attachmentId] = mediaId;
        return mediaId;
      } on PublishStorageFullException {
        return uploadViaDrive();
      } finally {
        onTransferProgress?.call(attachmentId, label, null);
      }
    }

    String? coverMediaId;
    String? coverUrl;
    final rawCover = page.coverImage?.trim();
    if (rawCover != null && rawCover.isNotEmpty) {
      if (rawCover.startsWith('http://') || rawCover.startsWith('https://')) {
        coverUrl = rawCover;
      } else {
        coverMediaId = await ensureMediaUploaded(rawCover, caption: 'cover');
      }
    }

    final serializedBlocks = <Map<String, dynamic>>[];
    final pageTitleCache = <String, String>{};

    for (final item in visibleTree) {
      final block = item.block;
      final depth = item.depth;
      Map<String, dynamic>? json;
      try {
        final decoded = jsonDecode(block.data);
        if (decoded is Map<String, dynamic>) {
          json = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
      if (json == null) continue;

      final isToggle = block.type == 'toggle' ||
          json['listType'] == 'toggle' ||
          json['blockType'] == 'toggle' ||
          json['type'] == 'toggle';
      if (isToggle) {
        json['runtimeType'] = 'list';
        json['listType'] = 'toggle';
      } else if (!json.containsKey('runtimeType')) {
        json['runtimeType'] = block.type;
      }

      BlockDataModel model;
      try {
        model = BlockDataModel.fromJson(json);
      } catch (_) {
        continue;
      }

      final serialized = await model.map<Future<Map<String, dynamic>?>>(
        text: (t) async => {
          'type': 'text',
          'depth': depth,
          'headingLevel': t.headingLevel,
          'quote': t.quote,
          'spans': _serializeSpans(t.spans),
        },
        list: (l) async => {
          'type': 'list',
          'depth': depth,
          'listType': l.listType,
          'checked': l.checked,
          'isExpanded': l.isExpanded,
          'spans': _serializeSpans(l.spans),
        },
        callout: (c) async => {
          'type': 'callout',
          'depth': depth,
          'icon': c.icon,
          'color': c.color,
          'spans': _serializeSpans(c.spans),
        },
        table: (t) async => {
          'type': 'table',
          'depth': depth,
          'columnCount': t.columnCount,
          'rows': t.rows
              .map(
                (r) => r.cells
                    .map((cell) => _serializeSpans(cell.spans))
                    .toList(),
              )
              .toList(),
        },
        code: (c) async => {
          'type': 'code',
          'depth': depth,
          'language': c.language,
          'code': c.code,
          'wrapLines': c.wrapLines,
          'showLineNumbers': c.showLineNumbers,
        },
        divider: (_) async => {'type': 'divider', 'depth': depth},
        image: (img) async {
          final mediaId = await ensureMediaUploaded(
            img.attachmentId,
            caption: img.caption,
          );
          if (mediaId == null) return null;
          return {
            'type': 'image',
            'depth': depth,
            'mediaId': mediaId,
            'caption': img.caption,
          };
        },
        video: (vid) async {
          final mediaId = await ensureMediaUploaded(
            vid.attachmentId,
            caption: vid.caption,
          );
          if (mediaId == null) return null;
          return {
            'type': 'video',
            'depth': depth,
            'mediaId': mediaId,
            'caption': vid.caption,
          };
        },
        audio: (aud) async {
          final mediaId = await ensureMediaUploaded(
            aud.attachmentId,
            caption: aud.caption,
          );
          if (mediaId == null) return null;
          return {
            'type': 'audio',
            'depth': depth,
            'mediaId': mediaId,
            'caption': aud.caption,
          };
        },
        pdf: (pdf) async {
          final mediaId = await ensureMediaUploaded(
            pdf.attachmentId,
            caption: pdf.caption,
          );
          if (mediaId == null) return null;
          return {
            'type': 'pdf',
            'depth': depth,
            'mediaId': mediaId,
            'caption': pdf.caption,
          };
        },
        file: (f) async {
          final mediaId = await ensureMediaUploaded(
            f.attachmentId,
            caption: f.caption,
          );
          if (mediaId == null) return null;
          return {
            'type': 'file',
            'depth': depth,
            'mediaId': mediaId,
            'caption': f.caption,
          };
        },
        bookmark: (b) async => {
          'type': 'bookmark',
          'depth': depth,
          'url': b.url,
          'title': b.title,
          'description': b.description,
        },
        webLink: (w) async => {
          'type': 'webLink',
          'depth': depth,
          'url': w.url,
        },
        reminder: (r) async => {
          'type': 'reminder',
          'depth': depth,
          'title': r.title,
          'dueAt': r.dueAt,
        },
        pageLink: (pl) async {
          final linkedTitle = pageTitleCache[pl.pageId] ??
              await () async {
                final res = await _pageRepository.getPage(pl.pageId);
                final t = res is Success<Page> ? res.value.title : 'Linked page';
                pageTitleCache[pl.pageId] = t;
                return t;
              }();
          return {
            'type': 'pageLink',
            'depth': depth,
            'title': linkedTitle.isEmpty ? 'Untitled' : linkedTitle,
          };
        },
        unknown: (_) async => null,
      );

      if (serialized != null) {
        serializedBlocks.add(serialized);
      }
    }

    final result = await _apiClient.publishPage(config, {
      'pageId': page.id,
      if (page.publishedSlug != null && page.publishedSlug!.isNotEmpty)
        'slug': page.publishedSlug,
      'title': page.title,
      'icon': page.icon,
      'accentColor': settings.accentColor.name,
      'fontSize': settings.fontSize.name,
      'editorAppearance': settings.editorAppearance.name,
      'themeMode': settings.themeMode,
      'coverMediaId': coverMediaId,
      'coverUrl': coverUrl,
      'coverOffset': coverOffset,
      'blocks': serializedBlocks,
    });

    if (result.removedDriveFileIds.isNotEmpty) {
      await _driveHelper.revokePublicPermissions(result.removedDriveFileIds);
    }

    final latestPageRes = await _pageRepository.getPage(pageId);
    final latestPage = latestPageRes is Success<Page> ? latestPageRes.value : page;
    await _pageRepository.updatePage(
      latestPage.copyWith(
        publishedSlug: result.slug,
        publishedUrl: result.url,
        publishedAt: result.updatedAt,
      ),
    );

    return result;
  }

  Future<void> unpublishPage(String pageId) async {
    final config = await _configService.loadConfig();
    if (!config.isConfigured) {
      throw const PublishApiException(
        400,
        'Configure your Oracle Publish Server URL and API Key in Settings first.',
      );
    }

    final pageResult = await _pageRepository.getPage(pageId);
    final page = switch (pageResult) {
      Success(:final value) => value,
      Error(:final failure) => throw StateError(failure.message),
    };

    final slug = page.publishedSlug;
    if (slug != null && slug.isNotEmpty) {
      final removedDriveIds = await _apiClient.unpublishPage(config, slug);
      if (removedDriveIds.isNotEmpty) {
        await _driveHelper.revokePublicPermissions(removedDriveIds);
      }
    }

    await _pageRepository.updatePage(
      page.copyWith(
        publishedSlug: null,
        publishedUrl: null,
        publishedAt: null,
      ),
    );
  }

  Future<double> _loadCoverOffset(String pageId) async {
    try {
      final row = await _db
          .customSelect(
            'SELECT cover_image_vertical_offset FROM pages WHERE id = ?',
            variables: [Variable.withString(pageId)],
          )
          .getSingleOrNull();
      final val = row?.readNullable<double>('cover_image_vertical_offset');
      return (val ?? 0.5).clamp(0.0, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  List<Map<String, dynamic>> _serializeSpans(List<TextSpanData> spans) {
    return spans
        .map(
          (s) => {
            'text': s.text,
            if (s.bold) 'bold': true,
            if (s.italic) 'italic': true,
            if (s.underline) 'underline': true,
            if (s.strikethrough) 'strikethrough': true,
            if (s.code) 'code': true,
            if (s.link != null && s.link!.isNotEmpty) 'link': s.link,
            if (s.pageLink != null && s.pageLink!.isNotEmpty)
              'pageLink': s.pageLink,
            if (s.pageLinkTitle != null && s.pageLinkTitle!.isNotEmpty)
              'pageLinkTitle': s.pageLinkTitle,
          },
        )
        .toList();
  }
}
