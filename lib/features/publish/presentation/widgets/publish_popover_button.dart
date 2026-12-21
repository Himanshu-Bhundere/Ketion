import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../../core/router/routes.dart';
import '../../../pages/domain/entities/page.dart' as entity;
import '../../../pages/presentation/providers/page_providers.dart';
import '../../../editor/presentation/providers/editor_state_provider.dart';
import '../providers/publish_providers.dart';

class PublishPopoverButton extends ConsumerStatefulWidget {
  final entity.Page page;

  const PublishPopoverButton({
    super.key,
    required this.page,
  });

  @override
  ConsumerState<PublishPopoverButton> createState() =>
      _PublishPopoverButtonState();
}

class _PublishPopoverButtonState extends ConsumerState<PublishPopoverButton> {
  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _overlayEntry;

  @override
  void dispose() {
    _removeOverlay();
    super.dispose();
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  Future<void> _flushEditorBeforePublish() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final flushCallback = ref.read(editorFlushCallbackProvider(widget.page.id));
    if (flushCallback != null) {
      await flushCallback();
    } else {
      final coordinator = ref.read(editorCoordinatorProvider(widget.page.id));
      if (coordinator != null) {
        await coordinator.flush();
      }
    }
  }

  Future<void> _handleButtonTap() async {
    if (_overlayEntry != null) {
      _removeOverlay();
      return;
    }

    final latestPage =
        ref.read(pageProvider(widget.page.id)).valueOrNull ?? widget.page;
    final isAlreadyPublished = latestPage.publishedSlug != null &&
        latestPage.publishedSlug!.isNotEmpty &&
        latestPage.publishedUrl != null &&
        latestPage.publishedUrl!.isNotEmpty;

    if (isAlreadyPublished) {
      _showPopover();
      return;
    }

    // First click on an unpublished note: publish immediately, then show popup beside button.
    final config = await ref.read(publishConfigServiceProvider).loadConfig();
    if (!config.isConfigured) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Set your Oracle server URL & API key in Settings → Web Publishing.',
          ),
          action: SnackBarAction(
            label: 'Settings',
            onPressed: () => context.push(Routes.settings),
          ),
        ),
      );
      return;
    }

    try {
      await _flushEditorBeforePublish();
      await ref
          .read(publishControllerProvider)
          .publishOrUpdate(widget.page.id);
      if (!mounted) return;
      _showPopover();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Publish failed: $e')),
      );
    }
  }

  void _showPopover() {
    _removeOverlay();
    final overlay = Overlay.of(context);
    _overlayEntry = OverlayEntry(
      builder: (overlayContext) {
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _removeOverlay,
              ),
            ),
            CompositedTransformFollower(
              link: _layerLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.bottomRight,
              followerAnchor: Alignment.topRight,
              offset: const Offset(0, 6),
              child: _PublishPopoverCard(
                pageId: widget.page.id,
                onClose: _removeOverlay,
                onUpdate: () async {
                  try {
                    await _flushEditorBeforePublish();
                    await ref
                        .read(publishControllerProvider)
                        .publishOrUpdate(widget.page.id);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Published page updated.'),
                        ),
                      );
                    }
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Update failed: $e')),
                      );
                    }
                  }
                },
                onUnpublish: () async {
                  _removeOverlay();
                  try {
                    await ref
                        .read(publishControllerProvider)
                        .unpublish(widget.page.id);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Page unpublished and link disabled.'),
                        ),
                      );
                    }
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Unpublish failed: $e')),
                      );
                    }
                  }
                },
              ),
            ),
          ],
        );
      },
    );
    overlay.insert(_overlayEntry!);
  }

  @override
  Widget build(BuildContext context) {
    final page =
        ref.watch(pageProvider(widget.page.id)).valueOrNull ?? widget.page;
    final isPublishing = ref.watch(isPagePublishingProvider(widget.page.id));
    final isPublished =
        page.publishedSlug != null && page.publishedSlug!.isNotEmpty;
    final theme = Theme.of(context);
    final isCompact = MediaQuery.sizeOf(context).width < 400;

    return CompositedTransformTarget(
      link: _layerLink,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        child: isCompact
            ? IconButton(
                key: const Key('editor_publish_button'),
                tooltip: isPublished ? 'Published online' : 'Publish online',
                onPressed: isPublishing ? null : _handleButtonTap,
                icon: isPublishing
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.primary,
                        ),
                      )
                    : Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Icon(
                            isPublished ? Icons.public : Icons.publish_outlined,
                            color: isPublished
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurface,
                          ),
                          if (isPublished)
                            Positioned(
                              right: -1,
                              top: -1,
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: Colors.green,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      ),
              )
            : TextButton.icon(
                key: const Key('editor_publish_button'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  backgroundColor: isPublished
                      ? theme.colorScheme.primary.withValues(alpha: 0.12)
                      : null,
                  foregroundColor: isPublished
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: isPublished
                        ? BorderSide(
                            color: theme.colorScheme.primary
                                .withValues(alpha: 0.35),
                          )
                        : BorderSide.none,
                  ),
                ),
                onPressed: isPublishing ? null : _handleButtonTap,
                icon: isPublishing
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.primary,
                        ),
                      )
                    : Icon(
                        isPublished ? Icons.public : Icons.publish_outlined,
                        size: 18,
                      ),
                label: Text(
                  isPublishing
                      ? 'Publishing...'
                      : (isPublished ? 'Published' : 'Publish'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
      ),
    );
  }
}

class _PublishPopoverCard extends ConsumerWidget {
  final String pageId;
  final VoidCallback onClose;
  final Future<void> Function() onUpdate;
  final Future<void> Function() onUnpublish;

  const _PublishPopoverCard({
    required this.pageId,
    required this.onClose,
    required this.onUpdate,
    required this.onUnpublish,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final page = ref.watch(pageProvider(pageId)).valueOrNull;
    final isPublishing = ref.watch(isPagePublishingProvider(pageId));
    final url = page?.publishedUrl ?? '';
    final publishedAt = page?.publishedAt;

    return Material(
      key: const Key('editor_publish_popover'),
      elevation: 10,
      borderRadius: BorderRadius.circular(14),
      color: theme.colorScheme.surface,
      child: Container(
        width: 310,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: Colors.green,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Published online',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: onClose,
                ),
              ],
            ),
            if (publishedAt != null) ...[
              const SizedBox(height: 2),
              Text(
                'Last updated ${_formatTimestamp(publishedAt)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      url,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      ),
                      maxLines: 2,
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    key: const Key('publish_popover_copy'),
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Copy link',
                    icon: const Icon(Icons.copy, size: 16),
                    onPressed: url.isEmpty
                        ? null
                        : () async {
                            await Clipboard.setData(ClipboardData(text: url));
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Link copied to clipboard'),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                            }
                          },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: url.isEmpty
                        ? null
                        : () async {
                            final uri = Uri.tryParse(url);
                            if (uri != null) {
                              await launchUrl(
                                uri,
                                mode: LaunchMode.externalApplication,
                              );
                            }
                          },
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('Open'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: isPublishing ? null : onUpdate,
                  icon: isPublishing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 16),
                  label: const Text('Update'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                key: const Key('publish_popover_unpublish'),
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
                onPressed: isPublishing ? null : onUnpublish,
                icon: const Icon(Icons.link_off, size: 16),
                label: const Text('Unpublish'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatTimestamp(DateTime dt) {
    final local = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }
}
