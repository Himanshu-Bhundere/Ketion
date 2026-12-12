import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as image_lib;

import 'checksum_service.dart';

class _ImageCompressionResult {
  final Uint8List? bytes;
  final String? mimeType;
  final String? extension;

  const _ImageCompressionResult({
    this.bytes,
    this.mimeType,
    this.extension,
  });
}

_ImageCompressionResult _compressImageInIsolate(Uint8List inputBytes) {
  final image_lib.Image? decoded = image_lib.decodeImage(inputBytes);
  if (decoded == null) {
    return const _ImageCompressionResult();
  }
  // Preserve alpha channel (e.g. transparent PNG/WebP) instead of turning it black in JPEG.
  if (decoded.hasAlpha) {
    return const _ImageCompressionResult();
  }
  final oriented = image_lib.bakeOrientation(decoded);
  image_lib.Image resized = oriented;
  if (oriented.width > 1920 || oriented.height > 1920) {
    if (oriented.width >= oriented.height) {
      resized = image_lib.copyResize(oriented, width: 1920);
    } else {
      resized = image_lib.copyResize(oriented, height: 1920);
    }
  }
  final compressed = image_lib.encodeJpg(resized, quality: 80);
  if (compressed.length < inputBytes.length) {
    return _ImageCompressionResult(
      bytes: Uint8List.fromList(compressed),
      mimeType: 'image/jpeg',
      extension: 'jpg',
    );
  }
  return const _ImageCompressionResult();
}

class StorageAttachmentResult {
  final String relativePath;
  final String? thumbnailRelativePath;
  final String hash;
  final int? originalFileSize;
  final int? compressedFileSize;
  final String? mimeType;

  const StorageAttachmentResult({
    required this.relativePath,
    this.thumbnailRelativePath,
    required this.hash,
    this.originalFileSize,
    this.compressedFileSize,
    this.mimeType,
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
    if (sourceFile.name.isNotEmpty) {
      final nameExt = p.extension(sourceFile.name);
      if (nameExt.startsWith('.') && nameExt.length > 1) {
        return nameExt.substring(1).toLowerCase();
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

  Future<void> _copyFileWithProgress(
    io.File source,
    io.File destination,
    int totalBytes, {
    void Function(double progress)? onProgress,
  }) async {
    if (onProgress == null || totalBytes <= 0) {
      await source.copy(destination.path);
      onProgress?.call(1.0);
      return;
    }

    final sink = destination.openWrite();
    var bytesWritten = 0;
    var lastReported = -1.0;
    try {
      await for (final chunk in source.openRead()) {
        sink.add(chunk);
        bytesWritten += chunk.length;
        final progress = (bytesWritten / totalBytes).clamp(0.0, 1.0);
        if (progress - lastReported >= 0.02 || progress == 1.0) {
          lastReported = progress;
          onProgress(progress);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  /// Saves a file to the managed attachments directory using its SHA-256 hash.
  ///
  /// The path format is `Attachments/<first_two_chars>/<hash>.<ext>`.
  /// Returns a [StorageAttachmentResult] with relative paths, hash, and optional compression metrics.
  Future<StorageAttachmentResult> saveAttachment(
    PlatformFile sourceFile, {
    bool generateThumbnail = false,
    bool compressImage = true,
    void Function(double progress, String stage)? onProgress,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError(
        'Local attachment storage is not supported on the web',
      );
    }

    onProgress?.call(0.05, 'Preparing file...');
    final mediaDir = await _attachmentsDir;
    int originalSize = sourceFile.size;
    int? compressedSize;
    var effectiveExt = _resolveExtension(sourceFile);
    String? effectiveMimeType;
    final isImage = ['jpg', 'jpeg', 'png', 'webp'].contains(effectiveExt);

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
        onProgress?.call(0.15, 'Reading image...');
        fileBytes = await srcFile.readAsBytes();
      }
    }

    // Optional image resizing and JPEG compression in a background isolate so UI progress stays smooth.
    if (compressImage &&
        isImage &&
        fileBytes != null &&
        fileBytes.length <= maxInMemoryImageDecodeBytes) {
      onProgress?.call(0.30, 'Optimizing image...');
      try {
        final compressionResult = await compute(
          _compressImageInIsolate,
          fileBytes,
        );
        if (compressionResult.bytes != null &&
            compressionResult.bytes!.length < originalSize) {
          compressedSize = compressionResult.bytes!.length;
          fileBytes = compressionResult.bytes;
          effectiveMimeType = compressionResult.mimeType;
          if (compressionResult.extension != null &&
              compressionResult.extension!.isNotEmpty) {
            effectiveExt = compressionResult.extension!;
          }
        }
      } catch (e) {
        debugPrint('Image compression fallback: $e');
      }
    }

    onProgress?.call(0.55, 'Computing checksum...');
    final hash = fileBytes != null
        ? _checksumService.calculateSha256FromBytes(fileBytes)
        : await _checksumService.calculateSha256(
            sourceFile,
            onProgress: (p) => onProgress?.call(
              0.55 + (0.25 * p),
              'Computing checksum...',
            ),
          );

    final prefix = hash.substring(0, 2);
    final extension = effectiveExt.isNotEmpty ? '.$effectiveExt' : '';

    // e.g., Attachments/ab
    final prefixDir = io.Directory(p.join(mediaDir.path, prefix));
    if (!await prefixDir.exists()) {
      await prefixDir.create(recursive: true);
    }

    final fileName = '$hash$extension';
    final relativePath = p.join(prefix, fileName).replaceAll('\\', '/');
    final destinationPath = p.join(mediaDir.path, prefix, fileName);

    final destinationFile = io.File(destinationPath);

    onProgress?.call(0.82, 'Saving to local storage...');
    if (!await destinationFile.exists()) {
      if (fileBytes != null) {
        await destinationFile.writeAsBytes(fileBytes);
      } else if (sourceFile.path != null) {
        await _copyFileWithProgress(
          io.File(sourceFile.path!),
          destinationFile,
          originalSize,
          onProgress: (p) => onProgress?.call(
            0.82 + (0.16 * p),
            'Saving to local storage...',
          ),
        );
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

    onProgress?.call(1.0, 'Saved');

    return StorageAttachmentResult(
      relativePath: relativePath,
      thumbnailRelativePath: thumbnailRelativePath,
      hash: hash,
      originalFileSize: originalSize,
      compressedFileSize: compressedSize,
      mimeType: effectiveMimeType,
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

  /// Deletes a file from the managed directory, retrying briefly on transient
  /// Windows file locks (e.g. while video_player_win finishes disposing).
  Future<void> deleteFile(String relativePath) async {
    if (kIsWeb) return;
    final mediaDir = await _attachmentsDir;
    final path = p.join(mediaDir.path, relativePath);
    final file = io.File(path);

    const retryDelays = [
      Duration(milliseconds: 150),
      Duration(milliseconds: 300),
      Duration(milliseconds: 600),
    ];

    for (var attempt = 0; attempt <= retryDelays.length; attempt++) {
      if (!await file.exists()) {
        break;
      }
      try {
        await file.delete();
        break;
      } on io.FileSystemException catch (e) {
        if (attempt == retryDelays.length) {
          debugPrint('Deferred attachment delete ($relativePath): $e');
          return;
        }
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }

    await _removeEmptyParentDirectory(file.parent, mediaDir);
  }

  Future<void> _removeEmptyParentDirectory(
    io.Directory dir,
    io.Directory rootDir,
  ) async {
    try {
      final normalizedDir = p.canonicalize(dir.path);
      final normalizedRoot = p.canonicalize(rootDir.path);
      if (normalizedDir == normalizedRoot ||
          !p.isWithin(normalizedRoot, normalizedDir)) {
        return;
      }
      if (await dir.exists() && await dir.list().isEmpty) {
        await dir.delete();
      }
    } catch (_) {
      // Ignore cleanup errors for directories.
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

    // Remove any now-empty hash prefix subdirectories.
    final remainingDirs = mediaDir
        .listSync(recursive: true)
        .whereType<io.Directory>()
        .toList()
      ..sort((a, b) => b.path.length.compareTo(a.path.length));
    for (final dir in remainingDirs) {
      await _removeEmptyParentDirectory(dir, mediaDir);
    }
  }
}

final attachmentStorageServiceProvider =
    Provider<AttachmentStorageService>((ref) {
  final checksumService = ref.watch(checksumServiceProvider);
  return AttachmentStorageService(checksumService);
});
