/// Helpers for inferring and normalizing MIME types from filenames and extensions.
class MimeTypeUtils {
  MimeTypeUtils._();

  static const Map<String, String> _extensionToMimeType = {
    // Images
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'gif': 'image/gif',
    'bmp': 'image/bmp',
    'svg': 'image/svg+xml',
    'heic': 'image/heic',
    'heif': 'image/heif',
    'avif': 'image/avif',
    'dng': 'image/x-adobe-dng',
    'tif': 'image/tiff',
    'tiff': 'image/tiff',
    'ico': 'image/x-icon',

    // Videos
    'mp4': 'video/mp4',
    'mov': 'video/quicktime',
    'm4v': 'video/x-m4v',
    'avi': 'video/x-msvideo',
    'mkv': 'video/x-matroska',
    'webm': 'video/webm',
    '3gp': 'video/3gpp',
    'wmv': 'video/x-ms-wmv',
    'flv': 'video/x-flv',
    'ts': 'video/mp2t',

    // Audio
    'mp3': 'audio/mpeg',
    'wav': 'audio/wav',
    'm4a': 'audio/mp4',
    'aac': 'audio/aac',
    'ogg': 'audio/ogg',
    'opus': 'audio/opus',
    'flac': 'audio/flac',
    'wma': 'audio/x-ms-wma',

    // Documents & text
    'pdf': 'application/pdf',
    'md': 'text/markdown',
    'markdown': 'text/markdown',
    'txt': 'text/plain',
    'log': 'text/plain',
    'csv': 'text/csv',
    'html': 'text/html',
    'htm': 'text/html',
    'rtf': 'application/rtf',
    'json': 'application/json',
    'xml': 'application/xml',
    'zip': 'application/zip',
    'doc': 'application/msword',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint',
    'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  };

  /// Infers a MIME type from a filename or extension, returning `null` if unknown.
  static String? inferFromFilename(String filenameOrExtension) {
    final trimmed = filenameOrExtension.trim();
    if (trimmed.isEmpty) return null;

    final dotIndex = trimmed.lastIndexOf('.');
    final ext = dotIndex != -1
        ? trimmed.substring(dotIndex + 1).toLowerCase()
        : trimmed.toLowerCase();

    return _extensionToMimeType[ext];
  }

  /// Resolves a usable MIME type using [mimeType] when specific, or [filename]
  /// / [extension] otherwise, falling back to `application/octet-stream`.
  static String resolve({
    String? mimeType,
    String? filename,
    String? extension,
  }) {
    final normalized = mimeType?.trim();
    if (normalized != null &&
        normalized.isNotEmpty &&
        normalized != 'application/octet-stream' &&
        normalized != '*/*') {
      return normalized;
    }

    if (extension != null && extension.isNotEmpty) {
      final inferred = inferFromFilename(extension);
      if (inferred != null) return inferred;
    }

    if (filename != null && filename.isNotEmpty) {
      final inferred = inferFromFilename(filename);
      if (inferred != null) return inferred;
    }

    return 'application/octet-stream';
  }

  /// Returns a canonical file extension (without leading dot) for a MIME type.
  static String? extensionFromMimeType(String? mimeType) {
    final normalized = mimeType?.split(';').first.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final entry in _extensionToMimeType.entries) {
      if (entry.value == normalized) {
        return entry.key;
      }
    }
    return null;
  }

  /// Ensures [filename] ends with an extension derived from [mimeType] if missing
  /// or generic (`.bin`, `.tmp`).
  static String ensureExtension(String filename, String? mimeType) {
    final trimmed = filename.trim();
    if (trimmed.isEmpty) {
      final ext = extensionFromMimeType(mimeType);
      return ext != null ? 'shared_file.$ext' : 'shared_file.bin';
    }
    final lastDot = trimmed.lastIndexOf('.');
    if (lastDot > 0 && lastDot < trimmed.length - 1) {
      final existingExt = trimmed.substring(lastDot + 1).toLowerCase();
      if (existingExt == 'bin' || existingExt == 'tmp') {
        final ext = extensionFromMimeType(mimeType);
        if (ext != null) {
          return '${trimmed.substring(0, lastDot)}.$ext';
        }
      }
      return trimmed;
    }
    final ext = extensionFromMimeType(mimeType);
    return ext != null ? '$trimmed.$ext' : trimmed;
  }
}
