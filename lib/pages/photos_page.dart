import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../application/account_status.dart';
import '../application/auto_backup_service.dart';
import '../application/device_media_service.dart';
import '../application/frontend_session.dart';
import '../application/home_scope.dart';
import '../application/photo_picker_service.dart';
import '../data/demo_remote_repositories.dart';
import '../data/local_home_repository.dart';
import '../design/cartoon_artwork.dart';
import '../design/cartoon_header.dart';
import '../design/photo_action.dart';
import '../design/space_theme.dart';
import '../design/space_widgets.dart';
import '../design/state_artwork.dart';
import '../design/vector_artwork.dart';
import '../domain/media_timeline.dart';
import '../domain/models.dart';
import '../domain/repositories.dart';
import 'connection_page.dart';
import 'library_widgets.dart';
import 'local_edit_sheets.dart';
import 'media_viewer.dart';
import 'uploads_page.dart';

class PhotosPage extends StatefulWidget {
  final VoidCallback onProfile;
  final bool active;
  final ValueChanged<bool>? onFocusChanged;
  const PhotosPage({
    super.key,
    required this.onProfile,
    this.active = true,
    this.onFocusChanged,
  });
  @override
  State<PhotosPage> createState() => _PhotosPageState();
}

class DashboardUploadBanner extends StatelessWidget {
  final UploadRepository uploads;
  const DashboardUploadBanner({super.key, required this.uploads});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: uploads,
      builder: (context, _) {
        if (uploads is DemoUploadRepository) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        final style = SpaceStyle.of(context);
        final remaining = uploads.remainingCount;
        final completed = uploads.completedCount;
        final total = uploads.items.length;
        if (remaining == 0 && !uploads.hasActiveUploads) {
          return const SizedBox.shrink();
        }

        final uploadingItem = uploads.items.where((u) => u.phase == UploadPhase.uploading).firstOrNull;
        final progress = total > 0
            ? ((completed + (uploadingItem?.progress ?? 0.0)) / total).clamp(0.0, 1.0)
            : 0.0;

        final isNearEnd = uploadingItem != null &&
            uploadingItem.totalBytes > 0 &&
            uploadingItem.bytesSent >= (uploadingItem.totalBytes * 0.98).round();
        final String titleText;
        if (isNearEnd) {
          titleText = 'Saving to server… ($remaining in queue)';
        } else if (uploadingItem != null && uploadingItem.title != null && uploadingItem.title!.isNotEmpty) {
          titleText = 'Uploading ${uploadingItem.title} ($remaining in queue)';
        } else {
          titleText = 'Backing up memories ($remaining remaining)';
        }

        final String subtitleText;
        if (uploadingItem != null && uploadingItem.totalBytes > 0) {
          final sentMb = (uploadingItem.bytesSent / (1024 * 1024)).toStringAsFixed(1);
          final totalMb = (uploadingItem.totalBytes / (1024 * 1024)).toStringAsFixed(1);
          final pct = (uploadingItem.progress * 100).round();
          subtitleText = '$pct% • $sentMb of $totalMb MB • Tap to view queue';
        } else {
          subtitleText = '$completed of $total uploaded • Tap to view queue';
        }

        return Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Material(
            key: const ValueKey('dashboard-upload-banner'),
            color: style.accentSoft,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => openSpacePage<void>(context, const UploadsPage()),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: style.accent.withValues(alpha: 0.3),
                    width: 1,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: style.accent.withValues(alpha: 0.15),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.cloud_upload_rounded,
                            size: 20,
                            color: style.accent,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                titleText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitleText,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.8),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: theme.iconTheme.color?.withValues(alpha: 0.5),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 4,
                        backgroundColor: style.accent.withValues(alpha: 0.2),
                        valueColor: AlwaysStoppedAnimation<Color>(style.accent),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _AccountStatusBanner extends StatefulWidget {
  final HomeRepository repository;
  const _AccountStatusBanner({required this.repository});

  @override
  State<_AccountStatusBanner> createState() => _AccountStatusBannerState();
}

class _AccountStatusBannerState extends State<_AccountStatusBanner> {
  bool _retrying = false;

  @override
  Widget build(BuildContext context) {
    final session = FrontendSessionScope.maybeOf(context);
    if (session == null || !session.isAuthenticated) {
      return const SizedBox.shrink();
    }

    return ListenableBuilder(
      listenable: Listenable.merge([session, widget.repository.connection]),
      builder: (context, _) {
        final mode = resolveAccountMode(
          session: session,
          connectionStatus: widget.repository.connection.status,
        );
        if (mode != AccountMode.offlineCached && mode != AccountMode.localAccount) {
          return const SizedBox.shrink();
        }
        final visual = accountModeVisual(mode, serverUri: session.serverUri);
        final dark = Theme.of(context).brightness == Brightness.dark;
        final fg = dark ? Color.lerp(visual.color, Colors.white, 0.35)! : visual.color;

        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Container(
            key: const ValueKey('account-status-banner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: visual.color.withValues(alpha: dark ? 0.18 : 0.1),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: visual.color.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                Icon(visual.icon, size: 18, color: fg),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    visual.shortBanner,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (mode == AccountMode.offlineCached)
                  TextButton(
                    key: const ValueKey('account-status-retry-btn'),
                    style: TextButton.styleFrom(
                      foregroundColor: fg,
                      minimumSize: const Size(48, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: _retrying
                        ? null
                        : () async {
                            setState(() => _retrying = true);
                            await retryServerConnection(
                              session: session,
                              repository: widget.repository,
                            );
                            if (mounted) setState(() => _retrying = false);
                          },
                    child: Text(_retrying ? 'Retrying…' : 'Retry'),
                  )
                else
                  TextButton(
                    key: const ValueKey('account-status-connect-btn'),
                    style: TextButton.styleFrom(
                      foregroundColor: fg,
                      minimumSize: const Size(48, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: () =>
                        openSpacePage<void>(context, const ConnectionPage()),
                    child: const Text('Server'),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _EmptyPhotoLibrary extends StatelessWidget {
  final VoidCallback onProfile;
  const _EmptyPhotoLibrary({required this.onProfile});
  @override
  Widget build(BuildContext context) {
    final repository = HomeScope.of(context);
    final text = Theme.of(context).textTheme;
    return SafeArea(
      bottom: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, spaceBottomPadding(context)),
        child: Column(
          children: [
            CartoonHeader(profile: repository.profile, onProfile: onProfile),
            _AccountStatusBanner(repository: repository),
            DashboardUploadBanner(uploads: repository.uploads),
            SpaceArtwork(
              'empty-garden',
              height: 172,
              width: double.infinity,
              fit: BoxFit.contain,
            ),
            const SizedBox(height: 12),
            Text(
              'Your memories start here',
              style: text.headlineMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Add photos, people and places\nthat matter most.',
              style: text.bodyMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            SpaceButton(
              key: const ValueKey('add-photos'),
              label: 'Add photos',
              icon: Icons.add_circle_outline_rounded,
              backgroundColor: const Color(0xFF1677E8),
              foregroundColor: Colors.white,
              onPressed: () => PhotoPickerHelper.showAddOptions(context),
            ),
            if (FrontendSessionScope.maybeOf(context)?.authToken == null &&
                repository.scenario == DemoScenario.empty) ...[
              const SizedBox(height: 10),
              TextButton(
                onPressed: () => repository.setScenario(DemoScenario.populated),
                child: const Text('Explore sample library'),
              ),
            ],
            if (FrontendSessionScope.maybeOf(context)?.authToken == null) ...[
              const SizedBox(height: 14),
              MemoryStatusBanner(
                warning: true,
                message: repository.scenario == DemoScenario.offline
                    ? "You’re offline\nSaved photos are available."
                    : 'Local preview\nYour saved library is kept.',
                onRetry: () => repository.setScenario(DemoScenario.populated),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PhotosPageState extends State<PhotosPage> with WidgetsBindingObserver {
  final search = TextEditingController();
  String filter = 'All';
  bool selecting = false;
  bool searching = false;
  final selected = <String>{};
  int selectionRevision = 0;
  int? _userColumns;
  DateTimeRange? selectedDateRange;
  int? jumpYear;

  StreamSubscription<void>? _mediaChangeSubscription;
  Timer? _mediaChangeDebounceTimer;
  bool _isAutoBackingUp = false;

  void _invalidateLocalMediaCaches() {
    DeviceMediaService.clearLocalMediaCache();
    MediaThumbnail.clearLocalCaches();
    MediaViewer.clearLocalCaches();
    if (mounted) setState(() {});
  }

  Future<void> _triggerSyncAndBackup() async {
    if (_isAutoBackingUp) return;
    final session = FrontendSessionScope.maybeOf(context);
    final repo = HomeScope.of(context);
    if (session?.serverUri != null &&
        session?.authToken != null &&
        repo is LocalHomeRepository) {
      _isAutoBackingUp = true;
      try {
        await repo.syncWithServer(
          serverUri: session!.serverUri!,
          token: session.authToken!,
        );
        _invalidateLocalMediaCaches();
        await AutoBackupService.triggerAutoBackupIfEnabled(repository: repo);
      } catch (_) {
      } finally {
        if (mounted) {
          _isAutoBackingUp = false;
        }
      }
    }
  }

  void _debounceAndTriggerBackup() {
    _mediaChangeDebounceTimer?.cancel();
    _mediaChangeDebounceTimer = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      _triggerSyncAndBackup();
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _triggerSyncAndBackup();
    });

    _mediaChangeSubscription = DeviceMediaService.onMediaChanged.listen((_) {
      _invalidateLocalMediaCaches();
      _debounceAndTriggerBackup();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _invalidateLocalMediaCaches();
      _debounceAndTriggerBackup();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _mediaChangeSubscription?.cancel();
    _mediaChangeDebounceTimer?.cancel();
    search.dispose();
    super.dispose();
  }
  void changeMode(VoidCallback update) {
    setState(update);
    widget.onFocusChanged?.call(selecting || searching);
  }

  void clearSelection() => changeMode(() {
    selectionRevision++;
    selecting = false;
    selected.clear();
  });
  void closeSearch() {
    FocusScope.of(context).unfocus();
    changeMode(() {
      searching = false;
      search.clear();
      jumpYear = null;
      selectedDateRange = null;
    });
  }

  void _openTimelineJumpSheet(BuildContext context, HomeRepository repository) {
    final availableYears = repository.media
        .map((m) => m.takenAt.year)
        .toSet()
        .toList()
      ..sort((a, b) => b.compareTo(a));

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (bottomSheetContext) {
        final text = Theme.of(bottomSheetContext).textTheme;
        final style = SpaceStyle.of(bottomSheetContext);

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Icon(Icons.calendar_month_rounded, color: style.accent),
                    const SizedBox(width: 8),
                    Text(
                      'Jump in Timeline',
                      style: text.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    if (jumpYear != null || selectedDateRange != null)
                      TextButton.icon(
                        key: const ValueKey('reset-date-filter-btn'),
                        icon: const Icon(Icons.clear_all_rounded, size: 18),
                        label: const Text('Reset'),
                        onPressed: () {
                          Navigator.pop(bottomSheetContext);
                          changeMode(() {
                            jumpYear = null;
                            selectedDateRange = null;
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'YEARS IN LIBRARY',
                  style: text.labelSmall?.copyWith(
                    letterSpacing: 1.1,
                    color: style.muted,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                if (availableYears.isEmpty)
                  Text('No dated photos found.', style: text.bodySmall)
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final yr in availableYears)
                        ActionChip(
                          key: ValueKey('year-jump-$yr'),
                          avatar: Icon(
                            Icons.calendar_today_rounded,
                            size: 16,
                            color: jumpYear == yr ? Colors.white : style.accent,
                          ),
                          label: Text('$yr'),
                          backgroundColor: jumpYear == yr ? style.accent : style.accentSoft,
                          labelStyle: TextStyle(
                            color: jumpYear == yr ? Colors.white : style.accent,
                            fontWeight: FontWeight.bold,
                          ),
                          onPressed: () {
                            Navigator.pop(bottomSheetContext);
                            changeMode(() {
                              jumpYear = (jumpYear == yr) ? null : yr;
                              selectedDateRange = null;
                            });
                          },
                        ),
                    ],
                  ),
                const SizedBox(height: 18),
                Text(
                  'CUSTOM DATE RANGE',
                  style: text.labelSmall?.copyWith(
                    letterSpacing: 1.1,
                    color: style.muted,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const ValueKey('pick-date-range-btn'),
                  icon: const Icon(Icons.date_range_rounded),
                  label: Text(
                    selectedDateRange != null
                        ? '${selectedDateRange!.start.day}/${selectedDateRange!.start.month}/${selectedDateRange!.start.year} – ${selectedDateRange!.end.day}/${selectedDateRange!.end.month}/${selectedDateRange!.end.year}'
                        : 'Select date range',
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 48),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () async {
                    Navigator.pop(bottomSheetContext);
                    final range = await showDateRangePicker(
                      context: context,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now().add(const Duration(days: 365)),
                      initialDateRange: selectedDateRange,
                    );
                    if (range != null && mounted) {
                      changeMode(() {
                        selectedDateRange = range;
                        jumpYear = null;
                      });
                    }
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void toggle(String id) => changeMode(() {
    selectionRevision++;
    selecting = true;
    selected.contains(id) ? selected.remove(id) : selected.add(id);
  });

  @override
  Widget build(BuildContext context) {
    final repository = HomeScope.of(context);
    final text = Theme.of(context).textTheme;
    final style = SpaceStyle.of(context);
    final query = search.text.trim().toLowerCase();

    const monthNames = {
      'jan': 1, 'january': 1,
      'feb': 2, 'february': 2,
      'mar': 3, 'march': 3,
      'apr': 4, 'april': 4,
      'may': 5,
      'jun': 6, 'june': 6,
      'jul': 7, 'july': 7,
      'aug': 8, 'august': 8,
      'sep': 9, 'september': 9,
      'oct': 10, 'october': 10,
      'nov': 11, 'november': 11,
      'dec': 12, 'december': 12,
    };

    final matchingAlbumMediaIds = <String>{};
    if (query.isNotEmpty) {
      for (final album in repository.albums) {
        if (album.title.toLowerCase().contains(query) ||
            album.description.toLowerCase().contains(query)) {
          matchingAlbumMediaIds.addAll(album.mediaIds);
        }
      }
    }

    final queryMonth = monthNames[query];
    final queryYear = int.tryParse(query);

    final allMedia = repository.media;
    final allMediaIds = allMedia.map((item) => item.id).toSet();
    final photos = allMedia.where((photo) {
      // 1. One-tap filter chips
      if (filter == 'Favorites' && !repository.favorites.contains(photo.id)) {
        return false;
      }
      if (filter == 'Videos' && photo.kind != MediaKind.video) {
        return false;
      }
      if (filter == 'Photos' && photo.kind != MediaKind.photo) {
        return false;
      }
      if (filter == 'Backed up' && !photo.isSynced) {
        return false;
      }
      if (filter == 'On Device' && photo.isSynced) {
        if (photo.asset.isEmpty || !File(photo.asset).existsSync()) {
          return false;
        }
      }

      // 2. Timeline Jumping (Year / Date Range)
      if (jumpYear != null && photo.takenAt.year != jumpYear) {
        return false;
      }
      if (selectedDateRange != null) {
        final taken = photo.takenAt;
        final start = DateTime(
          selectedDateRange!.start.year,
          selectedDateRange!.start.month,
          selectedDateRange!.start.day,
        );
        final end = DateTime(
          selectedDateRange!.end.year,
          selectedDateRange!.end.month,
          selectedDateRange!.end.day,
          23,
          59,
          59,
        );
        if (taken.isBefore(start) || taken.isAfter(end)) {
          return false;
        }
      }

      // 3. Search query matching
      if (query.isEmpty) return true;

      // File name / Title match
      if (photo.title.toLowerCase().contains(query)) return true;

      // Category / Folder match
      if (photo.category.toLowerCase().contains(query)) return true;

      // Asset path match (e.g. DCIM, Camera, WhatsApp, Screenshots)
      if (photo.asset.toLowerCase().contains(query)) return true;

      // Album membership match
      if (matchingAlbumMediaIds.contains(photo.id)) return true;

      // Month name match (e.g. "November" or "Nov")
      if (queryMonth != null && photo.takenAt.month == queryMonth) return true;

      // Year match (e.g. "2026")
      if (queryYear != null && query.length == 4 && photo.takenAt.year == queryYear) {
        return true;
      }

      // Date label match (e.g. "22 Nov", "Today", "Yesterday")
      if (photo.dateLabel(DateTime.now()).toLowerCase().contains(query)) return true;

      return false;
    }).toList();
    photos.sort(MediaItem.compareNewestFirst);
    final groups = selecting || searching
        ? {'Search results': photos}
        : groupMediaTimeline(photos, repository.groupFor);
    final columns = _userColumns ?? libraryColumns(context);
    final ids = selected.where(allMediaIds.contains).toList();
    final enabled = ids.isNotEmpty && repository.pendingWrites == 0;
    final allFavorite = ids.isNotEmpty && repository.favorites.containsAll(ids);
    final focused = selecting || searching;
    if (allMedia.isEmpty && !focused) {
      return ScenarioContent(
        repository: repository,
        child: _EmptyPhotoLibrary(onProfile: widget.onProfile),
      );
    }
    return PopScope(
      canPop: !widget.active || (!selecting && !searching),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && widget.active) {
          if (selecting) {
            clearSelection();
          } else if (searching) {
            closeSearch();
          }
        }
      },
      child: ScenarioContent(
        repository: repository,
        child: SafeArea(
          bottom: false,
          child: Stack(
            children: [
              RefreshIndicator(
                onRefresh: () async {
                    final session = FrontendSessionScope.maybeOf(context);
                    final targetUri = session?.serverUri;
                    final token = session?.authToken;
                    if (targetUri != null &&
                        token != null &&
                        repository is LocalHomeRepository) {
                      await repository.syncWithServer(
                        serverUri: targetUri,
                        token: token,
                      );
                    }
                  },
                  child: CustomScrollView(
                  key: const PageStorageKey('photos-scroll'),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverPadding(
                      key: const ValueKey('photos-header'),
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!focused) ...[
                              CartoonHeader(
                                profile: repository.profile,
                                onProfile: widget.onProfile,
                                action: IconButton(
                                  key: const ValueKey('add-memories-header-btn'),
                                  tooltip: 'Add memories from gallery',
                                  icon: const Icon(
                                    Icons.add_photo_alternate_rounded,
                                    color: Color(0xFF49A91D),
                                    size: 26,
                                  ),
                                  onPressed: () =>
                                      PhotoPickerHelper.showAddOptions(context),
                                ),
                              ),
                            Text(
                              'Your happy place',
                              style: text.headlineMedium,
                            ),
                            const SizedBox(height: 5),
                            Stack(
                              children: [
                                const MemoryGarden(),
                                Positioned(
                                  left: 0,
                                  top: 0,
                                  width: MediaQuery.sizeOf(context).width * .58,
                                  child: Text(
                                    'Photos, people and places\nthat matter most.',
                                    style: text.bodyMedium,
                                  ),
                                ),
                              ],
                            ),
                            if (FrontendSessionScope.maybeOf(context)?.authToken == null &&
                                (repository.scenario == DemoScenario.offline ||
                                 repository.scenario == DemoScenario.success ||
                                 repository.recoveryNotice != null))
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: MemoryStatusBanner(
                                  message: libraryStatus(repository),
                                  onRetry:
                                      repository.scenario ==
                                          DemoScenario.offline
                                      ? () => repository.setScenario(
                                          DemoScenario.populated,
                                        )
                                      : null,
                                ),
                              ),
                            _AccountStatusBanner(repository: repository),
                          ],
                          DashboardUploadBanner(uploads: repository.uploads),
                          const SizedBox(height: 10),
                          Row(
                            key: const ValueKey('photo-search-row'),
                            children: [
                              if (focused)
                                IconButton(
                                  tooltip: selecting
                                      ? 'Cancel selection'
                                      : 'Close search',
                                  onPressed: selecting
                                      ? clearSelection
                                      : closeSearch,
                                  icon: const Icon(Icons.arrow_back_rounded),
                                ),
                              Expanded(
                                key: const ValueKey('search-entry'),
                                child: TextField(
                                  key: const ValueKey('photo-search'),
                                  controller: search,
                                  onTap: () {
                                    if (!searching) {
                                      changeMode(() => searching = true);
                                    }
                                  },
                                  onChanged: (_) => changeMode(
                                    () => searching = search.text.isNotEmpty,
                                  ),
                                  textInputAction: TextInputAction.search,
                                  onSubmitted: (_) =>
                                      FocusScope.of(context).unfocus(),
                                  decoration: InputDecoration(
                                    hintText: 'Search your memories',
                                    prefixIcon: Icon(
                                      Icons.search_rounded,
                                      color: style.muted,
                                    ),
                                    suffixIcon: search.text.isEmpty
                                        ? null
                                        : IconButton(
                                            tooltip: 'Clear search',
                                            onPressed: closeSearch,
                                            icon: const Icon(
                                              Icons.close_rounded,
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                key: const ValueKey('timeline-jump-btn'),
                                tooltip: 'Jump in timeline',
                                icon: Icon(
                                  Icons.calendar_month_rounded,
                                  color: (jumpYear != null || selectedDateRange != null)
                                      ? const Color(0xFF1677E8)
                                      : style.muted,
                                ),
                                onPressed: () =>
                                    _openTimelineJumpSheet(context, repository),
                              ),
                              if (!focused) ...[
                                const SizedBox(width: 4),
                                IconButton(
                                  key: const ValueKey('grid-density-toggle'),
                                  tooltip: 'Grid view ($columns columns)',
                                  icon: Icon(
                                    columns == 2
                                        ? Icons.grid_view_rounded
                                        : columns == 3
                                            ? Icons.grid_on_rounded
                                            : Icons.view_comfy_rounded,
                                    color: style.muted,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      final current = _userColumns ?? libraryColumns(context);
                                      _userColumns = current == 2 ? 3 : (current == 3 ? 4 : 2);
                                    });
                                  },
                                ),
                              ],
                            ],
                          ),
                          if (jumpYear != null || selectedDateRange != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Container(
                                key: const ValueKey('active-date-badge'),
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: style.accentSoft,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: style.accent.withValues(alpha: 0.35)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.event_rounded, size: 16, color: style.accent),
                                    const SizedBox(width: 6),
                                    Text(
                                      jumpYear != null
                                          ? 'Year: $jumpYear'
                                          : '${selectedDateRange!.start.day}/${selectedDateRange!.start.month}/${selectedDateRange!.start.year} – ${selectedDateRange!.end.day}/${selectedDateRange!.end.month}/${selectedDateRange!.end.year}',
                                      style: text.bodySmall?.copyWith(color: style.accent, fontWeight: FontWeight.bold),
                                    ),
                                    const SizedBox(width: 4),
                                    Semantics(
                                      button: true,
                                      label: 'Clear date filter',
                                      child: InkWell(
                                        key: const ValueKey('clear-date-filter-btn'),
                                        borderRadius: BorderRadius.circular(24),
                                        onTap: () => changeMode(() {
                                          jumpYear = null;
                                          selectedDateRange = null;
                                        }),
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minWidth: 48,
                                            minHeight: 48,
                                          ),
                                          child: Center(
                                            child: Icon(Icons.close_rounded, size: 18, color: style.accent),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (!selecting) ...[
                            const SizedBox(height: 12),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final (label, icon) in [
                                    ('All', null),
                                    ('Favorites', Icons.favorite_border_rounded),
                                    ('Videos', Icons.play_arrow_outlined),
                                    ('Photos', Icons.photo_outlined),
                                    ('Backed up', Icons.cloud_done_outlined),
                                    ('On Device', Icons.phone_android_outlined),
                                  ])
                                    Padding(
                                      padding: const EdgeInsets.only(right: 8),
                                      child: SpaceFilter(
                                        key: ValueKey('filter-chip-$label'),
                                        label: label,
                                        icon: icon,
                                        selected: filter == label,
                                        onTap: () =>
                                            changeMode(() => filter = label),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                          if (searching && search.text.isEmpty) ...[
                            const SizedBox(height: 14),
                            Text(
                              'QUICK DISCOVERY & SUGGESTIONS',
                              style: text.labelSmall?.copyWith(
                                letterSpacing: 1.1,
                                color: style.muted,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                ActionChip(
                                  key: const ValueKey('suggestion-favorites'),
                                  avatar: const Icon(Icons.favorite_rounded, size: 16, color: Color(0xFFE91E63)),
                                  label: const Text('Favorites'),
                                  onPressed: () => changeMode(() => filter = 'Favorites'),
                                ),
                                ActionChip(
                                  key: const ValueKey('suggestion-videos'),
                                  avatar: const Icon(Icons.videocam_rounded, size: 16, color: Color(0xFF1976D2)),
                                  label: const Text('Videos'),
                                  onPressed: () => changeMode(() => filter = 'Videos'),
                                ),
                                ActionChip(
                                  key: const ValueKey('suggestion-backed-up'),
                                  avatar: const Icon(Icons.cloud_done_rounded, size: 16, color: Color(0xFF388E3C)),
                                  label: const Text('Backed up'),
                                  onPressed: () => changeMode(() => filter = 'Backed up'),
                                ),
                                ActionChip(
                                  key: const ValueKey('suggestion-on-device'),
                                  avatar: const Icon(Icons.phone_android_rounded, size: 16, color: Color(0xFF7B1FA2)),
                                  label: const Text('On Device'),
                                  onPressed: () => changeMode(() => filter = 'On Device'),
                                ),
                                for (final yr in repository.media.map((m) => m.takenAt.year).toSet().take(3))
                                  ActionChip(
                                    key: ValueKey('suggestion-year-$yr'),
                                    avatar: const Icon(Icons.calendar_today_rounded, size: 16, color: Color(0xFF009688)),
                                    label: Text('$yr'),
                                    onPressed: () => changeMode(() {
                                      jumpYear = yr;
                                      selectedDateRange = null;
                                    }),
                                  ),
                                for (final album in repository.albums.take(3))
                                  ActionChip(
                                    key: ValueKey('suggestion-album-${album.id}'),
                                    avatar: const Icon(Icons.photo_album_rounded, size: 16, color: Color(0xFFF57C00)),
                                    label: Text(album.title),
                                    onPressed: () {
                                      search.text = album.title;
                                      changeMode(() => searching = true);
                                    },
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (focused)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                      sliver: SliverToBoxAdapter(
                        child: Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                header: true,
                                label: 'Search results',
                                child: Text(
                                  '${photos.length} ${photos.length == 1 ? 'result' : 'results'}',
                                  key: const ValueKey('search-result-summary'),
                                  style: text.bodyMedium,
                                ),
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF1267D2),
                              ),
                              onPressed: photos.isEmpty
                                  ? null
                                  : () => changeMode(() {
                                      selectionRevision++;
                                      selecting = true;
                                      selected.addAll(
                                        photos.map((photo) => photo.id),
                                      );
                                    }),
                              child: const Text('Select all'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (photos.isEmpty)
                    SliverToBoxAdapter(
                      child: SpaceEmpty(
                        icon: (searching || filter != 'All' || jumpYear != null || selectedDateRange != null)
                            ? Icons.search_off_rounded
                            : Icons.photo_library_outlined,
                        title: repository.media.isEmpty
                            ? 'Your memories start here'
                            : 'A little quiet here',
                        action: (searching || filter != 'All' || jumpYear != null || selectedDateRange != null)
                            ? SpaceButton(
                                key: const ValueKey('reset-filters-btn'),
                                label: 'Reset search & filters',
                                onPressed: () => changeMode(() {
                                  filter = 'All';
                                  search.clear();
                                  searching = false;
                                  jumpYear = null;
                                  selectedDateRange = null;
                                }),
                              )
                            : repository.scenario == DemoScenario.empty
                                ? SpaceButton(
                                    label: 'Explore sample library',
                                    onPressed: () => repository.setScenario(
                                      DemoScenario.populated,
                                    ),
                                  )
                                : null,
                        message: (searching || filter != 'All' || jumpYear != null || selectedDateRange != null)
                            ? 'Try searching by filename, month (e.g. Nov), year (e.g. 2026), or reset your filters.'
                            : repository.media.isEmpty
                                ? repository.scenario == DemoScenario.empty
                                    ? 'Your saved library is safe. Explore the sample memories when you are ready.'
                                    : 'Photos you add will appear here, all together.'
                                : 'Try another search or choose a different filter.',
                      ),
                    ),
                  for (final group in groups.entries) ...[
                    if (!focused)
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        sliver: SliverToBoxAdapter(
                          child: SpaceSection(
                            group.key,
                            detail: '${group.value.length} memories',
                          ),
                        ),
                      ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      sliver: SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: 6,
                          crossAxisSpacing: 6,
                        ),
                        itemCount: group.value.length,
                        itemBuilder: (context, index) {
                          final photo = group.value[index];
                          return MemoryTile(
                            key: ValueKey('memory-${photo.id}'),
                            media: photo,
                            favorite: repository.favorites.contains(photo.id),
                            selected: selecting
                                ? selected.contains(photo.id)
                                : null,
                            onLongPress: () => toggle(photo.id),
                            onTap: selecting
                                ? () => toggle(photo.id)
                                : () => openMediaViewer(
                                    context,
                                    mediaIds: photos
                                        .map((item) => item.id)
                                        .toList(),
                                    initialId: photo.id,
                                  ),
                          );
                        },
                      ),
                    ),
                  ],
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        24,
                        20,
                        spaceBottomPadding(context) + (selecting ? 200 : 0),
                      ),
                      child: focused
                          ? const SizedBox.shrink()
                          : Text(
                              'The little moments. All together.',
                              textAlign: TextAlign.center,
                              style: text.bodyMedium,
                            ),
                    ),
                  ),
                ],
              ),
            ),
              if (selecting)
                Positioned(
                  left: 20,
                  right: 20,
                  bottom: 12 + MediaQuery.paddingOf(context).bottom,
                  child: SpaceCard(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${ids.length} selected',
                                style: text.titleMedium,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Cancel selection',
                              onPressed: clearSelection,
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: PhotoAction(
                                filled: true,
                                key: const ValueKey('bulk-share'),
                                icon: Icons.share_rounded,
                                tone: const Color(0xFF1677E8),
                                tooltip: 'Share selected memories',
                                label: 'Share',
                                onPressed: !enabled
                                    ? null
                                    : () async {
                                        final revision = selectionRevision;
                                        final count = ids.length;
                                        final localPaths = <String>[];
                                        for (final id in ids) {
                                          final item = repository.mediaById(id);
                                          if (item != null &&
                                              item.asset.isNotEmpty &&
                                              !item.asset.startsWith('http') &&
                                              !item.asset.startsWith('assets/') &&
                                              File(item.asset).existsSync()) {
                                            localPaths.add(item.asset);
                                          }
                                        }
                                        var shared = false;
                                        if (localPaths.isNotEmpty) {
                                          shared = await DeviceMediaService.shareMultipleMedia(
                                            filePaths: localPaths,
                                          );
                                        }
                                        if (!shared && context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                'Sharing $count ${count == 1 ? 'memory' : 'memories'}…',
                                              ),
                                              behavior: SnackBarBehavior.floating,
                                            ),
                                          );
                                        }
                                        if (mounted &&
                                            revision == selectionRevision) {
                                          clearSelection();
                                        }
                                      },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: PhotoAction(
                                filled: true,
                                key: const ValueKey('bulk-favorite'),
                                icon: allFavorite
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_outline_rounded,
                                tone: const Color(0xFFE95470),
                                tooltip: allFavorite
                                    ? 'Unfavorite selected photos'
                                    : 'Favorite selected photos',
                                label: allFavorite ? 'Unfavorite' : 'Favorite',
                                onPressed: !enabled
                                    ? null
                                    : () async {
                                        final revision = selectionRevision;
                                        final saved = await saveLocalChange(
                                          context,
                                          () => repository.setFavorites(
                                            ids,
                                            !allFavorite,
                                          ),
                                        );
                                        if (saved &&
                                            mounted &&
                                            revision == selectionRevision) {
                                          clearSelection();
                                        }
                                      },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: PhotoAction(
                                filled: true,
                                key: const ValueKey('bulk-album'),
                                icon: Icons.add_photo_alternate_outlined,
                                tooltip: 'Add selected photos to album',
                                label: 'Add to album',
                                onPressed: !enabled
                                    ? null
                                    : () async {
                                        final revision = selectionRevision;
                                        final saved =
                                            await showSpaceSheet<bool>(
                                              context,
                                              AlbumPickerSheet(mediaIds: ids),
                                            );
                                        if (saved == true &&
                                            mounted &&
                                            revision == selectionRevision) {
                                          clearSelection();
                                        }
                                      },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: PhotoAction(
                                filled: true,
                                key: const ValueKey('bulk-trash'),
                                icon: Icons.delete_outline_rounded,
                                tone: const Color(0xFFE74742),
                                tooltip: 'Move selected photos to Trash',
                                label: 'Trash',
                                onPressed: !enabled
                                    ? null
                                    : () async {
                                        final revision = selectionRevision;
                                        final saved = await trashMemories(
                                          context,
                                          ids,
                                        );
                                        if (saved &&
                                            mounted &&
                                            revision == selectionRevision) {
                                          clearSelection();
                                        }
                                      },
                              ),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: SizedBox(
                            width: double.infinity,
                            child: TextButton(
                              key: const ValueKey('clear-photo-selection'),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                backgroundColor: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerLow,
                                foregroundColor: Theme.of(context)
                                    .colorScheme
                                    .onSurface,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: clearSelection,
                              child: const Text('Clear selection'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
