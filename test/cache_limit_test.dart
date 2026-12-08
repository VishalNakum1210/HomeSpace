import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homespace/data/homespace_api_client.dart';
import 'package:homespace/data/local_home_repository.dart';
import 'package:homespace/data/snapshot_store.dart';
import 'package:homespace/domain/models.dart';
import 'package:homespace/services/cache_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('homespace_cache_limit_test');
    CacheService.customCacheDir = Directory('${tempDir.path}/cache')
      ..createSync(recursive: true);
  });

  tearDown(() {
    CacheService.customCacheDir = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('400 MB Cache Cap & Local Media Cleanup', () {
    test('CacheService enforces 400 MB default cap and LRU eviction priority', () async {
      expect(CacheService.maxCacheBytes, 400 * 1024 * 1024);
      expect(CacheService.targetCacheBytes, 320 * 1024 * 1024);

      final cacheDir = await CacheService.getManagedCacheDirectory();
      final shareDir = await CacheService.getShareTempDirectory();

      // Expired share file (> 1h old) should be purged even before size threshold.
      final oldShare = File('${shareDir.path}/share_old_video.mp4')
        ..writeAsBytesSync(List<int>.filled(4096, 1));
      oldShare.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 2)));

      // Active preview/thumb files with staggered timestamps.
      final oldPreview = File('${cacheDir.path}/preview_old.webp')
        ..writeAsBytesSync(List<int>.filled(6000, 2));
      oldPreview.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 40)));

      final newPreview = File('${cacheDir.path}/preview_new.webp')
        ..writeAsBytesSync(List<int>.filled(6000, 3));
      newPreview.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));

      final oldThumb = File('${cacheDir.path}/thumb_keep.webp')
        ..writeAsBytesSync(List<int>.filled(2000, 4));
      oldThumb.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 50)));

      // Enforce a tight 10 KB cap (target 8 KB) to verify priority & LRU order:
      // 1) oldShare deleted by age
      // 2) oldPreview (priority 1, oldest) deleted before newPreview & before thumb_keep (priority 2)
      await CacheService.enforceCacheLimit(maxBytes: 10000, targetBytes: 8000);

      expect(oldShare.existsSync(), isFalse);
      expect(oldPreview.existsSync(), isFalse);
      expect(newPreview.existsSync(), isTrue);
      expect(oldThumb.existsSync(), isTrue);
      expect(await CacheService.getCacheSizeBytes(), lessThanOrEqualTo(8000));
    });

    test('cleanupShareTemp removes share_tmp artifacts', () async {
      final shareDir = await CacheService.getShareTempDirectory();
      final tmp = File('${shareDir.path}/share_123.mp4')
        ..writeAsBytesSync(List<int>.filled(2048, 7));
      expect(tmp.existsSync(), isTrue);

      final reclaimed = await CacheService.cleanupShareTemp();
      expect(reclaimed, 2048);
      expect(tmp.existsSync(), isFalse);
    });

    test('Permanent delete cleans up homespace/local_media files but never deletes gallery originals', () async {
      final managedDir = Directory('${tempDir.path}/homespace/local_media')
        ..createSync(recursive: true);
      final galleryDir = Directory('${tempDir.path}/DCIM/Camera')
        ..createSync(recursive: true);

      final managedFile = File('${managedDir.path}/media-1_clip.mp4')
        ..writeAsBytesSync(List<int>.filled(2048, 1));
      final galleryFile = File('${galleryDir.path}/IMG_001.jpg')
        ..writeAsBytesSync(List<int>.filled(2048, 2));

      final repo = LocalHomeRepository(store: MemorySnapshotStore());
      addTearDown(repo.dispose);
      await repo.initialize();

      await repo.addMedia(
        MediaItem(
          id: 'media-managed-1',
          asset: managedFile.path,
          title: 'clip.mp4',
          category: 'Videos',
          takenAt: DateTime.now(),
          kind: MediaKind.video,
        ),
      );
      await repo.addMedia(
        MediaItem(
          id: 'media-gallery-1',
          asset: galleryFile.path,
          title: 'IMG_001.jpg',
          category: 'Camera',
          takenAt: DateTime.now(),
          kind: MediaKind.photo,
        ),
      );

      await repo.moveManyToTrash(['media-managed-1', 'media-gallery-1']);
      await repo.deleteManyPermanently(['media-managed-1', 'media-gallery-1']);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(managedFile.existsSync(), isFalse);
      expect(galleryFile.existsSync(), isTrue);
    });

    test('syncWithServer removes redundant homespace/local_media duplicate once synced', () async {
      final managedDir = Directory('${tempDir.path}/homespace/local_media')
        ..createSync(recursive: true);
      final managedFile = File('${managedDir.path}/media-local-1_photo.jpg')
        ..writeAsBytesSync(List<int>.filled(1024, 9));

      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/media') {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 'remote-photo-1',
                  'filename': 'photo.jpg',
                  'kind': 'photo',
                  'takenAt': '2026-11-20T10:00:00.000Z',
                  'size': 1024,
                  'mimeType': 'image/jpeg',
                },
              ],
              'total': 1,
            }),
            200,
          );
        }
        if (request.url.path == '/api/trash') {
          return http.Response(jsonEncode({'items': []}), 200);
        }
        if (request.url.path == '/api/albums') {
          return http.Response(jsonEncode({'albums': []}), 200);
        }
        return http.Response('{}', 404);
      });

      final repo = LocalHomeRepository(
        store: MemorySnapshotStore(),
        apiClient: HomeSpaceApiClient(client: mockClient),
      );
      addTearDown(repo.dispose);
      await repo.initialize();

      await repo.initForAuthenticatedUser(
        userId: 'user-vishal',
        name: 'Vishal',
        avatarTone: AvatarTone.blue,
        clearDemoSeed: true,
      );
      await repo.addMedia(
        MediaItem(
          id: 'media-local-1',
          asset: managedFile.path,
          title: 'photo.jpg',
          category: 'Camera',
          takenAt: DateTime.utc(2026, 11, 20),
        ),
      );

      await repo.syncWithServer(
        serverUri: Uri.parse('http://127.0.0.1:8888'),
        token: 'jwt-vishal',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(managedFile.existsSync(), isFalse);
      final synced = repo.mediaById('remote-photo-1');
      expect(synced, isNotNull);
      expect(synced!.asset.startsWith('http://127.0.0.1:8888/api/media/'), isTrue);
    });
  });
}
