import 'dart:io' as io;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

final attachmentExportServiceProvider = Provider<AttachmentExportService>((ref) {
  return AttachmentExportService();
});

class AttachmentExportService {
  Future<void> _copyFileWithProgress(
    io.File source,
    io.File destination,
    int totalBytes, {
    void Function(double progress, String stage)? onProgress,
  }) async {
    if (totalBytes <= 0 || onProgress == null) {
      await source.copy(destination.path);
      onProgress?.call(1.0, 'Saved');
      return;
    }

    final sink = destination.openWrite();
    var bytesWritten = 0;
    var lastReported = -1.0;
    try {
      await for (final chunk in source.openRead()) {
        sink.add(chunk);
        bytesWritten += chunk.length;
        final progress = (bytesWritten / totalBytes).clamp(0.0, 1.0);
        if (progress - lastReported >= 0.02 || progress == 1.0) {
          lastReported = progress;
          onProgress(progress, 'Saving to device...');
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  /// Saves or exports an attachment file from its local cache path to the user's device/gallery.
  /// On Desktop (Windows/macOS/Linux), opens a native Save File dialog.
  /// On Mobile (Android/iOS), opens the system Share sheet allowing saving to Photos/Files.
  Future<bool> saveAttachmentToDevice(
    String localFilePath, {
    String? fileName,
    Future<T> Function<T>(
      String title,
      Future<T> Function(void Function(double progress, String stage) report)
          task,
    )? runWithProgress,
  }) async {
    final file = io.File(localFilePath);
    if (!await file.exists()) {
      return false;
    }

    final name = fileName ?? p.basename(localFilePath);

    final isDesktop = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.linux);

    if (isDesktop) {
      try {
        final destinationPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Save attachment to device',
          fileName: name,
        );

        if (destinationPath == null) {
          // User cancelled
          return false;
        }

        final totalBytes = await file.length();
        final destinationFile = io.File(destinationPath);
        if (runWithProgress != null) {
          await runWithProgress(
            'Saving $name...',
            (report) => _copyFileWithProgress(
              file,
              destinationFile,
              totalBytes,
              onProgress: report,
            ),
          );
        } else {
          await file.copy(destinationPath);
        }
        return true;
      } catch (e) {
        debugPrint('Failed to save attachment on desktop: $e');
        return false;
      }
    } else {
      // Mobile platform: use Share sheet allowing saving to Gallery/Photos/Files
      try {
        if (runWithProgress != null) {
          await runWithProgress(
            'Preparing $name...',
            (report) async {
              report(0.5, 'Preparing file for export...');
              await Future<void>.delayed(Duration.zero);
              report(1.0, 'Ready');
            },
          );
        }
        final result = await SharePlus.instance.share(
          ShareParams(
            files: [XFile(localFilePath, name: name)],
            subject: name,
          ),
        );
        return result.status == ShareResultStatus.success;
      } catch (e) {
        debugPrint('Failed to export attachment on mobile: $e');
        return false;
      }
    }
  }
}
