import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide Page;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:ketion/core/utils/result.dart';
import 'package:ketion/features/assistive_ball/domain/services/assistive_ball_platform_service.dart';
import 'package:ketion/features/assistive_ball/presentation/providers/assistive_ball_provider.dart';
import 'package:ketion/features/assistive_ball/presentation/widgets/floating_note_view.dart';
import 'package:ketion/features/assistive_ball/presentation/widgets/root_assistive_ball_overlay.dart';
import 'package:ketion/features/blocks/domain/entities/block.dart';
import 'package:ketion/features/blocks/domain/usecases/get_page_blocks_usecase.dart';
import 'package:ketion/features/blocks/presentation/providers/block_providers.dart';
import 'package:ketion/features/editor/presentation/widgets/blocks/audio_block_widget.dart';
import 'package:ketion/features/media/data/repositories/attachment_repository_impl.dart';
import 'package:ketion/features/media/domain/entities/attachment.dart';
import 'package:ketion/features/media/domain/repositories/attachment_repository.dart';
import 'package:ketion/features/pages/domain/entities/page.dart';
import 'package:ketion/features/pages/domain/repositories/page_repository.dart';
import 'package:ketion/features/pages/presentation/providers/page_providers.dart';
import 'package:ketion/features/settings/domain/models/app_settings_model.dart';
import 'package:ketion/features/settings/domain/repositories/settings_repository.dart';
import 'package:ketion/features/settings/presentation/providers/settings_providers.dart';

class _FakePlatformService implements AssistiveBallPlatformService {
  @override
  bool get isSystemOverlaySupported => true;

  @override
  Future<bool> checkOverlayPermission() async => true;

  @override
  Future<bool> requestOverlayPermission() async => true;

  @override
  Future<void> showSystemOverlay({double? x, double? y}) async {}

  @override
  Future<void> hideSystemOverlay() async {}

  @override
  Future<void> updateSystemOverlayPosition(double x, double y) async {}

  @override
  void Function(double x, double y)? onPositionChanged;

  @override
  void Function()? onBallClicked;
}

class _FakeSettingsRepo implements SettingsRepository {
  AppSettingsModel _settings = const AppSettingsModel(assistiveBallEnabled: true);

  @override
  Future<AppSettingsModel> getSettings() async => _settings;

  @override
  Future<void> updateSettings(AppSettingsModel settings) async {
    _settings = settings;
  }
}

class _FakePageRepo extends Fake implements PageRepository {
  final Page page;
  _FakePageRepo(this.page);

  @override
  Future<Result<Page>> getPage(String id) async => Success(page);

  @override
  Future<Result<List<Page>>> getAllPages() async => Success([page]);
}

class _FakeGetPageBlocksUseCase extends Fake implements GetPageBlocksUseCase {
  final List<Block> blocks;
  _FakeGetPageBlocksUseCase(this.blocks);

  @override
  Future<Result<List<Block>>> call(String pageId) async => Success(blocks);
}

class _FakeAttachmentRepo extends Fake implements AttachmentRepository {
  final Attachment attachment;
  _FakeAttachmentRepo(this.attachment);

  @override
  Future<Attachment?> getAttachment(String id) async =>
      id == attachment.id ? attachment : null;

  @override
  Future<String> resolveAttachmentPath(Attachment attachment) async =>
      'audio.mp3';
}

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  final StreamController<Duration?> durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<Duration> positionController =
      StreamController<Duration>.broadcast();
  final StreamController<PlayerState> playerStateController =
      StreamController<PlayerState>.broadcast();

  Duration? _duration;
  final List<Duration> seekCalls = [];

  @override
  Duration? get duration => _duration;

  void emitDuration(Duration newDuration) {
    _duration = newDuration;
    durationController.add(newDuration);
  }

  @override
  Stream<Duration?> get durationStream => durationController.stream;

  @override
  Stream<Duration> get positionStream => positionController.stream;

  @override
  Stream<PlayerState> get playerStateStream => playerStateController.stream;

  @override
  Future<Duration?> setFilePath(
    String filePath, {
    dynamic tag,
    Duration? initialPosition,
    bool preload = true,
  }) async {
    return null;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (position != null) {
      seekCalls.add(position);
    }
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> dispose() async {
    await durationController.close();
    await positionController.close();
    await playerStateController.close();
  }
}

void main() {
  final now = DateTime.now();
  final testPage = Page(
    id: 'page-audio-1',
    title: 'Audio Note',
    createdAt: now,
    updatedAt: now,
  );
  final testAttachment = Attachment(
    id: 'att-audio-1',
    blockId: 'block-audio-1',
    mimeType: 'audio/mpeg',
    fileSize: 52120,
    localPath: 'audio.mp3',
    createdAt: now,
    updatedAt: now,
  );
  final testAudioBlock = Block(
    id: 'block-audio-1',
    pageId: testPage.id,
    type: 'audio',
    position: 1000.0,
    data: jsonEncode({
      'attachmentId': testAttachment.id,
      'caption': 'sample.mp3',
    }),
    createdAt: now,
    updatedAt: now,
  );

  Future<void> pumpOverlayAudioPreview(
    WidgetTester tester, {
    required bool isStandalone,
  }) async {
    final container = ProviderContainer(
      overrides: [
        assistiveBallPlatformServiceProvider
            .overrideWithValue(_FakePlatformService()),
        settingsRepositoryProvider.overrideWithValue(_FakeSettingsRepo()),
        pageRepositoryProvider.overrideWithValue(_FakePageRepo(testPage)),
        getPageBlocksUseCaseProvider
            .overrideWithValue(_FakeGetPageBlocksUseCase([testAudioBlock])),
        attachmentRepositoryProvider
            .overrideWithValue(_FakeAttachmentRepo(testAttachment)),
      ],
    );
    addTearDown(container.dispose);

    container.read(assistiveBallProvider.notifier).openFloatingNote(
          pageId: testPage.id,
          isStandalone: isStandalone,
        );

    // Mount RootAssistiveBallOverlay in MaterialApp.builder (above Navigator/Overlay),
    // matching lib/main.dart.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          builder: (context, child) {
            return RootAssistiveBallOverlay(
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(FloatingNoteView), findsOneWidget);
    expect(find.text('sample.mp3'), findsOneWidget);
    expect(find.byIcon(Icons.play_circle), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    expect(tester.getSize(find.byType(Slider)).height, lessThan(80.0));
    expect(tester.getSize(find.byType(Card)).height, lessThan(140.0));
    expect(tester.takeException(), isNull);
  }

  group('Assistive Ball Audio Preview Overlay Tests', () {
    testWidgets(
        'standalone overlay note preview renders audio Slider without missing Overlay error',
        (tester) async {
      await pumpOverlayAudioPreview(tester, isStandalone: true);
    });

    testWidgets(
        'in-app overlay note preview renders audio Slider without missing Overlay error',
        (tester) async {
      await pumpOverlayAudioPreview(tester, isStandalone: false);
    });

    testWidgets(
        'AudioBlockWidget delegates to shared player with caption, durationStream, and scrubbing',
        (tester) async {
      final fakePlayer = _FakeAudioPlayer();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            attachmentRepositoryProvider
                .overrideWithValue(_FakeAttachmentRepo(testAttachment)),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: AudioBlockWidget(
                block: testAudioBlock,
                onUpdate: (_) {},
                playerFactory: () => fakePlayer,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      fakePlayer.emitDuration(const Duration(minutes: 2, seconds: 15));
      await tester.pumpAndSettle();

      expect(find.text('sample.mp3'), findsOneWidget);
      expect(find.text('02:15'), findsOneWidget);

      await tester.drag(find.byType(Slider), const Offset(150, 0));
      await tester.pumpAndSettle();

      expect(fakePlayer.seekCalls, isNotEmpty);
      expect(fakePlayer.seekCalls.last, greaterThan(Duration.zero));
    });
  });
}
