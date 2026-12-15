import 'package:ketion/core/utils/result.dart';

class SyncDownloadResult {
  final List<Map<String, dynamic>> changes;
  final String? nextCursor;
  final bool hasMore;

  SyncDownloadResult({
    required this.changes,
    this.nextCursor,
    this.hasMore = false,
  });
}

abstract class SyncProvider {
  /// The identifier of the provider, e.g. 'google_drive'
  String get providerId;

  /// Initialize the provider (e.g. create workspace, get folder IDs)
  Future<Result<void>> initialize(String accessToken);

  /// Upload an attachment to the remote storage
  Future<Result<String>> uploadAttachment(
    String localPath,
    String mimeType,
    String checksum, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  });

  /// Download an attachment from remote storage
  Future<Result<void>> downloadAttachment(
    String remoteFileId,
    String destinationPath, {
    int? expectedSize,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  });

  /// Delete an attachment from remote storage (idempotent if already removed).
  Future<Result<void>> deleteAttachment(String remoteFileId);

  /// Upload metadata/changes (in a batch)
  Future<Result<void>> uploadChanges(
    String batchId,
    Map<String, dynamic> payload,
  );

  /// Download unseen changes
  Future<Result<SyncDownloadResult>> downloadChanges(String? cursor);

  /// Get start page token for bootstrap
  Future<Result<String>> getStartPageToken();

  /// Download historical batches during bootstrap
  Future<Result<SyncDownloadResult>> downloadHistoricalBatches(String? cursor);

  /// Get available storage information if applicable
  Future<Result<Map<String, dynamic>>> getAvailableStorage();
}
