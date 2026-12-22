import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/features/collections/domain/entities/collection.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/home/presentation/providers/home_providers.dart';
import 'package:ketion/features/pages/domain/entities/page.dart' as entity;
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/publish/presentation/providers/publish_providers.dart';
import 'package:ketion/features/sync/presentation/widgets/sync_guard_dialog.dart';

/// Finds an existing list matching [name] (trimmed, case-insensitive).
///
/// Pass [excludeId] when validating a rename so the list doesn't conflict with
/// itself.
Collection? findCollectionByName(
  List<Collection> collections,
  String name, {
  String? excludeId,
}) {
  final normalized = name.trim().toLowerCase();
  if (normalized.isEmpty) return null;
  for (final collection in collections) {
    if (excludeId != null && collection.id == excludeId) continue;
    if (collection.name.trim().toLowerCase() == normalized) {
      return collection;
    }
  }
  return null;
}

/// Finds an active note in [notes] matching [title] (trimmed, case-insensitive).
///
/// Pass [excludePageId] when renaming or moving an existing note so it doesn't
/// conflict with itself.
entity.Page? findDuplicateNoteInCollection(
  List<entity.Page> notes,
  String title, {
  String? excludePageId,
}) {
  final normalized = title.trim().toLowerCase();
  if (normalized.isEmpty) return null;
  for (final note in notes) {
    if (excludePageId != null && note.id == excludePageId) continue;
    if (note.title.trim().toLowerCase() == normalized) {
      return note;
    }
  }
  return null;
}

List<Collection> _sortCollections(List<Collection> collections) {
  return List<Collection>.from(collections)
    ..sort((a, b) {
      final cmp = a.createdAt.compareTo(b.createdAt);
      if (cmp != 0) return cmp;
      return a.id.compareTo(b.id);
    });
}

class _ListNameDialog extends StatefulWidget {
  final String title;
  final String labelText;
  final String? hintText;
  final String confirmLabel;
  final String initialValue;
  final List<Collection> existingCollections;
  final String? excludeId;
  final bool rejectDuplicate;

  const _ListNameDialog({
    required this.title,
    required this.labelText,
    required this.confirmLabel,
    this.hintText,
    this.initialValue = '',
    this.existingCollections = const [],
    this.excludeId,
    this.rejectDuplicate = false,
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
    if (widget.rejectDuplicate) {
      final match = findCollectionByName(
        widget.existingCollections,
        trimmed,
        excludeId: widget.excludeId,
      );
      if (match != null) {
        setState(
          () => _errorText = 'A list named "${match.name}" already exists',
        );
        return;
      }
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final match = !widget.rejectDuplicate
        ? findCollectionByName(
            widget.existingCollections,
            _controller.text,
            excludeId: widget.excludeId,
          )
        : null;

    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: widget.labelText,
              hintText: widget.hintText,
              errorText: _errorText,
            ),
            onChanged: (_) {
              setState(() => _errorText = null);
            },
            onSubmitted: (_) => _submit(),
          ),
          if (match != null) ...[
            const SizedBox(height: 8),
            Text(
              'List "${match.name}" already exists — it will be opened instead of duplicating.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ],
        ],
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

typedef _NewNoteSubmission = ({
  String name,
  String blockType,
  String? collectionId,
});

class _CreateListAndNoteDialog extends StatefulWidget {
  final List<Collection> existingCollections;
  final Map<String, List<entity.Page>> notesByCollection;
  final Collection? lockedCollection;

  const _CreateListAndNoteDialog({
    required this.existingCollections,
    this.notesByCollection = const {},
    this.lockedCollection,
  });

  @override
  State<_CreateListAndNoteDialog> createState() =>
      _CreateListAndNoteDialogState();
}

class _CreateListAndNoteDialogState extends State<_CreateListAndNoteDialog> {
  final TextEditingController _controller = TextEditingController();
  String _selectedBlockType = 'text';
  String? _selectedCollectionId;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _selectedCollectionId = widget.lockedCollection?.id;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Collection? _resolveTargetCollection(String trimmedName) {
    if (widget.lockedCollection != null) {
      return widget.lockedCollection;
    }
    if (_selectedCollectionId != null) {
      return widget.existingCollections
          .where((c) => c.id == _selectedCollectionId)
          .firstOrNull;
    }
    return findCollectionByName(widget.existingCollections, trimmedName);
  }

  entity.Page? _findDuplicateInTarget(String trimmedName) {
    final target = _resolveTargetCollection(trimmedName);
    if (target == null) return null;
    final notes = widget.notesByCollection[target.id] ?? const <entity.Page>[];
    return findDuplicateNoteInCollection(notes, trimmedName);
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = 'Please enter a note name');
      return;
    }
    final duplicate = _findDuplicateInTarget(trimmed);
    if (duplicate != null) {
      final target = _resolveTargetCollection(trimmed)!;
      setState(
        () => _errorText =
            'A note named "${duplicate.title}" already exists in "${target.name}"',
      );
      return;
    }
    Navigator.of(context).pop(
      (
        name: trimmed,
        blockType: _selectedBlockType,
        collectionId: widget.lockedCollection?.id ?? _selectedCollectionId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final trimmed = _controller.text.trim();
    final isLocked = widget.lockedCollection != null;
    final selectedCollection = isLocked
        ? widget.lockedCollection
        : (_selectedCollectionId == null
            ? null
            : widget.existingCollections
                .where((c) => c.id == _selectedCollectionId)
                .firstOrNull);
    final matchedCollection = selectedCollection == null
        ? findCollectionByName(widget.existingCollections, trimmed)
        : null;
    final duplicateInTarget =
        trimmed.isNotEmpty ? _findDuplicateInTarget(trimmed) : null;

    final String helperText;
    final bool highlightHelper;
    if (selectedCollection != null) {
      helperText = 'Will add to list "${selectedCollection.name}"';
      highlightHelper = true;
    } else if (matchedCollection != null) {
      helperText =
          'List "${matchedCollection.name}" already exists — will add note inside it';
      highlightHelper = true;
    } else if (trimmed.isNotEmpty) {
      helperText = 'Will create list "$trimmed" and add note inside';
      highlightHelper = false;
    } else {
      helperText = widget.existingCollections.isEmpty
          ? 'Creates a matching list and note inside it'
          : 'Pick an existing list below or type a name';
      highlightHelper = false;
    }

    final liveErrorText = _errorText ??
        (duplicateInTarget != null
            ? 'A note named "${duplicateInTarget.title}" already exists in '
                '"${(selectedCollection ?? matchedCollection)!.name}"'
            : null);

    return AlertDialog(
      title: Text(
        isLocked
            ? 'New Note in "${widget.lockedCollection!.name}"'
            : 'New Note',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Note name',
                hintText: 'e.g., Meeting notes',
                errorText: liveErrorText,
              ),
              onChanged: (_) {
                setState(() => _errorText = null);
              },
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 8),
            Text(
              helperText,
              style: theme.textTheme.bodySmall?.copyWith(
                color: highlightHelper
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (!isLocked && widget.existingCollections.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                'Save in list',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 150),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Auto'),
                        selected: _selectedCollectionId == null,
                        onSelected: (_) {
                          setState(() => _selectedCollectionId = null);
                        },
                      ),
                      for (final collection in widget.existingCollections)
                        ChoiceChip(
                          avatar: collection.icon != null &&
                                  collection.icon!.isNotEmpty
                              ? Text(
                                  collection.icon!,
                                  style: const TextStyle(fontSize: 13),
                                )
                              : const Icon(Icons.folder_outlined, size: 16),
                          label: Text(
                            collection.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                          selected: _selectedCollectionId == collection.id,
                          onSelected: (_) {
                            setState(
                              () => _selectedCollectionId = collection.id,
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ],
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
/// opening the note editor. If a list with the same name (case-insensitive)
/// already exists, reuses and expands it instead of creating a duplicate.
Future<Collection?> showCreateListDialog(
  BuildContext context,
  WidgetRef ref, {
  bool expandSidebar = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  List<Collection> existingCollections;
  try {
    existingCollections =
        _sortCollections(await ref.read(collectionsFutureProvider.future));
  } catch (_) {
    existingCollections = const [];
  }
  if (!context.mounted) return null;

  final name = await showDialog<String>(
    context: context,
    builder: (_) => _ListNameDialog(
      title: 'New List',
      labelText: 'List name',
      hintText: 'e.g., Work, Personal, Ideas',
      confirmLabel: 'Create',
      existingCollections: existingCollections,
    ),
  );

  if (name == null || name.isEmpty) return null;

  List<Collection> latestCollections;
  try {
    latestCollections =
        _sortCollections(await ref.read(collectionsFutureProvider.future));
  } catch (_) {
    latestCollections = existingCollections;
  }

  final existing = findCollectionByName(latestCollections, name);
  if (existing != null) {
    final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
    expanded.add(existing.id);
    ref.read(expandedPageIdsProvider.notifier).state = expanded;
    if (expandSidebar) {
      ref.read(desktopSidebarHomeExpandedProvider.notifier).state = true;
    } else {
      ref.read(homePagesSectionExpandedProvider.notifier).state = true;
    }
    messenger?.showSnackBar(
      SnackBar(content: Text('List "${existing.name}" already exists')),
    );
    return existing;
  }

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
  List<Collection> existingCollections;
  try {
    existingCollections =
        _sortCollections(await ref.read(collectionsFutureProvider.future));
  } catch (_) {
    existingCollections = const [];
  }
  if (!context.mounted) return false;

  final newName = await showDialog<String>(
    context: context,
    builder: (_) => _ListNameDialog(
      title: 'Rename List',
      labelText: 'List name',
      confirmLabel: 'Save',
      initialValue: collection.name,
      existingCollections: existingCollections,
      excludeId: collection.id,
      rejectDuplicate: true,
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

/// Prompts for a note name and optional existing list selection.
///
/// If the user selects an existing list, adds the note inside it. Otherwise,
/// if a list with the same name (case-insensitive) already exists, reuses that
/// existing list instead of creating a duplicate.
Future<entity.Page?> showCreateListAndNoteDialog(
  BuildContext context,
  WidgetRef ref, {
  bool expandSidebar = false,
  Collection? lockedCollection,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  List<Collection> existingCollections;
  try {
    existingCollections =
        _sortCollections(await ref.read(collectionsFutureProvider.future));
  } catch (_) {
    existingCollections = const [];
  }
  Map<String, List<entity.Page>> notesByCollection;
  try {
    notesByCollection = await ref.read(listPagesMapProvider.future);
  } catch (_) {
    notesByCollection = const {};
  }
  if (!context.mounted) return null;

  final submission = await showDialog<_NewNoteSubmission>(
    context: context,
    builder: (_) => _CreateListAndNoteDialog(
      existingCollections: existingCollections,
      notesByCollection: notesByCollection,
      lockedCollection: lockedCollection,
    ),
  );

  if (submission == null) return null;

  List<Collection> latestCollections;
  try {
    latestCollections =
        _sortCollections(await ref.read(collectionsFutureProvider.future));
  } catch (_) {
    latestCollections = existingCollections;
  }
  Map<String, List<entity.Page>> latestNotesByCollection;
  try {
    latestNotesByCollection = await ref.read(listPagesMapProvider.future);
  } catch (_) {
    latestNotesByCollection = notesByCollection;
  }

  Collection? targetCollection;
  var reusedExistingList = false;
  if (submission.collectionId != null) {
    targetCollection = latestCollections
        .where((c) => c.id == submission.collectionId)
        .firstOrNull ??
        (lockedCollection?.id == submission.collectionId
            ? lockedCollection
            : null);
    reusedExistingList = targetCollection != null;
  } else {
    targetCollection = findCollectionByName(latestCollections, submission.name);
    reusedExistingList = targetCollection != null;
  }

  if (targetCollection != null) {
    final duplicate = findDuplicateNoteInCollection(
      latestNotesByCollection[targetCollection.id] ?? const [],
      submission.name,
    );
    if (duplicate != null) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'A note named "${duplicate.title}" already exists in '
            '"${targetCollection.name}"',
          ),
        ),
      );
      return null;
    }
  }

  if (targetCollection == null) {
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
    targetCollection = collectionResult.valueOrNull!;
  }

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
    targetCollection.id,
  );

  final expanded = Set<String>.from(ref.read(expandedPageIdsProvider));
  expanded.add(targetCollection.id);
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

  if (reusedExistingList && submission.collectionId == null) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          'Added "${page.title}" to existing list "${targetCollection.name}"',
        ),
      ),
    );
  }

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

  try {
    final notesMap = await ref.read(listPagesMapProvider.future);
    final targetNotes = notesMap[toCollectionId] ?? const <entity.Page>[];
    final duplicate = findDuplicateNoteInCollection(
      targetNotes,
      page.title,
      excludePageId: page.id,
    );
    if (duplicate != null) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'Cannot move: "${page.title}" already exists in "$targetListName".',
          ),
        ),
      );
      return;
    }
  } catch (_) {}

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

class _RenameNoteDialog extends StatefulWidget {
  final String initialValue;
  final String pageId;
  final List<Collection> assignedCollections;
  final Map<String, List<entity.Page>> notesByCollection;

  const _RenameNoteDialog({
    required this.initialValue,
    required this.pageId,
    required this.assignedCollections,
    required this.notesByCollection,
  });

  @override
  State<_RenameNoteDialog> createState() => _RenameNoteDialogState();
}

class _RenameNoteDialogState extends State<_RenameNoteDialog> {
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

  String? _findDuplicateError(String trimmed) {
    for (final col in widget.assignedCollections) {
      final duplicate = findDuplicateNoteInCollection(
        widget.notesByCollection[col.id] ?? const <entity.Page>[],
        trimmed,
        excludePageId: widget.pageId,
      );
      if (duplicate != null) {
        return 'A note named "${duplicate.title}" already exists in "${col.name}"';
      }
    }
    return null;
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = 'Please enter a note name');
      return;
    }
    final duplicateError = _findDuplicateError(trimmed);
    if (duplicateError != null) {
      setState(() => _errorText = duplicateError);
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename Note'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: 'Note name',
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
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Prompts the user to rename [page], validating uniqueness within each list
/// containing the note (case-insensitive, trimmed).
Future<bool> showRenameNoteDialog(
  BuildContext context,
  WidgetRef ref,
  entity.Page page,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  List<Collection> assignedCollections = const [];
  try {
    final colResult = await ref
        .read(collectionRepositoryProvider)
        .getCollectionsForPage(page.id);
    assignedCollections = colResult.valueOrNull ?? const [];
  } catch (_) {}

  Map<String, List<entity.Page>> notesByCollection = const {};
  if (assignedCollections.isNotEmpty) {
    try {
      notesByCollection = await ref.read(listPagesMapProvider.future);
    } catch (_) {}
  }

  if (!context.mounted) return false;

  final newName = await showDialog<String>(
    context: context,
    builder: (_) => _RenameNoteDialog(
      initialValue: page.title,
      pageId: page.id,
      assignedCollections: assignedCollections,
      notesByCollection: notesByCollection,
    ),
  );

  if (newName == null || newName == page.title) return false;

  // Re-check latest collection membership and note names before saving.
  List<Collection> latestCollections = assignedCollections;
  try {
    final colResult = await ref
        .read(collectionRepositoryProvider)
        .getCollectionsForPage(page.id);
    latestCollections = colResult.valueOrNull ?? assignedCollections;
  } catch (_) {}

  if (latestCollections.isNotEmpty) {
    Map<String, List<entity.Page>> latestNotes = notesByCollection;
    try {
      latestNotes = await ref.read(listPagesMapProvider.future);
    } catch (_) {}
    for (final col in latestCollections) {
      final duplicate = findDuplicateNoteInCollection(
        latestNotes[col.id] ?? const <entity.Page>[],
        newName,
        excludePageId: page.id,
      );
      if (duplicate != null) {
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              'A note named "${duplicate.title}" already exists in "${col.name}"',
            ),
          ),
        );
        return false;
      }
    }
  }

  final pageResult = await ref.read(pageRepositoryProvider).getPage(page.id);
  final latestPage = pageResult.fold(
    (fetched) => fetched,
    (_) => page,
  );
  final updated = latestPage.copyWith(title: newName);
  final result = await ref.read(updatePageUseCaseProvider)(updated);
  return result.fold(
    (_) {
      ref.invalidate(pageProvider(page.id));
      ref.invalidate(allPagesProvider);
      ref.invalidate(recentPagesProvider);
      ref.invalidate(favoritePagesProvider);
      ref.invalidate(listPagesMapProvider);
      ref.invalidate(pageCollectionsFutureProvider(page.id));
      return true;
    },
    (failure) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Failed to rename note: ${failure.message}')),
      );
      return false;
    },
  );
}

/// Confirms and moves [page] to Trash, closing any open desktop editor tab and
/// refreshing related providers.
Future<bool> confirmAndDeleteNote(
  BuildContext context,
  WidgetRef ref,
  entity.Page page,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final displayTitle = page.title.isEmpty ? 'Untitled' : page.title;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Delete note?'),
      content: Text('Move "$displayTitle" to Trash?'),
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

  if (confirmed != true || !context.mounted) return false;

  final canTrash = await SyncGuardDialog.ensureNotSyncing(
    context,
    ref,
    actionDescription: 'move this note to Trash',
  );
  if (!canTrash) return false;

  final latestResult = await ref.read(pageRepositoryProvider).getPage(page.id);
  final latestPage = latestResult.fold((fetched) => fetched, (_) => page);
  final unpublishedOk =
      await ref.read(publishControllerProvider).unpublishIfPublished(latestPage);

  final result = await ref.read(deletePageUseCaseProvider)(page.id);
  return result.fold(
    (_) {
      ref.read(desktopEditorTabsProvider.notifier).closeTab(page.id);
      ref.invalidate(allPagesProvider);
      ref.invalidate(recentPagesProvider);
      ref.invalidate(favoritePagesProvider);
      ref.invalidate(deletedPagesProvider);
      ref.invalidate(listPagesMapProvider);
      ref.invalidate(pageProvider(page.id));
      ref.invalidate(pageCollectionsFutureProvider(page.id));
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            unpublishedOk
                ? 'Moved "$displayTitle" to Trash'
                : 'Moved "$displayTitle" to Trash, but could not remove its published web link.',
          ),
        ),
      );
      return true;
    },
    (failure) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Failed to delete note: ${failure.message}')),
      );
      return false;
    },
  );
}
