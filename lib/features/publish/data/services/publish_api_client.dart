import 'dart:convert';
import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../domain/models/publish_models.dart';

class PublishApiException implements Exception {
  final int statusCode;
  final String message;

  const PublishApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class PublishStorageFullException extends PublishApiException {
  const PublishStorageFullException(String message) : super(507, message);
}

class PublishApiClient {
  final http.Client _client;

  PublishApiClient({http.Client? client}) : _client = client ?? http.Client();

  Map<String, String> _authHeaders(PublishConfig config) => {
        'Authorization': 'Bearer ${config.apiKey.trim()}',
      };

  Uri _uri(PublishConfig config, String path) =>
      Uri.parse('${config.normalizedServerUrl}$path');

  String _extractError(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic> && decoded['error'] is String) {
        return decoded['error'] as String;
      }
    } catch (_) {}
    return 'Server error (HTTP $statusCode)';
  }

  Future<PublishQuota> getQuota(PublishConfig config) async {
    final response = await _client
        .get(_uri(config, '/api/quota'), headers: _authHeaders(config))
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw PublishApiException(
        response.statusCode,
        _extractError(response.body, response.statusCode),
      );
    }
    return PublishQuota.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  Future<Map<String, ExistingMediaMatch>> checkMediaChecksums(
    PublishConfig config,
    List<String> checksums,
  ) async {
    if (checksums.isEmpty) return const {};
    final response = await _client
        .post(
          _uri(config, '/api/media/check'),
          headers: {
            ..._authHeaders(config),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'checksums': checksums}),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw PublishApiException(
        response.statusCode,
        _extractError(response.body, response.statusCode),
      );
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final rawFound = decoded['found'];
    final results = <String, ExistingMediaMatch>{};
    if (rawFound is Map<String, dynamic>) {
      for (final entry in rawFound.entries) {
        if (entry.value is Map<String, dynamic>) {
          results[entry.key] = ExistingMediaMatch.fromJson(
            entry.value as Map<String, dynamic>,
          );
        }
      }
    }
    return results;
  }

  Future<String> uploadLocalFile(
    PublishConfig config, {
    required String localPath,
    required String fileName,
    required String mimeType,
    required String sha256,
    void Function(double progress)? onProgress,
  }) async {
    if (kIsWeb) {
      throw const PublishApiException(
        400,
        'Local file publishing is not supported on web builds.',
      );
    }
    final file = io.File(localPath);
    if (!await file.exists()) {
      throw PublishApiException(404, 'File not found locally: $fileName');
    }
    final totalLength = await file.length();
    final request = http.StreamedRequest(
      'PUT',
      _uri(config, '/api/media/upload'),
    );
    request.headers.addAll({
      ..._authHeaders(config),
      'Content-Type': mimeType.isEmpty ? 'application/octet-stream' : mimeType,
      'x-file-name': Uri.encodeComponent(fileName),
      'x-sha256': sha256,
    });
    request.contentLength = totalLength;

    final responseFuture = _client.send(request);
    var sent = 0;
    var lastProgress = -1.0;
    onProgress?.call(0.0);

    try {
      await for (final chunk in file.openRead()) {
        request.sink.add(chunk);
        sent += chunk.length;
        if (totalLength > 0) {
          final progress = (sent / totalLength).clamp(0.0, 1.0);
          if (progress == 1.0 || progress - lastProgress >= 0.02) {
            lastProgress = progress;
            onProgress?.call(progress);
          }
        }
      }
      await request.sink.close();
    } catch (e) {
      await request.sink.close().catchError((_) {});
      throw PublishApiException(500, 'Upload stream failed: $e');
    }

    final streamedResponse = await responseFuture;
    final body = await streamedResponse.stream.bytesToString();
    if (streamedResponse.statusCode == 507) {
      throw PublishStorageFullException(
        _extractError(body, streamedResponse.statusCode),
      );
    }
    if (streamedResponse.statusCode != 200 &&
        streamedResponse.statusCode != 201) {
      throw PublishApiException(
        streamedResponse.statusCode,
        _extractError(body, streamedResponse.statusCode),
      );
    }
    onProgress?.call(1.0);
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    return decoded['mediaId'] as String;
  }

  Future<String> registerGoogleDriveMedia(
    PublishConfig config, {
    required String driveFileId,
    required String mimeType,
    required String fileName,
    required int sizeBytes,
    String? sha256,
  }) async {
    final response = await _client
        .post(
          _uri(config, '/api/media/gdrive'),
          headers: {
            ..._authHeaders(config),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'driveFileId': driveFileId,
            'mimeType': mimeType,
            'fileName': fileName,
            'sizeBytes': sizeBytes,
            if (sha256 != null && sha256.isNotEmpty) 'sha256': sha256,
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw PublishApiException(
        response.statusCode,
        _extractError(response.body, response.statusCode),
      );
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return decoded['mediaId'] as String;
  }

  Future<PublishedPageResult> publishPage(
    PublishConfig config,
    Map<String, dynamic> payload,
  ) async {
    final response = await _client
        .post(
          _uri(config, '/api/publish'),
          headers: {
            ..._authHeaders(config),
            'Content-Type': 'application/json',
          },
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw PublishApiException(
        response.statusCode,
        _extractError(response.body, response.statusCode),
      );
    }
    return PublishedPageResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  Future<List<String>> unpublishPage(
    PublishConfig config,
    String slug,
  ) async {
    final response = await _client
        .delete(
          _uri(config, '/api/publish/${Uri.encodeComponent(slug)}'),
          headers: _authHeaders(config),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 404) {
      return const [];
    }
    if (response.statusCode != 200) {
      throw PublishApiException(
        response.statusCode,
        _extractError(response.body, response.statusCode),
      );
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final raw = decoded['removedDriveFileIds'];
    return raw is List ? raw.whereType<String>().toList() : const [];
  }

  void dispose() {
    _client.close();
  }
}
