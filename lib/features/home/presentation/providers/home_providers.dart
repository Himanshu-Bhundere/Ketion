import 'package:flutter_riverpod/flutter_riverpod.dart';

final activePageIdProvider = StateProvider<String?>((ref) => null);

/// Tracks which page IDs are expanded in the Notion-style page tree on both
/// mobile/tablet Home and the Windows desktop sidebar.
final expandedPageIdsProvider = StateProvider<Set<String>>((ref) => <String>{});

/// Tracks whether the top-level Pages/Home list section is expanded.
final homePagesSectionExpandedProvider = StateProvider<bool>((ref) => true);
