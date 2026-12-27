import 'dart:convert';
import 'dart:typed_data';

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/landing_settings.dart';
import 'package:annotations_shared/core/settings.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/discovery_reader_service.dart';
import 'package:annotations_shared/domain/services/legal_consent_service.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/components/account_menu.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_cache.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/tasks_workspace_page.dart';
import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'attachment_fixtures.dart';
import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets(
    'AppBrand and Footer render locked AsodyaLogo without Asodya prefix',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1300, 1000);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        AnnotationsApp(
          trackingEnabled: false,
          initialLocation: '/v1/home/engineering',
          service: fixtureService(),
        ),
      );
      await tester.pumpAndSettle();

      final logos = tester
          .widgetList<AsodyaLogo>(find.byType(AsodyaLogo))
          .toList();
      expect(logos.length, greaterThanOrEqualTo(2));
      for (final logo in logos) {
        expect(logo.app, AsodyaAppId.annotations);
      }
      expect(find.text('Asodya Annotations'), findsNothing);
    },
  );

  test('shared avatar URL uses /user/avatar/v1/{user_uuid_id} strictly', () {
    expect(
      Settings.userAvatarUriForGateway(
        'https://api.asodya.com/',
        'user-123-abc',
      ).toString(),
      'https://api.asodya.com/user/avatar/v1/user-123-abc',
    );
    expect(
      Settings.userAvatarUriForGateway('https://api.asodya.com', '   '),
      isNull,
    );
    expect(
      LandingSettings.support,
      'https://supports.asodya.com?app=annotations',
    );
    expect(LandingSettings.profile, 'https://profile.asodya.com');
    expect(LandingSettings.tasks, 'https://tasks.asodya.com');
    expect(
      LandingSettings.tasksUri(taskId: 'task-42').toString(),
      'https://tasks.asodya.com/tasks/task-42',
    );
    expect(
      LandingSettings.tasksUri(draftId: 'draft-9').toString(),
      'https://tasks.asodya.com/drafts/draft-9',
    );
    expect(
      LandingSettings.publicTaskUri('pub-77').toString(),
      'https://tasks.asodya.com/public/tasks/pub-77',
    );
  });

  testWidgets(
    'Account menu and MyNotes sidebar expose Profile, Support, and shared avatar',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1300, 1000);
      addTearDown(tester.view.reset);

      final client = MockClient((req) async {
        if (req.url.path == '/user/info/v1/') {
          return http.Response(
            jsonEncode({
              'data': {
                'email': 'wilson@example.test',
                'uuid_id': 'uuid-007',
                'first_name': 'Wilson',
                'last_name': 'Borba',
              },
            }),
            200,
          );
        }
        if (req.url.path == '/apps/annotations/v1/notes') {
          return http.Response(jsonEncode({'items': []}), 200);
        }
        if (req.url.path == '/apps/annotations/v1/projects') {
          return http.Response(jsonEncode({'items': []}), 200);
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final account = AccountService(
        client: client,
        gateway: 'https://api.asodya.com',
        platform: SessionPlatform(
          readCookie: (name) => name == 'csrf' ? 'csrf-token' : null,
          deleteCookie: (_) {},
          origin: () => 'https://annotations.asodya.com',
          open: (_) async {},
          aes: (_, _, data) async => Uint8List.fromList(data),
        ),
      );
      addTearDown(account.dispose);

      final myNotes = MyNotesService(
        client: client,
        apiBase: 'https://api.asodya.com/apps/annotations/v1',
        csrfProvider: () => 'csrf-token',
      );

      await tester.pumpWidget(
        AnnotationsApp(
          trackingEnabled: false,
          initialLocation: AccountService.myNotesPath,
          service: fixtureService(),
          account: account,
          myNotes: myNotes,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        account.avatarUri?.toString(),
        'https://api.asodya.com/user/avatar/v1/uuid-007',
      );
      final avatar = tester.widget<AccountAvatar>(
        find.byKey(const Key('account-avatar')),
      );
      expect(
        avatar.avatarUrl?.toString(),
        'https://api.asodya.com/user/avatar/v1/uuid-007',
      );

      // Expand bottom-left sidebar account block to verify Profile, Support, and non-admin gating.
      await tester.tap(
        find.byKey(const Key('my-notes-sidebar-account-trigger')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('my-notes-sidebar-account-panel')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('sidebar-profile')), findsOneWidget);
      expect(find.byKey(const Key('sidebar-support')), findsOneWidget);
      expect(find.byKey(const Key('sidebar-admin')), findsNothing);
    },
  );

  test(
    'TaskCardService unwraps Rule 28 Option 2 envelopes across all 6 AI draft routes',
    () async {
      final calls = <String>[];
      final client = MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        if (req.method == 'POST' && req.url.path.endsWith('/tasks/ai-extract')) {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['selection_text'], 'Buy milk and submit lab report');
          expect(body['draft_kind'], 'simple_tasks');
          expect(body['source_note_id'], 'note-99');
          return http.Response(
            jsonEncode({
              'message': {
                'code': 'draft_created',
                'text': 'AI task draft created.',
              },
              'data': {
                'draft': {
                  'draft_id': 'draft-1',
                  'status': 'pending_review',
                  'draft_kind': 'simple_tasks',
                  'source_note_id': 'note-99',
                  'source_excerpt': 'Buy milk and submit lab report',
                  'items': [
                    {'title': 'Buy milk'},
                    {
                      'title': 'Submit lab report',
                      'suggested_due_date': '2026-12-30',
                    },
                  ],
                },
              },
            }),
            201,
          );
        }
        if (req.method == 'GET' && req.url.path.endsWith('/tasks/drafts')) {
          return http.Response(
            jsonEncode({
              'message': {
                'code': 'drafts_listed',
                'text': 'AI task drafts retrieved.',
              },
              'data': {
                'drafts': [
                  {
                    'draft_id': 'draft-1',
                    'status': 'pending_review',
                    'items': [
                      {'title': 'Buy milk'},
                    ],
                  },
                ],
              },
            }),
            200,
          );
        }
        if (req.method == 'GET' &&
            req.url.path.endsWith('/tasks/drafts/draft-1')) {
          return http.Response(
            jsonEncode({
              'message': {
                'code': 'draft_retrieved',
                'text': 'AI task draft retrieved.',
              },
              'data': {
                'draft': {
                  'draft_id': 'draft-1',
                  'status': 'pending_review',
                  'items': [
                    {'title': 'Buy milk'},
                  ],
                },
              },
            }),
            200,
          );
        }
        if (req.method == 'PATCH' &&
            req.url.path.endsWith('/tasks/drafts/draft-1')) {
          return http.Response(
            jsonEncode({
              'message': {
                'code': 'draft_updated',
                'text': 'AI task draft updated.',
              },
              'data': {
                'draft': {
                  'draft_id': 'draft-1',
                  'status': 'pending_review',
                  'items': [
                    {'title': 'Buy oat milk'},
                  ],
                },
              },
            }),
            200,
          );
        }
        if (req.method == 'POST' &&
            req.url.path.endsWith('/tasks/drafts/draft-1/apply')) {
          return http.Response(
            jsonEncode({
              'message': {
                'code': 'draft_applied',
                'text': 'AI task draft applied.',
              },
              'data': {
                'draft': {'draft_id': 'draft-1', 'status': 'applied'},
                'created_tasks': [
                  {
                    'task_id': 'task-101',
                    'title': 'Buy oat milk',
                    'status': 'todo',
                  },
                ],
              },
            }),
            200,
          );
        }
        if (req.method == 'POST' &&
            req.url.path.endsWith('/tasks/drafts/draft-2/discard')) {
          return http.Response(
            jsonEncode({
              'message': {
                'code': 'draft_discarded',
                'text': 'AI task draft discarded.',
              },
              'data': {
                'draft': {'draft_id': 'draft-2', 'status': 'discarded'},
              },
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final service = TaskCardService(
        ApiAdapter(
          client: client,
          base: 'https://api.asodya.com/apps/annotations/v1',
        ),
      );

      final extracted = await service.extractAiTaskDraft(
        selectionText: 'Buy milk and submit lab report',
        sourceNoteId: 'note-99',
      );
      expect(extracted.draftId, 'draft-1');
      expect(extracted.items, hasLength(2));
      expect(extracted.items.last.suggestedDueDate, '2026-12-30');

      final listed = await service.listAiTaskDrafts(status: 'pending_review');
      expect(listed.single.draftId, 'draft-1');

      final detail = await service.getAiTaskDraft('draft-1');
      expect(detail.draftId, 'draft-1');

      final updated = await service.updateAiTaskDraft(
        'draft-1',
        items: const [AiTaskDraftItem(title: 'Buy oat milk')],
      );
      expect(updated.items.single.title, 'Buy oat milk');

      final applied = await service.applyAiTaskDraft('draft-1');
      expect(applied.draft.status, 'applied');
      expect(applied.createdTasks.single.taskId, 'task-101');
      expect(applied.createdTasks.single.status, TaskStatus.open);

      final discarded = await service.discardAiTaskDraft('draft-2');
      expect(discarded.status, 'discarded');

      expect(calls, [
        'POST /apps/annotations/v1/tasks/ai-extract',
        'GET /apps/annotations/v1/tasks/drafts',
        'GET /apps/annotations/v1/tasks/drafts/draft-1',
        'PATCH /apps/annotations/v1/tasks/drafts/draft-1',
        'POST /apps/annotations/v1/tasks/drafts/draft-1/apply',
        'POST /apps/annotations/v1/tasks/drafts/draft-2/discard',
      ]);
    },
  );

  testWidgets(
    'Public reader displays explicitly public task cards and locks private task cards',
    (tester) async {
      final doc =
          NoteDocument.fromJson(
                readablePublicDocument({
                  'blocks': [
                    {
                      'id': 'b-public',
                      'kind': 'task_card',
                      'task_id': 'task-pub-1',
                      'restricted': false,
                      'public_share_id': 'share-abc',
                      'title': 'Publish release checklist',
                      'status': 'in_progress',
                      'due_date': '2026-12-31',
                    },
                    {
                      'id': 'b-private',
                      'kind': 'task_card',
                      'task_id': 'task-priv-2',
                      'restricted': true,
                    },
                  ],
                }),
                schema: DocumentSchema('note-typed', 1),
              )
              as TypedDocument;
      final files = AttachmentCache(FileStore());
      addTearDown(files.dispose);

      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: Scaffold(
              body: TypedNoteReader(
                document: doc,
                files: files,
                onPlay: (_) {},
                publicProjection: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Explicitly public task renders safe projection with Open button.
      expect(
        find.byKey(const ValueKey('public-typed-task-b-public')),
        findsOneWidget,
      );
      expect(find.text('Publish release checklist'), findsOneWidget);
      // Private task stays strictly locked.
      expect(find.byKey(const Key('locked-b-private')), findsOneWidget);
    },
  );

  testWidgets(
    'TasksWorkspacePage wires AI drafts dialog and Open in Tasks handoff',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 820);
      addTearDown(tester.view.reset);

      var applied = false;
      final client = MockClient((req) async {
        if (req.method == 'GET' && req.url.path.endsWith('/tasks')) {
          return http.Response(
            jsonEncode({
              'items': applied
                  ? [
                      {
                        'task_id': 'task-ai-1',
                        'title': 'Review chemistry notes',
                        'status': 'todo',
                      },
                    ]
                  : [],
            }),
            200,
          );
        }
        if (req.method == 'GET' && req.url.path.endsWith('/tasks/drafts')) {
          return http.Response(
            jsonEncode({
              'message': {'code': 'drafts_listed', 'text': 'ok'},
              'data': {'drafts': []},
            }),
            200,
          );
        }
        if (req.method == 'POST' && req.url.path.endsWith('/tasks/ai-extract')) {
          return http.Response(
            jsonEncode({
              'message': {'code': 'draft_created', 'text': 'ok'},
              'data': {
                'draft': {
                  'draft_id': 'draft-77',
                  'status': 'pending_review',
                  'source_excerpt': 'Review chemistry notes before Monday',
                  'items': [
                    {'title': 'Review chemistry notes'},
                  ],
                },
              },
            }),
            201,
          );
        }
        if (req.method == 'POST' &&
            req.url.path.endsWith('/tasks/drafts/draft-77/apply')) {
          applied = true;
          return http.Response(
            jsonEncode({
              'message': {'code': 'draft_applied', 'text': 'ok'},
              'data': {
                'draft': {'draft_id': 'draft-77', 'status': 'applied'},
                'created_tasks': [
                  {
                    'task_id': 'task-ai-1',
                    'title': 'Review chemistry notes',
                    'status': 'todo',
                  },
                ],
              },
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final service = TaskCardService(
        ApiAdapter(
          client: client,
          base: 'https://api.asodya.com/apps/annotations/v1',
        ),
      );

      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: TasksWorkspacePage(service: service),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tasks-open-external')), findsOneWidget);
      expect(find.byKey(const Key('tasks-ai-drafts-button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('tasks-ai-drafts-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-ai-drafts-dialog')), findsOneWidget);
      expect(find.text('AI OUTPUT'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('tasks-ai-extract-input')),
        'Review chemistry notes before Monday',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tasks-ai-extract-submit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-ai-draft-draft-77')), findsOneWidget);

      await tester.tap(find.byKey(const Key('tasks-ai-draft-apply-draft-77')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tasks-ai-drafts-close')));
      await tester.pumpAndSettle();

      expect(find.text('Review chemistry notes'), findsWidgets);
    },
  );

  test(
    'AnnotationsLegalConsentService persists local acceptance and syncs with domain_api',
    () async {
      SharedPreferences.setMockInitialValues({});
      const consent = AnnotationsLegalConsentService();
      expect(await consent.hasAcceptedLocally(), isFalse);

      final recorded = await consent.recordLocalAcceptance(
        now: DateTime.utc(2026, 12, 27, 4, 0, 0),
      );
      expect(recorded.isComplete, isTrue);
      expect(recorded.needsRemoteSync, isTrue);
      expect(await consent.hasAcceptedLocally(), isTrue);

      final acceptedDocs = <String>[];
      final client = MockClient((req) async {
        if (req.method == 'GET' &&
            req.url.path == '/apps/domain/v1/legal/status') {
          return http.Response(
            jsonEncode({
              'message': {'code': 'legal_status', 'text': 'ok'},
              'data': {
                'terms_of_service': {'accepted': false},
                'privacy_policy': {'accepted': true},
              },
            }),
            200,
          );
        }
        if (req.method == 'POST' &&
            req.url.path == '/apps/domain/v1/legal/accept') {
          expect(req.headers['X-CSRF-Token'], 'csrf-123');
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          acceptedDocs.add('${body['document_type']}');
          return http.Response(
            jsonEncode({
              'message': {'code': 'legal_accepted', 'text': 'ok'},
              'data': {'accepted': true},
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final ok = await consent.syncPendingWithGateway(
        client: client,
        gatewayOrigin: 'https://api.asodya.com',
        headersFor: ({bool mutation = false}) => {
          'Cookie': 'sid=abc',
          if (mutation) 'X-CSRF-Token': 'csrf-123',
        },
      );
      expect(ok, isTrue);
      expect(acceptedDocs, ['terms_of_service']);

      final after = await consent.readLocal();
      expect(after?.synced, isTrue);
      expect(after?.needsRemoteSync, isFalse);
    },
  );

  testWidgets(
    'Issue #123: landing hero keeps strictly 1 CTA and mobile top bar stays clean across EN/PT/TH',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      addTearDown(tester.view.reset);

      for (final locale in ['en', 'pt-BR', 'th']) {
        for (final width in [320.0, 390.0]) {
          SharedPreferences.setMockInitialValues({'annotations.locale': locale});
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 844);

          final client = MockClient((req) async {
            if (req.url.path == '/user/info/v1/') {
              return http.Response('{}', 401);
            }
            if (req.url.path == '/public/notes') {
              return http.Response(jsonEncode({'items': []}), 200);
            }
            return http.Response('{}', 404);
          });
          addTearDown(client.close);

          final account = AccountService(
            client: client,
            gateway: 'https://api.asodya.com',
            platform: SessionPlatform(
              readCookie: (_) => null,
              deleteCookie: (_) {},
              origin: () => 'https://annotations.asodya.com',
              open: (_) async {},
              aes: (_, _, data) async => Uint8List.fromList(data),
            ),
          );
          addTearDown(account.dispose);

          await tester.pumpWidget(
            AnnotationsApp(
              trackingEnabled: false,
              initialLocation: '/v1/home',
              service: fixtureService(),
              account: account,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$width $locale');

          // Hero renders strictly 1 CTA button (no 4-button cluster).
          expect(find.byKey(const Key('overview-sign-in')), findsOneWidget);
          expect(find.byKey(const Key('overview-download')), findsNothing);
          expect(find.byKey(const Key('overview-browse')), findsNothing);
          expect(find.byKey(const Key('overview-instant')), findsNothing);

          // Mobile top bar keeps brand on left, bordered 44x44 menu on right,
          // and hides theme/language controls inside the drawer.
          final brandBox = tester.getRect(find.byKey(const Key('brand-home')));
          final menuBox = tester.getRect(find.byKey(const Key('tabs-menu')));
          expect(brandBox.left, lessThan(menuBox.left));
          expect(menuBox.width, 44.0);
          expect(menuBox.height, 44.0);
          expect(find.byKey(const Key('theme-toggle')), findsNothing);
          expect(find.byKey(const Key('language-switch')), findsNothing);

          await tester.tap(find.byKey(const Key('tabs-menu')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('theme-toggle')), findsOneWidget);
          expect(find.byKey(const Key('language-switch')), findsOneWidget);
          await tester.ensureVisible(find.byKey(const Key('menu-about')));
          expect(find.byKey(const Key('menu-about')), findsOneWidget);
          await tester.ensureVisible(find.byKey(const Key('menu-contact')));
          expect(find.byKey(const Key('menu-contact')), findsOneWidget);

          await tester.tap(find.byKey(const Key('shell-drawer-close')));
          await tester.pumpAndSettle();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        }
      }
    },
  );

  testWidgets(
    'Desktop public top bar exposes separate AsodyaLanguageSelector (EN/PT/TH) and Sun/Moon AsodyaThemeToggle without _DesktopPreferencesMenu',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        AnnotationsApp(
          trackingEnabled: false,
          initialLocation: '/v1/home',
          service: fixtureService(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('preferences-menu')), findsNothing);
      expect(find.byType(AsodyaLanguageSelector), findsOneWidget);
      expect(find.byType(AsodyaThemeToggle), findsOneWidget);

      await tester.tap(find.byKey(AsodyaLanguageSelector.buttonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AsodyaLanguageSelector.optionKey('pt')));
      await tester.pumpAndSettle();
      expect(find.text('Visão geral'), findsWidgets);

      await tester.tap(find.byKey(AsodyaLanguageSelector.buttonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AsodyaLanguageSelector.optionKey('th')));
      await tester.pumpAndSettle();
      expect(find.text('ภาพรวม'), findsWidgets);

      await tester.tap(find.byType(AsodyaThemeToggle));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AS3.CHROME.MATRIX.01 enforces 56px 2-element top bars at 390px and 768px, 300px tablet drawer, collapsible desktop sidebar, and access_level admin gating',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final client = MockClient((req) async {
        if (req.url.path == '/user/info/v1/') {
          return http.Response(
            jsonEncode({
              'data': {
                'email': 'admin@asodya.com',
                'uuid_id': 'uuid-admin',
                'first_name': 'Admin',
                'last_name': 'User',
                'access_level': 1,
              },
            }),
            200,
          );
        }
        if (req.url.path == '/apps/annotations/v1/notes') {
          return http.Response(jsonEncode({'items': []}), 200);
        }
        if (req.url.path == '/apps/annotations/v1/projects') {
          return http.Response(jsonEncode({'items': []}), 200);
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final account = AccountService(
        client: client,
        gateway: 'https://api.asodya.com',
        platform: SessionPlatform(
          readCookie: (name) => name == 'csrf' ? 'csrf-token' : null,
          deleteCookie: (_) {},
          origin: () => 'https://annotations.asodya.com',
          open: (_) async {},
          aes: (_, _, data) async => Uint8List.fromList(data),
        ),
      );
      addTearDown(account.dispose);

      final myNotes = MyNotesService(
        client: client,
        apiBase: 'https://api.asodya.com/apps/annotations/v1',
        csrfProvider: () => 'csrf-token',
      );

      // Mobile (390x844) & Tablet Option A (768x1024) workspace chrome.
      for (final (viewport, expectedDrawerWidth) in [
        (const Size(390, 844), 288.0),
        (const Size(768, 1024), 300.0),
      ]) {
        tester.view.physicalSize = viewport;
        await tester.pumpWidget(
          AnnotationsApp(
            key: ValueKey('ws_matrix_${viewport.width.toInt()}'),
            trackingEnabled: false,
            initialLocation: AccountService.myNotesPath,
            service: fixtureService(),
            account: account,
            myNotes: myNotes,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.getSize(find.byKey(const Key('my-notes-top-bar'))).height,
          56.0,
        );
        expect(find.byKey(const Key('account-avatar')), findsNothing);
        expect(find.byKey(const Key('theme-toggle')), findsNothing);
        expect(find.byKey(const Key('language-switch')), findsNothing);
        expect(
          find.byKey(const Key('my-notes-drawer-toggle')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('my-notes-drawer-toggle')));
        await tester.pumpAndSettle();
        expect(
          tester.getSize(find.byKey(const Key('my-notes-drawer'))).width,
          expectedDrawerWidth,
        );
        expect(find.byKey(const Key('sidebar-admin')), findsOneWidget);
        await tester.tap(find.byKey(const Key('my-notes-drawer-close')));
        await tester.pumpAndSettle();
      }

      // Desktop (1440x900): collapsible sidebar + bottom-left inline account panel + admin shortcut.
      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpWidget(
        AnnotationsApp(
          key: const ValueKey('ws_matrix_desktop'),
          trackingEnabled: false,
          initialLocation: AccountService.myNotesPath,
          service: fixtureService(),
          account: account,
          myNotes: myNotes,
        ),
      );
      await tester.pumpAndSettle();

      final sidebar = find.byKey(const Key('my-notes-sidebar'));
      expect(
        tester.getSize(sidebar).width,
        AsodyaWorkspaceShell.proportionalSidebarWidthFor(1440),
      );
      await tester.tap(find.byKey(const Key('my-notes-sidebar-toggle')));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(sidebar).width,
        AsodyaWorkspaceShell.collapsedRailWidth,
      );
      await tester.tap(find.byKey(const Key('my-notes-sidebar-toggle')));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(sidebar).width,
        AsodyaWorkspaceShell.proportionalSidebarWidthFor(1440),
      );

      await tester.tap(
        find.byKey(const Key('my-notes-sidebar-account-trigger')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('my-notes-sidebar-account-panel')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('sidebar-admin')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
