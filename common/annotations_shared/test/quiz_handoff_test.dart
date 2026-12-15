import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/core/settings.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/aes_cbc.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/certifications_handoff_launcher.dart';
import 'package:annotations_shared/domain/services/installed_account.dart';
import 'package:annotations_shared/domain/services/linux_scheme_probe.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/domain/services/native_auth_service.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/prepared_certification_service.dart';
import 'package:annotations_shared/domain/services/web_cloud_note_store.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/quiz_prepare_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'design_goldens_test.dart' show loadAppFonts;

const _studyUuid = '11111111-2222-3333-4444-555555555555';

class _TestSwitchableInstalledAccount extends InstalledAccount {
  _TestSwitchableInstalledAccount(NativeSession session, http.Client client)
    : _session = session,
      super(
        auth: NativeAuthService(
          client: client,
          storage: InMemorySecureSessionStorage(),
        ),
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: 'test-only-key',
      );

  NativeSession? _session;

  @override
  NativeSession? get activeSession => _session;

  @override
  bool get signedIn => _session != null;

  @override
  String? get localOwnerId => _session?.verifiedUserUuidId;

  @override
  String get userUuidId => _session?.verifiedUserUuidId ?? '';

  void switchTo(NativeSession? session) {
    _session = session;
    notifyListeners();
  }
}

class _BrowserStubAccount extends AccountService {
  _BrowserStubAccount(http.Client client)
    : super(
        client: client,
        gateway: 'https://api.asodya.com',
        platform: SessionPlatform(
          readCookie: (name) => name == 'csrf' ? 'csrf-web' : null,
          deleteCookie: (_) {},
          origin: () => 'https://annotations.asodya.com',
          open: (_) async {},
          aes: aesCbcEncrypt,
        ),
      );

  @override
  AccountStatus get status => AccountStatus.signedIn;

  @override
  bool get signedIn => true;

  @override
  String get userUuidId => 'owner-web-1';

  @override
  String get email => 'owner@example.com';

  @override
  String? get currentCsrf => 'csrf-web';
}

InstalledAccount _dummyInstalledAccount() => InstalledAccount(
  auth: NativeAuthService(
    client: MockClient((_) async => http.Response('{}', 200)),
    storage: InMemorySecureSessionStorage(),
  ),
  client: MockClient((_) async => http.Response('{}', 200)),
  platform: 'linux',
  open: (_) async {},
  aes: aesCbcEncrypt,
  appContextKey: 'test-only-key',
);

Future<void> _pumpFrames(WidgetTester tester, [int count = 12]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  for (final platform in [TargetPlatform.macOS, TargetPlatform.iOS]) {
    for (final available in [true, false]) {
      test(
        'Apple $platform native receiver available=$available preserves UUID-only target',
        () async {
          var fallbacks = 0;
          Uri? target;
          final launcher = CertificationsHandoffLauncher(
            isWeb: false,
            platform: platform,
            appleNativeLauncher: (uri) async {
              target = uri;
              return available;
            },
          );
          final result = await launcher.openStudy(
            studyId: _studyUuid,
            session: const NativeSession(
              sessionId: 'test-session',
              csrfToken: 'test-csrf',
            ),
            installed: _dummyInstalledAccount(),
            launchBrowserFallback: () async {
              fallbacks++;
            },
          );
          expect(
            target.toString(),
            'https://certifications.asodya.com/v1/studies/$_studyUuid',
          );
          expect(target!.hasQuery, isFalse);
          expect(target!.hasFragment, isFalse);
          expect(target!.userInfo, isEmpty);
          expect(result.launchedNativeApp, available);
          expect(fallbacks, available ? 0 : 1);
        },
      );
    }
    test(
      'Apple $platform owner change cancels pending native return and fallback',
      () async {
        var current = true, fallback = false;
        final launcher = CertificationsHandoffLauncher(
          isWeb: false,
          platform: platform,
          appleNativeLauncher: (_) async {
            current = false;
            return true;
          },
        );
        final result = await launcher.openStudy(
          studyId: _studyUuid,
          session: const NativeSession(
            sessionId: 'test-session',
            csrfToken: 'test-csrf',
          ),
          installed: _dummyInstalledAccount(),
          isCurrent: () => current,
          launchBrowserFallback: () async {
            fallback = true;
          },
        );
        expect(result.outcome, CertificationsDispatchOutcome.cancelled);
        expect(fallback, isFalse);
      },
    );
  }

  setUpAll(loadAppFonts);

  group('CertificationsHandoffLauncher', () {
    test('builds canonical web and linux URIs with no query or fragment', () {
      expect(
        CertificationsHandoffLauncher.resolveCertificationsHost(
          authBase: 'https://auth.asodya.com',
        ),
        'certifications.asodya.com',
      );
      expect(
        CertificationsHandoffLauncher.resolveCertificationsHost(
          authBase: 'https://auth.staging.asodya.com',
        ),
        'certifications.staging.asodya.com',
      );
      expect(
        CertificationsHandoffLauncher.resolveCertificationsHost(
          authBase: 'https://login.example.com',
        ),
        'certifications.asodya.com',
      );

      final webUri = CertificationsHandoffLauncher.webStudyUri(
        _studyUuid,
        authBase: 'https://auth.asodya.com',
      );
      expect(
        webUri.toString(),
        'https://certifications.asodya.com/v1/studies/$_studyUuid',
      );
      expect(webUri.hasQuery, isFalse);
      expect(webUri.hasFragment, isFalse);

      final linuxUri = CertificationsHandoffLauncher.linuxStudyUri(_studyUuid);
      expect(
        linuxUri.toString(),
        'asodya-certifications://open/v1/studies/$_studyUuid',
      );
      expect(linuxUri.hasQuery, isFalse);
      expect(linuxUri.hasFragment, isFalse);
    });

    test(
      'validates canonical UUIDs before building study URIs or launching',
      () async {
        const uppercaseUuid = '11111111-2222-3333-4444-5555555555AA';
        expect(
          CertificationsHandoffLauncher.isCanonicalStudyId(_studyUuid),
          isTrue,
        );
        expect(
          CertificationsHandoffLauncher.isCanonicalStudyId(uppercaseUuid),
          isTrue,
        );

        for (final invalid in const [
          '',
          '   ',
          ' $_studyUuid ',
          'study-1',
          '$_studyUuid/extra',
          '$_studyUuid?a=1',
          '$_studyUuid#frag',
          '11111111-2222-3333-4444-55555555555g',
          '11111111-2222-3333-4444-55555555555',
        ]) {
          expect(
            CertificationsHandoffLauncher.isCanonicalStudyId(invalid),
            isFalse,
            reason: 'Expected invalid studyId "$invalid"',
          );
          expect(
            () => CertificationsHandoffLauncher.webStudyUri(invalid),
            throwsArgumentError,
          );
          expect(
            () => CertificationsHandoffLauncher.linuxStudyUri(invalid),
            throwsArgumentError,
          );
        }

        var launched = false;
        final launcher = CertificationsHandoffLauncher(
          isWeb: true,
          urlLauncher: (_, _) async {
            launched = true;
            return true;
          },
        );
        await expectLater(
          () => launcher.openStudy(studyId: '$_studyUuid/extra'),
          throwsArgumentError,
        );
        expect(launched, isFalse);
      },
    );

    test('matches only exact Certifications Linux desktop entry id', () {
      expect(
        isExpectedLinuxDesktopHandler('com.asodya.certifications.desktop\n'),
        isTrue,
      );
      expect(
        isExpectedLinuxDesktopHandler(
          '  COM.ASODYA.CERTIFICATIONS.DESKTOP\r\n',
        ),
        isTrue,
      );
      for (final other in const [
        '',
        '   ',
        'firefox.desktop',
        'org.chromium.Chromium.desktop',
        'com.asodya.certifications.desktop.bak',
      ]) {
        expect(
          isExpectedLinuxDesktopHandler(other),
          isFalse,
          reason: 'Expected "$other" not to match',
        );
      }
    });

    test('web dispatches canonical /v1/studies/{uuid} externally', () async {
      final launched = <(Uri, LaunchMode)>[];
      final launcher = CertificationsHandoffLauncher(
        isWeb: true,
        urlLauncher: (uri, mode) async {
          launched.add((uri, mode));
          return true;
        },
      );

      final result = await launcher.openStudy(
        studyId: _studyUuid,
        authBase: 'https://auth.asodya.com',
      );

      expect(result.outcome, CertificationsDispatchOutcome.web);
      expect(result.launchedNativeApp, isFalse);
      expect(launched, [
        (
          Uri.parse('https://certifications.asodya.com/v1/studies/$_studyUuid'),
          LaunchMode.externalApplication,
        ),
      ]);
    });

    test(
      'android dispatches package-targeted MethodChannel when Certifications is installed',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        const channel = MethodChannel(
          'com.asodya.annotations/certifications_handoff',
        );
        final channelCalls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              channelCalls.add(call);
              return true;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );

        final launched = <(Uri, LaunchMode)>[];
        var fallbackCalled = false;
        final installed = _dummyInstalledAccount();
        const session = NativeSession(
          sessionId: 'sess-1',
          csrfToken: 'csrf-1',
          verifiedUserUuidId: 'owner-1',
        );
        final launcher = CertificationsHandoffLauncher(
          isWeb: false,
          platform: TargetPlatform.android,
          urlLauncher: (uri, mode) async {
            launched.add((uri, mode));
            return true;
          },
        );

        final result = await launcher.openStudy(
          studyId: _studyUuid,
          session: session,
          installed: installed,
          authBase: 'https://auth.asodya.com',
          launchBrowserFallback: () async {
            fallbackCalled = true;
          },
        );

        expect(result.outcome, CertificationsDispatchOutcome.androidNativeApp);
        expect(result.launchedNativeApp, isTrue);
        expect(fallbackCalled, isFalse);
        expect(launched, isEmpty);
        expect(channelCalls.single.method, 'launchCertificationsStudy');
        expect(channelCalls.single.arguments, {
          'url': 'https://certifications.asodya.com/v1/studies/$_studyUuid',
          'package': 'com.asodya.certifications',
        });
      },
    );

    test(
      'android falls back to browser continuation when native receiver is absent (API 24-29 safe)',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        const channel = MethodChannel(
          'com.asodya.annotations/certifications_handoff',
        );
        final channelCalls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              channelCalls.add(call);
              return false;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );

        final launched = <(Uri, LaunchMode)>[];
        var fallbackCalled = 0;
        final installed = _dummyInstalledAccount();
        const session = NativeSession(
          sessionId: 'sess-1',
          csrfToken: 'csrf-1',
          verifiedUserUuidId: 'owner-1',
        );
        final launcher = CertificationsHandoffLauncher(
          isWeb: false,
          platform: TargetPlatform.android,
          urlLauncher: (uri, mode) async {
            launched.add((uri, mode));
            return true;
          },
        );

        final resultFalse = await launcher.openStudy(
          studyId: _studyUuid,
          session: session,
          installed: installed,
          authBase: 'https://auth.asodya.com',
          launchBrowserFallback: () async {
            fallbackCalled++;
          },
        );

        expect(
          resultFalse.outcome,
          CertificationsDispatchOutcome.browserFallback,
        );
        expect(resultFalse.launchedNativeApp, isFalse);
        expect(fallbackCalled, 1);
        expect(launched, isEmpty);
        expect(channelCalls.single.method, 'launchCertificationsStudy');

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        final resultMissingPlugin = await launcher.openStudy(
          studyId: _studyUuid,
          session: session,
          installed: installed,
          authBase: 'https://auth.asodya.com',
          launchBrowserFallback: () async {
            fallbackCalled++;
          },
        );
        expect(
          resultMissingPlugin.outcome,
          CertificationsDispatchOutcome.browserFallback,
        );
        expect(fallbackCalled, 2);
        expect(launched, isEmpty);
      },
    );

    test(
      'openStudy cancels cleanly if owner scope changes during native probe',
      () async {
        final installed = _dummyInstalledAccount();
        const session = NativeSession(
          sessionId: 'sess-1',
          csrfToken: 'csrf-1',
          verifiedUserUuidId: 'owner-1',
        );
        var linuxCurrent = true;
        var linuxUrlLaunched = false;
        var linuxFallback = false;
        final linuxLauncher = CertificationsHandoffLauncher(
          isWeb: false,
          platform: TargetPlatform.linux,
          hasLinuxHandler: () async {
            linuxCurrent = false;
            return true;
          },
          urlLauncher: (_, _) async {
            linuxUrlLaunched = true;
            return true;
          },
        );
        final linuxResult = await linuxLauncher.openStudy(
          studyId: _studyUuid,
          session: session,
          installed: installed,
          isCurrent: () => linuxCurrent,
          launchBrowserFallback: () async {
            linuxFallback = true;
          },
        );
        expect(linuxResult.outcome, CertificationsDispatchOutcome.cancelled);
        expect(linuxUrlLaunched, isFalse);
        expect(linuxFallback, isFalse);

        var androidCurrent = true;
        var androidUrlLaunched = false;
        var androidFallback = false;
        final androidLauncher = CertificationsHandoffLauncher(
          isWeb: false,
          platform: TargetPlatform.android,
          androidNativeLauncher: (_) async {
            androidCurrent = false;
            return true;
          },
          urlLauncher: (_, _) async {
            androidUrlLaunched = true;
            return true;
          },
        );
        final androidResult = await androidLauncher.openStudy(
          studyId: _studyUuid,
          session: session,
          installed: installed,
          isCurrent: () => androidCurrent,
          launchBrowserFallback: () async {
            androidFallback = true;
          },
        );
        expect(androidResult.outcome, CertificationsDispatchOutcome.cancelled);
        expect(androidUrlLaunched, isFalse);
        expect(androidFallback, isFalse);
      },
    );

    test('linux dispatches custom URI when desktop handler exists', () async {
      final launched = <(Uri, LaunchMode)>[];
      var fallbackCalled = false;
      final installed = _dummyInstalledAccount();
      const session = NativeSession(
        sessionId: 'sess-1',
        csrfToken: 'csrf-1',
        verifiedUserUuidId: 'owner-1',
      );
      final launcher = CertificationsHandoffLauncher(
        isWeb: false,
        platform: TargetPlatform.linux,
        hasLinuxHandler: () async => true,
        urlLauncher: (uri, mode) async {
          launched.add((uri, mode));
          return true;
        },
      );

      final result = await launcher.openStudy(
        studyId: _studyUuid,
        session: session,
        installed: installed,
        launchBrowserFallback: () async {
          fallbackCalled = true;
        },
      );

      expect(result.outcome, CertificationsDispatchOutcome.linuxNativeApp);
      expect(result.launchedNativeApp, isTrue);
      expect(fallbackCalled, isFalse);
      expect(launched, [
        (
          Uri.parse('asodya-certifications://open/v1/studies/$_studyUuid'),
          LaunchMode.externalApplication,
        ),
      ]);
    });

    test(
      'linux falls back to browser continuation when handler is absent',
      () async {
        final launched = <(Uri, LaunchMode)>[];
        var fallbackCalled = false;
        final installed = _dummyInstalledAccount();
        const session = NativeSession(
          sessionId: 'sess-1',
          csrfToken: 'csrf-1',
          verifiedUserUuidId: 'owner-1',
        );
        final launcher = CertificationsHandoffLauncher(
          isWeb: false,
          platform: TargetPlatform.linux,
          hasLinuxHandler: () async => false,
          urlLauncher: (uri, mode) async {
            launched.add((uri, mode));
            return true;
          },
        );

        final result = await launcher.openStudy(
          studyId: _studyUuid,
          session: session,
          installed: installed,
          launchBrowserFallback: () async {
            fallbackCalled = true;
          },
        );

        expect(result.outcome, CertificationsDispatchOutcome.browserFallback);
        expect(result.launchedNativeApp, isFalse);
        expect(fallbackCalled, isTrue);
        expect(launched, isEmpty);
      },
    );
  });

  group('QuizPrepareToolbarButton & QuizHandoffDialog & QuizSourceSelectorDialog', () {
    testWidgets(
      'QuizPrepareToolbarButton animates when busy on desktop and mobile',
      (tester) async {
        final preferences = Preferences();
        addTearDown(preferences.dispose);

        Widget wrap(Widget child) => AppScope(
          preferences: preferences,
          service: AnnotationsService(
            api: ApiAdapter(
              base: Settings.current.apiBase,
              client: MockClient((_) async => http.Response('{}', 200)),
            ),
          ),
          child: MaterialApp(
            theme: appTheme(Brightness.dark),
            home: Scaffold(body: Center(child: child)),
          ),
        );

        await tester.pumpWidget(
          wrap(
            const QuizPrepareToolbarButton(
              key: Key('editor-prepare-quiz'),
              compact: false,
              busy: true,
              isContinue: true,
              onPressed: null,
            ),
          ),
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Preparing…'), findsOneWidget);

        await tester.pumpWidget(
          wrap(
            const QuizPrepareToolbarButton(
              key: Key('editor-prepare-quiz'),
              compact: true,
              busy: true,
              isContinue: false,
              onPressed: null,
            ),
          ),
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      },
    );

    testWidgets(
      'QuizHandoffDialog transitions preparing -> concluded -> open & error',
      (tester) async {
        final preferences = Preferences();
        addTearDown(preferences.dispose);
        final controller = QuizHandoffController(
          isContinue: false,
          initialStage: 'Preparing note and attachments…',
        );
        addTearDown(controller.dispose);
        var openedCount = 0;
        var closedCount = 0;

        await tester.pumpWidget(
          AppScope(
            preferences: preferences,
            service: AnnotationsService(
              api: ApiAdapter(
                base: Settings.current.apiBase,
                client: MockClient((_) async => http.Response('{}', 200)),
              ),
            ),
            child: MaterialApp(
              theme: appTheme(Brightness.dark),
              home: Scaffold(
                body: QuizHandoffDialog(
                  controller: controller,
                  strings: const QuizHandoffStrings(
                    preparingTitle: 'Preparing quiz in Certifications',
                    openingTitle: 'Opening quiz in Certifications',
                    waitNote: 'Please wait while your study is prepared.',
                    concludedTitle: 'Quiz ready in Certifications',
                    concludedBody:
                        'Preparation concluded. Open the study in Certifications to start when you are ready.',
                    openCta: 'Open in Certifications',
                    openingCta: 'Opening…',
                    errorTitle: 'Could not prepare quiz',
                    closeLabel: 'Close',
                  ),
                  onOpen: () async {
                    openedCount++;
                  },
                  onClose: () {
                    closedCount++;
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('quiz-handoff-dialog')), findsOneWidget);
        expect(find.text('Preparing quiz in Certifications'), findsOneWidget);
        expect(find.text('Preparing note and attachments…'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.byKey(const Key('quiz-handoff-open')), findsNothing);

        controller.setStage('Creating study in Certifications…');
        await tester.pump();
        expect(find.text('Creating study in Certifications…'), findsOneWidget);

        controller.setConcluded(studyTitle: 'Organic Chemistry Lecture 4');
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('quiz-handoff-concluded')), findsOneWidget);
        expect(find.text('Quiz ready in Certifications'), findsOneWidget);
        expect(find.text('Organic Chemistry Lecture 4'), findsOneWidget);
        await tester.tap(find.byKey(const Key('quiz-handoff-open')));
        await tester.pumpAndSettle();
        expect(openedCount, 1);

        controller.setError('This prepared study is no longer available.');
        await tester.pumpAndSettle();
        expect(find.text('Could not prepare quiz'), findsOneWidget);
        await tester.tap(find.byKey(const Key('quiz-handoff-close')));
        await tester.pump();
        expect(closedCount, 1);
      },
    );

    for (final (size, mode, locale) in [
      (const Size(1280, 800), Brightness.dark, 'en'),
      (const Size(1280, 800), Brightness.light, 'en'),
      (const Size(768, 1024), Brightness.dark, 'pt-BR'),
      (const Size(390, 844), Brightness.dark, 'en'),
      (const Size(360, 800), Brightness.light, 'th'),
    ]) {
      testWidgets(
        'QuizSourceSelectorDialog fits cleanly without overflow at ${size.width.toInt()}x${size.height.toInt()} ($mode, $locale)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);

          final errors = <FlutterErrorDetails>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = (details) {
            errors.add(details);
          };
          addTearDown(() => FlutterError.onError = prevOnError);

          final preferences = Preferences();
          preferences.locale = locale;
          addTearDown(preferences.dispose);

          const options = [
            QuizSourceOption(
              id: 'note_original',
              label: 'Original note text only',
              source: PreparedCertificationSource(
                kind: 'note_original',
                selectionKind: 'all',
              ),
            ),
            QuizSourceOption(
              id: 'file:f1',
              fileId: 'f1',
              label:
                  'very-long-attached-organic-chemistry-reference-workbook-2026-edition.pdf',
              attachment: LocalAttachment(
                id: 'f1',
                name:
                    'very-long-attached-organic-chemistry-reference-workbook-2026-edition.pdf',
                type: 'application/pdf',
                size: 245760,
                path: '/tmp/f1.pdf',
              ),
            ),
          ];

          await tester.pumpWidget(
            AppScope(
              preferences: preferences,
              service: AnnotationsService(
                api: ApiAdapter(
                  base: Settings.current.apiBase,
                  client: MockClient((_) async => http.Response('{}', 200)),
                ),
              ),
              child: MaterialApp(
                theme: appTheme(mode),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: QuizSourceSelectorDialog(
                      noteTitle: 'Organic Chemistry Lecture 4',
                      representationLabel: 'Original',
                      initialStudyTitle: 'Organic Chemistry Lecture 4',
                      sourceLimitMessage:
                          'Note sources include readable text only. Select attached files separately.',
                      options: options,
                      strings: QuizSourceDialogStrings.of(context),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final confirmFinder = find.byKey(const Key('quiz-source-confirm'));
          expect(confirmFinder, findsOneWidget);
          expect(tester.widget<FilledButton>(confirmFinder).onPressed, isNull);

          final checkFinder = find.byKey(
            const Key('quiz-source-note_original'),
          );
          expect(checkFinder, findsOneWidget);
          final boxTopLeft = tester.getTopLeft(checkFinder);
          final labelTopLeft = tester.getTopLeft(
            find.text('Original note text only'),
          );
          expect(boxTopLeft.dx, lessThan(labelTopLeft.dx));

          await tester.tap(checkFinder);
          await tester.pumpAndSettle();
          expect(
            tester.widget<FilledButton>(confirmFinder).onPressed,
            isNotNull,
          );

          expect(errors, isEmpty);
        },
      );
    }

    testWidgets(
      'NoteEditorPage shows animated Preparing button while gated and blocks double tap',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        late Directory root;
        late SqliteNoteStore store;
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('quiz_busy_test_');
          store = await SqliteNoteStore.open(root.path);
        });
        addTearDown(() async {
          await store.close();
          await root.delete(recursive: true);
        });

        final schema = DocumentSchema('note-original', 1);
        await tester.runAsync(() async {
          await store.save(
            LocalNoteDraft(
              id: 'n-busy',
              schema: schema,
              document: NoteDocument.fromJson({
                'page': {
                  'width': 1000,
                  'background': {'kind': 'blank'},
                },
                'items': [
                  {
                    'id': 't1',
                    'kind': 'text',
                    'x': 0,
                    'y': 0,
                    'width': 300,
                    'height': 40,
                    'spans': [
                      {'text': 'Catalyst notes'},
                    ],
                  },
                ],
              }, schema: schema),
              title: 'Catalyst notes',
              accountId: 'owner-1',
            ),
          );
          await store.setSync(
            'n-busy',
            state: LocalSyncState.synced,
            accountId: 'owner-1',
            serverNoteId: 'srv-n-busy',
            serverRevision: 1,
            serverOriginalRevisionId: 'rev-1',
          );
        });

        final catalogStarted = Completer<void>();
        final releaseCatalog = Completer<http.Response>();
        var catalogCalls = 0;

        final apiClient = MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path == '/apps/annotations/v1/me/notes/srv-n-busy') {
            catalogCalls++;
            if (!catalogStarted.isCompleted) catalogStarted.complete();
            return releaseCatalog.future;
          }
          return http.Response('{}', 404);
        });
        addTearDown(apiClient.close);

        final accountClient = MockClient((_) async => http.Response('{}', 200));
        addTearDown(accountClient.close);
        final account = _TestSwitchableInstalledAccount(
          const NativeSession(
            sessionId: 'sess-1',
            csrfToken: 'csrf-1',
            verifiedUserUuidId: 'owner-1',
          ),
          accountClient,
        );
        final workspace = LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: PlatformProfile.fullWriter,
        );
        final preferences = Preferences();
        addTearDown(preferences.dispose);

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 900);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          AppScope(
            preferences: preferences,
            service: AnnotationsService(
              api: ApiAdapter(
                base: 'https://api.asodya.com/apps/annotations/v1',
                client: apiClient,
              ),
            ),
            workspace: workspace,
            installed: account,
            child: MaterialApp(
              theme: appTheme(Brightness.dark),
              home: const NoteEditorPage(noteId: 'n-busy'),
            ),
          ),
        );
        await _pumpFrames(tester);

        await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
        await tester.pump();
        await tester.runAsync(() => catalogStarted.future);
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Preparing…'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // Second tap while busy must be ignored.
        await tester.tap(
          find.byKey(const Key('editor-prepare-quiz')),
          warnIfMissed: false,
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(catalogCalls, 1);

        releaseCatalog.complete(http.Response('{}', 500));
        await _pumpFrames(tester);
        expect(find.text('Preparing…'), findsNothing);
      },
    );

    testWidgets(
      'Web owner flow opens modal loading -> concluded popup -> /v1/studies/{uuid}',
      (tester) async {
        final noteJson = {
          'note_id': 'n-web-1',
          'client_note_id': 'local-web-1',
          'main_representation': 'original',
          'revision': 2,
          'title': 'Thermodynamics Lecture',
          'tags': <String>[],
          'project_ids': <String>[],
          'updated_at': 1796500000,
          'published': false,
          'provenance': {'platform': 'web', 'device': 'Browser'},
          'representations': [
            {
              'representation': 'original',
              'revision_id': 'rev-orig-2',
              'schema_version': 1,
              'document': {
                'page': {
                  'width': 1000,
                  'background': {'kind': 'blank'},
                },
                'items': [
                  {
                    'id': 't1',
                    'kind': 'text',
                    'x': 20,
                    'y': 20,
                    'width': 320,
                    'height': 48,
                    'spans': [
                      {'text': 'Entropy always increases.'},
                    ],
                  },
                ],
              },
            },
          ],
        };

        final studyCreateStarted = Completer<void>();
        final releaseStudyCreate = Completer<http.Response>();

        final ownerClient = MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path == '/apps/annotations/v1/me/notes/n-web-1') {
            return http.Response(jsonEncode(noteJson), 200);
          }
          if (request.method == 'POST' &&
              request.url.path ==
                  '/apps/annotations/v1/me/notes/n-web-1/certifications/prepared') {
            if (!studyCreateStarted.isCompleted) studyCreateStarted.complete();
            return releaseStudyCreate.future;
          }
          if (request.method == 'GET' &&
              request.url.path ==
                  '/apps/certifications/v1/studies/$_studyUuid') {
            return http.Response(
              jsonEncode({
                'study': {
                  'id': _studyUuid,
                  'title': 'Thermodynamics Lecture',
                  'status': 'draft',
                },
                'sources': [],
                'quota': {'used_bytes': 0, 'max_bytes': 100},
                'config': {'language': 'en', 'count': 10},
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });
        addTearDown(ownerClient.close);

        final account = _BrowserStubAccount(ownerClient);
        addTearDown(account.dispose);
        final myNotes = MyNotesService(
          apiBase: 'https://api.asodya.com/apps/annotations/v1',
          client: ownerClient,
          csrfProvider: () => 'csrf-web',
        );
        final workspace = openWebCloudWorkspace(
          account: account,
          myNotes: myNotes,
        );
        await tester.runAsync(() => workspace.store.load('n-web-1'));

        final launched = <(Uri, LaunchMode)>[];
        final webLauncher = CertificationsHandoffLauncher(
          isWeb: true,
          urlLauncher: (uri, mode) async {
            launched.add((uri, mode));
            return true;
          },
        );
        final preferences = Preferences();
        addTearDown(preferences.dispose);

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 900);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          AppScope(
            preferences: preferences,
            service: AnnotationsService(
              api: ApiAdapter(
                base: 'https://api.asodya.com/apps/annotations/v1',
                client: ownerClient,
              ),
            ),
            workspace: workspace,
            account: account,
            myNotes: myNotes,
            child: MaterialApp(
              theme: appTheme(Brightness.dark),
              home: NoteEditorPage(
                noteId: 'n-web-1',
                workspacePath: '/v1/me/notes',
                certificationsLauncherForTesting: webLauncher,
              ),
            ),
          ),
        );
        await _pumpFrames(tester);

        await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('quiz-source-note_original')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('quiz-source-confirm')));
        await tester.pump();
        await tester.runAsync(() => studyCreateStarted.future);
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(const Key('quiz-handoff-dialog')), findsOneWidget);
        expect(find.text('Creating study in Certifications…'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);

        releaseStudyCreate.complete(
          http.Response(
            jsonEncode({
              'study': {
                'id': _studyUuid,
                'title': 'Thermodynamics Lecture',
                'status': 'draft',
              },
              'sources': [],
              'quota': {'used_bytes': 0, 'max_bytes': 100},
              'config': {'language': 'en', 'count': 10},
            }),
            201,
          ),
        );
        await _pumpFrames(tester);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('quiz-handoff-concluded')), findsOneWidget);
        expect(find.text('Quiz ready in Certifications'), findsOneWidget);
        expect(launched, isEmpty);

        await tester.tap(find.byKey(const Key('quiz-handoff-open')));
        await tester.pumpAndSettle();

        expect(launched, [
          (
            Uri.parse(
              'https://certifications.asodya.com/v1/studies/$_studyUuid',
            ),
            LaunchMode.externalApplication,
          ),
        ]);
      },
    );

    testWidgets(
      'owner change while modal dialog is concluded closes dialog without launching',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        late Directory root;
        late SqliteNoteStore store;
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('quiz_owner_close_');
          store = await SqliteNoteStore.open(root.path);
        });
        addTearDown(() async {
          await store.close();
          await root.delete(recursive: true);
        });

        final schema = DocumentSchema('note-original', 1);
        await tester.runAsync(() async {
          await store.save(
            LocalNoteDraft(
              id: 'n-race',
              schema: schema,
              document: NoteDocument.fromJson({
                'page': {
                  'width': 1000,
                  'background': {'kind': 'blank'},
                },
                'items': [
                  {
                    'id': 't1',
                    'kind': 'text',
                    'x': 0,
                    'y': 0,
                    'width': 300,
                    'height': 40,
                    'spans': [
                      {'text': 'Race check'},
                    ],
                  },
                ],
              }, schema: schema),
              title: 'Race note',
              accountId: 'owner-a',
            ),
          );
          await store.setSync(
            'n-race',
            state: LocalSyncState.synced,
            accountId: 'owner-a',
            serverNoteId: 'srv-race',
            serverRevision: 1,
            serverOriginalRevisionId: 'rev-1',
          );
          await store.savePreparedStudyReference(
            'n-race',
            accountId: 'owner-a',
            serverNoteId: 'srv-race',
            serverRevision: 1,
            studyId: _studyUuid,
          );
        });

        final apiClient = MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path == '/apps/annotations/v1/me/notes/srv-race') {
            return http.Response(
              jsonEncode({
                'note_id': 'srv-race',
                'revision': 1,
                'title': 'Race note',
                'representations': [
                  {
                    'representation': 'original',
                    'revision_id': 'rev-1',
                    'document': {
                      'page': {
                        'width': 1000,
                        'background': {'kind': 'blank'},
                      },
                      'items': [
                        {
                          'id': 't1',
                          'kind': 'text',
                          'spans': [
                            {'text': 'Race check'},
                          ],
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }
          if (request.method == 'GET' &&
              request.url.path ==
                  '/apps/certifications/v1/studies/$_studyUuid') {
            return http.Response(
              jsonEncode({
                'study': {
                  'id': _studyUuid,
                  'title': 'Race study',
                  'status': 'draft',
                },
                'sources': [],
                'quota': {'used_bytes': 0, 'max_bytes': 100},
                'config': {'language': 'en', 'count': 10},
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });
        addTearDown(apiClient.close);

        final accountClient = MockClient((_) async => http.Response('{}', 200));
        addTearDown(accountClient.close);
        final account = _TestSwitchableInstalledAccount(
          const NativeSession(
            sessionId: 'sess-a',
            csrfToken: 'csrf-a',
            verifiedUserUuidId: 'owner-a',
          ),
          accountClient,
        );
        final workspace = LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: PlatformProfile.fullWriter,
        );
        final launched = <Uri>[];
        final launcher = CertificationsHandoffLauncher(
          isWeb: false,
          platform: TargetPlatform.linux,
          hasLinuxHandler: () async => true,
          urlLauncher: (uri, _) async {
            launched.add(uri);
            return true;
          },
        );
        final preferences = Preferences();
        addTearDown(preferences.dispose);

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 900);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          AppScope(
            preferences: preferences,
            service: AnnotationsService(
              api: ApiAdapter(
                base: 'https://api.asodya.com/apps/annotations/v1',
                client: apiClient,
              ),
            ),
            workspace: workspace,
            installed: account,
            child: MaterialApp(
              theme: appTheme(Brightness.dark),
              home: NoteEditorPage(
                noteId: 'n-race',
                certificationsLauncherForTesting: launcher,
              ),
            ),
          ),
        );
        await _pumpFrames(tester);

        await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
        await _pumpFrames(tester);
        expect(find.byKey(const Key('quiz-handoff-concluded')), findsOneWidget);

        // Switch owner before user taps Open in Certifications.
        account.switchTo(
          const NativeSession(
            sessionId: 'sess-b',
            csrfToken: 'csrf-b',
            verifiedUserUuidId: 'owner-b',
          ),
        );
        await _pumpFrames(tester);

        await tester.tap(find.byKey(const Key('quiz-handoff-open')));
        await _pumpFrames(tester);

        expect(launched, isEmpty);
        expect(find.byKey(const Key('quiz-handoff-dialog')), findsNothing);
      },
    );

    testWidgets('NoteEditorPage native Linux & Android launch and error recovery', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      late Directory root;
      late SqliteNoteStore store;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('quiz_native_e2e_');
        store = await SqliteNoteStore.open(root.path);
      });
      addTearDown(() async {
        await store.close();
        await root.delete(recursive: true);
      });

      final schema = DocumentSchema('note-original', 1);
      await tester.runAsync(() async {
        await store.save(
          LocalNoteDraft(
            id: 'n-native',
            schema: schema,
            document: NoteDocument.fromJson({
              'page': {
                'width': 1000,
                'background': {'kind': 'blank'},
              },
              'items': [
                {
                  'id': 't1',
                  'kind': 'text',
                  'x': 0,
                  'y': 0,
                  'width': 300,
                  'height': 40,
                  'spans': [
                    {'text': 'Native handoff check'},
                  ],
                },
              ],
            }, schema: schema),
            title: 'Native note',
            accountId: 'owner-nat',
          ),
        );
        await store.setSync(
          'n-native',
          state: LocalSyncState.synced,
          accountId: 'owner-nat',
          serverNoteId: 'srv-nat',
          serverRevision: 1,
          serverOriginalRevisionId: 'rev-1',
        );
        await store.savePreparedStudyReference(
          'n-native',
          accountId: 'owner-nat',
          serverNoteId: 'srv-nat',
          serverRevision: 1,
          studyId: _studyUuid,
        );
      });

      var failStudyRead = false;
      final apiClient = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/apps/annotations/v1/me/notes/srv-nat') {
          return http.Response(
            jsonEncode({
              'note_id': 'srv-nat',
              'revision': 1,
              'title': 'Native note',
              'representations': [
                {
                  'representation': 'original',
                  'revision_id': 'rev-1',
                  'document': {
                    'page': {
                      'width': 1000,
                      'background': {'kind': 'blank'},
                    },
                    'items': [
                      {
                        'id': 't1',
                        'kind': 'text',
                        'spans': [
                          {'text': 'Native handoff check'},
                        ],
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/apps/certifications/v1/studies/$_studyUuid') {
          if (failStudyRead) return http.Response('{}', 500);
          return http.Response(
            jsonEncode({
              'study': {
                'id': _studyUuid,
                'title': 'Native study',
                'status': 'draft',
              },
              'sources': [],
              'quota': {'used_bytes': 0, 'max_bytes': 100},
              'config': {'language': 'en', 'count': 10},
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(apiClient.close);

      final accountClient = MockClient((_) async => http.Response('{}', 200));
      addTearDown(accountClient.close);
      final account = _TestSwitchableInstalledAccount(
        const NativeSession(
          sessionId: 'sess-nat',
          csrfToken: 'csrf-nat',
          verifiedUserUuidId: 'owner-nat',
        ),
        accountClient,
      );
      final workspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.fullWriter,
      );
      final preferences = Preferences();
      addTearDown(preferences.dispose);

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(tester.view.reset);

      // 1. Linux desktop handler installed -> custom URI dispatch
      final linuxLaunched = <(Uri, LaunchMode)>[];
      final linuxLauncher = CertificationsHandoffLauncher(
        isWeb: false,
        platform: TargetPlatform.linux,
        hasLinuxHandler: () async => true,
        urlLauncher: (uri, mode) async {
          linuxLaunched.add((uri, mode));
          return true;
        },
      );

      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(
            api: ApiAdapter(
              base: 'https://api.asodya.com/apps/annotations/v1',
              client: apiClient,
            ),
          ),
          workspace: workspace,
          installed: account,
          child: MaterialApp(
            theme: appTheme(Brightness.dark),
            home: NoteEditorPage(
              noteId: 'n-native',
              certificationsLauncherForTesting: linuxLauncher,
            ),
          ),
        ),
      );
      await _pumpFrames(tester);

      await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('quiz-handoff-concluded')), findsOneWidget);
      await tester.tap(find.byKey(const Key('quiz-handoff-open')));
      await _pumpFrames(tester);

      expect(linuxLaunched, [
        (
          Uri.parse('asodya-certifications://open/v1/studies/$_studyUuid'),
          LaunchMode.externalApplication,
        ),
      ]);

      // 2. Android package-targeted native launch
      final androidLaunched = <Uri>[];
      final androidLauncher = CertificationsHandoffLauncher(
        isWeb: false,
        platform: TargetPlatform.android,
        androidNativeLauncher: (uri) async {
          androidLaunched.add(uri);
          return true;
        },
      );
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(
            api: ApiAdapter(
              base: 'https://api.asodya.com/apps/annotations/v1',
              client: apiClient,
            ),
          ),
          workspace: workspace,
          installed: account,
          child: MaterialApp(
            key: const Key('android-app'),
            theme: appTheme(Brightness.dark),
            home: NoteEditorPage(
              noteId: 'n-native',
              certificationsLauncherForTesting: androidLauncher,
            ),
          ),
        ),
      );
      await _pumpFrames(tester);

      await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('quiz-handoff-open')));
      await _pumpFrames(tester);

      expect(androidLaunched, [
        Uri.parse('https://certifications.asodya.com/v1/studies/$_studyUuid'),
      ]);

      // 3. Error recovery inside modal dialog (500 on study read)
      failStudyRead = true;
      await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
      await _pumpFrames(tester);
      expect(find.text('Could not prepare quiz'), findsOneWidget);
      await tester.tap(find.byKey(const Key('quiz-handoff-close')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('quiz-handoff-dialog')), findsNothing);
      expect(find.text('Preparing…'), findsNothing);
      failStudyRead = false;

      // 4. Async account change during Linux handler probe aborts dispatch without arming return
      var switchedDuringProbe = false;
      var switchedLaunched = false;
      final switchProbeLauncher = CertificationsHandoffLauncher(
        isWeb: false,
        platform: TargetPlatform.linux,
        hasLinuxHandler: () async {
          if (!switchedDuringProbe) {
            switchedDuringProbe = true;
            account.switchTo(
              const NativeSession(
                sessionId: 'sess-other',
                csrfToken: 'csrf-other',
                verifiedUserUuidId: 'owner-other',
              ),
            );
          }
          return true;
        },
        urlLauncher: (_, _) async {
          switchedLaunched = true;
          return true;
        },
      );
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(
            api: ApiAdapter(
              base: 'https://api.asodya.com/apps/annotations/v1',
              client: apiClient,
            ),
          ),
          workspace: workspace,
          installed: account,
          child: MaterialApp(
            key: const Key('switch-probe-app'),
            theme: appTheme(Brightness.dark),
            home: NoteEditorPage(
              noteId: 'n-native',
              certificationsLauncherForTesting: switchProbeLauncher,
            ),
          ),
        ),
      );
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('quiz-handoff-open')));
      await _pumpFrames(tester);
      expect(switchedDuringProbe, isTrue);
      expect(switchedLaunched, isFalse);

      // 5. Malformed stored preparedStudyId shows unavailable error without dispatch
      await tester.runAsync(() async {
        await store.savePreparedStudyReference(
          'n-native',
          accountId: 'owner-nat',
          serverNoteId: 'srv-nat',
          serverRevision: 1,
          studyId: 'malformed/extra',
        );
      });
      account.switchTo(
        const NativeSession(
          sessionId: 'sess-nat',
          csrfToken: 'csrf-nat',
          verifiedUserUuidId: 'owner-nat',
        ),
      );
      var malformedLaunched = false;
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(
            api: ApiAdapter(
              base: 'https://api.asodya.com/apps/annotations/v1',
              client: apiClient,
            ),
          ),
          workspace: workspace,
          installed: account,
          child: MaterialApp(
            key: const Key('malformed-app'),
            theme: appTheme(Brightness.dark),
            home: NoteEditorPage(
              noteId: 'n-native',
              certificationsLauncherForTesting: CertificationsHandoffLauncher(
                isWeb: false,
                platform: TargetPlatform.linux,
                hasLinuxHandler: () async => true,
                urlLauncher: (_, _) async {
                  malformedLaunched = true;
                  return true;
                },
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
      await _pumpFrames(tester);
      expect(find.text('Could not prepare quiz'), findsOneWidget);
      expect(
        find.text(
          'This prepared study is no longer available. Choose sources to prepare a new one.',
        ),
        findsOneWidget,
      );
      expect(malformedLaunched, isFalse);
      await tester.tap(find.byKey(const Key('quiz-handoff-close')));
      await _pumpFrames(tester);
    });
  });
}
