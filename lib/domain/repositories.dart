import 'package:flutter/foundation.dart';

import 'models.dart';

class LocalActionException implements Exception {
  final String message;
  const LocalActionException(this.message);
  @override
  String toString() => message;
}

abstract interface class LibraryRepository {
  List<MediaItem> get media;
  Set<String> get favorites;
  List<TrashEntry> get trash;
  MediaItem? mediaById(String id);
  Future<void> addMedia(MediaItem item);
  Future<void> addMediaItems(List<MediaItem> items);
  Future<void> toggleFavorite(String id);
  Future<void> setFavorites(List<String> ids, bool favorite);
  Future<void> moveToTrash(String id);
  Future<void> moveManyToTrash(List<String> ids);
  Future<void> restore(String id);
  Future<void> restoreMany(List<String> ids);
  Future<void> deletePermanently(String id);
  Future<void> deleteManyPermanently(List<String> ids);
  Future<void> emptyTrash();
}

abstract interface class AlbumRepository {
  List<Album> get albums;
  List<MediaItem> photosFor(Album album);
  MediaItem? coverFor(Album album);
  FamilyMember memberById(String id);
  Future<String> createAlbum(
    String title, {
    String description = '',
    List<String> mediaIds = const [],
    String? coverId,
  });
  Future<void> renameAlbum(String id, String title);
  Future<void> updateAlbum(
    String id,
    String title,
    String description, {
    String? coverId,
  });
  Future<void> deleteAlbum(String id);
  Future<void> setAlbumCover(String albumId, String mediaId);
  Future<void> addToAlbum(String albumId, String mediaId);
  Future<void> addManyToAlbum(String albumId, List<String> mediaIds);
  Future<void> removeFromAlbum(String albumId, String mediaId);
  Future<void> removeManyFromAlbum(String albumId, List<String> mediaIds);
  Future<void> setMemberRole(String albumId, String userId, AlbumRole role);
  Future<void> removeMember(String albumId, String userId);
}

abstract interface class ProfileRepository {
  ProfileSettings get profile;
  Future<void> setAppearance(Appearance appearance);
  Future<void> updateProfile(String name, AvatarTone tone);
  Future<void> setAppLock({required bool enabled, String? pin});
}

abstract class HomeRepository extends ChangeNotifier
    implements LibraryRepository, AlbumRepository, ProfileRepository {
  bool get ready;
  String? get bootError;
  String? get recoveryNotice;
  int get pendingWrites;
  int get storageVersion => 0;
  DemoScenario get scenario;
  LibrarySnapshot get snapshot;
  ConnectionRepository get connection;
  UploadRepository get uploads;
  Future<void> initialize();
  void setScenario(DemoScenario scenario);
  String groupFor(MediaItem item);
  Future<void> clearUserData();
  Future<void> resetForLogout();
  Future<void> resetToDemo();
  Future<StorageBreakdown> getStorageBreakdown();
  Future<List<FamilyAccount>> getFamilyAccounts();
  Future<void> createFamilyMember({
    required String name,
    required String email,
    required String password,
    AvatarTone avatarTone = AvatarTone.orange,
    int storageQuotaBytes = 15 * 1024 * 1024 * 1024,
    bool isAdmin = false,
  });
  Future<void> updateFamilyMemberQuota(String userId, int storageQuotaBytes);
  Future<void> deleteFamilyMember(String userId);
}

abstract interface class ConnectionRepository implements Listenable {
  ConnectionStatus get status;
  Future<ConnectionStatus> connect(Uri address);
  void disconnect();
}

abstract interface class UploadRepository implements Listenable {
  List<UploadItem> get items;
  void pause(String id);
  void resume(String id);
  void retry(String id);
  void cancel(String id);
  void clearCompleted();
}

extension UploadRepositoryX on UploadRepository {
  /// The count of items currently waiting in queue or actively uploading.
  int get remainingCount => items.where(
        (i) => i.phase == UploadPhase.queued || i.phase == UploadPhase.uploading,
      ).length;

  /// The count of items completed.
  int get completedCount => items.where((i) => i.phase == UploadPhase.completed).length;

  /// The count of active items (not completed and not canceled).
  int get activeCount => items.where(
        (i) => i.phase != UploadPhase.completed && i.phase != UploadPhase.canceled,
      ).length;

  /// Whether any items are currently queued or uploading.
  bool get hasActiveUploads => remainingCount > 0;
}
