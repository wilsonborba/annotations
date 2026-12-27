import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';

import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/landing_settings.dart';
import '../../../../core/platform_profile.dart';
import '../../../../core/tracking_manifest.dart';
import '../../../../domain/services/account_service.dart' show AccountStatus;
import '../../components/account_menu.dart' show AccountAvatar;
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/shell.dart';

/// The minimal bar of the installed writer (A2/F1 minimal UI; installed-app
/// rule: no browser landing): the brand, language and theme only.
class WriterShell extends StatelessWidget {
  const WriterShell({
    super.key,
    required this.child,
    this.centerInViewport = false,
  });

  final Widget child;
  final bool centerInViewport;

  @override
  Widget build(BuildContext context) {
    final prefs = AppScope.of(context).preferences;
    final workspace = AppScope.of(context).workspace;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final width = MediaQuery.sizeOf(context).width;
    return Scaffold(
      appBar: AppBar(
        key: const Key('writer-bar'),
        toolbarHeight: width >= 1024
            ? AsodyaSpacing.workspaceDesktopTopBarHeight
            : AsodyaSpacing.mobileHeaderHeight,
        titleSpacing: width > 740 ? 34 : 12,
        title: AppBrand(
          homeLabel: context.tr('workspaceTitle'),
          showTitle: width >= 430,
          onHome: () {},
        ),
        actions: [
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
          const SizedBox(width: 8),
          const InstalledAccountControl(),
          const SizedBox(width: 12),
        ],
      ),
      body: centerInViewport && workspace?.profile == PlatformProfile.fullWriter
          ? LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: child,
                ),
              ),
            )
          : SingleChildScrollView(child: child),
    );
  }
}

/// The account of the writer bar: Sign in, or the avatar with the email
/// and Log out. Nothing shows while the live check runs.
class InstalledAccountControl extends StatelessWidget {
  const InstalledAccountControl({super.key});

  @override
  Widget build(BuildContext context) {
    final account = AppScope.of(context).installed;
    if (account == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) => switch (account.status) {
        AccountStatus.checking => const SizedBox(
          key: Key('account-checking'),
          width: 36,
        ),
        AccountStatus.signedOut => track(
          'shell.account.sign_in',
          AppButton.subtle(
            key: const Key('bar-sign-in'),
            label: context.tr('signIn'),
            onPressed: () => context.go('/v1/sign-in'),
          ),
        ),
        AccountStatus.signedIn => MenuAnchor(
          alignmentOffset: const Offset(0, 6),
          menuChildren: [
            Padding(
              key: const Key('account-email'),
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Text(account.email),
            ),
            const Divider(height: 1),
            track(
              'shell.account.profile',
              MenuItemButton(
                key: const Key('account-profile'),
                requestFocusOnHover: false,
                leadingIcon: const AppIcon(AppIcons.openIn, size: 18),
                onPressed: () => launchUrl(
                  Uri.parse(LandingSettings.profile),
                  mode: LaunchMode.externalApplication,
                ),
                child: Text(context.tr('profile')),
              ),
            ),
            track(
              'shell.account.support',
              MenuItemButton(
                key: const Key('account-support'),
                requestFocusOnHover: false,
                leadingIcon: const AppIcon(AppIcons.infoCircle, size: 18),
                onPressed: () => launchUrl(
                  Uri.parse(LandingSettings.support),
                  mode: LaunchMode.externalApplication,
                ),
                child: Text(context.tr('support')),
              ),
            ),
            const Divider(height: 1),
            track(
              'shell.account.log_out',
              MenuItemButton(
                key: const Key('account-log-out'),
                requestFocusOnHover: false,
                onPressed: account.logOut,
                child: Text(context.tr('logOut')),
              ),
            ),
          ],
          builder: (context, controller, _) => Semantics(
            button: true,
            label: '${context.tr('account')}: ${account.email}',
            child: AccountAvatar(
              key: const Key('account-avatar'),
              letter: account.email.isEmpty
                  ? '?'
                  : account.email.characters.first.toUpperCase(),
              avatarUrl: account.avatarUri,
              avatarHeaders: account.headers(),
              open: controller.isOpen,
              onTap: () =>
                  controller.isOpen ? controller.close() : controller.open(),
            ),
          ),
        ),
      },
    );
  }
}
