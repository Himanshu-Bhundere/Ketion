import 'dart:async';
import 'dart:io' as io;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/core/errors/failures.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/media/domain/entities/attachment.dart';
import 'package:ketion/features/media/domain/entities/attachment_upload_status.dart';
import 'package:ketion/features/media/domain/repositories/attachment_repository.dart';
import 'package:ketion/features/media/data/services/attachment_storage_service.dart';
import 'package:ketion/features/media/data/services/attachment_sync_service_impl.dart';
import 'package:ketion/features/sync/domain/providers/sync_provider.dart';
import 'package:ketion/features/sync/domain/repositories/sync_engine_repository.dart';
import 'package:ketion/features/sync/domain/usecases/sync_now_usecase.dart';

class _FakeAttachmentRepository implements AttachmentRepository {
  final Map<String, Attachment> attachments = {};
  final List<String> statusUpdates = [];

  @override
  Future<String> resolveAttachmentPath(Attachment attachment) async =>
      '/mock/path/${attachment.id}';

  @override
  Future<void> updateAttachmentSyncStatus(
    String id,
    String uploadStatus, {
    String? driveFileId,
    String? localPath,
  }) async {
    statusUpdates.add('$id:$uploadStatus');
    final current = attachments[id];
    if (current != null) {
      attachments[id] = current.copyWith(
        uploadStatus: AttachmentUploadStatus.fromString(uploadStatus),
        driveFileId: driveFileId ?? current.driveFileId,
        localPath: localPath ?? current.localPath,
      );
    }
  }

  @override
  Future<void> reconcileDeletedBlockAttachments() async {}

  @override
  Future<List<Attachment>> getPendingRemoteDeletions() async {
    final activeDriveIds = attachments.values
        .where((a) => !a.deleted && a.driveFileId != null)
        .map((a) => a.driveFileId!)
        .toSet();
    return attachments.values
        .where(
          (a) =>
              a.deleted &&
              a.driveFileId != null &&
              !activeDriveIds.contains(a.driveFileId),
        )
        .toList();
  }

  @override
  Future<void> clearDriveFileId(String id) async {
    final current = attachments[id];
    if (current != null) {
      attachments[id] = current.copyWith(driveFileId: null);
    }
  }

  @override
  Future<List<Attachment>> getPendingUploads() async {
    return attachments.values
        .where(
          (a) =>
              !a.deleted &&
              (a.uploadStatus == AttachmentUploadStatus.pending ||
                  a.uploadStatus == AttachmentUploadStatus.failed ||
                  a.uploadStatus == AttachmentUploadStatus.uploading),
        )
        .toList();
  }

  @override
  Future<List<Attachment>> getPendingDownloads() async {
    return attachments.values
        .where(
          (a) => !a.deleted && a.driveFileId != null && a.localPath == null,
        )
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSyncProvider implements SyncProvider {
  double? emittedProgress;
  bool shouldFail = false;
  Completer<void>? uploadSignal;

  @override
  String get providerId => 'fake_sync';

  @override
  Future<Result<String>> uploadAttachment(
    String localPath,
    String mimeType,
    String checksum, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    onProgress?.call(0.0);
    onProgress?.call(0.5);
    onProgress?.call(1.0);

    if (uploadSignal != null) {
      await uploadSignal!.future;
    }

    if (isCancelled?.call() == true) {
      return const Error(SyncFailure('Upload cancelled by user'));
    }

    if (shouldFail) {
      return const Error(SyncFailure('Simulated upload failure'));
    }

    return const Success('drive-file-id-123');
  }

  final List<String> deletedRemoteFileIds = [];
  bool shouldFailDownload = false;

  @override
  Future<Result<void>> downloadAttachment(
    String remoteFileId,
    String destinationPath, {
    int? expectedSize,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    onProgress?.call(0.0);
    onProgress?.call(0.5);
    if (isCancelled?.call() == true) {
      return const Error(
        SyncFailure('Download cancelled by user', isCancelled: true),
      );
    }
    if (shouldFailDownload) {
      return const Error(SyncFailure('Simulated download failure'));
    }
    final file = io.File(destinationPath);
    await file.writeAsBytes(const [1, 2, 3, 4]);
    onProgress?.call(1.0);
    return const Success(null);
  }

  @override
  Future<Result<void>> deleteAttachment(String remoteFileId) async {
    deletedRemoteFileIds.add(remoteFileId);
    return const Success(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSyncEngineRepository implements SyncEngineRepository {
  @override
  Future<Result<void>> syncNow() async => const Success(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeStorageService extends Fake implements AttachmentStorageService {
  @override
  Future<StorageAttachmentResult> saveAttachment(
    PlatformFile sourceFile, {
    bool generateThumbnail = false,
    bool compressImage = true,
    void Function(double progress, String stage)? onProgress,
  }) async {
    onProgress?.call(0.5, 'Saving');
    onProgress?.call(1.0, 'Saved');
    return const StorageAttachmentResult(
      relativePath: 'ab/downloaded.mp4',
      hash: 'sha256-hash',
    );
  }
}

void main() {
  group('Attachment Upload Progress & Recovery Tests', () {
    late _FakeAttachmentRepository repository;
    late _FakeSyncProvider syncProvider;
    late _FakeStorageService storageService;
    late Attachment testAttachment;

    setUp(() {
      repository = _FakeAttachmentRepository();
      syncProvider = _FakeSyncProvider();
      storageService = _FakeStorageService();

      testAttachment = Attachment(
        id: 'att-1',
        blockId: 'block-1',
        localPath: 'Attachments/12/file.png',
        mimeType: 'image/png',
        checksumSha256: 'sha256-hash',
        fileSize: 1024,
        uploadStatus: AttachmentUploadStatus.pending,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        version: 1,
        deleted: false,
        isPinnedOffline: false,
      );
      repository.attachments[testAttachment.id] = testAttachment;
    });

    test('Upload emits initial 0%, live progress updates, and clears progress to null on completion', () async {
      final progressUpdates = <double?>[];
      final statusUpdates = <String>[];

      final service = AttachmentSyncServiceImpl(
        repository,
        syncProvider,
        storageService,
        onProgressChanged: (id, progress) {
          progressUpdates.add(progress);
        },
        onStatusChanged: (id) {
          statusUpdates.add(id);
        },
      );

      await service.uploadAttachment(testAttachment);

      // Verify sequence of progress: 0.0 (initial), 0.0, 0.5, 1.0 (from sync provider), null (cleanup in finally)
      expect(progressUpdates, contains(0.0));
      expect(progressUpdates, contains(0.5));
      expect(progressUpdates, contains(1.0));
      expect(progressUpdates.last, isNull);

      // Verify database status transitions: uploading -> uploaded
      expect(repository.statusUpdates, contains('att-1:${AttachmentUploadStatus.uploading.value}'));
      expect(repository.statusUpdates, contains('att-1:${AttachmentUploadStatus.uploaded.value}'));
    });

    test('Failed upload marks attachment status as failed and resets progress to null', () async {
      syncProvider.shouldFail = true;
      final progressUpdates = <double?>[];

      final service = AttachmentSyncServiceImpl(
        repository,
        syncProvider,
        storageService,
        onProgressChanged: (id, progress) {
          progressUpdates.add(progress);
        },
      );

      await service.uploadAttachment(testAttachment);

      expect(repository.statusUpdates, contains('att-1:${AttachmentUploadStatus.uploading.value}'));
      expect(repository.statusUpdates, contains('att-1:${AttachmentUploadStatus.failed.value}'));
      expect(progressUpdates.last, isNull);
    });

    test('Cancelled upload marks attachment status as cancelled', () async {
      final uploadSignal = Completer<void>();
      syncProvider.uploadSignal = uploadSignal;

      final service = AttachmentSyncServiceImpl(
        repository,
        syncProvider,
        storageService,
      );

      final uploadFuture = service.uploadAttachment(testAttachment);
      await service.cancelSync(testAttachment.id);
      uploadSignal.complete();
      await uploadFuture;

      expect(repository.statusUpdates, contains('att-1:${AttachmentUploadStatus.cancelled.value}'));
    });

    test('getPendingUploads includes uploading status to recover interrupted uploads', () async {
      repository.attachments['att-interrupted'] = testAttachment.copyWith(
        id: 'att-interrupted',
        uploadStatus: AttachmentUploadStatus.uploading,
      );

      final pending = await repository.getPendingUploads();
      final ids = pending.map((a) => a.id).toList();
      expect(ids, contains('att-interrupted'));
    });

    test('syncPendingAttachments deletes remote Drive files for soft-deleted attachments and clears driveFileId', () async {
      repository.attachments.clear();
      repository.attachments['att-deleted'] = testAttachment.copyWith(
        id: 'att-deleted',
        deleted: true,
        driveFileId: 'drive-to-delete-1',
        uploadStatus: AttachmentUploadStatus.uploaded,
      );

      final service = AttachmentSyncServiceImpl(
        repository,
        syncProvider,
        storageService,
      );

      await service.syncPendingAttachments();

      expect(syncProvider.deletedRemoteFileIds, ['drive-to-delete-1']);
      expect(repository.attachments['att-deleted']?.driveFileId, isNull);
    });

    test('downloadAttachment emits progress updates and succeeds when file is saved locally', () async {
      final downloadProgress = <double?>[];
      final remoteVideo = testAttachment.copyWith(
        id: 'att-dl-ok',
        localPath: null,
        driveFileId: 'drive-vid-1',
        mimeType: 'video/mp4',
        checksumSha256: 'sha256-hash',
        uploadStatus: AttachmentUploadStatus.uploaded,
      );
      repository.attachments[remoteVideo.id] = remoteVideo;

      final service = AttachmentSyncServiceImpl(
        repository,
        syncProvider,
        storageService,
        onDownloadProgressChanged: (id, progress) {
          downloadProgress.add(progress);
        },
      );

      await service.downloadAttachment(remoteVideo);

      expect(service.lastFailedDownloads, 0);
      expect(downloadProgress.first, 0.0);
      expect(downloadProgress.any((p) => p != null && p > 0.0 && p < 1.0), isTrue);
      expect(downloadProgress, contains(1.0));
      expect(downloadProgress.last, isNull);
      expect(repository.attachments['att-dl-ok']?.localPath, 'ab/downloaded.mp4');
    });

    test('SyncNowUseCase returns Error instead of Success when an attachment download fails', () async {
      syncProvider.shouldFailDownload = true;
      repository.attachments.clear();
      repository.attachments['att-dl-fail'] = testAttachment.copyWith(
        id: 'att-dl-fail',
        localPath: null,
        driveFileId: 'drive-vid-fail',
        mimeType: 'video/mp4',
        uploadStatus: AttachmentUploadStatus.uploaded,
      );

      final service = AttachmentSyncServiceImpl(
        repository,
        syncProvider,
        storageService,
      );
      final useCase = SyncNowUseCase(_FakeSyncEngineRepository(), service);

      final res = await useCase();

      expect(res.isError, isTrue);
      expect(service.lastFailedDownloads, 1);
      expect(
        repository.attachments['att-dl-fail']?.uploadStatus,
        AttachmentUploadStatus.failed,
      );
    });
  });
}
