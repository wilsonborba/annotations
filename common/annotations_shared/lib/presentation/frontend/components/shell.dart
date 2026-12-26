import 'package:annotations_shared/core/tracking_manifest.dart';
import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/landing_settings.dart';
import '../../../core/settings.dart';
import '../../../domain/services/account_service.dart';
import 'account_menu.dart';
import 'controls.dart';
import 'landing_image.dart';
import 'icons.dart';
import 'scope.dart';
import 'theme.dart';
import 'tokens.dart';

/// The landing tabs (H6 section 3 point 2), one page each.
const landingTabs = <(String, String, String)>[
  ('/v1/home', 'tabOverview', 'shell.navigation.overview'),
  ('/v1/home/features', 'tabFeatures', 'shell.navigation.features'),
  ('/v1/home/how-it-works', 'tabHowItWorks', 'shell.navigation.how_it_works'),
  ('/v1/home/engineering', 'tabEngineering', 'shell.navigation.engineering'),
  ('/v1/home/download', 'tabDownload', 'shell.navigation.download'),
];

/// Minimum width for the complete inline toolbar at the default text size.
const tabsMenuWidth = 1300.0;

/// Keep the full three-language control only when the AppBar has room for it
/// beside the brand and account, theme and navigation actions.
const compactLanguageWidth = 800.0;
const compactWordmarkWidth = 620.0;

class PageShell extends StatelessWidget {
  final Widget child;

  /// Uses app navigation on an account destination inside the public router.
  final bool internal;

  /// The path of the current page, to mark the current tab.
  final String location;

  /// Whether the app bar shows an automatic back arrow on pushed routes.
  final bool automaticallyImplyLeading;
  const PageShell({
    super.key,
    required this.child,
    this.location = '',
    this.internal = false,
    this.automaticallyImplyLeading = true,
  });
  @override
  Widget build(BuildContext context) {
    final account = AppScope.of(context).account;
    if (account == null) return _buildScaffold(context, signedIn: false);
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) =>
          _buildScaffold(context, signedIn: account.signedIn),
    );
  }

  Widget _buildScaffold(BuildContext context, {required bool signedIn}) {
    final width = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final wide = width >= tabsMenuWidth * textScale;
    final prefs = AppScope.of(context).preferences;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final inMyNotes =
        location == AccountService.myNotesPath ||
        location.startsWith('${AccountService.myNotesPath}/');
    final hideLandingTabs = internal || inMyNotes;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: automaticallyImplyLeading,
        toolbarHeight: 72,
        titleSpacing: width > 740 ? 34 : 12,
        title: Row(
          children: [
            track(
              'shell.navigation.home',
              AppBrand(
                homeLabel: context.tr(hideLandingTabs ? 'myNotes' : 'home'),
                // Beside the tabs the title needs a wide window.
                showTitle: wide ? width >= 1180 : width >= compactWordmarkWidth,
                onHome: () => context.go(
                  hideLandingTabs ? AccountService.myNotesPath : '/v1/home',
                ),
              ),
            ),
            if (wide && !hideLandingTabs) ...[
              const SizedBox(width: 4),
              for (final (route, key, id) in landingTabs)
                track(
                  id,
                  ShellTab(
                    key: Key('tab-$key'),
                    label: context.tr(key),
                    selected: location == route,
                    onPressed: () => context.go(route),
                  ),
                ),
            ],
          ],
        ),
        actions: [
          if (wide) ...[
            if (signedIn) ...[
              track(
                'shell.navigation.my_notes',
                ShellTab(
                  key: const Key('bar-my-notes'),
                  label: context.tr('myNotes'),
                  selected: inMyNotes,
                  onPressed: () => context.go(AccountService.myNotesPath),
                ),
              ),
              const SizedBox(width: 4),
            ],
            track(
              'shell.navigation.notes',
              AppButton.subtle(
                key: const Key('bar-notes'),
                label: context.tr('barNotes'),
                onPressed: () => context.go('/v1/menu'),
              ),
            ),
            const SizedBox(width: 4),
            track(
              'shell.navigation.instant',
              AppButton.subtle(
                key: const Key('bar-instant'),
                label: context.tr('barInstant'),
                onPressed: () => context.go('/v1/instant'),
              ),
            ),
            const SizedBox(width: 16),
          ],
          if (width < compactLanguageWidth)
            CompactLanguageSwitch(
              selected: prefs.locale,
              onChanged: prefs.language,
            )
          else
            LanguageSwitch(selected: prefs.locale, onChanged: prefs.language),
          SizedBox(width: width < 430 ? 2 : 6),
          track(
            'shell.theme.toggle',
            AppIconButton.navigation(
              key: const Key('theme-toggle'),
              icon: AppIcons.contrast,
              label: context.tr('theme'),
              onPressed: () => prefs.toggle(dark),
            ),
          ),
          if (AppScope.of(context).account != null)
            SizedBox(width: width < 430 ? 2 : 8),
          AccountControl(location: location, compact: !wide),
          if (!wide)
            track(
              'shell.navigation.menu',
              _BarMenu(
                location: location,
                menu: (accountEntries) => AppMenuButton(
                  key: const Key('tabs-menu'),
                  icon: AppIcons.menu,
                  label: context.tr('menu'),
                  round: true,
                  entries: [
                    if (!wide) ...accountEntries,
                    for (final (route, key) in [
                      if (!hideLandingTabs)
                        for (final (route, key, _) in landingTabs) (route, key),
                      if (signedIn) (AccountService.myNotesPath, 'myNotes'),
                      ('/v1/menu', 'barNotes'),
                      ('/v1/instant', 'barInstant'),
                    ])
                      AppMenuEntry(
                        key: Key('menu-$key'),
                        label: context.tr(key),
                        checked: location == route,
                        onSelected: () {
                          trackChoice(context, 'shell.navigation.menu', route);
                          context.go(route);
                        },
                      ),
                  ],
                ),
              ),
            ),
          SizedBox(width: width < 430 ? 6 : 12),
        ],
      ),
      // The router's navigator fills the body; each page scrolls on its
      // own (ShellPage). A scroll view around the navigator gave the
      // outgoing page the height of the incoming one during a transition
      // (annotations#58).
      body: child,
    );
  }
}

/// One tab of the top bar. The current tab is a selection: a green fill
/// with dark text, with the darker outline on light surfaces.
class ShellTab extends StatelessWidget {
  const ShellTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: TextButton(
          onPressed: onPressed,
          style:
              appButtonStyle(
                c,
                Theme.of(context).textTheme,
                AppButtonKind.subtle,
              ).copyWith(
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                ),
                backgroundColor: selected
                    ? WidgetStatePropertyAll(c.selection)
                    : null,
                foregroundColor: selected
                    ? WidgetStatePropertyAll(c.onSelection)
                    : null,
                side: selected && !c.isDark
                    ? WidgetStatePropertyAll(
                        BorderSide(color: c.selectionOutline),
                      )
                    : null,
              ),
          child: Text(label),
        ),
      ),
    );
  }
}

/// One page of the shell: the page and the footer in their own scroll
/// view, so a page transition never sizes one page by another.
class ShellPage extends StatelessWidget {
  final Widget child;
  const ShellPage({super.key, required this.child});

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [child, const Footer()],
    ),
  );
}

/// Interface language: the same segmented switcher as the other Asodya apps.
class LanguageSwitch extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onChanged;
  const LanguageSwitch({
    super.key,
    required this.selected,
    required this.onChanged,
  });
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = Theme.of(context).textTheme.labelMedium!;
    return Tooltip(
      message: context.tr('language'),
      child: Container(
        key: const Key('language-switch'),
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: c.subtle,
          borderRadius: BorderRadius.circular(appRadius + 2),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (code, text) in const [
              ('en', 'EN'),
              ('pt-BR', 'PT'),
              ('th', 'TH'),
            ])
              track(
                code == 'en'
                    ? 'shell.language.english'
                    : code == 'th'
                    ? 'shell.language.thai'
                    : 'shell.language.portuguese',
                Semantics(
                  selected: code == selected,
                  child: InkWell(
                    key: Key('language-$code'),
                    onTap: () {
                      trackChoice(context, 'shell.language.select', code);
                      onChanged(code);
                    },
                    borderRadius: BorderRadius.circular(appRadius),
                    // The current choice is a selection: green fill, dark text.
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: code == selected
                            ? c.selection
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(appRadius),
                        border: Border.all(
                          color: code == selected && !c.isDark
                              ? c.selectionOutline
                              : Colors.transparent,
                        ),
                      ),
                      child: Text(
                        text,
                        style: label.copyWith(
                          color: code == selected
                              ? c.onSelection
                              : c.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Keeps all three interface languages available when the full segmented
/// control would leave too little room for the brand and other toolbar
/// actions. PopupMenuButton retains the standard keyboard and touch behavior.
class CompactLanguageSwitch extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onChanged;

  const CompactLanguageSwitch({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  static const _languages = <(String, String, String)>[
    ('en', 'EN', 'English'),
    ('pt-BR', 'PT', 'Português'),
    ('th', 'TH', 'ไทย'),
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final current = _languages.firstWhere(
      (language) => language.$1 == selected,
      orElse: () => _languages.first,
    );
    return PopupMenuButton<String>(
      key: const Key('language-switch'),
      tooltip: context.tr('language'),
      onSelected: (code) {
        trackChoice(context, 'shell.language.select', code);
        onChanged(code);
      },
      itemBuilder: (context) => [
        for (final (code, shortName, name) in _languages)
          PopupMenuItem<String>(
            key: Key('compact-language-$code'),
            value: code,
            child: track(
              code == 'en'
                  ? 'shell.language.english'
                  : code == 'th'
                  ? 'shell.language.thai'
                  : 'shell.language.portuguese',
              Semantics(
                label: name,
                selected: code == selected,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(width: 34, child: Text(shortName)),
                    Text(name),
                    if (code == selected) ...[
                      const SizedBox(width: 12),
                      const AppIcon(AppIcons.checkmarkCircle, size: 16),
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
      child: Semantics(
        button: true,
        label: '${context.tr('language')}: ${current.$3}',
        child: Container(
          constraints: const BoxConstraints(minHeight: 40, minWidth: 52),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
          decoration: BoxDecoration(
            color: colors.subtle,
            borderRadius: BorderRadius.circular(appRadius + 2),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(current.$2, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(width: 3),
              AppIcon(
                AppIcons.chevronDown,
                size: 14,
                color: colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ContentWidth extends StatelessWidget {
  final Widget child;
  final double width;
  final EdgeInsets? padding;
  const ContentWidth({
    super.key,
    required this.child,
    this.width = 1180,
    this.padding,
  });
  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: Padding(
        padding:
            padding ??
            EdgeInsets.symmetric(
              horizontal: MediaQuery.sizeOf(context).width > 740 ? 32 : 20,
              vertical: 40,
            ),
        child: child,
      ),
    ),
  );
}

/// Minimal footer: brand and build version on the left, five essential links
/// on the right.
class Footer extends StatelessWidget {
  const Footer({super.key});
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final brandAndBuild = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AsodyaLogo(
              AsodyaAppId.annotations,
              size: 22,
              excludeFromSemantics: true,
            ),
            const SizedBox(width: 8),
            Text('Annotations', style: text.titleSmall),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          Settings.current.footerVersionLabel,
          key: const Key('footer-build'),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: text.bodySmall?.copyWith(color: c.textSecondary),
        ),
      ],
    );
    final links = Wrap(
      spacing: 24,
      runSpacing: 8,
      children: [
        for (final (label, url) in [
          (context.tr('footerPrivacy'), LandingSettings.privacy),
          (context.tr('footerTerms'), LandingSettings.terms),
          (context.tr('footerConsent'), LandingSettings.consent),
          (context.tr('footerSupport'), LandingSettings.support),
          (context.tr('footerAbout'), LandingSettings.about),
        ])
          FooterLink(label: label, url: url),
      ],
    );
    return Container(
      key: const Key('footer'),
      margin: const EdgeInsets.only(top: 64),
      decoration: BoxDecoration(
        color: c.subtle,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: ContentWidth(
        width: 1264,
        padding: EdgeInsets.symmetric(
          horizontal: MediaQuery.sizeOf(context).width > 740 ? 32 : 20,
          vertical: 28,
        ),
        // Full content width, so the footer lines up with the page.
        child: SizedBox(
          width: double.infinity,
          child: LayoutBuilder(
            key: const Key('footer-content'),
            builder: (context, constraints) => constraints.maxWidth >= 820
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      brandAndBuild,
                      const SizedBox(width: 24),
                      Flexible(child: links),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      brandAndBuild,
                      const SizedBox(height: 16),
                      links,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class FooterLink extends StatelessWidget {
  final String label, url;
  const FooterLink({super.key, required this.label, required this.url});
  @override
  Widget build(BuildContext context) => track(
    'shell.footer.link',
    Semantics(
      link: true,
      child: InkWell(
        key: Key('footer-$url'),
        onTap: () {
          trackChoice(context, 'shell.footer.link', url);
          launchUrl(Uri.parse(url));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: context.colors.link,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Missing or private content: no retry, because trying again cannot reveal it.
class NotFoundState extends StatelessWidget {
  const NotFoundState({super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48),
    child: Column(
      children: [
        const StatePicture('S01'),
        Text(context.tr('notFound'), key: const Key('not-found')),
        const SizedBox(height: 12),
        track(
          'shell.error.back',
          AppButton(
            label: context.tr('back'),
            icon: AppIcons.chevronLeft,
            onPressed: () => context.go('/v1/menu'),
          ),
        ),
      ],
    ),
  );
}

/// A failed load: short message, the error reference code and Retry.
class LoadError extends StatelessWidget {
  final VoidCallback retry;

  /// The reference code of the reported error, when one exists.
  final String? reference;
  const LoadError({super.key, required this.retry, this.reference});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48),
    child: Column(
      children: [
        AppIcon(
          AppIcons.cloudDisconnected,
          size: 32,
          color: context.colors.danger,
        ),
        const SizedBox(height: 12),
        Text(context.tr('error')),
        if (reference != null) ...[
          const SizedBox(height: 6),
          Text(
            '${context.tr('reference')}: $reference',
            key: const Key('error-reference'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 12),
        track(
          'shell.error.retry',
          AppButton(label: context.tr('retry'), onPressed: retry),
        ),
      ],
    ),
  );
}

/// Rebuilds the bar menu when the account state changes, so its Sign in row
/// follows the live session.
class _BarMenu extends StatelessWidget {
  const _BarMenu({required this.location, required this.menu});

  final String location;
  final Widget Function(List<AppMenuEntry> accountEntries) menu;

  @override
  Widget build(BuildContext context) {
    final account = AppScope.of(context).account;
    if (account == null) return menu(const []);
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) => menu(accountMenuEntries(context, location)),
    );
  }
}
