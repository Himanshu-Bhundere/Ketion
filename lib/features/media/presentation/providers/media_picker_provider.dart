import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../../core/utils/mime_type_utils.dart';
import '../../domain/entities/attachment.dart';
import '../../domain/repositories/attachment_repository.dart';
import '../../data/repositories/attachment_repository_impl.dart';

final mediaPickerProvider = Provider<MediaPickerService>((ref) {
  final repository = ref.watch(attachmentRepositoryProvider);
  return MediaPickerService(repository);
});

class MediaPickerService {
  final AttachmentRepository _repository;
  final ImagePicker _imagePicker = ImagePicker();

  MediaPickerService(this._repository);

  Future<Attachment?> pickImage({
    required String pageId,
    required String blockId,
    Future<bool> Function(int sizeInBytes)? onCheckSize,
    void Function(double progress, String stage)? onProgress,
    Future<T> Function<T>(
      String title,
      Future<T> Function(void Function(double progress, String stage) report)
          task,
    )? runWithProgress,
  }) async {
    final xFile = await _imagePicker.pickImage(source: ImageSource.gallery);
    if (xFile == null) return null;

    final size = await xFile.length();

    if (onCheckSize != null) {
      final shouldProceed = await onCheckSize(size);
      if (!shouldProceed) return null;
    }

    try {
      final platformFile = PlatformFile(
        name: xFile.name,
        size: size,
        path: xFile.path,
        bytes: kIsWeb ? await xFile.readAsBytes() : null,
      );

      final mimeType = MimeTypeUtils.resolve(
        filename: xFile.name,
      );

      if (runWithProgress != null) {
        return await runWithProgress(
          'Saving image...',
          (report) => _repository.saveAttachment(
            pageId: pageId,
            blockId: blockId,
            sourceFile: platformFile,
            mimeType: mimeType,
            onProgress: report,
          ),
        );
      }

      final attachment = await _repository.saveAttachment(
        pageId: pageId,
        blockId: blockId,
        sourceFile: platformFile,
        mimeType: mimeType,
        onProgress: onProgress,
      );
      return attachment;
    } catch (e) {
      return null;
    }
  }

  Future<Attachment?> importExternalFile({
    required String pageId,
    required String blockId,
    required PlatformFile file,
    String? mimeType,
    void Function(double progress, String stage)? onProgress,
  }) async {
    try {
      final resolvedMimeType = MimeTypeUtils.resolve(
        mimeType: mimeType,
        filename: file.name,
        extension: file.extension,
      );

      final attachment = await _repository.saveAttachment(
        pageId: pageId,
        blockId: blockId,
        sourceFile: file,
        mimeType: resolvedMimeType,
        onProgress: onProgress,
      );
      return attachment;
    } catch (e) {
      debugPrint('[MediaPickerService] importExternalFile error: $e');
      return null;
    }
  }

  Future<Attachment?> pickFile({
    required String pageId,
    required String blockId,
    Future<bool> Function(int sizeInBytes)? onCheckSize,
    void Function(double progress, String stage)? onProgress,
    Future<T> Function<T>(
      String title,
      Future<T> Function(void Function(double progress, String stage) report)
          task,
    )? runWithProgress,
  }) async {
    final result = await FilePicker.platform.pickFiles(withData: kIsWeb);
    if (result == null || result.files.isEmpty) return null;

    final platformFile = result.files.single;
    final size = platformFile.size;

    if (onCheckSize != null) {
      final shouldProceed = await onCheckSize(size);
      if (!shouldProceed) return null;
    }

    try {
      final mimeType = MimeTypeUtils.resolve(
        filename: platformFile.name,
        extension: platformFile.extension,
      );

      if (runWithProgress != null) {
        final label = mimeType.startsWith('video/')
            ? 'Saving video...'
            : mimeType.startsWith('image/')
                ? 'Saving image...'
                : 'Saving file...';
        return await runWithProgress(
          label,
          (report) => _repository.saveAttachment(
            pageId: pageId,
            blockId: blockId,
            sourceFile: platformFile,
            mimeType: mimeType,
            onProgress: report,
          ),
        );
      }

      final attachment = await _repository.saveAttachment(
        pageId: pageId,
        blockId: blockId,
        sourceFile: platformFile,
        mimeType: mimeType,
        onProgress: onProgress,
      );
      return attachment;
    } catch (e) {
      return null;
    }
  }

  Future<Attachment?> pickCoverImage({
    required String pageId,
    int maxSizeInBytes = 50 * 1024 * 1024,
    void Function(double progress, String stage)? onProgress,
    Future<T> Function<T>(
      String title,
      Future<T> Function(void Function(double progress, String stage) report)
          task,
    )? runWithProgress,
  }) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
      withData: kIsWeb,
    );

    if (result == null || result.files.isEmpty) return null;

    final file = result.files.single;

    if (file.size == 0) {
      throw StateError('Cover image is empty.');
    }

    if (file.size > maxSizeInBytes) {
      final limitMB = maxSizeInBytes ~/ (1024 * 1024);
      throw StateError('Cover images must be $limitMB MB or smaller.');
    }

    final mimeType = MimeTypeUtils.resolve(
      filename: file.name,
      extension: file.extension,
    );
    final resolvedMime = mimeType == 'application/octet-stream'
        ? 'image/jpeg'
        : mimeType;

    if (runWithProgress != null) {
      return runWithProgress(
        'Saving cover image...',
        (report) => _repository.saveAttachment(
          pageId: pageId,
          blockId: 'page-cover:$pageId',
          sourceFile: file,
          mimeType: resolvedMime,
          onProgress: report,
        ),
      );
    }

    return _repository.saveAttachment(
      pageId: pageId,
      blockId: 'page-cover:$pageId',
      sourceFile: file,
      mimeType: resolvedMime,
      onProgress: onProgress,
    );
  }

  Future<Attachment?> getAttachment(String id) {
    return _repository.getAttachment(id);
  }

  Future<String?> resolveAttachmentPath(Attachment attachment) {
    return _repository.resolveAttachmentPath(attachment);
  }
}
