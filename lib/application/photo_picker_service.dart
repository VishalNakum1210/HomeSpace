import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mime/mime.dart';
import 'package:path_provider/path_provider.dart';

import '../data/http_remote_repositories.dart';
import '../domain/models.dart';
import '../domain/repositories.dart';
import '../pages/library_widgets.dart';
import '../pages/uploads_page.dart';
import '../widgets/app_lock_overlay.dart';
import 'device_media_service.dart';
import 'frontend_session.dart';
import 'home_scope.dart';

class PhotoPickerHelper {
  static final ImagePicker _picker = ImagePicker();

  static Future<void> showAddOptions(
    BuildContext context, {
    String? targetAlbumId,
  }) async {
    final repository = HomeScope.of(context);
    final session = FrontendSessionScope.maybeOf(context);

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: Colors.grey.withAlpha(80),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  targetAlbumId != null ? 'Add to Album' : 'Add Memories',
                  style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 14),
                ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE8F5E9),
                    foregroundColor: Color(0xFF2E7D32),
                    child: Icon(Icons.photo_library_rounded),
                  ),
                  title: const Text('Choose from gallery'),
                  subtitle: const Text('Upload photos from this device'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    pickFromGallery(
                      context,
                      repository: repository,
                      session: session,
                      targetAlbumId: targetAlbumId,
                    );
                  },
                ),
                ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE3F2FD),
                    foregroundColor: Color(0xFF1565C0),
                    child: Icon(Icons.camera_alt_rounded),
                  ),
                  title: const Text('Take a photo'),
                  subtitle: const Text('Capture a moment right now'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    takePhoto(
                      context,
                      repository: repository,
                      session: session,
                      targetAlbumId: targetAlbumId,
                    );
                  },
                ),
                ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFFFF3E0),
                    foregroundColor: Color(0xFFE65100),
                    child: Icon(Icons.videocam_rounded),
                  ),
                  title: const Text('Choose videos'),
                  subtitle: const Text('Select one or more videos'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    pickVideo(
                      context,
                      repository: repository,
                      session: session,
                      targetAlbumId: targetAlbumId,
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static Future<void> pickFromGallery(
    BuildContext context, {
    required HomeRepository repository,
    FrontendSession? session,
    String? targetAlbumId,
  }) async {
    try {
      final images = await AppLockOverlay.runWithoutLock(
        () => _picker.pickMultiImage(),
      );
      if (images.isEmpty) return;

      if (!context.mounted) return;
      _processFiles(
        context,
        files: images,
        repository: repository,
        session: session,
        kind: MediaKind.photo,
        category: 'Gallery',
        targetAlbumId: targetAlbumId,
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to pick photos: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  static Future<void> takePhoto(
    BuildContext context, {
    required HomeRepository repository,
    FrontendSession? session,
    String? targetAlbumId,
  }) async {
    try {
      final photo = await AppLockOverlay.runWithoutLock(
        () => _picker.pickImage(source: ImageSource.camera),
      );
      if (photo == null) return;

      if (!context.mounted) return;
      _processFiles(
        context,
        files: [photo],
        repository: repository,
        session: session,
        kind: MediaKind.photo,
        category: 'Camera',
        targetAlbumId: targetAlbumId,
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Camera error: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  static Future<void> pickVideo(
    BuildContext context, {
    required HomeRepository repository,
    FrontendSession? session,
    String? targetAlbumId,
  }) async {
    try {
      final selected = await AppLockOverlay.runWithoutLock(
        () => _picker.pickMultipleMedia(),
      );
      if (selected.isEmpty) return;

      if (!context.mounted) return;
      _processFiles(
        context,
        files: selected,
        repository: repository,
        session: session,
        kind: MediaKind.video,
        category: 'Videos',
        targetAlbumId: targetAlbumId,
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Video picker error: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  static bool _isVideoFile(XFile file, String? detectedMime, MediaKind fallback) {
    if (detectedMime != null && detectedMime.startsWith('video/')) return true;
    if (detectedMime != null && detectedMime.startsWith('image/')) return false;
    final lower = file.name.toLowerCase();
    if (lower.endsWith('.mp4') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.webm') ||
        lower.endsWith('.avi') ||
        lower.endsWith('.3gp') ||
        lower.endsWith('.m4v')) {
      return true;
    }
    if (lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.heif') ||
        lower.endsWith('.gif')) {
      return false;
    }
    return fallback == MediaKind.video;
  }

  static Future<String> _persistLocalCopy(XFile file, String id, String filename) async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/homespace/local_media');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final safeName = filename.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1F]'), '_');
      final dest = File('${dir.path}/${id}_$safeName');
      await File(file.path).copy(dest.path);
      return dest.path;
    } catch (_) {
      return file.path;
    }
  }

  static Future<void> _processFiles(
    BuildContext context, {
    required List<XFile> files,
    required HomeRepository repository,
    FrontendSession? session,
    required MediaKind kind,
    required String category,
    String? targetAlbumId,
  }) async {
    final serverUri = session?.serverUri;
    final token = session?.authToken;
    final isOnlineServer = serverUri != null &&
        token != null &&
        !token.startsWith('local_') &&
        repository.uploads is HttpUploadRepository;

    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        content: Text(
          isOnlineServer
              ? 'Uploading ${files.length} ${files.length == 1 ? 'memory' : 'memories'} to your home server…'
              : 'Adding ${files.length} ${files.length == 1 ? 'memory' : 'memories'} to your library…',
        ),
        action: SnackBarAction(
          label: 'View Queue',
          onPressed: () {
            messenger.clearSnackBars();
            if (context.mounted) {
              openSpacePage<void>(context, const UploadsPage());
            }
          },
        ),
      ),
    );

    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final filename = file.name;
      final detectedMime = file.mimeType ?? lookupMimeType(filename);
      final isVideo = _isVideoFile(file, detectedMime, kind);
      final fileKind = isVideo ? MediaKind.video : MediaKind.photo;
      final mimeType = detectedMime ?? (isVideo ? 'video/mp4' : 'image/jpeg');

      DateTime? takenAt = await DeviceMediaService.getMediaTakenAt(
        filePath: file.path,
        fileName: filename,
        isVideo: isVideo,
      );
      if (takenAt == null) {
        try {
          takenAt = await file.lastModified();
        } catch (_) {}
      }
      takenAt ??= DateTime.now();

      final fileLength = await file.length();

      if (isOnlineServer) {
        final uploadRepo = repository.uploads as HttpUploadRepository;
        final uploadId = 'up-${DateTime.now().microsecondsSinceEpoch}-$i';
        uploadRepo.queueUpload(
          id: uploadId,
          mediaId: uploadId,
          totalBytes: fileLength,
          filePath: file.path,
          filename: filename,
          mimeType: mimeType,
          targetAlbumId: targetAlbumId,
          takenAt: takenAt,
        );
      } else {
        final localId = 'media-${DateTime.now().microsecondsSinceEpoch}-$i';
        final persistedPath = await _persistLocalCopy(file, localId, filename);
        final item = MediaItem(
          id: localId,
          asset: persistedPath,
          title: filename,
          category: isVideo ? 'Videos' : category,
          takenAt: takenAt,
          kind: fileKind,
          sizeBytes: fileLength,
          mimeType: mimeType,
        );
        await repository.addMedia(item);
        if (targetAlbumId != null) {
          try {
            await repository.addToAlbum(targetAlbumId, item.id);
          } catch (_) {}
        }
      }
    }
  }
}
