import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/features/collections/domain/entities/collection.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/home/presentation/providers/home_providers.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';

class _ListNameDialog extends StatefulWidget {
  final String title;
  final String labelText;
  final String? hintText;
  final String confirmLabel;
  final String initialValue;

  const _ListNameDialog({
    required this.title,
    required this.labelText,
    required this.confirmLabel,
    this.hintText,
    this.initialValue = '',
  });

  @override
  State<_ListNameDialog> createState() => _ListNameDialogState();
}

class _ListNameDialogState extends State<_ListNameDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = 'Please enter a list name');
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: widget.labelText,
          hintText: widget.hintText,
          errorText: _errorText,
        ),
        onChanged: (_) {
          if (_errorText != null) {
            setState(() => _errorText = null);
          }
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _CreateListAndNoteDialog extends StatefulWidget {
  const _CreateListAndNoteDialog();

  @override
  State<_CreateListAndNoteDialog> createState() =>
      _CreateListAndNoteDialogState();
}

class _CreateListAndNoteDialogState extends State<_CreateListAndNoteDialog> {
  final TextEditingController _controller = TextEditingController();
  String _selectedBlockType = 'text';
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = 'Please enter a note name');
      return;
    }
    Navigator.of(context).pop(
      (name: trimmed, blockType: _selectedBlockType),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Note'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: 'Note name',
              hintText: 'Creates a matching list and note inside it',
              errorText: _errorText,
            ),
            onChanged: (_) {
              if (_errorText != null) {
                setState(() => _errorText = null);
              }
            },
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 16),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                value: 'text',
                icon: Icon(Icons.description_outlined),
                label: Text('Note'),
              ),
              ButtonSegment(
                value: 'checklist',
                icon: Icon(Icons.check_box_outlined),
                label: Text('Checklist'),
              ),
            ],
            selected: {_selectedBlockType},
            onSelectionChanged: (selection) {
              setState(() => _selectedBlockType = selection.first);
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Create'),
        ),
      ],
    );
  }
}

/// Prompts the user for a list name and creates a new [Collection] without
/// opening the note editor.
Future<Collection?> showCreateListDialog(
  BuildContext context,
  WidgetRef ref, {
  bool expandSidebar = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final name = await showDialog<String>(
    context: context,
    builder: (_) => const _ListNameDialog(
      title: 'New List',
      labelText: 'List name',
      hintText: 'e.g., Work, Personal, Ideas',
      confirmLabel: 'Create',
    ),
  );

  if (name == null || name.isEmpty) return null;

  final result = await ref.read(createCollectionUseCaseProvider)(name: name);
  return result.fold(
    (collection) {
      if (expandSidebar) {
        ref.read(desktopSidebarHomeExpandedProvider.notifier).state = true;
      } else {
        ref.read(homePagesSectionExpandedProvider.notifier).state = true;
      }
      ref.invalidate(collectionsFutureProvider);
      ref.invalidate(listPagesMapProvider);
      return collection;
    },
    (failure) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Failed to create list: ${failure.message}')),
      );
      return null;
    },
  );
}

/// Prompts the user to rename an existing list [collection].
Future<bool> showRenameListDialog(
  BuildContext context,
  WidgetRef ref,
  Collection collection,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final newName = await showDialog<String>(
    context: context,
    builder: (_) => _ListNameDialog(
      title: 'Rename List',
      labelText: 'List name',
      confirmLabel: 'Save',
      initialValue: collection.name,
    ),
  );

  if (newName == null || newName == collection.name) return false;

  final updated = collection.copyWith(name: newName);
  final result = await ref.read(updateCollectionUseCaseProvider)(updated);
  return result.fold(
    (_) {
      ref.invalidate(collectionsFutureProvider);
      ref.invalidate(listPagesMapProvider);
      return true;
    },
    (failure) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Failed to rename list: ${failure.message}')),
      );
      return false;
    },
  );
}

/// Checks whether [collection] is empty before deleting it.
///
/// If active notes still exist inside the list, displays an error dialog asking
/// the user to remove or move them first.
Future<bool> confirmAndDeleteList(
  BuildContext context,
  WidgetRef ref,
  Collection collection,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final map = await ref.read(listPagesMapProvider.future);
  final notesInList = map[collection.id] ?? const <entity.Page>[];

  if (!context.mounted) return false;

  if (notesInList.isNotEmpty) {
    final count = notesInList.length;
    final noun = count == 1 ? 'note' : 'notes';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          Icons.error_outline,
          color: Theme.of(dialogContext).colorScheme.error,
        ),
        title: const Text('Cannot delete list'),
        content: Text(
          '"${collection.name}" still has $count $noun inside. '
          'Please remove or move the $noun to another list before deleting it.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    return false;
  }

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Delete list?'),
      content: Text('Are you sure you want to delete "${collection.name}"?'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(dialogContext).colorScheme.error,
            foregroundColor: Theme.of(dialogContext).colorScheme.onError,
          ),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );

  if (confirmed != true) return false;

  final result = await ref.read(deleteCollectionUseCaseProvider)(collection.id);
  return result.fold(
    (_) {
      final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
      expanded.remove(collection.id);
      ref.read(expandedPageIdsProvider.notifier).state = expanded;
      ref.invalidate(collectionsFutureProvider);
      ref.invalidate(listPagesMapProvider);
      return true;
    },
    (failure) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Failed to delete list: ${failure.message}')),
      );
      return false;
    },
  );
}

/// Prompts for a note name, creates a list with that same name, creates the
/// note (or checklist) inside that list, and returns the created [entity.Page].
Future<entity.Page?> showCreateListAndNoteDialog(
  BuildContext context,
  WidgetRef ref, {
  bool expandSidebar = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final submission = await showDialog<({String name, String blockType})>(
    context: context,
    builder: (_) => const _CreateListAndNoteDialog(),
  );

  if (submission == null) return null;

  final collectionResult = await ref.read(createCollectionUseCaseProvider)(
    name: submission.name,
  );
  if (collectionResult.isError) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          'Failed to create list: ${collectionResult.failureOrNull?.message}',
        ),
      ),
    );
    return null;
  }
  final collection = collectionResult.valueOrNull!;

  final pageResult = await ref.read(createPageUseCaseProvider)(
    title: submission.name,
    initialBlockType: submission.blockType,
  );
  if (pageResult.isError) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          'Failed to create note: ${pageResult.failureOrNull?.message}',
        ),
      ),
    );
    return null;
  }
  final page = pageResult.valueOrNull!;

  await ref.read(assignCollectionToPageUseCaseProvider)(
    page.id,
    collection.id,
  );

  final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
  expanded.add(collection.id);
  ref.read(expandedPageIdsProvider.notifier).state = expanded;
  if (expandSidebar) {
    ref.read(desktopSidebarHomeExpandedProvider.notifier).state = true;
  } else {
    ref.read(homePagesSectionExpandedProvider.notifier).state = true;
  }

  ref.invalidate(collectionsFutureProvider);
  ref.invalidate(listPagesMapProvider);
  ref.invalidate(allPagesProvider);
  ref.invalidate(recentPagesProvider);
  ref.invalidate(favoritePagesProvider);
  ref.invalidate(pageProvider(page.id));
  ref.invalidate(pageCollectionsFutureProvider(page.id));

  return page;
}

/// Moves [page] from [fromCollectionId] to [toCollectionId] and expands the
/// destination list so the moved note is immediately visible.
Future<void> moveNoteBetweenLists(
  BuildContext context,
  WidgetRef ref, {
  required entity.Page page,
  required String fromCollectionId,
  required String toCollectionId,
  required String targetListName,
}) async {
  if (fromCollectionId == toCollectionId) return;
  final messenger = ScaffoldMessenger.maybeOf(context);

  final removeResult = await ref.read(removeCollectionFromPageUseCaseProvider)(
    page.id,
    fromCollectionId,
  );
  if (removeResult.isError) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          'Failed to move note: ${removeResult.failureOrNull?.message}',
        ),
      ),
    );
    return;
  }

  final assignResult = await ref.read(assignCollectionToPageUseCaseProvider)(
    page.id,
    toCollectionId,
  );
  if (assignResult.isError) {
    // Best-effort rollback so the note isn't left orphaned from its source list.
    await ref.read(assignCollectionToPageUseCaseProvider)(
      page.id,
      fromCollectionId,
    );
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          'Failed to move note: ${assignResult.failureOrNull?.message}',
        ),
      ),
    );
    return;
  }

  final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
  expanded.add(toCollectionId);
  ref.read(expandedPageIdsProvider.notifier).state = expanded;

  ref.invalidate(listPagesMapProvider);
  ref.invalidate(pageCollectionsFutureProvider(page.id));

  final noteTitle = page.title.isEmpty ? 'Untitled' : page.title;
  messenger?.showSnackBar(
    SnackBar(content: Text('Moved "$noteTitle" to "$targetListName"')),
  );
}
