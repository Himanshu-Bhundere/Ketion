import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ketion/features/publish/data/services/publish_api_client.dart';
import 'package:ketion/features/publish/domain/models/publish_models.dart';

void main() {
  test('PublishConfig normalizes URL and defaults match Oracle setup', () {
    const config = PublishConfig(
      serverUrl: 'https://ketion-pages.duckdns.org///',
      apiKey: 'secret',
    );
    expect(config.normalizedServerUrl, 'https://ketion-pages.duckdns.org');
    expect(config.isConfigured, isTrue);
    expect(config.driveFallbackPercent, 85);
    expect(config.driveFallbackFileMb, 1024);
    expect(config.driveFallbackFileBytes, 1024 * 1024 * 1024);
    expect(config.autoUpdate, isTrue);
  });

  test('formatPublishBytes formats human-readable sizes', () {
    expect(formatPublishBytes(0), '0 B');
    expect(formatPublishBytes(512), '512 B');
    expect(formatPublishBytes(2048), '2.00 KB');
    expect(formatPublishBytes(5 * 1024 * 1024), '5.00 MB');
    expect(formatPublishBytes(2 * 1024 * 1024 * 1024), '2.00 GB');
  });

  test('PublishApiClient sends Bearer token and parses quota/publish/unpublish',
      () async {
    const config = PublishConfig(
      serverUrl: 'https://ketion-pages.duckdns.org',
      apiKey: 'my-test-key',
    );

    final mockClient = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer my-test-key');
      if (request.method == 'GET' && request.url.path == '/api/quota') {
        return http.Response(
          jsonEncode({
            'usedBytes': 1024,
            'limitBytes': 10240,
            'percentUsed': 10.0,
            'fileCount': 2,
            'pageCount': 1,
            'driveProxyConfigured': true,
          }),
          200,
        );
      }
      if (request.method == 'POST' && request.url.path == '/api/publish') {
        return http.Response(
          jsonEncode({
            'slug': 'a' * 43,
            'url': 'https://ketion-pages.duckdns.org/p/${'a' * 43}',
            'publishedAt': 1700000000000,
            'updatedAt': 1700000005000,
            'removedDriveFileIds': ['drive-1'],
          }),
          201,
        );
      }
      if (request.method == 'DELETE' &&
          request.url.path == '/api/publish/${'a' * 43}') {
        return http.Response(
          jsonEncode({'ok': true, 'removedDriveFileIds': ['drive-2']}),
          200,
        );
      }
      return http.Response('{"error":"not found"}', 404);
    });

    final client = PublishApiClient(client: mockClient);
    final quota = await client.getQuota(config);
    expect(quota.percentUsed, 10.0);
    expect(quota.driveProxyConfigured, isTrue);

    final result = await client.publishPage(config, {'pageId': 'p1'});
    expect(result.slug, 'a' * 43);
    expect(result.removedDriveFileIds, ['drive-1']);

    final removed = await client.unpublishPage(config, 'a' * 43);
    expect(removed, ['drive-2']);

    client.dispose();
  });
}
