import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homespace/app.dart';
import 'package:homespace/application/frontend_session.dart';
import 'package:homespace/application/home_scope.dart';
import 'package:homespace/application/known_accounts.dart';
import 'package:homespace/data/homespace_api_client.dart';
import 'package:homespace/data/http_remote_repositories.dart';
import 'package:homespace/data/local_home_repository.dart';
import 'package:homespace/data/snapshot_store.dart';
import 'package:homespace/design/space_theme.dart';
import 'package:homespace/domain/models.dart';
import 'package:homespace/pages/auth_page.dart';
import 'package:homespace/services/cache_service.dart';
import 'package:homespace/services/secure_storage_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    await (FontLoader('Nunito')
          ..addFont(rootBundle.load('assets/fonts/Nunito-Variable.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('homespace_switch_test');
    KnownAccountsStore.customDirectory = null;
    KnownAccountsStore.clearMemoryForTest();
    CacheService.customCacheDir = Directory('${tempDir.path}/cache')
      ..createSync(recursive: true);
  });

  tearDown(() {
    KnownAccountsStore.customDirectory = null;
    KnownAccountsStore.clearMemoryForTest();
    CacheService.customCacheDir = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Account switching, indicators & profile layout', () {
    test(
      'Switching from Rahul to Vishal works even when Vishal was in family list, and FileSnapshotStore isolates each user',
      () async {
        final store = FileSnapshotStore(() async => tempDir);
        final mockClient = MockClient((request) async {
          if (request.url.path == '/api/media') {
            final auth = request.headers['Authorization'] ?? '';
            final isRahul = auth.contains('token-rahul');
            return http.Response(
              jsonEncode({
                'items': [
                  {
                    'id': isRahul ? 'media-rahul-1' : 'media-vishal-1',
                    'filename': isRahul ? 'rahul.jpg' : 'vishal.jpg',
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
          if (request.url.path == '/api/family/members') {
            return http.Response(
              jsonEncode({
                'members': [
                  {'id': 'user-rahul', 'name': 'Rahul'},
                  {'id': 'user-vishal', 'name': 'Vishal'},
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });

        final repo = LocalHomeRepository(
          store: store,
          apiClient: HomeSpaceApiClient(client: mockClient),
        );
        addTearDown(repo.dispose);
        await repo.initialize();

        // 1. Login as Rahul & sync (adds Vishal into state.family)
        await repo.initForAuthenticatedUser(
          userId: 'user-rahul',
          name: 'Rahul',
          avatarTone: AvatarTone.orange,
          isAdmin: true,
          clearDemoSeed: true,
        );
        await repo.syncWithServer(
          serverUri: Uri.parse('http://127.0.0.1:8888'),
          token: 'token-rahul',
        );
        expect(repo.profile.name, 'Rahul');
        expect(repo.media.map((m) => m.id), ['media-rahul-1']);
        expect(repo.snapshot.family.any((f) => f.id == 'user-vishal'), isTrue);

        // 2. Logout
        await repo.resetForLogout();
        expect(repo.profile.userId, 'local_user');
        expect(repo.profile.name, 'Local User');
        expect(repo.media, isEmpty);
        expect(repo.snapshot.family, isEmpty);

        // 3. Login as Vishal (must NOT stay stuck on Rahul or throw Duplicate record)
        await repo.initForAuthenticatedUser(
          userId: 'user-vishal',
          name: 'Vishal',
          avatarTone: AvatarTone.blue,
          isAdmin: false,
          clearDemoSeed: true,
        );
        await repo.syncWithServer(
          serverUri: Uri.parse('http://127.0.0.1:8888'),
          token: 'token-vishal',
        );
        expect(repo.profile.userId, 'user-vishal');
        expect(repo.profile.name, 'Vishal');
        expect(repo.profile.isAdmin, isFalse);
        expect(repo.media.map((m) => m.id), ['media-vishal-1']);
        expect(repo.snapshot.family.any((f) => f.id == 'user-vishal'), isFalse);

        // 4. Verify explicit logout deleted Rahul's remote cached store on disk
        await repo.resetForLogout();
        expect(
          Directory('${tempDir.path}/users/user-rahul').existsSync(),
          isFalse,
        );
        await repo.initForAuthenticatedUser(
          userId: 'user-rahul',
          name: 'Rahul',
          avatarTone: AvatarTone.orange,
          isAdmin: true,
          clearDemoSeed: true,
        );
        expect(repo.profile.name, 'Rahul');
        expect(repo.media, isEmpty);
      },
    );

    test(
      'Detects tampered session userId via /api/auth/me, corrects forged isAdmin, and encrypts/migrates stores',
      () async {
        final secureMap = <String, String>{};
        SecureStorageService.debugMemoryStore = secureMap;
        addTearDown(() => SecureStorageService.debugMemoryStore = null);

        // 1. Tamper test: server says token belongs to user-rahul (non-admin),
        //    but local snapshot was tampered to user-papa.
        var tamperedTriggered = false;
        final mismatchClient = MockClient((request) async {
          if (request.url.path == '/api/auth/me') {
            return http.Response(
              jsonEncode({
                'user': {
                  'id': 'user-rahul',
                  'email': 'rahul@example.com',
                  'name': 'Rahul',
                  'avatarTone': 'orange',
                  'isAdmin': false,
                },
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        });

        final repo = LocalHomeRepository(
          store: MemorySnapshotStore(),
          apiClient: HomeSpaceApiClient(client: mismatchClient),
          onSessionTamperedOrRevoked: () async {
            tamperedTriggered = true;
          },
        );
        addTearDown(repo.dispose);
        await repo.initialize();

        await repo.initForAuthenticatedUser(
          userId: 'user-papa',
          name: 'Papa',
          avatarTone: AvatarTone.green,
          isAdmin: true,
          clearDemoSeed: true,
        );
        await repo.syncWithServer(
          serverUri: Uri.parse('http://127.0.0.1:8888'),
          token: 'jwt-rahul',
        );
        expect(tamperedTriggered, isTrue);

        // 2. Authoritative /api/auth/me corrects tampered isAdmin flag
        final adminCorrectClient = MockClient((request) async {
          if (request.url.path == '/api/auth/me') {
            return http.Response(
              jsonEncode({
                'user': {
                  'id': 'user-rahul',
                  'email': 'rahul@example.com',
                  'name': 'Rahul',
                  'avatarTone': 'orange',
                  'isAdmin': false,
                },
              }),
              200,
            );
          }
          if (request.url.path == '/api/media') {
            return http.Response(jsonEncode({'items': [], 'total': 0}), 200);
          }
          if (request.url.path == '/api/trash') {
            return http.Response(jsonEncode({'items': []}), 200);
          }
          if (request.url.path == '/api/albums') {
            return http.Response(jsonEncode({'albums': []}), 200);
          }
          return http.Response('{}', 404);
        });

        final repo2 = LocalHomeRepository(
          store: MemorySnapshotStore(),
          apiClient: HomeSpaceApiClient(client: adminCorrectClient),
        );
        addTearDown(repo2.dispose);
        await repo2.initialize();
        await repo2.initForAuthenticatedUser(
          userId: 'user-rahul',
          name: 'Rahul',
          avatarTone: AvatarTone.orange,
          isAdmin: true, // tampered locally
          clearDemoSeed: true,
        );
        await repo2.syncWithServer(
          serverUri: Uri.parse('http://127.0.0.1:8888'),
          token: 'jwt-rahul',
        );
        expect(repo2.profile.isAdmin, isFalse);

        // 3. FileSessionStore migrates plaintext session.json into secure storage & deletes plaintext
        final legacySessionFile = File('${tempDir.path}/session.json');
        legacySessionFile.writeAsStringSync(
          jsonEncode({'token': 'jwt-1', 'userId': 'user-rahul'}),
        );
        final sessionStore = FileSessionStore(
          () async => tempDir,
          useSecureStorage: true,
        );
        final loaded = await sessionStore.loadSession();
        expect(loaded?['userId'], 'user-rahul');
        expect(legacySessionFile.existsSync(), isFalse);
        expect(secureMap.containsKey('session_v1'), isTrue);

        // 4. KnownAccountsStore rejects tampered local-only record with non-local userId
        final legacyAccountsFile = File('${tempDir.path}/known_accounts.json');
        legacyAccountsFile.writeAsStringSync(
          jsonEncode({
            'papa@example.com': {
              'userId': 'user-papa',
              'email': 'papa@example.com',
              'name': 'Papa',
              'avatarTone': 'orange',
              'isAdmin': true,
              'isLocalOnly': true,
            },
          }),
        );
        KnownAccountsStore.customDirectory = tempDir;
        expect(await KnownAccountsStore.findByEmail('papa@example.com'), isNull);
      },
    );

    testWidgets(
      'Replacing email on AuthPage logs into the new user account and clears previous user profile',
      (tester) async {
        tester.view.physicalSize = const Size(412, 892);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final mockClient = MockClient((request) async {
          if (request.url.path == '/api/auth/login') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final email = body['email'] as String;
            if (email == 'rahul@example.com') {
              return http.Response(
                jsonEncode({
                  'token': 'jwt-rahul',
                  'user': {
                    'id': 'user-rahul',
                    'email': 'rahul@example.com',
                    'name': 'Rahul',
                    'avatarTone': 'orange',
                    'isAdmin': true,
                  },
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'token': 'jwt-vishal',
                'user': {
                  'id': 'user-vishal',
                  'email': 'vishal@example.com',
                  'name': 'Vishal',
                  'avatarTone': 'blue',
                  'isAdmin': false,
                },
              }),
              200,
            );
          }
          if (request.url.path == '/api/family/members') {
            return http.Response(
              jsonEncode({
                'members': [
                  {'id': 'user-rahul', 'name': 'Rahul'},
                  {'id': 'user-vishal', 'name': 'Vishal'},
                ],
              }),
              200,
            );
          }
          if (request.url.path == '/api/media') {
            return http.Response(jsonEncode({'items': [], 'total': 0}), 200);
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
        final session = FrontendSession(
          serverUri: Uri.parse('http://127.0.0.1:8888'),
        );
        session.onLogout = () async {
          await repo.resetForLogout();
        };
        addTearDown(repo.dispose);
        addTearDown(session.dispose);
        await repo.initialize();

        await tester.pumpWidget(
          HomeScope(
            repository: repo,
            child: MaterialApp(
              theme: spaceTheme(Brightness.light, SpacePage.profile),
              home: AuthPage(
                session: session,
                apiClientFactory: () => HomeSpaceApiClient(client: mockClient),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Login as Rahul
        await tester.enterText(
          find.byKey(const ValueKey('auth-Email')),
          'rahul@example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('auth-Password')),
          'password123',
        );
        await tester.ensureVisible(find.byKey(const ValueKey('auth-submit')));
        await tester.tap(find.byKey(const ValueKey('auth-submit')));
        await tester.pumpAndSettle();

        expect(session.userName, 'Rahul');
        expect(repo.profile.name, 'Rahul');

        // Logout & login as Vishal by replacing email
        await session.logout();
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('auth-Email')),
          'vishal@example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('auth-Password')),
          'password123',
        );
        await tester.ensureVisible(find.byKey(const ValueKey('auth-submit')));
        await tester.tap(find.byKey(const ValueKey('auth-submit')));
        await tester.pumpAndSettle();

        expect(session.userName, 'Vishal');
        expect(repo.profile.name, 'Vishal');
        expect(repo.profile.userId, 'user-vishal');
        expect(repo.profile.isAdmin, isFalse);
      },
    );

    testWidgets(
      'Shows Offline Cached vs Local Account indicators and places Auto-backup & About HomeSpace in exact Profile order',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final connection = HttpConnectionRepository(
          initialAddress: Uri.parse('http://127.0.0.1:8888'),
        );
        addTearDown(connection.dispose);
        final repo = LocalHomeRepository(
          store: MemorySnapshotStore(),
          customConnection: connection,
          initialAppearance: Appearance.light,
        );
        final session = FrontendSession();
        addTearDown(repo.dispose);
        addTearDown(session.dispose);

        await session.setAuthenticated(
          serverUri: Uri.parse('http://127.0.0.1:8888'),
          token: 'real-server-token',
          userId: 'user-vishal',
          email: 'vishal@example.com',
          name: 'Vishal',
          avatarTone: AvatarTone.blue,
        );

        await tester.pumpWidget(
          HomeSpaceApp(repository: repo, session: session),
        );
        await tester.pumpAndSettle();

        // 1. Offline / Cached account indicator on PhotosPage
        connection.markOffline(Uri.parse('http://127.0.0.1:8888'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('account-status-banner')), findsOneWidget);
        expect(find.text('Offline · Viewing cached account'), findsOneWidget);

        // 2. Navigate to Profile -> check Cached Account badge
        await tester.tap(find.byKey(const ValueKey('tab-profile')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('account-mode-badge')), findsOneWidget);
        expect(find.text('Offline · Cached account'), findsOneWidget);

        // 3. Verify Profile ordering:
        // StorageMeterCard -> Auto-backup -> ... -> About HomeSpace (second-last) -> Motion & accessibility (last)
        final storageBottom =
            tester.getBottomLeft(find.byKey(const ValueKey('storage-setting'))).dy;
        final backupTop =
            tester.getTopLeft(find.byKey(const ValueKey('backup-setting'))).dy;
        final appearanceTop =
            tester.getTopLeft(find.byKey(const ValueKey('appearance-setting'))).dy;
        final appLockTop =
            tester.getTopLeft(find.byKey(const ValueKey('app-lock-setting'))).dy;
        final aboutTop =
            tester.getTopLeft(find.byKey(const ValueKey('about-setting'))).dy;
        final motionTop =
            tester.getTopLeft(find.text('Motion & accessibility')).dy;

        expect(backupTop, greaterThan(storageBottom));
        expect(appearanceTop, greaterThan(backupTop));
        expect(aboutTop, greaterThan(appLockTop));
        expect(motionTop, greaterThan(aboutTop));

        // 4. Verify Auto-backup is NOT inside About HomeSpace sheet
        await tester.ensureVisible(find.byKey(const ValueKey('about-setting')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('about-setting')));
        await tester.pumpAndSettle();
        expect(find.text('Auto-backup folders'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        // 5. Switch to Local-only account token -> Local account indicator shown
        await session.setAuthenticated(
          serverUri: Uri.parse('http://127.0.0.1:8888'),
          token: 'local_123456',
          userId: 'local_vishal',
          email: 'vishal@example.com',
          name: 'Vishal',
          avatarTone: AvatarTone.blue,
        );
        await tester.pumpAndSettle();
        expect(find.text('Local account · Saved on this device'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('tab-profile')));
        await tester.pumpAndSettle();
        expect(find.text('Local account · Device only'), findsOneWidget);
      },
    );
  });
}
