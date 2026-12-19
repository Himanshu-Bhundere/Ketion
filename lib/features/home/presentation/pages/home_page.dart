import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ketion/core/presentation/widgets/skeleton_loader.dart';
import 'package:ketion/core/theme/app_spacing.dart';
import 'package:ketion/core/theme/app_typography.dart';
import 'package:ketion/core/theme/breakpoints.dart';
import 'package:ketion/features/home/presentation/providers/desktop_tabs_provider.dart';
import 'package:ketion/features/pages/presentation/widgets/list_dialogs.dart';
import 'package:ketion/features/pages/presentation/widgets/page_tree_section.dart';
import 'package:ketion/features/reminders/domain/models/reminder_kind.dart'
    as ketion_kind;
import 'package:ketion/features/reminders/domain/usecases/resolve_reminder_usecase.dart'
    as ketion_resolve;
import 'package:ketion/features/reminders/presentation/providers/reminder_providers.dart';
import 'package:ketion/features/reminders/presentation/utils/reminder_display_formatter.dart';

class HomePage extends ConsumerStatefulWidget {
  final DateTime Function()? nowProvider;

  const HomePage({
    super.key,
    this.nowProvider,
  });

  /// Returns a greeting matching the local hour of [dateTime]:
  /// - 05:00–11:59 -> 'Good morning'
  /// - 12:00–16:59 -> 'Good afternoon'
  /// - 17:00–20:59 -> 'Good evening'
  /// - 21:00–04:59 -> 'Good night'
  static String greetingForTime(DateTime dateTime) {
    final hour = dateTime.toLocal().hour;
    if (hour >= 5 && hour < 12) {
      return 'Good morning';
    } else if (hour >= 12 && hour < 17) {
      return 'Good afternoon';
    } else if (hour >= 17 && hour < 21) {
      return 'Good evening';
    } else {
      return 'Good night';
    }
  }

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with WidgetsBindingObserver {
  Timer? _greetingTimer;
  late String _greeting;

  DateTime _currentTime() => (widget.nowProvider ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _greeting = HomePage.greetingForTime(_currentTime());
    WidgetsBinding.instance.addObserver(this);
    _greetingTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _refreshGreeting(),
    );
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nowProvider != widget.nowProvider) {
      _refreshGreeting();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshGreeting();
    }
  }

  void _refreshGreeting() {
    final nextGreeting = HomePage.greetingForTime(_currentTime());
    if (nextGreeting != _greeting && mounted) {
      setState(() {
        _greeting = nextGreeting;
      });
    }
  }

  @override
  void dispose() {
    _greetingTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final greeting = HomePage.greetingForTime(_currentTime());
    _greeting = greeting;

    return Scaffold(
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverAppBar(
              floating: true,
              title: Text(greeting),
              centerTitle: false,
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.lg,
              ),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  const PageTreeSection(headerLabel: 'Pages'),
                  const SizedBox(height: AppSpacing.xxl),
                  _buildRemindersSection(context),
                ]),
              ),
            ),
          ],
        ),
      ),
      floatingActionButton:
          MediaQuery.of(context).size.width < AppBreakpoints.medium
              ? FloatingActionButton(
                  heroTag: 'home_fab',
                  tooltip: 'New note',
                  onPressed: () async {
                    final page =
                        await showCreateListAndNoteDialog(context, ref);
                    if (page != null && context.mounted) {
                      openEditorNote(context, ref, page.id);
                    }
                  },
                  child: const Icon(Icons.add),
                )
              : null,
    );
  }

  Widget _buildRemindersSection(BuildContext context) {
    final remindersAsync = ref.watch(todayRemindersProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Today\'s Schedule', style: AppTypography.title),
        const SizedBox(height: AppSpacing.lg),
        remindersAsync.when(
          data: (reminders) {
            if (reminders.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 16.0),
                child: Text('No schedule for today.'),
              );
            }
            return Column(
              children: reminders.map((reminder) {
                final isAlarm = reminder.kind == ketion_kind.ReminderKind.alarm;
                return Card(
                  elevation: 0,
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  margin: const EdgeInsets.only(bottom: 8.0),
                  child: ListTile(
                    leading: Icon(
                      isAlarm ? Icons.alarm : Icons.notifications_active,
                    ),
                    title: Text(reminder.title),
                    subtitle: Text(
                      ReminderDisplayFormatter.formatDueLabel(
                        context,
                        reminder.reminderTime,
                      ),
                    ),
                    trailing: isAlarm
                        ? IconButton(
                            icon: const Icon(Icons.delete_outline),
                            tooltip: 'Delete alarm',
                            onPressed: () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: const Text('Delete Alarm'),
                                  content: const Text(
                                    'Are you sure you want to delete this alarm?',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: const Text('Cancel'),
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      child: const Text('Delete'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirmed == true) {
                                final deleteUseCase =
                                    ref.read(deleteReminderUseCaseProvider);
                                await deleteUseCase.execute(reminder.id);
                              }
                            },
                          )
                        : IconButton(
                            icon: const Icon(Icons.check_circle_outline),
                            tooltip: 'Complete',
                            onPressed: () async {
                              final resolveUseCase =
                                  ref.read(resolveReminderUseCaseProvider);
                              await resolveUseCase.execute(
                                reminderId: reminder.id,
                                action: ketion_resolve
                                    .ReminderResolutionAction.complete,
                                occurrenceTime: reminder.reminderTime,
                              );
                            },
                          ),
                  ),
                );
              }).toList(),
            );
          },
          loading: () => SkeletonLoader(
            width: double.infinity,
            height: 72,
            borderRadius: BorderRadius.circular(12),
          ),
          error: (e, st) => const Text('Failed to load schedule'),
        ),
      ],
    );
  }
}
