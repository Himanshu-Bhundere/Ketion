import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import '../../../../media/presentation/providers/attachment_provider.dart';

class KetionAudioPlayerComponent extends ConsumerStatefulWidget {
  final String attachmentId;
  final String? caption;
  final AudioPlayer Function()? playerFactory;

  const KetionAudioPlayerComponent({
    super.key,
    required this.attachmentId,
    this.caption,
    this.playerFactory,
  });

  @override
  ConsumerState<KetionAudioPlayerComponent> createState() =>
      _KetionAudioPlayerComponentState();
}

class _KetionAudioPlayerComponentState
    extends ConsumerState<KetionAudioPlayerComponent> {
  AudioPlayer? _player;
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isInitialised = false;
  bool _isInitializing = false;
  String? _loadedPath;
  bool _isDragging = false;
  double _dragValue = 0.0;

  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<PlayerState>? _playerStateSub;

  @override
  void didUpdateWidget(covariant KetionAudioPlayerComponent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachmentId != widget.attachmentId) {
      unawaited(_disposePlayer());
    }
  }

  Future<void> _disposePlayer() async {
    await _durationSub?.cancel();
    await _positionSub?.cancel();
    await _playerStateSub?.cancel();
    _durationSub = null;
    _positionSub = null;
    _playerStateSub = null;

    final player = _player;
    _player = null;
    _loadedPath = null;
    _isInitialised = false;
    _isInitializing = false;
    _isPlaying = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _isDragging = false;
    _dragValue = 0.0;
    await player?.dispose();
  }

  Future<void> _initPlayer(String filePath) async {
    if (_isInitializing || (_isInitialised && _loadedPath == filePath)) {
      return;
    }

    if (_loadedPath != null && _loadedPath != filePath) {
      await _disposePlayer();
    }

    _isInitializing = true;
    final player = (widget.playerFactory ?? AudioPlayer.new)();

    try {
      _durationSub = player.durationStream.listen((duration) {
        if (!mounted || duration == null) return;
        setState(() {
          _duration = duration;
        });
      });

      _positionSub = player.positionStream.listen((pos) {
        if (!mounted || _isDragging) return;
        final resolvedDuration = player.duration;
        setState(() {
          if (resolvedDuration != null && resolvedDuration > Duration.zero) {
            _duration = resolvedDuration;
          }
          _position = pos;
        });
      });

      _playerStateSub = player.playerStateStream.listen((state) {
        if (!mounted) return;
        final resolvedDuration = player.duration;
        setState(() {
          if (resolvedDuration != null && resolvedDuration > Duration.zero) {
            _duration = resolvedDuration;
          }
          _isPlaying = state.playing;
          if (state.processingState == ProcessingState.completed) {
            _isPlaying = false;
            _position = Duration.zero;
            unawaited(player.seek(Duration.zero));
            unawaited(player.pause());
          }
        });
      });

      final initialDuration = await player.setFilePath(filePath);
      if (!mounted) {
        await player.dispose();
        return;
      }

      setState(() {
        _player = player;
        _loadedPath = filePath;
        _duration = initialDuration ?? player.duration ?? _duration;
        _isInitialised = true;
        _isInitializing = false;
      });
    } catch (_) {
      await _durationSub?.cancel();
      await _positionSub?.cancel();
      await _playerStateSub?.cancel();
      _durationSub = null;
      _positionSub = null;
      _playerStateSub = null;
      _isInitializing = false;
      await player.dispose();
    }
  }

  void _togglePlayback() {
    final player = _player;
    if (player == null) return;
    if (_isPlaying) {
      unawaited(player.pause());
    } else {
      unawaited(player.play());
    }
  }

  String _formatDuration(Duration d) {
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (d.inHours > 0) {
      return '${d.inHours}:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    unawaited(_durationSub?.cancel());
    unawaited(_positionSub?.cancel());
    unawaited(_playerStateSub?.cancel());
    unawaited(_player?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.attachmentId.isEmpty) {
      return const SizedBox(
        height: 60,
        child: Center(child: Text('Invalid audio block')),
      );
    }

    final attachmentAsync = ref.watch(attachmentProvider(widget.attachmentId));

    return attachmentAsync.when(
      data: (attachment) {
        if (attachment == null) {
          return const SizedBox(
            height: 60,
            child: Center(child: Text('Audio not found in database')),
          );
        }

        final pathAsync = ref.watch(attachmentPathProvider(attachment));

        return pathAsync.when(
          data: (localPath) {
            if (localPath == null || localPath.isEmpty) {
              return const SizedBox(
                height: 60,
                child: Center(child: Text('Audio file not available locally')),
              );
            }

            if ((!_isInitialised || _loadedPath != localPath) &&
                !_isInitializing) {
              unawaited(_initPlayer(localPath));
            }

            final totalMs = _duration.inMilliseconds;
            final currentMs = totalMs > 0
                ? _position.inMilliseconds.clamp(0, totalMs)
                : 0;
            final sliderValue = _isDragging
                ? _dragValue.clamp(0.0, 1.0)
                : (totalMs > 0 ? (currentMs / totalMs).clamp(0.0, 1.0) : 0.0);
            final displayPosition = _isDragging && totalMs > 0
                ? Duration(milliseconds: (_dragValue * totalMs).round())
                : _position;
            final canSeek = _isInitialised && totalMs > 0;

            return Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                side: BorderSide(color: Theme.of(context).dividerColor),
                borderRadius: BorderRadius.circular(8.0),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12.0,
                  vertical: 8.0,
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        _isPlaying ? Icons.pause_circle : Icons.play_circle,
                        size: 40,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      onPressed: _isInitialised ? _togglePlayback : null,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (widget.caption != null &&
                              widget.caption!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4.0),
                              child: Text(
                                widget.caption!,
                                style: Theme.of(context).textTheme.bodyMedium,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          Builder(
                            builder: (sliderContext) {
                              final slider = SliderTheme(
                                data: SliderThemeData(
                                  trackHeight: 2.0,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 6.0,
                                  ),
                                  overlayShape: const RoundSliderOverlayShape(
                                    overlayRadius: 12.0,
                                  ),
                                  activeTrackColor:
                                      Theme.of(sliderContext).colorScheme.primary,
                                  inactiveTrackColor: Theme.of(sliderContext)
                                      .colorScheme
                                      .surfaceContainerHighest,
                                ),
                                child: Slider(
                                  value: sliderValue,
                                  onChangeStart: canSeek
                                      ? (value) {
                                          setState(() {
                                            _isDragging = true;
                                            _dragValue = value.clamp(0.0, 1.0);
                                          });
                                        }
                                      : null,
                                  onChanged: canSeek
                                      ? (value) {
                                          final clamped = value.clamp(0.0, 1.0);
                                          setState(() {
                                            _isDragging = true;
                                            _dragValue = clamped;
                                            _position = Duration(
                                              milliseconds:
                                                  (clamped * totalMs).round(),
                                            );
                                          });
                                        }
                                      : null,
                                  onChangeEnd: canSeek
                                      ? (value) {
                                          final clamped = value.clamp(0.0, 1.0);
                                          final newPos = Duration(
                                            milliseconds:
                                                (clamped * totalMs).round(),
                                          );
                                          setState(() {
                                            _isDragging = false;
                                            _position = newPos;
                                          });
                                          unawaited(_player?.seek(newPos));
                                        }
                                      : null,
                                ),
                              );
                              return Overlay.maybeOf(sliderContext) != null
                                  ? slider
                                  : Overlay.wrap(child: slider);
                            },
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                _formatDuration(displayPosition),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              Text(
                                _formatDuration(_duration),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
          loading: () => const SizedBox(
            height: 60,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, st) => SizedBox(
            height: 60,
            child: Center(child: Text('Error loading audio path: $e')),
          ),
        );
      },
      loading: () => const SizedBox(
        height: 60,
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (e, st) => SizedBox(
        height: 60,
        child: Center(child: Text('Error loading audio metadata: $e')),
      ),
    );
  }
}
