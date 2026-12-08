import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../application/auto_backup_service.dart';
import '../application/device_media_service.dart';
import '../domain/models.dart';
import '../domain/repositories.dart';
import '../domain/server_address.dart';
import '../services/cache_service.dart';
import 'homespace_api_client.dart';

class HttpConnectionRepository extends ChangeNotifier implements ConnectionRepository {
  final HomeSpaceApiClient _apiClient;
  ConnectionStatus _status;
  int _attempt = 0;
  bool _disposed = false;

  HttpConnectionRepository({
    HomeSpaceApiClient? apiClient,
    Uri? initialAddress,
  })  : _apiClient = apiClient ?? HomeSpaceApiClient(),
        _status = initialAddress != null
            ? ConnectionStatus(
                ConnectionPhase.disconnected,
                'Ready to connect to $initialAddress',
                address: initialAddress,
                isDemo: false,
              )
            : const ConnectionStatus(
                ConnectionPhase.disconnected,
                'No home server is connected.',
                isDemo: false,
              );

  @override
  ConnectionStatus get status => _status;

  @override
  Future<ConnectionStatus> connect(Uri address) async {
    if (_disposed) throw const LocalActionException('This session is closed.');
    parseServerAddress(address.toString());
    final attempt = ++_attempt;

    _status = ConnectionStatus(
      ConnectionPhase.connecting,
      'Connecting to home server…',
      address: address,
      isDemo: false,
    );
    notifyListeners();

    try {
      final isHealthy = await _apiClient.checkHealth(address);
      if (attempt != _attempt || _disposed) return _status;

      if (isHealthy) {
        _status = ConnectionStatus(
          ConnectionPhase.connected,
          'Connected to HomeSpace server.',
          address: address,
          isDemo: false,
        );
      } else {
        _status = ConnectionStatus(
          ConnectionPhase.failed,
          'Could not find a HomeSpace server at this address. Check IP and port.',
          address: address,
          isDemo: false,
        );
      }
    } catch (_) {
      if (attempt != _attempt || _disposed) return _status;
      _status = ConnectionStatus(
        ConnectionPhase.failed,
        'Connection failed. Ensure laptop is on and reachable.',
        address: address,
        isDemo: false,
      );
    }

    notifyListeners();
    return _status;
  }

  @override
  void disconnect() {
    if (_disposed) return;
    _attempt++;
    _status = const ConnectionStatus(
      ConnectionPhase.disconnected,
      'Disconnected from home server.',
      isDemo: false,
    );
    notifyListeners();
  }

  /// Marks the server connection as online after a successful API sync.
  void markConnected(Uri address) {
    if (_disposed) return;
    if (_status.phase == ConnectionPhase.connected &&
        _status.address?.toString() == address.toString()) {
      return;
    }
    _status = ConnectionStatus(
      ConnectionPhase.connected,
      'Connected to HomeSpace server.',
      address: address,
      isDemo: false,
    );
    notifyListeners();
  }

  /// Marks the server connection as offline when sync cannot reach the server.
  void markOffline(Uri? address, [String? message]) {
    if (_disposed) return;
    final nextMessage = message ?? 'Server unreachable. Showing cached library.';
    if (_status.phase == ConnectionPhase.offline &&
        _status.address?.toString() == address?.toString() &&
        _status.message == nextMessage) {
      return;
    }
    _status = ConnectionStatus(
      ConnectionPhase.offline,
      nextMessage,
      address: address ?? _status.address,
      isDemo: false,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _attempt++;
    _apiClient.close();
    super.dispose();
  }
}

class _PendingUploadTask {
  final UploadItem item;
  final List<int>? bytes;
  final String? filePath;
  final String filename;
  final String? mimeType;
  final String? targetAlbumId;
  final DateTime? takenAt;
  String? serverUploadId;

  _PendingUploadTask({
    required this.item,
    this.bytes,
    this.filePath,
    required this.filename,
    this.mimeType,
    this.targetAlbumId,
    this.takenAt,
  });
}

class HttpUploadRepository extends ChangeNotifier implements UploadRepository {
  final HomeSpaceApiClient _apiClient;
  final List<UploadItem> _items = [];
  final List<_PendingUploadTask> _pendingQueue = [];
  final Map<String, _PendingUploadTask> _taskRegistry = {};
  bool _isProcessing = false;
  final Uri? Function()? getServerAddress;
  final String? Function()? getAuthToken;
  final void Function(MediaItem item, String? targetAlbumId)? onMediaUploaded;
  final List<MediaItem> Function()? getExistingMedia;

  HttpUploadRepository({
    HomeSpaceApiClient? apiClient,
    this.getServerAddress,
    this.getAuthToken,
    this.onMediaUploaded,
    this.getExistingMedia,
  }) : _apiClient = apiClient ?? HomeSpaceApiClient();

  @override
  List<UploadItem> get items => List.unmodifiable(_items);

  void queueUpload({
    required String id,
    required String mediaId,
    required int totalBytes,
    List<int>? bytes,
    String? filePath,
    required String filename,
    String? mimeType,
    String? targetAlbumId,
    DateTime? takenAt,
  }) {
    final item = UploadItem(
      id: id,
      mediaId: mediaId,
      title: filename,
      totalBytes: totalBytes,
      phase: UploadPhase.queued,
    );
    _items.add(item);
    final task = _PendingUploadTask(
      item: item,
      bytes: bytes,
      filePath: filePath,
      filename: filename,
      mimeType: mimeType,
      targetAlbumId: targetAlbumId,
      takenAt: takenAt,
    );
    _taskRegistry[id] = task;
    _pendingQueue.add(task);
    notifyListeners();

    _processQueue();
  }

  void _processQueue() {
    if (_isProcessing || _pendingQueue.isEmpty) return;
    _isProcessing = true;
    _runQueueLoop();
  }

  Future<void> _runQueueLoop() async {
    await DeviceMediaService.acquireWakeLock();
    try {
      while (_pendingQueue.isNotEmpty) {
        final task = _pendingQueue.removeAt(0);
        final currentIdx = _items.indexWhere((e) => e.id == task.item.id);
        if (currentIdx == -1 ||
            _items[currentIdx].phase == UploadPhase.canceled ||
            _items[currentIdx].phase == UploadPhase.paused) {
          continue;
        }
        await _startUpload(task);
      }
    } finally {
      _isProcessing = false;
      final hasActive = _items.any(
        (i) => i.phase == UploadPhase.uploading || i.phase == UploadPhase.queued,
      );
      if (!hasActive) {
        await DeviceMediaService.releaseWakeLock();
      }
    }
  }

  Future<void> _startUpload(_PendingUploadTask task) async {
    final item = task.item;
    final idx = _items.indexWhere((e) => e.id == item.id);
    if (idx == -1) return;

    _items[idx] = _items[idx].copyWith(
      phase: UploadPhase.uploading,
      clearError: true,
    );
    notifyListeners();

    try {
      final serverUri = getServerAddress?.call();
      final token = getAuthToken?.call();

      MediaItem mediaToSave;
      if (serverUri != null &&
          token != null &&
          task.filePath != null &&
          File(task.filePath!).existsSync()) {
        var lastReport = 0;
        mediaToSave = await _apiClient.uploadMediaFile(
          baseUri: serverUri,
          token: token,
          filePath: task.filePath!,
          filename: task.filename,
          mimeType: task.mimeType,
          takenAt: task.takenAt,
          existingUploadId: task.serverUploadId,
          onUploadSessionCreated: (uploadId) {
            task.serverUploadId = uploadId;
          },
          shouldStop: () {
            final currentIdx = _items.indexWhere((e) => e.id == item.id);
            if (currentIdx == -1) return true;
            final phase = _items[currentIdx].phase;
            return phase == UploadPhase.paused || phase == UploadPhase.canceled;
          },
          onProgress: (sent, total) {
            final now = DateTime.now().millisecondsSinceEpoch;
            if (now - lastReport > 80 || sent >= total) {
              lastReport = now;
              final currentIdx = _items.indexWhere((e) => e.id == item.id);
              if (currentIdx != -1) {
                final currentPhase = _items[currentIdx].phase;
                if (currentPhase == UploadPhase.paused ||
                    currentPhase == UploadPhase.canceled) {
                  return;
                }
                _items[currentIdx] = _items[currentIdx].copyWith(
                  phase: UploadPhase.uploading,
                  bytesSent: sent,
                  totalBytes: total > 0 ? total : _items[currentIdx].totalBytes,
                );
                notifyListeners();
              }
            }
          },
        );
      } else {
        final isVideo = (task.mimeType?.startsWith('video/') ?? false) ||
            task.filename.toLowerCase().endsWith('.mp4') ||
            task.filename.toLowerCase().endsWith('.mov') ||
            task.filename.toLowerCase().endsWith('.mkv');

        mediaToSave = MediaItem(
          id: task.item.mediaId.isNotEmpty
              ? task.item.mediaId
              : 'm_${DateTime.now().millisecondsSinceEpoch}',
          asset: task.filePath ?? task.filename,
          title: task.filename,
          category: 'Camera',
          takenAt: task.takenAt ?? DateTime.now(),
          kind: isVideo ? MediaKind.video : MediaKind.photo,
        );
      }

      final currentIdx = _items.indexWhere((e) => e.id == item.id);
      if (currentIdx != -1) {
        _items[currentIdx] = item.copyWith(
          bytesSent: item.totalBytes,
          phase: UploadPhase.completed,
        );
        _taskRegistry.remove(item.id);
        notifyListeners();
      }

      unawaited(DeviceMediaService.markItemUploaded(task.filename, item.totalBytes));

      // Pre-cache & upload thumbnail for videos so it survives storage deletion
      if (!kIsWeb && task.filePath != null && File(task.filePath!).existsSync()) {
        try {
          final isVideo = (task.mimeType?.startsWith('video/') ?? false) ||
              task.filename.toLowerCase().endsWith('.mp4') ||
              task.filename.toLowerCase().endsWith('.mov');
          if (isVideo) {
            final localThumb = await DeviceMediaService.getVideoThumbnail(
              task.filePath!,
              fileName: task.filename,
            );
            if (localThumb != null && File(localThumb).existsSync()) {
              final managedCacheDir = await CacheService.getManagedCacheDirectory();
              final serverThumb = File('${managedCacheDir.path}/thumb_${mediaToSave.id}.webp');
              if (!serverThumb.existsSync()) {
                await File(localThumb).copy(serverThumb.path);
              }
              if (serverUri != null && token != null) {
                unawaited(
                  _apiClient.uploadMediaThumbnail(
                    baseUri: serverUri,
                    token: token,
                    mediaId: mediaToSave.id,
                    thumbPath: serverThumb.path,
                  ).catchError((_) {}),
                );
              }
              unawaited(CacheService.enforceCacheLimitThrottled());
            }
          }
        } catch (_) {}
      }

      final deletedSignatures = await AutoBackupService.getDeletedSignatures();
      final isDeleted = deletedSignatures.contains(task.filename.toLowerCase().trim());
      if (!isDeleted) {
        onMediaUploaded?.call(mediaToSave, task.targetAlbumId);
      }
    } on UploadInterruptedException {
      // Paused or canceled mid-chunk: preserve paused progress or clean canceled state.
      final currentIdx = _items.indexWhere((e) => e.id == item.id);
      if (currentIdx != -1 && _items[currentIdx].phase == UploadPhase.canceled) {
        _cleanupServerUploadSession(task.serverUploadId);
        task.serverUploadId = null;
        _taskRegistry.remove(item.id);
      }
    } catch (e, st) {
      debugPrint('HttpUploadRepository: upload failed for ${task.filename}: $e\n$st');
      final friendlyError = e is HomeSpaceServerException
          ? e.message
          : 'Upload failed. Check your server connection and retry.';
      final currentIdx = _items.indexWhere((e) => e.id == item.id);
      if (currentIdx != -1) {
        final currentPhase = _items[currentIdx].phase;
        if (currentPhase != UploadPhase.paused && currentPhase != UploadPhase.canceled) {
          _items[currentIdx] = _items[currentIdx].copyWith(
            bytesSent: _items[currentIdx].bytesSent,
            phase: UploadPhase.failed,
            errorMessage: friendlyError,
          );
          notifyListeners();
        }
      }
    }
  }

  void _cleanupServerUploadSession(String? serverUploadId) {
    if (serverUploadId == null || serverUploadId.isEmpty) return;
    final serverUri = getServerAddress?.call();
    final token = getAuthToken?.call();
    if (serverUri == null || token == null) return;
    unawaited(
      _apiClient
          .cancelChunkedUpload(
            baseUri: serverUri,
            token: token,
            uploadId: serverUploadId,
          )
          .catchError((_) {}),
    );
  }

  @override
  void pause(String id) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx != -1 && _items[idx].phase == UploadPhase.uploading) {
      _items[idx] = _items[idx].copyWith(phase: UploadPhase.paused);
      notifyListeners();
    }
  }

  @override
  void resume(String id) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx != -1 && _items[idx].phase == UploadPhase.paused) {
      _items[idx] = _items[idx].copyWith(phase: UploadPhase.queued);
      notifyListeners();
      final task = _taskRegistry[id];
      if (task != null && !_pendingQueue.any((t) => t.item.id == id)) {
        _pendingQueue.add(task);
        _processQueue();
      }
    }
  }

  @override
  void retry(String id) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx != -1) {
      _items[idx] = _items[idx].copyWith(
        phase: UploadPhase.queued,
        bytesSent: 0,
        clearError: true,
      );
      notifyListeners();
      final task = _taskRegistry[id];
      if (task != null) {
        if (!_pendingQueue.any((t) => t.item.id == id)) {
          _pendingQueue.add(task);
        }
        _processQueue();
      }
    }
  }

  @override
  void cancel(String id) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx != -1) {
      _items[idx] = _items[idx].copyWith(phase: UploadPhase.canceled);
      _pendingQueue.removeWhere((task) => task.item.id == id);
      final task = _taskRegistry.remove(id);
      if (task != null) {
        _cleanupServerUploadSession(task.serverUploadId);
        task.serverUploadId = null;
      }
      notifyListeners();
    }
  }

  @override
  void clearCompleted() {
    for (final item in _items) {
      if (item.phase == UploadPhase.completed ||
          item.phase == UploadPhase.canceled) {
        _taskRegistry.remove(item.id);
      }
    }
    _items.removeWhere((item) =>
        item.phase == UploadPhase.completed ||
        item.phase == UploadPhase.canceled);
    notifyListeners();
  }

  /// Cancels pending/active uploads and resets queue state on account logout.
  void clearAll() {
    for (final item in _items) {
      if (item.phase == UploadPhase.uploading ||
          item.phase == UploadPhase.queued ||
          item.phase == UploadPhase.paused) {
        _taskRegistry.remove(item.id)?.serverUploadId = null;
      }
    }
    _pendingQueue.clear();
    _taskRegistry.clear();
    _items.clear();
    notifyListeners();
  }
}
