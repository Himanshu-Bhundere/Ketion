import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'dart:io' as io;

/// Service responsible for calculating checksums of files for deduplication.
class ChecksumService {
  /// Calculates the SHA-256 checksum of a file's contents.
  Future<String> calculateSha256(
    PlatformFile file, {
    void Function(double progress)? onProgress,
  }) async {
    if (kIsWeb) {
      if (file.bytes == null) {
        throw UnsupportedError('File bytes are not available on web');
      }
      final digest = sha256.convert(file.bytes!);
      onProgress?.call(1.0);
      return digest.toString();
    }
    if (file.path == null) {
      if (file.bytes != null) {
        final hash = calculateSha256FromBytes(file.bytes!);
        onProgress?.call(1.0);
        return hash;
      }
      throw ArgumentError('File path and bytes are both null');
    }
    final ioFile = io.File(file.path!);
    final totalLength = await ioFile.length();
    if (onProgress == null || totalLength <= 0) {
      final digest = await sha256.bind(ioFile.openRead()).first;
      onProgress?.call(1.0);
      return digest.toString();
    }

    var bytesRead = 0;
    var lastReported = -1.0;
    final progressStream = ioFile.openRead().map((chunk) {
      bytesRead += chunk.length;
      final progress = (bytesRead / totalLength).clamp(0.0, 1.0);
      if (progress - lastReported >= 0.02 || progress == 1.0) {
        lastReported = progress;
        onProgress(progress);
      }
      return chunk;
    });
    final digest = await sha256.bind(progressStream).first;
    return digest.toString();
  }

  /// Calculates the SHA-256 checksum directly from raw byte list.
  String calculateSha256FromBytes(List<int> bytes) {
    final digest = sha256.convert(bytes);
    return digest.toString();
  }
}

final checksumServiceProvider = Provider<ChecksumService>((ref) {
  return ChecksumService();
});
