import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/entities/attachment.dart';
import '../../data/repositories/attachment_repository_impl.dart';

final attachmentProvider =
    FutureProvider.family<Attachment?, String>((ref, id) async {
  final repository = ref.watch(attachmentRepositoryProvider);
  return repository.getAttachment(id);
});

final attachmentPathProvider =
    FutureProvider.family<String?, Attachment>((ref, attachment) async {
  final repository = ref.watch(attachmentRepositoryProvider);
  return repository.resolveAttachmentPath(attachment);
});

/// Tracks real-time upload progress (0.0 to 1.0) for active attachments.
final attachmentUploadProgressProvider =
    StateProvider.family<double?, String>((ref, id) => null);

/// Tracks real-time download progress (0.0 to 1.0) for active attachments.
final attachmentDownloadProgressProvider =
    StateProvider.family<double?, String>((ref, id) => null);

class ActiveAttachmentUpload {
  final String id;
  final String label;
  final double progress;
  final bool isDownload;

  const ActiveAttachmentUpload({
    required this.id,
    required this.label,
    required this.progress,
    this.isDownload = false,
  });

  int get percentage => (progress.clamp(0.0, 1.0) * 100).round();
}

/// Tracks active attachment transfers (uploads and downloads) globally so a
/// progress banner stays visible regardless of which screen is open.
final activeAttachmentUploadsProvider =
    StateProvider<Map<String, ActiveAttachmentUpload>>((ref) => const {});
