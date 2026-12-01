import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'dart:io' as io;

/// Service responsible for calculating checksums of files for deduplication.
class ChecksumService {
  /// Calculates the SHA-256 checksum of a file's contents.
  Future<String> calculateSha256(PlatformFile file) async {
    if (kIsWeb) {
      if (file.bytes == null) {
        throw UnsupportedError('File bytes are not available on web');
      }
      final digest = sha256.convert(file.bytes!);
      return digest.toString();
    }
    if (file.path == null) {
      if (file.bytes != null) {
        return calculateSha256FromBytes(file.bytes!);
      }
      throw ArgumentError('File path and bytes are both null');
    }
    final digest = await sha256.bind(io.File(file.path!).openRead()).first;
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
