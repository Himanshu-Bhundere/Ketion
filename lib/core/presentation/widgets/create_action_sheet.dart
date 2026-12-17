import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';

class CreateActionSheet extends ConsumerStatefulWidget {
  final String? parentPageId;
  final String? collectionId;

  const CreateActionSheet({
    super.key,
    this.parentPageId,
    this.collectionId,
  });

  static Future<entity.Page?> show(
    BuildContext context, {
    String? parentPageId,
    String? collectionId,
  }) {
    return showModalBottomSheet<entity.Page>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) => CreateActionSheet(
        parentPageId: parentPageId,
        collectionId: collectionId,
      ),
    );
  }

  @override
  ConsumerState<CreateActionSheet> createState() => _CreateActionSheetState();
}

class _CreateActionSheetState extends ConsumerState<CreateActionSheet> {
  bool _isCreating = false;

  Future<void> _createWithType(
    BuildContext context, {
    required String initialBlockType,
    required String errorLabel,
  }) async {
    if (_isCreating) return;
    setState(() => _isCreating = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    final result = await ref.read(createPageUseCaseProvider)(
      title: '',
      parentPageId: widget.parentPageId,
      initialBlockType: initialBlockType,
    );

    await result.fold(
      (page) async {
        if (widget.collectionId != null) {
          final assignResult =
              await ref.read(assignCollectionToPageUseCaseProvider)(
            page.id,
            widget.collectionId!,
          );
          if (assignResult.isError) {
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  'Created note, but failed to add to list: '
                  '${assignResult.failureOrNull}',
                ),
              ),
            );
          }
          ref.invalidate(pageCollectionsFutureProvider(page.id));
          ref.invalidate(listPagesMapProvider);
        }
        ref.invalidate(allPagesProvider);
        ref.invalidate(recentPagesProvider);
        ref.invalidate(favoritePagesProvider);
        ref.invalidate(pageProvider(page.id));
        if (mounted) {
          navigator.pop(page);
        }
      },
      (error) async {
        if (mounted) {
          setState(() => _isCreating = false);
        }
        messenger.showSnackBar(
          SnackBar(content: Text('Failed to create $errorLabel: $error')),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16.0),
            child: Text(
              'Create New',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.description),
            title: const Text('New Note'),
            enabled: !_isCreating,
            onTap: () => _createWithType(
              context,
              initialBlockType: 'text',
              errorLabel: 'note',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.check_box),
            title: const Text('Checklist'),
            enabled: !_isCreating,
            onTap: () => _createWithType(
              context,
              initialBlockType: 'checklist',
              errorLabel: 'checklist',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.file_upload),
            title: const Text('Import'),
            subtitle: const Text(
              'Coming Soon',
              style: TextStyle(fontStyle: FontStyle.italic),
            ),
            enabled: true,
            onTap: () {
              Navigator.of(context).pop();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Import is coming soon!')),
              );
            },
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}
