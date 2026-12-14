import 'dart:async';
import 'package:flutter/material.dart';
import '../../domain/entities/attachment.dart';
import '../../domain/entities/attachment_upload_status.dart';

class MediaProgressState {
  final double? progress;
  final String message;

  const MediaProgressState({
    this.progress,
    required this.message,
  });

  int? get percentage {
    final p = progress;
    if (p == null) return null;
    return (p.clamp(0.0, 1.0) * 100).round();
  }
}

/// Shows a non-dismissible modal dialog displaying live progress while saving
/// media, exporting attachments, or creating/restoring local backups.
class MediaSaveProgressDialog {
  MediaSaveProgressDialog._();

  static Future<T> run<T>(
    BuildContext context, {
    required String title,
    String initialMessage = 'Preparing...',
    IconData icon = Icons.save_outlined,
    required Future<T> Function(
      void Function(double progress, String message) reportProgress,
    ) task,
  }) async {
    final notifier = ValueNotifier<MediaProgressState>(
      MediaProgressState(progress: 0.0, message: initialMessage),
    );
    final navigator = Navigator.of(context, rootNavigator: true);
    var dialogClosed = false;

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        useRootNavigator: true,
        builder: (dialogContext) {
          final theme = Theme.of(dialogContext);
          return PopScope(
            canPop: false,
            child: AlertDialog(
              title: Row(
                children: [
                  Icon(icon, color: theme.colorScheme.primary, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              content: ValueListenableBuilder<MediaProgressState>(
                valueListenable: notifier,
                builder: (_, state, __) {
                  final pct = state.percentage;
                  final barValue =
                      (state.progress != null && state.progress! > 0)
                          ? state.progress!.clamp(0.0, 1.0)
                          : null;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LinearProgressIndicator(
                        value: barValue,
                        minHeight: 6,
                        borderRadius: BorderRadius.circular(3),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              state.message,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (pct != null && pct > 0) ...[
                            const SizedBox(width: 8),
                            Text(
                              '$pct%',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          );
        },
      ).whenComplete(() {
        dialogClosed = true;
      }),
    );

    // Yield a frame so the dialog renders before task work starts.
    await Future<void>.delayed(Duration.zero);

    void report(double progress, String message) {
      if (!dialogClosed) {
        notifier.value = MediaProgressState(
          progress: progress.clamp(0.0, 1.0),
          message: message,
        );
      }
    }

    try {
      return await task(report);
    } finally {
      if (!dialogClosed && navigator.mounted) {
        navigator.pop();
        dialogClosed = true;
      }
      notifier.dispose();
    }
  }
}

/// Reusable overlay showing live upload progress, cancellation, or retry state
/// on image and video attachment widgets across all editor implementations.
class AttachmentUploadProgressOverlay extends StatelessWidget {
  final Attachment attachment;
  final double? progress;
  final bool isVideo;
  final VoidCallback onCancel;
  final VoidCallback onRetry;

  const AttachmentUploadProgressOverlay({
    super.key,
    required this.attachment,
    required this.progress,
    this.isVideo = false,
    required this.onCancel,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final isUploading = progress != null ||
        attachment.uploadStatus == AttachmentUploadStatus.uploading;
    if (isUploading) {
      final effectiveProgress = progress;
      final pct =
          effectiveProgress != null ? (effectiveProgress * 100).toInt() : 0;
      final label = isVideo
          ? (effectiveProgress != null
              ? 'Uploading video... $pct%'
              : 'Uploading video...')
          : (effectiveProgress != null
              ? 'Uploading... $pct%'
              : 'Uploading...');
      final barValue = (effectiveProgress != null && effectiveProgress > 0)
          ? effectiveProgress.clamp(0.0, 1.0)
          : null;

      return Positioned(
        bottom: 8,
        left: 8,
        right: 8,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(color: Colors.white, fontSize: 11),
                    ),
                    const SizedBox(height: 4),
                    LinearProgressIndicator(
                      value: barValue,
                      backgroundColor: Colors.white24,
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close, color: Colors.white, size: 16),
                onPressed: onCancel,
                tooltip: 'Cancel upload',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              ),
            ],
          ),
        ),
      );
    }

    if (attachment.uploadStatus == AttachmentUploadStatus.failed ||
        attachment.uploadStatus == AttachmentUploadStatus.cancelled) {
      return Positioned(
        bottom: 8,
        left: 8,
        right: 8,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  isVideo
                      ? 'Video upload failed or cancelled'
                      : 'Upload failed or cancelled',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                  ),
                ),
              ),
              TextButton(
                onPressed: onRetry,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }
}

/// Placeholder displayed when a remote attachment exists in Drive
/// (`driveFileId != null`) but has not finished downloading to local storage.
class AttachmentDownloadPlaceholder extends StatelessWidget {
  final Attachment attachment;
  final double? downloadProgress;
  final bool isVideo;
  final VoidCallback onRetryDownload;

  const AttachmentDownloadPlaceholder({
    super.key,
    required this.attachment,
    required this.downloadProgress,
    required this.onRetryDownload,
    this.isVideo = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasRemote =
        attachment.driveFileId != null && attachment.driveFileId!.isNotEmpty;
    final mediaLabel = isVideo ? 'video' : 'image';

    if (!hasRemote) {
      return Container(
        height: isVideo ? 200 : 100,
        margin: const EdgeInsets.symmetric(vertical: 8.0),
        decoration: BoxDecoration(
          color: theme.brightness == Brightness.dark
              ? Colors.grey.shade900
              : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(8.0),
        ),
        child: Center(
          child: Text(
            isVideo
                ? 'Video file not available locally'
                : 'Image file not found.',
            style: const TextStyle(color: Colors.grey),
          ),
        ),
      );
    }

    final isDownloading = downloadProgress != null;
    final failed = !isDownloading &&
        attachment.uploadStatus == AttachmentUploadStatus.failed;
    final pct = downloadProgress != null
        ? (downloadProgress!.clamp(0.0, 1.0) * 100).round()
        : null;
    final title = isDownloading
        ? 'Downloading $mediaLabel... ${pct != null && pct > 0 ? '$pct%' : ''}'.trim()
        : failed
            ? 'Failed to download $mediaLabel'
            : 'Waiting to download $mediaLabel...';
    final barValue = (downloadProgress != null && downloadProgress! > 0)
        ? downloadProgress!.clamp(0.0, 1.0)
        : null;

    return Container(
      height: isVideo ? 200 : 120,
      margin: const EdgeInsets.symmetric(vertical: 8.0),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      decoration: BoxDecoration(
        color: theme.brightness == Brightness.dark
            ? Colors.grey.shade900
            : Colors.grey.shade200,
        borderRadius: BorderRadius.circular(8.0),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                failed
                    ? Icons.error_outline
                    : Icons.cloud_download_outlined,
                size: 28,
                color: failed
                    ? theme.colorScheme.error
                    : theme.colorScheme.primary,
              ),
              const SizedBox(height: 8),
              Text(
                title,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              if (!failed)
                LinearProgressIndicator(
                  value: barValue,
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(3),
                )
              else
                TextButton.icon(
                  onPressed: onRetryDownload,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Retry download'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
