import 'package:flutter/material.dart';
import '../../../../core/utils/result.dart';
import '../../domain/models/editor_open_target.dart';
import 'block_editor_widget.dart';
import 'super_editor_host.dart';

class KetionEditorHost extends StatefulWidget {
  final String pageId;
  final bool focusTitle;
  final Future<Result<void>> Function(String) onTitleChanged;
  final Future<Result<void>> Function(String) onIconChanged;
  final Future<Result<void>> Function(String?)? onCoverChanged;
  final Future<Result<void>> Function(double)? onCoverPositionChanged;
  final EditorOpenTarget? openTarget;
  final ScrollController? scrollController;
  final bool isKeyboardVisible;

  const KetionEditorHost({
    super.key,
    required this.pageId,
    required this.onTitleChanged,
    required this.onIconChanged,
    this.onCoverChanged,
    this.onCoverPositionChanged,
    this.focusTitle = false,
    this.openTarget,
    this.scrollController,
    this.isKeyboardVisible = false,
  });

  // Development-only migration switch.
  static const bool useSuperEditor = true;

  @override
  State<KetionEditorHost> createState() => KetionEditorHostState();
}

class KetionEditorHostState extends State<KetionEditorHost> {
  final GlobalKey<SuperEditorHostState> _superEditorKey = GlobalKey();

  Future<void> flush() async {
    await _superEditorKey.currentState?.flush();
  }

  @override
  Widget build(BuildContext context) {
    if (KetionEditorHost.useSuperEditor) {
      return SuperEditorHost(
        key: _superEditorKey,
        pageId: widget.pageId,
        focusTitle: widget.focusTitle,
        onTitleChanged: widget.onTitleChanged,
        onIconChanged: widget.onIconChanged,
        onCoverChanged: widget.onCoverChanged,
        onCoverPositionChanged: widget.onCoverPositionChanged,
        openTarget: widget.openTarget,
        scrollController: widget.scrollController,
        isKeyboardVisible: widget.isKeyboardVisible,
      );
    } else {
      return BlockEditorWidget(
        pageId: widget.pageId,
        focusTitle: widget.focusTitle,
        onTitleChanged: widget.onTitleChanged,
        onIconChanged: widget.onIconChanged,
        onCoverChanged: widget.onCoverChanged,
        onCoverPositionChanged: widget.onCoverPositionChanged,
      );
    }
  }
}
