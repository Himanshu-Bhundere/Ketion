import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ketion/features/collections/presentation/providers/collection_providers.dart';
import 'package:ketion/features/home/presentation/pages/home_page.dart';
import 'package:ketion/features/reminders/presentation/providers/reminder_providers.dart';

void main() {
  group('HomePage.greetingForTime', () {
    test('returns Good morning from 05:00 to 11:59 local time', () {
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 5, 0)),
        'Good morning',
      );
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 11, 59)),
        'Good morning',
      );
    });

    test('returns Good afternoon from 12:00 to 16:59 local time', () {
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 12, 0)),
        'Good afternoon',
      );
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 16, 59)),
        'Good afternoon',
      );
    });

    test('returns Good evening from 17:00 to 20:59 local time', () {
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 17, 0)),
        'Good evening',
      );
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 20, 59)),
        'Good evening',
      );
    });

    test('returns Good night from 21:00 to 04:59 local time', () {
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 21, 0)),
        'Good night',
      );
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 23, 59)),
        'Good night',
      );
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 0, 0)),
        'Good night',
      );
      expect(
        HomePage.greetingForTime(DateTime(2026, 12, 18, 4, 59)),
        'Good night',
      );
    });
  });

  group('HomePage widget greeting', () {
    Widget buildHome(DateTime Function() nowProvider) {
      return ProviderScope(
        overrides: [
          todayRemindersProvider.overrideWith((ref) => Stream.value(const [])),
          collectionsFutureProvider.overrideWith((ref) async => const []),
          listPagesMapProvider.overrideWith((ref) async => const {}),
        ],
        child: MaterialApp(
          home: HomePage(nowProvider: nowProvider),
        ),
      );
    }

    testWidgets('displays greeting matching local time', (tester) async {
      await tester.pumpWidget(buildHome(() => DateTime(2026, 12, 18, 9, 30)));
      await tester.pumpAndSettle();
      expect(find.text('Good morning'), findsOneWidget);

      await tester.pumpWidget(buildHome(() => DateTime(2026, 12, 18, 13, 30)));
      await tester.pumpAndSettle();
      expect(find.text('Good afternoon'), findsOneWidget);

      await tester.pumpWidget(buildHome(() => DateTime(2026, 12, 18, 18, 15)));
      await tester.pumpAndSettle();
      expect(find.text('Good evening'), findsOneWidget);

      await tester.pumpWidget(buildHome(() => DateTime(2026, 12, 18, 22, 45)));
      await tester.pumpAndSettle();
      expect(find.text('Good night'), findsOneWidget);
      expect(find.text('Recently Viewed'), findsNothing);
      expect(find.text('Today\'s Schedule'), findsOneWidget);
      expect(find.text('Pages'), findsOneWidget);
    });

    testWidgets('updates greeting automatically when time crosses boundary',
        (tester) async {
      var simulatedNow = DateTime(2026, 12, 18, 11, 59);
      await tester.pumpWidget(buildHome(() => simulatedNow));
      await tester.pumpAndSettle();
      expect(find.text('Good morning'), findsOneWidget);

      simulatedNow = DateTime(2026, 12, 18, 12, 0);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('Good afternoon'), findsOneWidget);
    });

    testWidgets('updates greeting on app resume lifecycle event',
        (tester) async {
      var simulatedNow = DateTime(2026, 12, 18, 16, 55);
      await tester.pumpWidget(buildHome(() => simulatedNow));
      await tester.pumpAndSettle();
      expect(find.text('Good afternoon'), findsOneWidget);

      simulatedNow = DateTime(2026, 12, 18, 21, 5);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Good night'), findsOneWidget);
      expect(find.text('Recently Viewed'), findsNothing);
      expect(find.text('Today\'s Schedule'), findsOneWidget);
      expect(find.text('Pages'), findsOneWidget);
    });
  });
}
