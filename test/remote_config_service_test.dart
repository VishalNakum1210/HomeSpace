import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homespace/application/frontend_session.dart';
import 'package:homespace/data/local_home_repository.dart';
import 'package:homespace/data/snapshot_store.dart';
import 'package:homespace/pages/splash_page.dart';
import 'package:homespace/services/remote_config_service.dart';

void main() {
  tearDown(() {
    RemoteConfigService.debugMockFetcher = null;
    RemoteConfigService.debugMockHealthChecker = null;
  });

  group('Firebase Remote Config URL resolution', () {
    test('adopts verified Remote Config HTTPS URL and persists it in session store', () async {
      final store = MemorySessionStore();
      final session = FrontendSession(
        serverUri: Uri.parse('https://old-server.example.com:8443'),
        store: store,
      );
      addTearDown(session.dispose);

      RemoteConfigService.debugMockFetcher = ({required forceRefresh}) async =>
          'https://new-laptop.tailnet.ts.net:8443';
      RemoteConfigService.debugMockHealthChecker = (uri) async =>
          uri.host == 'new-laptop.tailnet.ts.net';

      final res = await RemoteConfigService.resolveAndApplyServerUrl(
        session: session,
        forceRefresh: true,
      );

      expect(res.source, RemoteUrlSource.remoteConfigVerified);
      expect(res.updated, isTrue);
      expect(res.uri.toString(), 'https://new-laptop.tailnet.ts.net:8443');
      expect(session.serverUri.toString(), 'https://new-laptop.tailnet.ts.net:8443');

      // Re-open app without logging in yet: saved serverUri must still restore
      final restoredSession = FrontendSession(store: store);
      addTearDown(restoredSession.dispose);
      final isAuth = await restoredSession.restoreSession();
      expect(isAuth, isFalse);
      expect(
        restoredSession.serverUri.toString(),
        'https://new-laptop.tailnet.ts.net:8443',
      );
    });

    test('falls back to saved URL when Remote Config URL fails /api/health and saved URL is healthy', () async {
      final session = FrontendSession(
        serverUri: Uri.parse('https://working-saved.example.com:8443'),
      );
      addTearDown(session.dispose);

      RemoteConfigService.debugMockFetcher = ({required forceRefresh}) async =>
          'https://broken-cloud.example.com:8443';
      RemoteConfigService.debugMockHealthChecker = (uri) async =>
          uri.host == 'working-saved.example.com';

      final res = await RemoteConfigService.resolveAndApplyServerUrl(
        session: session,
      );

      expect(res.source, RemoteUrlSource.savedFallback);
      expect(res.updated, isFalse);
      expect(
        session.serverUri.toString(),
        'https://working-saved.example.com:8443',
      );
    });

    test('replaces dead saved URL with valid HTTPS Remote Config URL', () async {
      final session = FrontendSession(
        serverUri: Uri.parse('https://dead-old-server.example.com:8443'),
      );
      addTearDown(session.dispose);

      RemoteConfigService.debugMockFetcher = ({required forceRefresh}) async =>
          'https://new-cloud-server.example.com';
      RemoteConfigService.debugMockHealthChecker = (_) async => false;

      final res = await RemoteConfigService.resolveAndApplyServerUrl(
        session: session,
      );

      expect(res.source, RemoteUrlSource.remoteConfigUnverifiedFallback);
      expect(res.updated, isTrue);
      expect(
        session.serverUri.toString(),
        'https://new-cloud-server.example.com',
      );
    });

    test('fresh install adopts valid HTTPS Remote Config URL even if laptop is sleeping', () async {
      final session = FrontendSession();
      addTearDown(session.dispose);

      RemoteConfigService.debugMockFetcher = ({required forceRefresh}) async =>
          'https://family-nas.example.com:8443';
      RemoteConfigService.debugMockHealthChecker = (_) async => false;

      final res = await RemoteConfigService.resolveAndApplyServerUrl(
        session: session,
      );

      expect(res.source, RemoteUrlSource.remoteConfigUnverifiedFallback);
      expect(res.updated, isTrue);
      expect(session.serverUri.toString(), 'https://family-nas.example.com:8443');
    });

    test('rejects insecure public http:// URL from Remote Config', () async {
      final session = FrontendSession(
        serverUri: Uri.parse('https://safe-saved.example.com:8443'),
      );
      addTearDown(session.dispose);

      RemoteConfigService.debugMockFetcher = ({required forceRefresh}) async =>
          'http://insecure-public.example.com:8888';
      RemoteConfigService.debugMockHealthChecker = (_) async => true;

      final res = await RemoteConfigService.resolveAndApplyServerUrl(
        session: session,
      );

      expect(res.source, RemoteUrlSource.savedFallback);
      expect(res.uri.toString(), 'https://safe-saved.example.com:8443');
    });

    testWidgets('SplashPage fetches Remote Config URL before navigating forward', (tester) async {
      final session = FrontendSession();
      final repository = LocalHomeRepository(store: MemorySnapshotStore());
      addTearDown(session.dispose);
      addTearDown(repository.dispose);

      RemoteConfigService.debugMockFetcher = ({required forceRefresh}) async =>
          'https://updated-via-splash.ts.net:8443';
      RemoteConfigService.debugMockHealthChecker = (_) async => true;

      var done = false;
      await tester.pumpWidget(
        MaterialApp(
          home: SplashPage(
            session: session,
            repository: repository,
            onInitialized: () => done = true,
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      expect(done, isTrue);
      expect(
        session.serverUri.toString(),
        'https://updated-via-splash.ts.net:8443',
      );
    });
  });
}
