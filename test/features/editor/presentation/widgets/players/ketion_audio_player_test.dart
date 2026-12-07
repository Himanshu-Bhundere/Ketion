import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:ketion/features/editor/presentation/widgets/players/ketion_audio_player.dart';
import 'package:ketion/features/media/data/repositories/attachment_repository_impl.dart';
import 'package:ketion/features/media/domain/entities/attachment.dart';
import 'package:ketion/features/media/domain/repositories/attachment_repository.dart';

class _FakeAttachmentRepository extends Fake implements AttachmentRepository {
  final Attachment attachment;
  final String localPath;

  _FakeAttachmentRepository({
    required this.attachment,
    required this.localPath,
  });

  @override
  Future<Attachment?> getAttachment(String id) async {
    return id == attachment.id ? attachment : null;
  }

  @override
  Future<String> resolveAttachmentPath(Attachment attachment) async {
    return localPath;
  }
}

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  final StreamController<Duration?> durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<Duration> positionController =
      StreamController<Duration>.broadcast();
  final StreamController<PlayerState> playerStateController =
      StreamController<PlayerState>.broadcast();

  Duration? _duration;
  final Duration? initialSetFilePathDuration;
  final List<Duration> seekCalls = [];
  bool disposed = false;

  _FakeAudioPlayer({this.initialSetFilePathDuration});

  @override
  Duration? get duration => _duration;

  void emitDuration(Duration? newDuration) {
    _duration = newDuration;
    durationController.add(newDuration);
  }

  void emitPosition(Duration newPosition) {
    positionController.add(newPosition);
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
    _duration = initialSetFilePathDuration;
    return initialSetFilePathDuration;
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
    disposed = true;
    await durationController.close();
    await positionController.close();
    await playerStateController.close();
  }
}

void main() {
  testWidgets(
      'displays total duration from durationStream and seeks on Slider drag',
      (tester) async {
    final now = DateTime.now();
    final attachment = Attachment(
      id: 'att-audio-1',
      blockId: 'block-1',
      mimeType: 'audio/mpeg',
      fileSize: 1024,
      localPath: 'audio.mp3',
      createdAt: now,
      updatedAt: now,
    );
    final fakePlayer = _FakeAudioPlayer(
      // Simulate just_audio_windows returning null on setFilePath before durationStream fires
      initialSetFilePathDuration: null,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          attachmentRepositoryProvider.overrideWithValue(
            _FakeAttachmentRepository(
              attachment: attachment,
              localPath: 'audio.mp3',
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: KetionAudioPlayerComponent(
              attachmentId: 'att-audio-1',
              playerFactory: () => fakePlayer,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Emit total duration asynchronously as Windows/platform backends do after load
    fakePlayer.emitDuration(const Duration(minutes: 1, seconds: 30));
    fakePlayer.emitPosition(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(find.text('01:30'), findsOneWidget);
    expect(find.text('00:02'), findsOneWidget);

    final sliderFinder = find.byType(Slider);
    expect(sliderFinder, findsOneWidget);

    // Drag the slider horizontally toward the middle/right to seek
    await tester.drag(sliderFinder, const Offset(150, 0));
    await tester.pumpAndSettle();

    expect(fakePlayer.seekCalls, isNotEmpty);
    expect(fakePlayer.seekCalls.last, greaterThan(const Duration(seconds: 2)));
  });
}
