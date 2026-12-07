import 'dart:convert';
import 'dart:io' as io;
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:ketion/features/blocks/domain/entities/block.dart';
import 'package:ketion/features/editor/domain/models/block_data_models.dart';
import 'package:ketion/features/import_export/domain/models/document_model.dart';
import 'package:ketion/features/import_export/domain/services/export_repository.dart';
import 'package:ketion/features/media/domain/entities/attachment.dart';
import 'package:ketion/features/media/domain/repositories/attachment_repository.dart';
import 'package:ketion/features/pages/domain/entities/page.dart';
import 'package:ketion/features/editor/domain/services/block_tree_service.dart';
import 'package:share_plus/share_plus.dart';

class ExportUseCase {
  final List<ExportRepository> _exporters;
  final AttachmentRepository? _attachmentRepository;

  ExportUseCase(this._exporters, [this._attachmentRepository]);

  /// Exports a page to the selected format and shares it.
  Future<void> exportAndShare(
    Page page,
    List<Block> blocks,
    String extension,
  ) async {
    final exporter = _exporters.firstWhere((e) => e.fileExtension == extension);

    final document = await _mapToDocument(page, blocks);
    final bytes = await exporter.exportDocument(document);

    final sanitizedTitle = page.title.trim().isEmpty
        ? 'Untitled'
        : page.title.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').replaceAll(' ', '_');
    final fileName = '$sanitizedTitle.$extension';

    if (!kIsWeb && io.Platform.isWindows) {
      final typeGroup = XTypeGroup(
        label: extension.toUpperCase(),
        extensions: [extension],
      );
      final fileSaveLocation = await getSaveLocation(
        suggestedName: fileName,
        acceptedTypeGroups: [typeGroup],
      );
      if (fileSaveLocation == null) {
        return;
      }
      final file = io.File(fileSaveLocation.path);
      await file.writeAsBytes(bytes);
      return;
    }

    final xFile = XFile.fromData(
      bytes,
      name: fileName,
      mimeType: _getMimeType(extension),
    );

    await SharePlus.instance.share(
      ShareParams(
        files: [xFile],
        subject: page.title,
      ),
    );
  }

  /// Exports a page to the selected format and returns the raw bytes.
  Future<Uint8List> exportToBytes(
    Page page,
    List<Block> blocks,
    String extension,
  ) async {
    final exporter = _exporters.firstWhere((e) => e.fileExtension == extension);
    final document = await _mapToDocument(page, blocks);
    return exporter.exportDocument(document);
  }

  String _getMimeType(String extension) {
    switch (extension) {
      case 'pdf':
        return 'application/pdf';
      case 'md':
        return 'text/markdown';
      case 'json':
        return 'application/json';
      default:
        return 'application/octet-stream';
    }
  }

  Future<ExportDocument> _mapToDocument(Page page, List<Block> blocks) async {
    final nodes = <DocumentNode>[];

    final blocksById = {for (final b in blocks) b.id: b};

    final toggleBlockIds = <String>{};
    for (final b in blocks) {
      try {
        final map = jsonDecode(b.data);
        if (map is Map<String, dynamic>) {
          if (b.type == 'toggle' ||
              map['listType'] == 'toggle' ||
              map['blockType'] == 'toggle' ||
              map['type'] == 'toggle') {
            toggleBlockIds.add(b.id);
          }
        }
      } catch (_) {
        if (b.type == 'toggle') {
          toggleBlockIds.add(b.id);
        }
      }
    }

    bool isDescendantOfToggle(Block block) {
      final visited = <String>{};
      String? currentParentId = block.parentBlockId;
      while (currentParentId != null && currentParentId.isNotEmpty) {
        if (toggleBlockIds.contains(currentParentId)) return true;
        if (!visited.add(currentParentId)) break;
        final parent = blocksById[currentParentId];
        if (parent == null) break;
        currentParentId = parent.parentBlockId;
      }
      return false;
    }

    // The visible tree marks descendants of collapsed toggles as intentionally
    // hidden. Do not append unvisited blocks afterward, because that would leak
    // collapsed children into the PDF.
    final visibleTree = BlockTreeService.buildVisibleTree(blocks);

    for (final item in visibleTree.map(
      (visible) => (block: visible.block, depth: visible.depth),
    )) {
      final block = item.block;
      final depth = item.depth;
      final parentKey = block.parentBlockId;
      final isNestedUnderToggle = isDescendantOfToggle(block);
      final json = Map<String, dynamic>.from(
        jsonDecode(block.data) as Map<String, dynamic>,
      );
      final isToggle = block.type == 'toggle' ||
          json['listType'] == 'toggle' ||
          json['blockType'] == 'toggle' ||
          json['type'] == 'toggle';

      if (isToggle) {
        // Force legacy toggle records through the canonical list/toggle model.
        json['runtimeType'] = 'list';
        json['listType'] = 'toggle';
      } else if (!json.containsKey('runtimeType')) {
        json['runtimeType'] = block.type;
      }
      final blockDataModel = BlockDataModel.fromJson(json);

      await blockDataModel.maybeMap(
        text: (TextBlockData textBlock) async {
          if (textBlock.headingLevel > 0) {
            nodes.add(
              DocumentNode.heading(
                level: textBlock.headingLevel,
                spans: _mapSpans(textBlock.spans),
                depth: depth,
                parentKey: parentKey,
                isNestedUnderToggle: isNestedUnderToggle,
              ),
            );
          } else {
            nodes.add(
              DocumentNode.paragraph(
                spans: _mapSpans(textBlock.spans),
                depth: depth,
                parentKey: parentKey,
                isNestedUnderToggle: isNestedUnderToggle,
              ),
            );
          }
        },
        list: (ListBlockData listBlock) async {
          // Skip empty list nodes so they do not produce stray bullet points,
          // but preserve toggle headers even if empty so toggle hierarchy is maintained.
          final isToggle = listBlock.listType.toLowerCase() == 'toggle';
          final hasContent = listBlock.spans.isNotEmpty &&
              listBlock.spans.any((s) => s.text.trim().isNotEmpty);
          if (!hasContent && !isToggle) {
            return;
          }

          nodes.add(
            DocumentNode.list(
              listType: isToggle
                  ? (listBlock.isExpanded ? 'toggle_expanded' : 'toggle')
                  : listBlock.listType,
              checked: listBlock.checked,
              spans: _mapSpans(listBlock.spans),
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        callout: (CalloutBlockData calloutBlock) async {
          nodes.add(
            DocumentNode.callout(
              icon: calloutBlock.icon,
              color: calloutBlock.color,
              spans: _mapSpans(calloutBlock.spans),
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        table: (TableBlockData tableBlock) async {
          final rows = tableBlock.rows.map((r) {
            return r.cells
                .map((c) => c.spans.map((s) => s.text).join(''))
                .toList();
          }).toList();

          nodes.add(
            DocumentNode.table(
              columnCount: tableBlock.columnCount,
              rows: rows,
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        divider: (DividerBlockData dividerBlock) async {
          nodes.add(
            DocumentNode.divider(
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        code: (CodeBlockData codeBlock) async {
          nodes.add(
            DocumentNode.code(
              language: codeBlock.language,
              code: codeBlock.code,
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        image: (ImageBlockData imgBlock) async {
          final resolved = await _resolveAttachment(
            attachmentId: imgBlock.attachmentId,
            caption: imgBlock.caption,
            defaultTypeLabel: 'Image',
          );

          Uint8List? imageBytes;
          if (resolved.isAvailable && resolved.localFilePath != null) {
            try {
              final file = io.File(resolved.localFilePath!);
              if (await file.exists()) {
                imageBytes = await file.readAsBytes();
              }
            } catch (_) {}
          }

          nodes.add(
            DocumentNode.image(
              attachmentId: imgBlock.attachmentId,
              caption: imgBlock.caption,
              fileName: resolved.fileName,
              imageBytes: imageBytes,
              isAvailable: resolved.isAvailable && imageBytes != null,
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        video: (VideoBlockData videoBlock) async {
          final resolved = await _resolveAttachment(
            attachmentId: videoBlock.attachmentId,
            caption: videoBlock.caption,
            defaultTypeLabel: 'Video',
          );
          nodes.add(
            DocumentNode.file(
              attachmentId: videoBlock.attachmentId,
              caption: videoBlock.caption,
              fileName: resolved.fileName,
              fileSize: resolved.fileSize,
              mimeType: resolved.mimeType,
              fileTypeLabel: 'Video',
              isAvailable: resolved.isAvailable,
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        audio: (AudioBlockData audioBlock) async {
          final resolved = await _resolveAttachment(
            attachmentId: audioBlock.attachmentId,
            caption: audioBlock.caption,
            defaultTypeLabel: 'Audio',
          );
          nodes.add(
            DocumentNode.file(
              attachmentId: audioBlock.attachmentId,
              caption: audioBlock.caption,
              fileName: resolved.fileName,
              fileSize: resolved.fileSize,
              mimeType: resolved.mimeType,
              fileTypeLabel: 'Audio',
              isAvailable: resolved.isAvailable,
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        pdf: (PdfBlockData pdfBlock) async {
          final resolved = await _resolveAttachment(
            attachmentId: pdfBlock.attachmentId,
            caption: pdfBlock.caption,
            defaultTypeLabel: 'PDF Document',
          );
          nodes.add(
            DocumentNode.file(
              attachmentId: pdfBlock.attachmentId,
              caption: pdfBlock.caption,
              fileName: resolved.fileName,
              fileSize: resolved.fileSize,
              mimeType: resolved.mimeType,
              fileTypeLabel: 'PDF Document',
              isAvailable: resolved.isAvailable,
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        file: (FileBlockData fileBlock) async {
          final resolved = await _resolveAttachment(
            attachmentId: fileBlock.attachmentId,
            caption: fileBlock.caption,
            defaultTypeLabel: 'File Attachment',
          );
          nodes.add(
            DocumentNode.file(
              attachmentId: fileBlock.attachmentId,
              caption: fileBlock.caption,
              fileName: resolved.fileName,
              fileSize: resolved.fileSize,
              mimeType: resolved.mimeType,
              fileTypeLabel: 'File Attachment',
              isAvailable: resolved.isAvailable,
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        bookmark: (BookmarkBlockData bookmarkBlock) async {
          nodes.add(
            DocumentNode.paragraph(
              spans: [
                DocumentTextSpan(
                  text: bookmarkBlock.title ?? bookmarkBlock.url,
                  link: bookmarkBlock.url,
                  bold: true,
                ),
              ],
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        webLink: (WebLinkBlockData webLinkBlock) async {
          nodes.add(
            DocumentNode.paragraph(
              spans: [
                DocumentTextSpan(
                  text: webLinkBlock.url,
                  link: webLinkBlock.url,
                ),
              ],
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        reminder: (ReminderBlockData reminderBlock) async {
          nodes.add(
            DocumentNode.paragraph(
              spans: [
                DocumentTextSpan(
                  text: '⏰ ${reminderBlock.title} (${reminderBlock.dueAt})',
                ),
              ],
              depth: depth,
              parentKey: parentKey,
              isNestedUnderToggle: isNestedUnderToggle,
            ),
          );
        },
        unknown: (UnknownBlockData _) async {},
        orElse: () async {},
      );
    }

    final coverImageBytes = await _resolveCoverImageBytes(page.coverImage);
    final iconImageBytes = await _rasterizeIconToPng(page.icon);

    return ExportDocument(
      title: page.title,
      nodes: nodes,
      icon: page.icon,
      iconImageBytes: iconImageBytes,
      coverImageBytes: coverImageBytes,
      createdAt: page.createdAt,
      updatedAt: page.updatedAt,
    );
  }

  Future<Uint8List?> _resolveCoverImageBytes(String? coverImage) async {
    if (coverImage == null) return null;
    final trimmed = coverImage.trim();
    if (trimmed.isEmpty) return null;

    Uint8List? rawBytes;

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      try {
        final response = await http
            .get(Uri.parse(trimmed))
            .timeout(const Duration(seconds: 5));
        if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
          rawBytes = response.bodyBytes;
        }
      } catch (_) {}
    }

    if (rawBytes == null && !kIsWeb) {
      var localPath = trimmed;
      if (localPath.startsWith('file://')) {
        try {
          localPath = Uri.parse(localPath).toFilePath();
        } catch (_) {}
      }
      localPath = p.normalize(localPath);
      try {
        final file = io.File(localPath);
        if (await file.exists()) {
          rawBytes = await file.readAsBytes();
        }
      } catch (_) {}
    }

    if (rawBytes == null) {
      final resolved = await _resolveAttachment(
        attachmentId: trimmed,
        defaultTypeLabel: 'Cover',
      );
      if (resolved.isAvailable && resolved.localFilePath != null) {
        try {
          final file = io.File(resolved.localFilePath!);
          if (await file.exists()) {
            rawBytes = await file.readAsBytes();
          }
        } catch (_) {}
      }
    }

    if (rawBytes == null || rawBytes.isEmpty) return null;
    return _normalizePdfImageBytes(rawBytes);
  }

  Uint8List? _normalizePdfImageBytes(Uint8List rawBytes) {
    final isPng = rawBytes.length >= 4 &&
        rawBytes[0] == 0x89 &&
        rawBytes[1] == 0x50 &&
        rawBytes[2] == 0x4E &&
        rawBytes[3] == 0x47;
    final isJpeg =
        rawBytes.length >= 2 && rawBytes[0] == 0xFF && rawBytes[1] == 0xD8;
    if (isPng || isJpeg) {
      return rawBytes;
    }
    try {
      final decoded = img.decodeImage(rawBytes);
      if (decoded != null) {
        return Uint8List.fromList(img.encodePng(decoded));
      }
    } catch (_) {}
    return null;
  }

  Future<Uint8List?> _rasterizeIconToPng(String? icon) async {
    if (icon == null) return null;
    final trimmed = icon.trim();
    if (trimmed.isEmpty) return null;

    try {
      const double canvasSize = 96.0;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        const ui.Rect.fromLTWH(0, 0, canvasSize, canvasSize),
      );
      final builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(
          textAlign: ui.TextAlign.center,
          fontSize: 64,
        ),
      )
        ..pushStyle(
          ui.TextStyle(
            color: const ui.Color(0xFF000000),
            fontSize: 64,
            fontFamilyFallback: const [
              'Segoe UI Emoji',
              'Apple Color Emoji',
              'Noto Color Emoji',
            ],
          ),
        )
        ..addText(trimmed);
      final paragraph = builder.build()
        ..layout(const ui.ParagraphConstraints(width: canvasSize));
      final dy = ((canvasSize - paragraph.height) / 2).clamp(0.0, canvasSize);
      canvas.drawParagraph(paragraph, ui.Offset(0, dy));
      final picture = recorder.endRecording();
      final image = picture.toImageSync(canvasSize.toInt(), canvasSize.toInt());
      try {
        final byteData = await image
            .toByteData(format: ui.ImageByteFormat.png)
            .timeout(const Duration(seconds: 2));
        return byteData?.buffer.asUint8List();
      } finally {
        image.dispose();
        picture.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  Future<_ResolvedAttachment> _resolveAttachment({
    required String attachmentId,
    String? caption,
    required String defaultTypeLabel,
  }) async {
    final repo = _attachmentRepository;
    Attachment? attachment;
    if (repo != null) {
      try {
        attachment = await repo.getAttachment(attachmentId);
      } catch (_) {}
    }

    String? localFilePath;
    bool isAvailable = false;
    int? fileSize = attachment?.fileSize;
    String? mimeType = attachment?.mimeType;

    if (attachment != null && repo != null) {
      try {
        final resolvedPath = await repo.resolveAttachmentPath(attachment);
        if (resolvedPath.isNotEmpty) {
          final file = io.File(resolvedPath);
          if (await file.exists()) {
            isAvailable = true;
            localFilePath = resolvedPath;
            fileSize ??= await file.length();
          }
        }
      } catch (_) {}
    }

    // Direct filesystem path fallback
    if (!isAvailable) {
      try {
        final directFile = io.File(attachmentId);
        if (await directFile.exists()) {
          isAvailable = true;
          localFilePath = attachmentId;
          fileSize ??= await directFile.length();
        }
      } catch (_) {}
    }

    String? resolvedFileName;
    if (caption != null && caption.trim().isNotEmpty) {
      resolvedFileName = caption.trim();
    } else if (localFilePath != null) {
      resolvedFileName = p.basename(localFilePath);
    } else if (attachment?.localPath != null) {
      resolvedFileName = p.basename(attachment!.localPath!);
    }

    return _ResolvedAttachment(
      fileName: resolvedFileName,
      localFilePath: localFilePath,
      fileSize: fileSize,
      mimeType: mimeType,
      isAvailable: isAvailable,
    );
  }

  List<DocumentTextSpan> _mapSpans(List<TextSpanData> spans) {
    return spans
        .map(
          (s) => DocumentTextSpan(
            text: s.text,
            bold: s.bold,
            italic: s.italic,
            underline: s.underline,
            strikethrough: s.strikethrough,
            code: s.code,
            link: s.link,
            pageLink: s.pageLinkTitle,
          ),
        )
        .toList();
  }
}

class _ResolvedAttachment {
  final String? fileName;
  final String? localFilePath;
  final int? fileSize;
  final String? mimeType;
  final bool isAvailable;

  const _ResolvedAttachment({
    this.fileName,
    this.localFilePath,
    this.fileSize,
    this.mimeType,
    required this.isAvailable,
  });
}
