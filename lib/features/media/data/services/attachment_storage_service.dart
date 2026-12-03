import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as image_lib;

import 'checksum_service.dart';

class StorageAttachmentResult {
  final String relativePath;
  final String? thumbnailRelativePath;
  final String hash;
  final int? originalFileSize;
  final int? compressedFileSize;

  const StorageAttachmentResult({
    required this.relativePath,
    this.thumbnailRelativePath,
    required this.hash,
    this.originalFileSize,
    this.compressedFileSize,
  });

  String get $1 => relativePath;
  String? get $2 => thumbnailRelativePath;
  String get $3 => hash;
  int? get $4 => originalFileSize;
  int? get $5 => compressedFileSize;
}

/// Service responsible for managing attachment files on the local filesystem.
///
/// Uses content-addressable storage (SHA-256) for deduplication.
class AttachmentStorageService {
  static const int maxInMemoryImageDecodeBytes = 25 * 1024 * 1024;
  final ChecksumService _checksumService;

  AttachmentStorageService(this._checksumService);

  String _resolveExtension(PlatformFile sourceFile) {
    final rawExt = sourceFile.extension?.trim();
    if (rawExt != null && rawExt.isNotEmpty) {
      return rawExt.toLowerCase();
    }
    if (sourceFile.path != null && sourceFile.path!.isNotEmpty) {
      final pathExt = p.extension(sourceFile.path!);
      if (pathExt.startsWith('.') && pathExt.length > 1) {
        return pathExt.substring(1).toLowerCase();
      }
    }
    return '';
  }

  Future<io.Directory> get _attachmentsDir async {
    final dir = await getApplicationSupportDirectory();
    final mediaDir = io.Directory(p.join(dir.path, 'Attachments'));
    if (!await mediaDir.exists()) {
      await mediaDir.create(recursive: true);
    }
    return mediaDir;
  }

  /// Saves a file to the managed attachments directory using its SHA-256 hash.
  ///
  /// The path format is `Attachments/<first_two_chars>/<hash>.<ext>`.
  /// Returns a [StorageAttachmentResult] with relative paths, hash, and optional compression metrics.
  Future<StorageAttachmentResult> saveAttachment(
    PlatformFile sourceFile, {
    bool generateThumbnail = false,
    bool compressImage = true,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError(
        'Local attachment storage is not supported on the web',
      );
    }

    final mediaDir = await _attachmentsDir;
    int originalSize = sourceFile.size;
    int? compressedSize;
    final ext = _resolveExtension(sourceFile);
    final isImage = ['jpg', 'jpeg', 'png', 'webp'].contains(ext);

    Uint8List? fileBytes = sourceFile.bytes;
    if (fileBytes != null && originalSize <= 0) {
      originalSize = fileBytes.length;
    }
    if (fileBytes == null) {
      if (sourceFile.path == null) {
        throw StateError('Cannot save attachment: neither path nor bytes available.');
      }
      final srcFile = io.File(sourceFile.path!);
      if (!await srcFile.exists()) {
        throw StateError('Source attachment file does not exist: ${sourceFile.path}');
      }
      if (originalSize <= 0) {
        originalSize = await srcFile.length();
      }
      // Decode/buffer bytes only when image resizing or thumbnailing requires them
      // and the file fits safely within mobile memory bounds.
      if (isImage &&
          (compressImage || generateThumbnail) &&
          originalSize <= maxInMemoryImageDecodeBytes) {
        fileBytes = await srcFile.readAsBytes();
      }
    }

    // Optional image resizing and JPEG compression if image exceeds standard bounds
    if (compressImage &&
        isImage &&
        fileBytes != null &&
        fileBytes.length <= maxInMemoryImageDecodeBytes) {
      try {
        final image_lib.Image? decoded = image_lib.decodeImage(fileBytes);
        if (decoded != null) {
          image_lib.Image resized = decoded;
          if (decoded.width > 1920 || decoded.height > 1920) {
            if (decoded.width >= decoded.height) {
              resized = image_lib.copyResize(decoded, width: 1920);
            } else {
              resized = image_lib.copyResize(decoded, height: 1920);
            }
          }
          final compressed = image_lib.encodeJpg(resized, quality: 85);
          if (compressed.length < originalSize) {
            compressedSize = compressed.length;
            fileBytes = Uint8List.fromList(compressed);
          }
        }
      } catch (e) {
        debugPrint('Image compression fallback: $e');
      }
    }

    final hash = fileBytes != null
        ? _checksumService.calculateSha256FromBytes(fileBytes)
        : await _checksumService.calculateSha256(sourceFile);

    final prefix = hash.substring(0, 2);
    final extension = ext.isNotEmpty ? '.$ext' : '';

    // e.g., Attachments/ab
    final prefixDir = io.Directory(p.join(mediaDir.path, prefix));
    if (!await prefixDir.exists()) {
      await prefixDir.create(recursive: true);
    }

    final fileName = '$hash$extension';
    final relativePath = p.join(prefix, fileName).replaceAll('\\', '/');
    final destinationPath = p.join(mediaDir.path, prefix, fileName);

    final destinationFile = io.File(destinationPath);

    if (!await destinationFile.exists()) {
      if (fileBytes != null) {
        await destinationFile.writeAsBytes(fileBytes);
      } else if (sourceFile.path != null) {
        await io.File(sourceFile.path!).copy(destinationPath);
      } else {
        throw Exception('Cannot save file: neither path nor bytes available.');
      }
    }

    String? thumbnailRelativePath;
    if (generateThumbnail && isImage && originalSize <= maxInMemoryImageDecodeBytes) {
      final thumbFileName = '${hash}_thumb.jpg';
      thumbnailRelativePath =
          p.join(prefix, thumbFileName).replaceAll('\\', '/');
      final thumbDestPath = p.join(mediaDir.path, prefix, thumbFileName);
      final thumbFile = io.File(thumbDestPath);

      if (!await thumbFile.exists()) {
        try {
          final bytes = fileBytes ??
              (sourceFile.bytes ?? await io.File(sourceFile.path!).readAsBytes());
          final image_lib.Image? image = image_lib.decodeImage(bytes);
          if (image != null) {
            final thumbnail = image_lib.copyResize(image, width: 256);
            await thumbFile
                .writeAsBytes(image_lib.encodeJpg(thumbnail, quality: 70));
          } else {
            thumbnailRelativePath = null;
          }
        } catch (e) {
          thumbnailRelativePath = null;
        }
      }
    }

    return StorageAttachmentResult(
      relativePath: relativePath,
      thumbnailRelativePath: thumbnailRelativePath,
      hash: hash,
      originalFileSize: originalSize,
      compressedFileSize: compressedSize,
    );
  }

  /// Retrieves a file from the managed directory given its relative path.
  Future<io.File?> getFile(String relativePath) async {
    if (kIsWeb) return null;
    final mediaDir = await _attachmentsDir;
    final path = p.join(mediaDir.path, relativePath);
    final file = io.File(path);

    if (await file.exists()) {
      return file;
    }
    return null;
  }

  /// Deletes a file from the managed directory.
  Future<void> deleteFile(String relativePath) async {
    if (kIsWeb) return;
    final mediaDir = await _attachmentsDir;
    final path = p.join(mediaDir.path, relativePath);
    final file = io.File(path);

    if (await file.exists()) {
      await file.delete();
    }
  }

  /// Resolves an absolute path from a relative path for UI consumption.
  Future<String> resolvePath(String relativePath) async {
    if (kIsWeb) return relativePath;
    final mediaDir = await _attachmentsDir;
    return p.normalize(p.join(mediaDir.path, relativePath));
  }

  /// Performs garbage collection by deleting physical files that are not in the [validRelativePaths] set.
  Future<void> garbageCollect(Set<String> validRelativePaths) async {
    if (kIsWeb) return;
    final mediaDir = await _attachmentsDir;
    if (!await mediaDir.exists()) return;

    final entities = mediaDir.listSync(recursive: true);
    for (final entity in entities) {
      if (entity is io.File) {
        final relativePath = p.relative(entity.path, from: mediaDir.path);
        // Normalize path separators to forward slash for comparison
        final normalizedPath = relativePath.replaceAll('\\', '/');

        if (!validRelativePaths.contains(normalizedPath)) {
          try {
            await entity.delete();
          } catch (e) {
            // Ignore deletion errors (e.g. file locked)
          }
        }
      }
    }
  }
}

final attachmentStorageServiceProvider =
    Provider<AttachmentStorageService>((ref) {
  final checksumService = ref.watch(checksumServiceProvider);
  return AttachmentStorageService(checksumService);
});
