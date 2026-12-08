import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import '../../../../blocks/domain/entities/block.dart';
import '../../../domain/models/block_data_models.dart';
import '../players/ketion_audio_player.dart';

class AudioBlockWidget extends StatelessWidget {
  final Block block;
  final ValueChanged<Block> onUpdate;
  final AudioPlayer Function()? playerFactory;

  const AudioBlockWidget({
    super.key,
    required this.block,
    required this.onUpdate,
    this.playerFactory,
  });

  AudioBlockData _parseData() {
    try {
      final Map<String, dynamic> json =
          Map<String, dynamic>.from(jsonDecode(block.data) as Map);
      json['runtimeType'] = 'audio';
      return BlockDataModel.fromJson(json) as AudioBlockData;
    } catch (_) {
      return const BlockDataModel.audio(attachmentId: '') as AudioBlockData;
    }
  }

  @override
  Widget build(BuildContext context) {
    final blockData = _parseData();
    return KetionAudioPlayerComponent(
      attachmentId: blockData.attachmentId,
      caption: blockData.caption,
      playerFactory: playerFactory,
    );
  }
}
