import 'package:annotations_shared/core/tracking_manifest.dart';
import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/landing_settings.dart';
import '../../../core/settings.dart';
import '../../../domain/services/account_service.dart';
import '../../../domain/services/preferences.dart';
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

const _overviewSubTabs = <(String, String, String)>[
  ('/v1/home', 'tabOverview', 'shell.navigation.overview'),
  ('/v1/home/features', 'tabFeatures', 'shell.navigation.features'),
  ('/v1/home/how-it-works', 'tabHowItWorks', 'shell.navigation.how_it_works'),
  ('/v1/home/engineering', 'tabEngineering', 'shell.navigation.engineering'),
];

bool _isOverviewRoute(String location) =>
    location == '/v1/home' ||
    location == '/v1/home/features' ||
    location == '/v1/home/how-it-works' ||
    location == '/v1/home/engineering';

/// Minimum width for the complete inline toolbar at the default text size.
const tabsMenuWidth = 1024.0;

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
    final showOverviewSubTabs =
        wide && !hideLandingTabs && _isOverviewRoute(location);
    final c = context.colors;

    return Scaffold(
      endDrawer: !wide
          ? _ShellDrawer(
              location: location,
              hideLandingTabs: hideLandingTabs,
              signedIn: signedIn,
              dark: dark,
              prefs: prefs,
            )
          : null,
      appBar: AppBar(
        automaticallyImplyLeading: automaticallyImplyLeading,
        toolbarHeight: wide
            ? AsodyaSpacing.publicDesktopTopBarHeight
            : AsodyaSpacing.mobileHeaderHeight,
        titleSpacing: wide ? (width > 740 ? 34 : 16) : 12,
        title: Row(
          children: [
            Flexible(
              flex: wide ? 0 : 1,
              child: track(
                'shell.navigation.home',
                AppBrand(
                  homeLabel: context.tr(hideLandingTabs ? 'myNotes' : 'home'),
                  showTitle: true,
                  onHome: () => context.go(
                    hideLandingTabs ? AccountService.myNotesPath : '/v1/home',
                  ),
                ),
              ),
            ),
            if (wide && !hideLandingTabs) ...[
              const SizedBox(width: 12),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      track(
                        'shell.navigation.overview',
                        ShellTab(
                          key: const Key('tab-tabOverview'),
                          label: context.tr('tabOverview'),
                          selected: _isOverviewRoute(location),
                          onPressed: () => context.go('/v1/home'),
                        ),
                      ),
                      track(
                        'shell.navigation.download',
                        ShellTab(
                          key: const Key('tab-tabDownload'),
                          label: context.tr('tabDownload'),
                          selected: location == '/v1/home/download',
                          onPressed: () => context.go('/v1/home/download'),
                        ),
                      ),
                      track(
                        'shell.navigation.notes',
                        ShellTab(
                          key: const Key('bar-notes'),
                          label: context.tr('barNotes'),
                          selected:
                              location == '/v1/menu' ||
                              location.startsWith('/v1/n/'),
                          onPressed: () => context.go('/v1/menu'),
                        ),
                      ),
                      track(
                        'shell.navigation.instant',
                        ShellTab(
                          key: const Key('bar-instant'),
                          label: context.tr('barInstant'),
                          selected: location == '/v1/instant',
                          onPressed: () => context.go('/v1/instant'),
                        ),
                      ),
                      ShellTab(
                        key: const Key('tab-about'),
                        label: context.tr('footerAbout'),
                        selected: false,
                        onPressed: () => launchUrl(
                          Uri.parse(LandingSettings.about),
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                      ShellTab(
                        key: const Key('tab-contact'),
                        label: context.tr('tabContact'),
                        selected: false,
                        onPressed: () => launchUrl(
                          Uri.parse(LandingSettings.support),
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                      if (signedIn)
                        track(
                          'shell.navigation.my_notes',
                          ShellTab(
                            key: const Key('bar-my-notes'),
                            label: context.tr('myNotes'),
                            selected: inMyNotes,
                            onPressed: () =>
                                context.go(AccountService.myNotesPath),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            if (wide && hideLandingTabs) ...[
              const SizedBox(width: 12),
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
            ],
          ],
        ),
        bottom: showOverviewSubTabs
            ? PreferredSize(
                preferredSize: const Size.fromHeight(42),
                child: Container(
                  key: const Key('overview-sub-tabs'),
                  width: double.infinity,
                  height: 42,
                  padding: EdgeInsets.symmetric(
                    horizontal: width > 740 ? 34 : 16,
                  ),
                  decoration: BoxDecoration(
                    color: c.surface,
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (route, key, id) in _overviewSubTabs)
                          if (route != '/v1/home')
                            track(
                              id,
                              _OverviewSubTab(
                                key: Key('tab-$key'),
                                label: context.tr(key),
                                selected: location == route,
                                onPressed: () => context.go(route),
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
              )
            : null,
        actions: [
          if (wide) ...[
            LanguageSwitch(
              selected: prefs.locale,
              onChanged: prefs.language,
              popover: true,
            ),
            const SizedBox(width: 6),
            track(
              'shell.theme.toggle',
              AsodyaThemeToggle(
                key: const Key('theme-toggle'),
                tooltip: context.tr('theme'),
                onPressed: () => prefs.toggle(dark),
              ),
            ),
            if (AppScope.of(context).account != null)
              const SizedBox(width: 8),
            AccountControl(location: location, compact: false),
            const SizedBox(width: 16),
          ] else ...[
            Builder(
              builder: (barContext) => track(
                'shell.navigation.menu',
                ConstrainedBox(
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                  child: AppIconButton.bordered(
                    key: const Key('tabs-menu'),
                    icon: AppIcons.menu,
                    label: context.tr('menu'),
                    onPressed: () => Scaffold.of(barContext).openEndDrawer(),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
          ],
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

class _OverviewSubTab extends StatelessWidget {
  const _OverviewSubTab({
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
      child: InkWell(
        onTap: onPressed,
        child: Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected ? c.accent : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: selected ? c.text : c.textSecondary,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _ShellDrawer extends StatelessWidget {
  const _ShellDrawer({
    required this.location,
    required this.hideLandingTabs,
    required this.signedIn,
    required this.dark,
    required this.prefs,
  });

  final String location;
  final bool hideLandingTabs;
  final bool signedIn;
  final bool dark;
  final Preferences prefs;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final account = AppScope.of(context).account;
    final showSignInRow =
        account != null && account.status == AccountStatus.signedOut;
    final viewportWidth = MediaQuery.sizeOf(context).width;

    return Drawer(
      key: const Key('shell-drawer'),
      width: AsodyaSpacing.drawerWidthFor(viewportWidth),
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: AsodyaSpacing.mobileHeaderHeight,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const AsodyaLogo(
                          AsodyaAppId.annotations,
                          size: 26,
                          excludeFromSemantics: true,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Annotations',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleMedium,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 44,
                    ),
                    child: AppIconButton.bordered(
                      key: const Key('shell-drawer-close'),
                      icon: AppIcons.close,
                      label: context.tr('close'),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  if (!hideLandingTabs)
                    for (final (route, key, _) in landingTabs)
                      _DrawerTile(
                        key: Key('menu-$key'),
                        label: context.tr(key),
                        selected: location == route,
                        onTap: () {
                          trackChoice(context, 'shell.navigation.menu', route);
                          Navigator.of(context).maybePop();
                          context.go(route);
                        },
                      ),
                  _DrawerTile(
                    key: const Key('menu-barNotes'),
                    label: context.tr('barNotes'),
                    selected: location == '/v1/menu',
                    onTap: () {
                      trackChoice(
                        context,
                        'shell.navigation.menu',
                        '/v1/menu',
                      );
                      Navigator.of(context).maybePop();
                      context.go('/v1/menu');
                    },
                  ),
                  _DrawerTile(
                    key: const Key('menu-barInstant'),
                    label: context.tr('barInstant'),
                    selected: location == '/v1/instant',
                    onTap: () {
                      trackChoice(
                        context,
                        'shell.navigation.menu',
                        '/v1/instant',
                      );
                      Navigator.of(context).maybePop();
                      context.go('/v1/instant');
                    },
                  ),
                  if (signedIn) ...[
                    _DrawerTile(
                      key: const Key('menu-myNotes'),
                      label: context.tr('myNotes'),
                      selected: location == AccountService.myNotesPath,
                      onTap: () {
                        trackChoice(
                          context,
                          'shell.navigation.menu',
                          AccountService.myNotesPath,
                        );
                        Navigator.of(context).maybePop();
                        context.go(AccountService.myNotesPath);
                      },
                    ),
                    _DrawerTile(
                      key: const Key('menu-tasks'),
                      icon: AppIcons.checkmarkCircle,
                      label: context.tr('tasksTitle'),
                      selected: location == '/v1/tasks',
                      onTap: () {
                        Navigator.of(context).maybePop();
                        context.go('/v1/tasks');
                      },
                    ),
                  ],
                  _DrawerTile(
                    key: const Key('menu-about'),
                    label: context.tr('footerAbout'),
                    selected: false,
                    onTap: () {
                      Navigator.of(context).maybePop();
                      launchUrl(
                        Uri.parse(LandingSettings.about),
                        mode: LaunchMode.externalApplication,
                      );
                    },
                  ),
                  _DrawerTile(
                    key: const Key('menu-contact'),
                    label: context.tr('tabContact'),
                    selected: false,
                    onTap: () {
                      Navigator.of(context).maybePop();
                      launchUrl(
                        Uri.parse(LandingSettings.support),
                        mode: LaunchMode.externalApplication,
                      );
                    },
                  ),
                  if (signedIn && account != null) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Divider(height: 1),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                      child: Row(
                        children: [
                          AccountAvatar(
                            letter: (account.name.isNotEmpty
                                    ? account.name
                                    : account.email.isNotEmpty
                                    ? account.email
                                    : 'A')
                                .characters
                                .first
                                .toUpperCase(),
                            avatarUrl: account.avatarUri,
                            open: false,
                            onTap: () {},
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (account.name.isNotEmpty)
                                  Text(
                                    account.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.titleSmall,
                                  ),
                                Text(
                                  account.email,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.bodySmall?.copyWith(
                                    color: c.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    _DrawerTile(
                      key: const Key('menu-profile'),
                      icon: AppIcons.openIn,
                      label: context.tr('profile'),
                      selected: false,
                      onTap: () {
                        Navigator.of(context).maybePop();
                        launchUrl(
                          Uri.parse(LandingSettings.profile),
                          mode: LaunchMode.externalApplication,
                        );
                      },
                    ),
                    _DrawerTile(
                      key: const Key('menu-support'),
                      icon: AppIcons.infoCircle,
                      label: context.tr('support'),
                      selected: false,
                      onTap: () {
                        Navigator.of(context).maybePop();
                        launchUrl(
                          Uri.parse(LandingSettings.support),
                          mode: LaunchMode.externalApplication,
                        );
                      },
                    ),
                    if (account.isAdmin)
                      _DrawerTile(
                        key: const Key('menu-admin'),
                        icon: AppIcons.lock,
                        label: context.tr('admin'),
                        selected: false,
                        onTap: () {
                          Navigator.of(context).maybePop();
                          launchUrl(
                            Uri.parse(LandingSettings.admin),
                            mode: LaunchMode.externalApplication,
                          );
                        },
                      ),
                    _DrawerTile(
                      key: const Key('menu-log-out'),
                      label: context.tr('logOut'),
                      selected: false,
                      onTap: () async {
                        final router = GoRouter.of(context);
                        final here = router.state.uri.path;
                        Navigator.of(context).maybePop();
                        await account.logOut();
                        if (here == AccountService.myNotesPath ||
                            here.startsWith('${AccountService.myNotesPath}/') ||
                            here == '/v1/tasks' ||
                            here.startsWith('/v1/tasks/')) {
                          router.go('/v1/home');
                        }
                      },
                    ),
                  ],
                  if (showSignInRow) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Divider(height: 1),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: AsodyaButton(
                        key: const Key('menu-sign-in'),
                        label: context.tr('signIn'),
                        variant: AsodyaButtonVariant.primary,
                        size: AsodyaButtonSize.medium,
                        onPressed: () {
                          trackChoice(context, 'shell.account.sign_in', 'menu');
                          Navigator.of(context).maybePop();
                          signInOrOpen(
                            context,
                            returnTo: location.startsWith('/v1/')
                                ? location
                                : null,
                          );
                        },
                      ),
                    ),
                  ],
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Divider(height: 1),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                    child: Text(
                      context.tr('preferences').toUpperCase(),
                      style: text.labelSmall?.copyWith(
                        color: c.textSecondary,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                  track(
                    'shell.theme.toggle',
                    KeyedSubtree(
                      key: const Key('theme-toggle'),
                      child: AsodyaThemeToggle.drawerRow(
                        lightLabel: context.tr('lightTheme'),
                        darkLabel: context.tr('darkTheme'),
                        onPressed: () => prefs.toggle(dark),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: LanguageSwitch(
                      selected: prefs.locale,
                      onChanged: prefs.language,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: Text(
                Settings.current.footerVersionLabel,
                key: const Key('shell-drawer-version'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(color: c.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DrawerTile extends StatelessWidget {
  const _DrawerTile({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final AppIconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? c.selection : Colors.transparent,
        borderRadius: BorderRadius.circular(appRadius),
        child: InkWell(
          borderRadius: BorderRadius.circular(appRadius),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                if (icon != null) ...[
                  AppIcon(
                    icon!,
                    size: 18,
                    color: selected ? c.onSelection : c.icon,
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: selected ? c.onSelection : c.text,
                    ),
                  ),
                ),
                if (selected)
                  AppIcon(
                    AppIcons.checkmarkCircle,
                    size: 16,
                    color: c.onSelection,
                  ),
              ],
            ),
          ),
        ),
      ),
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

/// Interface language: separated EN/PT/TH selector matching `AsodyaLanguageSelector`.
class LanguageSwitch extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onChanged;
  final bool popover;
  const LanguageSwitch({
    super.key,
    required this.selected,
    required this.onChanged,
    this.popover = false,
  });
  @override
  Widget build(BuildContext context) {
    final activeCode = selected == 'pt-BR' ? 'pt' : selected;
    if (popover) {
      return KeyedSubtree(
        key: const Key('language-switch'),
        child: AsodyaLanguageSelector(
          activeLanguageCode: activeCode,
          options: AsodyaLanguageOption.defaults,
          tooltip: context.tr('language'),
          onSelected: (code) {
            final mapped = code == 'pt' ? 'pt-BR' : code;
            trackChoice(context, 'shell.language.select', mapped);
            onChanged(mapped);
          },
        ),
      );
    }
    return KeyedSubtree(
      key: const Key('language-switch'),
      child: AsodyaLanguageSelector.segmented(
        activeLanguageCode: activeCode,
        options: AsodyaLanguageOption.defaults,
        tooltip: context.tr('language'),
        sectionLabel: context.tr('language'),
        onSelected: (code) {
          final mapped = code == 'pt' ? 'pt-BR' : code;
          trackChoice(context, 'shell.language.select', mapped);
          onChanged(mapped);
        },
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
