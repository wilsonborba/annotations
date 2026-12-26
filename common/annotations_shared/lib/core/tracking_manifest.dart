import 'package:flutter/material.dart';
import 'package:screen_trail/screen_trail.dart';
export 'package:screen_trail/screen_trail.dart';

// Keep these identities synchronized with tracking_manifest.json.
const annotationScreens = <TrailScreen>[
  TrailScreen(
    name: 'features',
    route: '/v1/home/features',
    label: 'Annotations features',
  ),
  TrailScreen(
    name: 'how_it_works',
    route: '/v1/home/how-it-works',
    label: 'Annotations how it works',
  ),
  TrailScreen(
    name: 'engineering',
    route: '/v1/home/engineering',
    label: 'Annotations engineering',
  ),
  TrailScreen(
    name: 'download',
    route: '/v1/home/download',
    label: 'Annotations download',
  ),
  TrailScreen(name: 'landing', route: '/v1/home', label: 'Annotations home'),
  TrailScreen(name: 'catalog', route: '/v1/menu', label: 'Articles catalog'),
  TrailScreen(
    name: 'article',
    route: '/v1/menu/:channel/:slug',
    label: 'Article',
  ),
  TrailScreen(name: 'instant', route: '/v1/instant', label: 'Instant Share'),
  TrailScreen(
    name: 'instant',
    route: '/v1/instant/:code',
    label: 'Instant Share room',
    sensitivePath: true,
  ),
];
const annotationElements = <String, TrailElement>{
  'landing.card.notes': TrailElement(
    id: 'landing.card.notes',
    label: 'Landing card notes',
    path: 'landing > card > notes',
  ),
  'landing.card.feature': TrailElement(
    id: 'landing.card.feature',
    label: 'Landing card feature',
    path: 'landing > card > feature',
  ),
  'landing.showcase.select': TrailElement(
    id: 'landing.showcase.select',
    label: 'Landing showcase select',
    path: 'landing > showcase > select',
  ),
  'landing.install.action': TrailElement(
    id: 'landing.install.action',
    label: 'Landing install action',
    path: 'landing > install > action',
  ),
  'landing.install.how': TrailElement(
    id: 'landing.install.how',
    label: 'Landing install how',
    path: 'landing > install > how',
  ),
  'shell.navigation.overview': TrailElement(
    id: 'shell.navigation.overview',
    label: 'Shell navigation overview',
    path: 'shell > navigation > overview',
  ),
  'shell.navigation.features': TrailElement(
    id: 'shell.navigation.features',
    label: 'Shell navigation features',
    path: 'shell > navigation > features',
  ),
  'shell.navigation.how_it_works': TrailElement(
    id: 'shell.navigation.how_it_works',
    label: 'Shell navigation how it works',
    path: 'shell > navigation > how_it_works',
  ),
  'shell.navigation.engineering': TrailElement(
    id: 'shell.navigation.engineering',
    label: 'Shell navigation engineering',
    path: 'shell > navigation > engineering',
  ),
  'shell.navigation.download': TrailElement(
    id: 'shell.navigation.download',
    label: 'Shell navigation download',
    path: 'shell > navigation > download',
  ),
  'landing.download.open': TrailElement(
    id: 'landing.download.open',
    label: 'Landing download open',
    path: 'landing > download > open',
  ),
  'landing.card.instant': TrailElement(
    id: 'landing.card.instant',
    label: 'Landing card instant',
    path: 'landing > card > instant',
  ),
  'landing.notice.terms': TrailElement(
    id: 'landing.notice.terms',
    label: 'Landing notice terms',
    path: 'landing > notice > terms',
  ),
  'landing.notice.privacy': TrailElement(
    id: 'landing.notice.privacy',
    label: 'Landing notice privacy',
    path: 'landing > notice > privacy',
  ),
  'engineering.diagram.open': TrailElement(
    id: 'engineering.diagram.open',
    label: 'Engineering diagram open',
    path: 'engineering > diagram > open',
  ),
  'engineering.repo.open': TrailElement(
    id: 'engineering.repo.open',
    label: 'Engineering repo open',
    path: 'engineering > repo > open',
  ),
  'download.command.copy': TrailElement(
    id: 'download.command.copy',
    label: 'Download command copy',
    path: 'download > command > copy',
  ),
  'download.releases.open': TrailElement(
    id: 'download.releases.open',
    label: 'Download releases open',
    path: 'download > releases > open',
  ),
  'download.repo.open': TrailElement(
    id: 'download.repo.open',
    label: 'Download repo open',
    path: 'download > repo > open',
  ),
  'features.surface': TrailElement(
    id: 'features.surface',
    label: 'Features surface',
    path: 'features > surface',
  ),
  'how_it_works.surface': TrailElement(
    id: 'how_it_works.surface',
    label: 'How it works surface',
    path: 'how_it_works > surface',
  ),
  'engineering.surface': TrailElement(
    id: 'engineering.surface',
    label: 'Engineering surface',
    path: 'engineering > surface',
  ),
  'download.surface': TrailElement(
    id: 'download.surface',
    label: 'Download surface',
    path: 'download > surface',
  ),
  'landing.catalog.all': TrailElement(
    id: 'landing.catalog.all',
    label: 'Landing catalog all',
    path: 'landing > catalog > all',
  ),
  'landing.instant.open': TrailElement(
    id: 'landing.instant.open',
    label: 'Landing instant open',
    path: 'landing > instant > open',
  ),
  'landing.browse.open': TrailElement(
    id: 'landing.browse.open',
    label: 'Landing browse open',
    path: 'landing > browse > open',
  ),
  'catalog.pagination.more': TrailElement(
    id: 'catalog.pagination.more',
    label: 'Catalog pagination more',
    path: 'catalog > pagination > more',
  ),
  'catalog.channel.select': TrailElement(
    id: 'catalog.channel.select',
    label: 'Catalog channel select',
    path: 'catalog > channel > select',
  ),
  'catalog.topic.select': TrailElement(
    id: 'catalog.topic.select',
    label: 'Catalog topic select',
    path: 'catalog > topic > select',
  ),
  'catalog.search.input': TrailElement(
    id: 'catalog.search.input',
    label: 'Catalog search input',
    path: 'catalog > search > input',
  ),
  'article.author.open': TrailElement(
    id: 'article.author.open',
    label: 'Article author open',
    path: 'article > author > open',
  ),
  'article.content_language.dropdown': TrailElement(
    id: 'article.content_language.dropdown',
    label: 'Article content language dropdown',
    path: 'article > content_language > dropdown',
  ),
  'article.share.copy': TrailElement(
    id: 'article.share.copy',
    label: 'Article share copy',
    path: 'article > share > copy',
  ),
  'article.catalog.back': TrailElement(
    id: 'article.catalog.back',
    label: 'Article catalog back',
    path: 'article > catalog > back',
  ),
  'instant.room.open': TrailElement(
    id: 'instant.room.open',
    label: 'Instant room open',
    path: 'instant > room > open',
  ),
  'instant.room.code': TrailElement(
    id: 'instant.room.code',
    label: 'Instant room code',
    path: 'instant > room > code',
  ),
  'instant.item.download': TrailElement(
    id: 'instant.item.download',
    label: 'Instant item download',
    path: 'instant > item > download',
  ),
  'instant.item.edit': TrailElement(
    id: 'instant.item.edit',
    label: 'Instant item edit',
    path: 'instant > item > edit',
  ),
  'instant.item.link': TrailElement(
    id: 'instant.item.link',
    label: 'Instant item link',
    path: 'instant > item > link',
  ),
  'instant.room.copy': TrailElement(
    id: 'instant.room.copy',
    label: 'Instant room copy',
    path: 'instant > room > copy',
  ),
  'instant.room.reopen': TrailElement(
    id: 'instant.room.reopen',
    label: 'Instant room reopen',
    path: 'instant > room > reopen',
  ),
  'instant.composer.upload': TrailElement(
    id: 'instant.composer.upload',
    label: 'Instant composer upload',
    path: 'instant > composer > upload',
  ),
  'instant.composer.add': TrailElement(
    id: 'instant.composer.add',
    label: 'Instant composer add',
    path: 'instant > composer > add',
  ),
  'instant.composer.text': TrailElement(
    id: 'instant.composer.text',
    label: 'Instant composer text',
    path: 'instant > composer > text',
  ),
  'instant.item.remove': TrailElement(
    id: 'instant.item.remove',
    label: 'Instant item remove',
    path: 'instant > item > remove',
  ),
  'instant.edit.save': TrailElement(
    id: 'instant.edit.save',
    label: 'Instant edit save',
    path: 'instant > edit > save',
  ),
  'instant.edit.cancel': TrailElement(
    id: 'instant.edit.cancel',
    label: 'Instant edit cancel',
    path: 'instant > edit > cancel',
  ),
  'instant.edit.content': TrailElement(
    id: 'instant.edit.content',
    label: 'Instant edit content',
    path: 'instant > edit > content',
  ),
  'article.media.report': TrailElement(
    id: 'article.media.report',
    label: 'Article media report',
    path: 'article > media > report',
  ),
  'article.media.link': TrailElement(
    id: 'article.media.link',
    label: 'Article media link',
    path: 'article > media > link',
  ),
  'catalog.article.open': TrailElement(
    id: 'catalog.article.open',
    label: 'Catalog article open',
    path: 'catalog > article > open',
  ),
  'shell.error.retry': TrailElement(
    id: 'shell.error.retry',
    label: 'Shell error retry',
    path: 'shell > error > retry',
  ),
  'shell.error.back': TrailElement(
    id: 'shell.error.back',
    label: 'Shell error back',
    path: 'shell > error > back',
  ),
  'shell.footer.link': TrailElement(
    id: 'shell.footer.link',
    label: 'Shell footer link',
    path: 'shell > footer > link',
  ),
  'shell.language.select': TrailElement(
    id: 'shell.language.select',
    label: 'Shell language select',
    path: 'shell > language > select',
  ),
  'shell.navigation.menu': TrailElement(
    id: 'shell.navigation.menu',
    label: 'Shell navigation menu',
    path: 'shell > navigation > menu',
  ),
  'shell.theme.toggle': TrailElement(
    id: 'shell.theme.toggle',
    label: 'Shell theme toggle',
    path: 'shell > theme > toggle',
  ),
  'shell.account.sign_in': TrailElement(
    id: 'shell.account.sign_in',
    label: 'Shell account sign in',
    path: 'shell > account > sign_in',
  ),
  'shell.account.my_notes': TrailElement(
    id: 'shell.account.my_notes',
    label: 'Shell account my notes',
    path: 'shell > account > my_notes',
  ),
  'shell.account.log_out': TrailElement(
    id: 'shell.account.log_out',
    label: 'Shell account log out',
    path: 'shell > account > log_out',
  ),
  'landing.account.open': TrailElement(
    id: 'landing.account.open',
    label: 'Landing account open',
    path: 'landing > account > open',
  ),
  'account.sync.retry': TrailElement(
    id: 'account.sync.retry',
    label: 'Account sync retry',
    path: 'account > sync > retry',
  ),
  'account.notes.retry': TrailElement(
    id: 'account.notes.retry',
    label: 'Account notes retry',
    path: 'account > notes > retry',
  ),
  'account.notes.sign_in': TrailElement(
    id: 'account.notes.sign_in',
    label: 'Account notes sign in',
    path: 'account > notes > sign_in',
  ),
  'account.notes.open': TrailElement(
    id: 'account.notes.open',
    label: 'Account notes open',
    path: 'account > notes > open',
  ),
  'account.note.view': TrailElement(
    id: 'account.note.view',
    label: 'Account note view',
    path: 'account > note > view',
  ),
  'account.note.back': TrailElement(
    id: 'account.note.back',
    label: 'Account note back',
    path: 'account > note > back',
  ),
  'intro.skip': TrailElement(
    id: 'intro.skip',
    label: 'Intro skip',
    path: 'intro > skip',
  ),
  'intro.next': TrailElement(
    id: 'intro.next',
    label: 'Intro next',
    path: 'intro > next',
  ),
  'workspace.note.new': TrailElement(
    id: 'workspace.note.new',
    label: 'Workspace note new',
    path: 'workspace > note > new',
  ),
  'workspace.backup.restore': TrailElement(
    id: 'workspace.backup.restore',
    label: 'Workspace backup restore',
    path: 'workspace > backup > restore',
  ),
  'workspace.note.back': TrailElement(
    id: 'workspace.note.back',
    label: 'Workspace note back',
    path: 'workspace > note > back',
  ),
  'workspace.note.prepare_quiz': TrailElement(
    id: 'workspace.note.prepare_quiz',
    label: 'Workspace note prepare quiz',
    path: 'workspace > note > prepare_quiz',
  ),
  'workspace.note.convert_handwriting': TrailElement(
    id: 'workspace.note.convert_handwriting',
    label: 'Workspace note convert handwriting',
    path: 'workspace > note > convert_handwriting',
  ),
  'workspace.note.content_jobs': TrailElement(
    id: 'workspace.note.content_jobs',
    label: 'Workspace note content jobs',
    path: 'workspace > note > content_jobs',
  ),
  'workspace.note.sync': TrailElement(
    id: 'workspace.note.sync',
    label: 'Workspace note sync',
    path: 'workspace > note > sync',
  ),
  'account.installed.start': TrailElement(
    id: 'account.installed.start',
    label: 'Account installed start',
    path: 'account > installed > start',
  ),
  'account.installed.finish': TrailElement(
    id: 'account.installed.finish',
    label: 'Account installed finish',
    path: 'account > installed > finish',
  ),
  'account.installed.reopen': TrailElement(
    id: 'account.installed.reopen',
    label: 'Account installed reopen',
    path: 'account > installed > reopen',
  ),
  'account.installed.cancel': TrailElement(
    id: 'account.installed.cancel',
    label: 'Account installed cancel',
    path: 'account > installed > cancel',
  ),
  'account.installed.back': TrailElement(
    id: 'account.installed.back',
    label: 'Account installed back',
    path: 'account > installed > back',
  ),
  'workspace.cloud.retry': TrailElement(
    id: 'workspace.cloud.retry',
    label: 'Workspace cloud retry',
    path: 'workspace > cloud > retry',
  ),
  'export.retry': TrailElement(
    id: 'export.retry',
    label: 'Export retry',
    path: 'export > retry',
  ),
  'export.placeholders': TrailElement(
    id: 'export.placeholders',
    label: 'Export placeholders',
    path: 'export > placeholders',
  ),
  'export.save': TrailElement(
    id: 'export.save',
    label: 'Export save',
    path: 'export > save',
  ),
  'workspace.note.export': TrailElement(
    id: 'workspace.note.export',
    label: 'Workspace note export',
    path: 'workspace > note > export',
  ),
  'shell.navigation.instant': TrailElement(
    id: 'shell.navigation.instant',
    label: 'Shell navigation instant',
    path: 'shell > navigation > instant',
  ),
  'shell.navigation.tasks': TrailElement(
    id: 'shell.navigation.tasks',
    label: 'Shell navigation tasks',
    path: 'shell > navigation > tasks',
  ),
  'shell.navigation.notes': TrailElement(
    id: 'shell.navigation.notes',
    label: 'Shell navigation notes',
    path: 'shell > navigation > notes',
  ),
  'shell.navigation.my_notes': TrailElement(
    id: 'shell.navigation.my_notes',
    label: 'Shell navigation my notes',
    path: 'shell > navigation > my_notes',
  ),
  'shell.navigation.home': TrailElement(
    id: 'shell.navigation.home',
    label: 'Shell navigation home',
    path: 'shell > navigation > home',
  ),
  'shell.language.english': TrailElement(
    id: 'shell.language.english',
    label: 'Shell language english',
    path: 'shell > language > english',
  ),
  'shell.language.portuguese': TrailElement(
    id: 'shell.language.portuguese',
    label: 'Shell language portuguese',
    path: 'shell > language > portuguese',
  ),
  'shell.language.thai': TrailElement(
    id: 'shell.language.thai',
    label: 'Shell language thai',
    path: 'shell > language > thai',
  ),
  'landing.surface': TrailElement(
    id: 'landing.surface',
    label: 'Landing surface',
    path: 'landing > surface',
  ),
  'catalog.surface': TrailElement(
    id: 'catalog.surface',
    label: 'Catalog surface',
    path: 'catalog > surface',
  ),
  'article.surface': TrailElement(
    id: 'article.surface',
    label: 'Article surface',
    path: 'article > surface',
  ),
  'instant.surface': TrailElement(
    id: 'instant.surface',
    label: 'Instant surface',
    path: 'instant > surface',
  ),
  'reader.link.copy': TrailElement(
    id: 'reader.link.copy',
    label: 'Reader link copy',
    path: 'reader > link > copy',
  ),
  'reader.link.open': TrailElement(
    id: 'reader.link.open',
    label: 'Reader link open',
    path: 'reader > link > open',
  ),
  'discovery.more': TrailElement(
    id: 'discovery.more',
    label: 'Discovery more',
    path: 'discovery > more',
  ),
  'reader.view.switch': TrailElement(
    id: 'reader.view.switch',
    label: 'Reader view switch',
    path: 'reader > view > switch',
  ),
  'shell.account.profile': TrailElement(
    id: 'shell.account.profile',
    label: 'Shell account profile',
    path: 'shell > account > profile',
  ),
  'shell.account.support': TrailElement(
    id: 'shell.account.support',
    label: 'Shell account support',
    path: 'shell > account > support',
  ),
  'intro.legal.accept': TrailElement(
    id: 'intro.legal.accept',
    label: 'Intro legal accept',
    path: 'intro > legal > accept',
  ),
};

/// Fields whose typed value never leaves the device. Add every field that
/// holds note text, transcription drafts, credentials or room codes.
const sensitiveElements = <String>{
  'instant.room.code',
  'instant.composer.text',
  'instant.edit.content',
};

Widget track(
  String id,
  Widget child, {
  TextEditingController? controller,
  bool sensitive = false,
}) {
  final element = annotationElements[id]!;
  return controller == null
      ? TrackedElement(element: element, child: child)
      : TrackedInput(
          element: element,
          controller: controller,
          sensitive: sensitive || sensitiveElements.contains(id),
          child: child,
        );
}

void trackSubmit(BuildContext context, String id) =>
    ScreenTrailScope.maybeOf(context)?.event('submit', annotationElements[id]!);
void trackChoice(BuildContext context, String id, String? value) =>
    ScreenTrailScope.maybeOf(
      context,
    )?.event('input', annotationElements[id]!, value: value);
