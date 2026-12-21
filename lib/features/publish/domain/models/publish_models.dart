class PublishConfig {
  static const String defaultServerUrl = 'https://ketion-pages.duckdns.org';
  static const int defaultDriveFallbackPercent = 85;
  static const int defaultDriveFallbackFileMb = 1024;

  final String serverUrl;
  final String apiKey;
  final int driveFallbackPercent;
  final int driveFallbackFileMb;
  final bool autoUpdate;

  const PublishConfig({
    this.serverUrl = defaultServerUrl,
    this.apiKey = '',
    this.driveFallbackPercent = defaultDriveFallbackPercent,
    this.driveFallbackFileMb = defaultDriveFallbackFileMb,
    this.autoUpdate = true,
  });

  String get normalizedServerUrl =>
      serverUrl.trim().replaceAll(RegExp(r'/+$'), '');

  int get driveFallbackFileBytes => driveFallbackFileMb * 1024 * 1024;

  bool get isConfigured =>
      normalizedServerUrl.isNotEmpty && apiKey.trim().isNotEmpty;

  PublishConfig copyWith({
    String? serverUrl,
    String? apiKey,
    int? driveFallbackPercent,
    int? driveFallbackFileMb,
    bool? autoUpdate,
  }) {
    return PublishConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      apiKey: apiKey ?? this.apiKey,
      driveFallbackPercent: driveFallbackPercent ?? this.driveFallbackPercent,
      driveFallbackFileMb: driveFallbackFileMb ?? this.driveFallbackFileMb,
      autoUpdate: autoUpdate ?? this.autoUpdate,
    );
  }
}

class PublishQuota {
  final int usedBytes;
  final int limitBytes;
  final double percentUsed;
  final int fileCount;
  final int pageCount;
  final bool driveProxyConfigured;

  const PublishQuota({
    required this.usedBytes,
    required this.limitBytes,
    required this.percentUsed,
    required this.fileCount,
    required this.pageCount,
    required this.driveProxyConfigured,
  });

  factory PublishQuota.fromJson(Map<String, dynamic> json) {
    return PublishQuota(
      usedBytes: (json['usedBytes'] as num?)?.toInt() ?? 0,
      limitBytes: (json['limitBytes'] as num?)?.toInt() ?? 0,
      percentUsed: (json['percentUsed'] as num?)?.toDouble() ?? 0.0,
      fileCount: (json['fileCount'] as num?)?.toInt() ?? 0,
      pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
      driveProxyConfigured: json['driveProxyConfigured'] as bool? ?? false,
    );
  }

  String formatUsed() => formatPublishBytes(usedBytes);
  String formatLimit() => formatPublishBytes(limitBytes);
}

class PublishedPageResult {
  final String slug;
  final String url;
  final DateTime publishedAt;
  final DateTime updatedAt;
  final List<String> removedDriveFileIds;

  const PublishedPageResult({
    required this.slug,
    required this.url,
    required this.publishedAt,
    required this.updatedAt,
    this.removedDriveFileIds = const [],
  });

  factory PublishedPageResult.fromJson(Map<String, dynamic> json) {
    final rawRemoved = json['removedDriveFileIds'];
    return PublishedPageResult(
      slug: json['slug'] as String,
      url: json['url'] as String,
      publishedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['publishedAt'] as num).toInt(),
        isUtc: true,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['updatedAt'] as num).toInt(),
        isUtc: true,
      ),
      removedDriveFileIds: rawRemoved is List
          ? rawRemoved.whereType<String>().toList()
          : const [],
    );
  }
}

class ExistingMediaMatch {
  final String mediaId;
  final String storageType;
  final int sizeBytes;
  final String? driveFileId;

  const ExistingMediaMatch({
    required this.mediaId,
    required this.storageType,
    required this.sizeBytes,
    this.driveFileId,
  });

  factory ExistingMediaMatch.fromJson(Map<String, dynamic> json) {
    return ExistingMediaMatch(
      mediaId: json['mediaId'] as String,
      storageType: json['storageType'] as String? ?? 'local',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      driveFileId: json['driveFileId'] as String?,
    );
  }
}

String formatPublishBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index++;
  }
  final decimals = value >= 100 || index == 0 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(decimals)} ${units[index]}';
}
