import 'core/tracking_manifest.dart';
import 'core/tracking.dart';
import 'dal/remote/aes_cbc.dart';
import 'dal/remote/api_adapter.dart';
import 'dal/remote/browser_session_client.dart';
import 'domain/services/web_cloud_note_store.dart';
import 'presentation/frontend/widgets/workspace/content_job_access_web.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'core/settings.dart';
import 'core/landing_settings.dart';
import 'dal/remote/browser/session_browser.dart' as browser;
import 'domain/services/account_service.dart';
import 'domain/services/installed_account.dart';
import 'domain/services/local_workspace.dart';
import 'domain/services/my_notes_service.dart';
import 'domain/services/preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'presentation/frontend/widgets/account/my_notes_page.dart';
import 'presentation/frontend/widgets/account/sync_page.dart';
import 'presentation/frontend/widgets/workspace/installed_sign_in_page.dart';
import 'presentation/frontend/widgets/workspace/intro_page.dart';
import 'presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'presentation/frontend/widgets/workspace/tasks_workspace_page.dart';
import 'presentation/frontend/widgets/workspace/transcription_review_page.dart';
import 'presentation/frontend/widgets/workspace/content_job_review_page.dart';
import 'presentation/frontend/widgets/workspace/workspace_page.dart';
import 'presentation/frontend/widgets/workspace/writer_shell.dart';
import 'domain/services/annotations_service.dart';
import 'presentation/frontend/components/scope.dart';
import 'presentation/frontend/components/shell.dart';
import 'presentation/frontend/components/theme.dart';
import 'presentation/frontend/widgets/gallery/gallery_page.dart';
import 'presentation/frontend/widgets/landing/download_page.dart';
import 'presentation/frontend/widgets/landing/engineering_page.dart';
import 'presentation/frontend/widgets/landing/features_page.dart';
import 'presentation/frontend/widgets/landing/how_it_works_page.dart';
import 'presentation/frontend/widgets/landing/landing_page.dart';
import 'domain/services/discovery_reader_service.dart';
import 'presentation/frontend/widgets/discovery/discovery_pages.dart';
import 'presentation/frontend/widgets/instant/instant_page.dart';
import 'presentation/frontend/widgets/instant/instant_room_page.dart';

class AnnotationsApp extends StatefulWidget {
  final AnnotationsService? service;
  final String? initialLocation;
  final ScreenTrail? tracker;
  final bool trackingEnabled;

  /// The browser account; by default the real one in a browser and none in
  /// the installed apps (annotations#38).
  final AccountService? account;
  final MyNotesService? myNotes;

  /// The notes on this device. Installed apps give it and open the writer
  /// workspace (first start: the intro); the browser has none.
  final LocalWorkspace? workspace;

  /// True when the intro was seen (installed apps).
  final bool introSeen;

  /// The installed-app account (native handoff); null in the browser.
  final InstalledAccount? installed;

  /// Production handwriting transcription workflow access when enabled.
  final TranscriptionReviewAccess? transcriptionAccess;
  final ContentJobReviewAccess? contentJobsAccess;

  /// Optional callback fired whenever the installed-app route changes so the
  /// host platform can persist and restore the last visited screen.
  final Future<void> Function(String location)? onNativeRouteChanged;
  const AnnotationsApp({
    super.key,
    this.installed,
    this.workspace,
    this.introSeen = true,
    this.account,
    this.myNotes,
    this.service,
    this.initialLocation,
    this.tracker,
    this.trackingEnabled = true,
    this.transcriptionAccess,
    this.contentJobsAccess,
    this.onNativeRouteChanged,
  });
  @override
  State<AnnotationsApp> createState() => _AnnotationsAppState();
}

class _AnnotationsAppState extends State<AnnotationsApp> {
  late final service = widget.service ?? AnnotationsService();
  final preferences = Preferences();
  late final GoRouter router;
  HttpTrailTransport? _transport;
  late final tracker =
      widget.tracker ??
      createTracker(
        transport: _transport = createTrailTransport(),
        autoFlush: widget.trackingEnabled,
      );
  late final errors = ClientErrors(tracker);
  late final http.Client? _browserClient = kIsWeb
      ? browser.createCredentialsClient()
      : null;
  late final AccountService? account =
      widget.account ??
      (kIsWeb && _browserClient != null
          ? AccountService(
              client: _browserClient,
              appContextKey: Settings.current.appContextKey,
              authBase: Settings.current.authBase,
              platform: SessionPlatform(
                readCookie: browser.readCookie,
                deleteCookie: browser.deleteCookie,
                origin: browser.currentOrigin,
                open: (uri) => launchUrl(uri, webOnlyWindowName: '_self'),
                aes: aesCbcEncrypt,
              ),
            )
          : null);
  late final CloudSyncTracker _cloudSyncTracker = CloudSyncTracker();
  late final MyNotesService? myNotes =
      widget.myNotes ??
      (_browserClient != null
          ? MyNotesService(
              client: _browserClient,
              csrfProvider: () => account?.currentCsrf,
              syncTracker: _cloudSyncTracker,
            )
          : null);
  late final LocalWorkspace? _effectiveWorkspace =
      widget.workspace ??
      (account != null && myNotes != null
          ? openWebCloudWorkspace(
              account: account!,
              myNotes: myNotes!,
              syncTracker: myNotes!.syncTracker ?? _cloudSyncTracker,
              conflictPolicyReader: () => preferences.syncConflictPolicy,
            )
          : null);
  late final ContentJobReviewAccess? _effectiveContentJobs =
      widget.contentJobsAccess ??
      (widget.workspace == null && account != null
          ? openWebContentJobAccess(
              account: account!,
              api: ApiAdapter(
                client: BrowserSessionClient(
                  account!,
                  _browserClient ?? myNotes?.client ?? account!.httpClient,
                ),
                base: service.api.base,
              ),
            )
          : null);
  void trackRoute() {
    final delegateUri = router.routerDelegate.currentConfiguration.uri;
    final uri = delegateUri.path.isNotEmpty
        ? delegateUri
        : router.routeInformationProvider.value.uri;
    tracker.view(uri.path);
    final persist = widget.onNativeRouteChanged;
    if (persist != null) {
      final loc = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
      persist(loc);
    }
  }

  static bool _isSyncRoute(String? location) {
    if (location == null || location.isEmpty) return false;
    final path = Uri.tryParse(location)?.path;
    return path == AccountService.syncPath ||
        path == '${AccountService.syncPath}/';
  }

  @override
  void initState() {
    super.initState();
    registerDesignLicenses();
    preferences.load();
    // Skip the boot session check on /sync so SyncPage._redeem() owns the
    // exchange and subsequent identity check without a racing 403.
    final bootRoute = widget.initialLocation;
    final skipBootCheck =
        _isSyncRoute(bootRoute) ||
        (bootRoute == null &&
            (_isSyncRoute(
                  WidgetsBinding.instance.platformDispatcher.defaultRouteName,
                ) ||
                (kIsWeb && _isSyncRoute(Uri.base.path))));
    if (!skipBootCheck) {
      account?.check();
    }
    widget.installed?.check();
    if (widget.trackingEnabled) errors.install();
    service.api.onError = (error, stack, operation) => errors.report(
      error,
      stack,
      operation: operation,
      type: 'ApiError',
      httpStatus: error is ApiError ? error.status : null,
    );
    router = GoRouter(
      initialLocation:
          widget.initialLocation ??
          (widget.workspace == null
              ? null
              : widget.introSeen
              ? '/v1/write'
              : '/v1/welcome'),
      observers: [ScreenTrailObserver(tracker)],
      routes: [
        GoRoute(path: '/', redirect: (_, _) => '/v1/home'),
        // The shared editor takes the whole window, like the note editor
        // (annotations#44); the site navigation stays on /v1/instant.
        GoRoute(
          path: '/v1/instant/:code',
          builder: (_, state) => Scaffold(
            body: SafeArea(
              child: InstantRoomPage(code: state.pathParameters['code']!),
            ),
          ),
        ),
        if (widget.workspace != null) ...[
          GoRoute(path: '/v1/welcome', builder: (_, _) => const IntroPage()),
          GoRoute(
            path: '/v1/sign-in',
            builder: (_, _) => const WriterShell(
              centerInViewport: true,
              child: InstalledSignInPage(),
            ),
          ),
          GoRoute(
            path: '/v1/write',
            builder: (_, _) => const WriterShell(child: WorkspacePage()),
          ),
          GoRoute(
            path: '/v1/write/:id',
            builder: (_, state) => NoteEditorPage(
              key: ValueKey(state.pathParameters['id']),
              noteId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/v1/instant',
            builder: (_, _) =>
                const WriterShell(child: InstantPage(backToWorkspace: true)),
          ),
          GoRoute(
            path: '/v1/tasks',
            builder: (_, _) => const TasksWorkspacePage(),
          ),
        ],
        if (widget.workspace == null) ...[
          GoRoute(
            path: AccountService.myNotesPath,
            builder: (_, _) => const MyNotesPage(),
          ),
          GoRoute(
            path: '/v1/tasks',
            builder: (_, _) => const TasksWorkspacePage(),
          ),
          GoRoute(
            path: '${AccountService.myNotesPath}/:id',
            builder: (_, state) => WebNoteEditorPage(
              key: ValueKey(state.pathParameters['id']),
              noteId: state.pathParameters['id']!,
            ),
          ),
        ],
        GoRoute(
          path: AccountService.syncPath,
          builder: (_, state) => Scaffold(
            body: SyncPage(
              token: state.uri.queryParameters[AccountService.tokenParam] ?? '',
              onAddress: browser.replaceAddress,
            ),
          ),
        ),
        ShellRoute(
          builder: (_, state, child) => PageShell(
            location: state.uri.path,
            internal:
                state.fullPath == AccountService.myNotesPath ||
                state.fullPath == '${AccountService.myNotesPath}/:id',
            child: child,
          ),
          routes: [
            GoRoute(
              path: '/v1/home',
              builder: (_, _) => const ShellPage(child: LandingPage()),
            ),
            GoRoute(
              path: '/v1/home/features',
              builder: (_, _) => const ShellPage(child: FeaturesPage()),
            ),
            GoRoute(
              path: '/v1/home/how-it-works',
              builder: (_, _) => const ShellPage(child: HowItWorksPage()),
            ),
            GoRoute(
              path: '/v1/home/engineering',
              builder: (_, _) => const ShellPage(child: EngineeringPage()),
            ),
            GoRoute(
              path: '/v1/home/download',
              builder: (_, state) => ShellPage(
                child: DownloadPage(
                  selectedPlatform: InstallPlatform.parse(
                    state.uri.queryParameters['platform'],
                  ),
                ),
              ),
            ),
            GoRoute(
              path: '/v1/menu',
              builder: (_, state) {
                final q = state.uri.queryParameters;
                return ShellPage(
                  child: BrowsePage(
                    query: DiscoveryQuery(
                      q: q['q'] ?? '',
                      tag: q['tag'],
                      authorId: q['author'],
                      language: q['language'],
                      projectId: q['project'],
                    ),
                  ),
                );
              },
            ),
            GoRoute(
              path: '/v1/authors/:id',
              builder: (_, state) => ShellPage(
                child: AuthorPage(authorId: state.pathParameters['id']!),
              ),
            ),
            GoRoute(
              path: '/v1/projects/:id',
              builder: (_, state) => ShellPage(
                child: ProjectPage(projectId: state.pathParameters['id']!),
              ),
            ),
            GoRoute(
              path: '/v1/public/notes/:id',
              builder: (_, state) => ShellPage(
                child: ReaderPage(
                  key: ValueKey(state.uri.toString()),
                  noteId: state.pathParameters['id']!,
                  view: switch (state.uri.queryParameters['view']) {
                    'typed' => NoteViewMode.typed,
                    'original' => NoteViewMode.original,
                    _ => null,
                  },
                ),
              ),
            ),
            GoRoute(
              path: '/v1/menu/:channel/:slug',
              // Historical post URLs have no authorized mapping to a public
              // note ID. Keep a local not-found state without fetching /posts.
              builder: (_, _) => const ShellPage(child: NotFoundState()),
            ),
            if (widget.workspace == null)
              GoRoute(
                path: '/v1/instant',
                builder: (_, _) => const ShellPage(child: InstantPage()),
              ),

            // Design review only: release builds have no gallery route.
            if (kDebugMode)
              GoRoute(
                path: '/v1/gallery',
                builder: (_, _) => const ShellPage(child: GalleryPage()),
              ),
          ],
        ),
      ],
    );
    router.routeInformationProvider.addListener(trackRoute);
    router.routerDelegate.addListener(trackRoute);
    trackRoute();
  }

  @override
  void dispose() {
    router.routeInformationProvider.removeListener(trackRoute);
    router.routerDelegate.removeListener(trackRoute);
    router.dispose();
    service.api.onError = null;
    errors.dispose();
    tracker.dispose();
    _transport?.close();
    preferences.dispose();
    _browserClient?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: preferences,
    builder: (_, _) => AppScope(
      preferences: preferences,
      service: service,
      account: account,
      myNotes: myNotes,
      workspace: _effectiveWorkspace,
      installed: widget.installed,
      transcriptionAccess: widget.transcriptionAccess,
      contentJobsAccess: _effectiveContentJobs,
      child: MaterialApp.router(
        restorationScopeId: 'asodya_annotations',
        title: 'Annotations',
        debugShowCheckedModeBanner: false,
        theme: appTheme(Brightness.light),
        darkTheme: appTheme(Brightness.dark),
        themeMode: preferences.theme,
        routerConfig: router,
        // The text editor of note blocks needs its localizations (#23).
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        builder: (context, child) => ScreenTrailRoot(
          tracker: tracker,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    ),
  );
}
