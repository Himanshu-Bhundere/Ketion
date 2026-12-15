import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:super_editor/super_editor.dart';
import '../../../../media/presentation/providers/attachment_provider.dart';
import '../../../../media/presentation/widgets/media_progress_dialog.dart';
import '../../../../media/data/repositories/attachment_repository_impl.dart';
import '../../../../media/data/services/attachment_export_service.dart';
import '../../../../media/data/services/attachment_sync_service_impl.dart';
import '../../../../sync/presentation/widgets/sync_guard_dialog.dart';
import 'ketion_in_frame_player.dart';

class KetionVideoPlayerComponent extends ConsumerWidget {
  final String attachmentId;
  final String? nodeId;
  final Editor? editor;
  final bool allowFullscreen;

  const KetionVideoPlayerComponent({
    super.key,
    required this.attachmentId,
    this.nodeId,
    this.editor,
    this.allowFullscreen = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (attachmentId.isEmpty) {
      return const SizedBox(
        height: 100,
        child: Center(child: Text('Invalid video block')),
      );
    }

    final attachmentAsync = ref.watch(attachmentProvider(attachmentId));
    final progress = ref.watch(attachmentUploadProgressProvider(attachmentId));
    final downloadProgress =
        ref.watch(attachmentDownloadProgressProvider(attachmentId));

    return attachmentAsync.when(
      data: (attachment) {
        if (attachment == null) {
          return const SizedBox(
            height: 100,
            child: Center(child: Text('Video not found in database')),
          );
        }

        final pathAsync = ref.watch(attachmentPathProvider(attachment));

        return pathAsync.when(
          data: (localPath) {
            if (localPath == null || localPath.isEmpty) {
              return AttachmentDownloadPlaceholder(
                attachment: attachment,
                downloadProgress: downloadProgress,
                isVideo: true,
                onRetryDownload: () {
                  ref
                      .read(attachmentSyncServiceProvider)
                      .downloadAttachment(attachment);
                },
              );
            }

            return Stack(
              children: [
                KetionInFramePlayer(
                  filePath: localPath,
                  allowFullscreen: allowFullscreen,
                ),
                // Top-right contextual menu button
                Positioned(
                  top: 8,
                  right: 8,
                  child: Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert, color: Colors.white, size: 20),
                      tooltip: 'Video options',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      onSelected: (value) async {
                        if (value == 'save') {
                          final success = await ref
                              .read(attachmentExportServiceProvider)
                              .saveAttachmentToDevice(
                                localPath,
                                runWithProgress: <T>(title, task) =>
                                    MediaSaveProgressDialog.run<T>(
                                  context,
                                  title: title,
                                  initialMessage: 'Saving to local storage...',
                                  task: task,
                                ),
                              );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  success
                                      ? 'Video saved successfully'
                                      : 'Failed to save video',
                                ),
                              ),
                            );
                          }
                        } else if (value == 'delete') {
                          final canDelete =
                              await SyncGuardDialog.ensureNotSyncing(
                            context,
                            ref,
                            actionDescription: 'delete this video',
                          );
                          if (!canDelete || !context.mounted) return;
                          // Capture repo & messenger before DeleteNodeRequest unmounts this widget.
                          final attachmentRepo =
                              ref.read(attachmentRepositoryProvider);
                          final messenger = ScaffoldMessenger.maybeOf(context);
                          if (editor != null && nodeId != null) {
                            editor!.execute([
                              DeleteNodeRequest(nodeId: nodeId!),
                            ]);
                            // Let Flutter unmount & dispose VideoPlayerController so
                            // Windows releases the open file handle before deletion.
                            await WidgetsBinding.instance.endOfFrame;
                          }
                          await attachmentRepo.deleteAttachment(attachmentId);
                          messenger?.showSnackBar(
                            const SnackBar(
                              content: Text('Video deleted from note'),
                            ),
                          );
                        }
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: 'save',
                          child: Row(
                            children: [
                              Icon(Icons.download, size: 20),
                              SizedBox(width: 8),
                              Text('Save to device'),
                            ],
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'delete',
                          child: Row(
                            children: [
                              Icon(Icons.delete_outline, color: Colors.red, size: 20),
                              SizedBox(width: 8),
                              Text('Delete from note', style: TextStyle(color: Colors.red)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Upload progress / retry overlay
                AttachmentUploadProgressOverlay(
                  attachment: attachment,
                  progress: progress,
                  isVideo: true,
                  onCancel: () {
                    ref
                        .read(attachmentSyncServiceProvider)
                        .cancelSync(attachmentId);
                  },
                  onRetry: () {
                    ref
                        .read(attachmentSyncServiceProvider)
                        .uploadAttachment(attachment);
                  },
                ),
              ],
            );
          },
          loading: () => const SizedBox(
            height: 200,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, st) => SizedBox(
            height: 100,
            child: Center(child: Text('Error loading video path: $e')),
          ),
        );
      },
      loading: () => const SizedBox(
        height: 200,
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (e, st) => SizedBox(
        height: 100,
        child: Center(child: Text('Error loading video metadata: $e')),
      ),
    );
  }
}
