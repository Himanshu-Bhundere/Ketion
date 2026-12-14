import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../blocks/domain/entities/block.dart';
import '../../../../media/presentation/providers/attachment_provider.dart';
import '../../../../media/presentation/widgets/media_progress_dialog.dart';
import '../../../../media/data/services/attachment_sync_service_impl.dart';
import '../../../domain/models/block_data_models.dart';
import '../players/ketion_in_frame_player.dart';

class VideoBlockWidget extends ConsumerStatefulWidget {
  final Block block;
  final ValueChanged<Block> onUpdate;
  final bool allowFullscreen;

  const VideoBlockWidget({
    super.key,
    required this.block,
    required this.onUpdate,
    this.allowFullscreen = true,
  });

  @override
  ConsumerState<VideoBlockWidget> createState() => _VideoBlockWidgetState();
}

class _VideoBlockWidgetState extends ConsumerState<VideoBlockWidget> {
  late VideoBlockData _blockData;

  @override
  void initState() {
    super.initState();
    _parseData();
  }

  void _parseData() {
    try {
      final Map<String, dynamic> json =
          jsonDecode(widget.block.data) as Map<String, dynamic>;
      json['runtimeType'] = 'video';
      _blockData = BlockDataModel.fromJson(json) as VideoBlockData;
    } catch (e) {
      _blockData =
          const BlockDataModel.video(attachmentId: '') as VideoBlockData;
    }
  }

  @override
  void didUpdateWidget(covariant VideoBlockWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.block.data != widget.block.data) {
      _parseData();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_blockData.attachmentId.isEmpty) {
      return const SizedBox(
        height: 100,
        child: Center(child: Text('Invalid video block')),
      );
    }

    final attachmentAsync =
        ref.watch(attachmentProvider(_blockData.attachmentId));

    return attachmentAsync.when(
      data: (attachment) {
        if (attachment == null) {
          return const SizedBox(
            height: 100,
            child: Center(child: Text('Video not found in database')),
          );
        }

        final pathAsync = ref.watch(attachmentPathProvider(attachment));
        final downloadProgress =
            ref.watch(attachmentDownloadProgressProvider(attachment.id));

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

            final progress =
                ref.watch(attachmentUploadProgressProvider(attachment.id));

            return Stack(
              children: [
                KetionInFramePlayer(
                  filePath: localPath,
                  caption: _blockData.caption,
                  allowFullscreen: widget.allowFullscreen,
                ),
                AttachmentUploadProgressOverlay(
                  attachment: attachment,
                  progress: progress,
                  isVideo: true,
                  onCancel: () {
                    ref
                        .read(attachmentSyncServiceProvider)
                        .cancelSync(attachment.id);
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
