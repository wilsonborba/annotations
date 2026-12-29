import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';

import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/features.dart';
import '../../../../core/landing_settings.dart';
import '../../../../core/platform_profile.dart';
import '../../../../core/tracking_manifest.dart';
import '../../../../domain/services/account_service.dart' show AccountStatus;
import '../../components/account_menu.dart' show AccountAvatar;
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/shell.dart';

/// Installed writer shell following the Asodya top-bar rule:
/// - Desktop (>= 1024px): logo + app title on left, compact preferences and
///   account control on right.
/// - Mobile & Tablet (< 1024px): logo + app title on left, single burger menu
///   button on right opening a drawer with profile, workspace links, theme,
///   and language (EN / PT / TH).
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
    final isDesktop = width >= 1024;
    final tokens =
        Theme.of(context).extension<AsodyaThemeExtension>()?.colors ??
        (dark ? AsodyaColors.darkTokens : AsodyaColors.lightTokens);
    return Scaffold(
      backgroundColor: tokens.canvas,
      endDrawer: isDesktop ? null : const _WriterMobileDrawer(),
      appBar: AppBar(
        key: const Key('writer-bar'),
        backgroundColor: tokens.surfaceL1,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: tokens.border)),
        toolbarHeight: isDesktop
            ? AsodyaSpacing.workspaceDesktopTopBarHeight
            : AsodyaSpacing.mobileHeaderHeight,
        titleSpacing: isDesktop ? 32 : 14,
        title: AppBrand(
          homeLabel: context.tr('workspaceTitle'),
          showTitle: true,
          onHome: () => context.go('/v1/write'),
        ),
        actions: isDesktop
            ? [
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
              ]
            : [
                Builder(
                  builder: (barContext) => IconButton(
                    key: const Key('writer-menu-button'),
                    tooltip: context.tr('menu'),
                    onPressed: () => Scaffold.of(barContext).openEndDrawer(),
                    icon: AsodyaIcon(
                      AsodyaIcons.menu,
                      size: 20,
                      color: tokens.inkPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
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

class _WriterMobileDrawer extends StatelessWidget {
  const _WriterMobileDrawer();

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final prefs = scope.preferences;
    final account = scope.installed;
    final workspace = scope.workspace;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tokens =
        Theme.of(context).extension<AsodyaThemeExtension>()?.colors ??
        (dark ? AsodyaColors.darkTokens : AsodyaColors.lightTokens);
    final text = Theme.of(context).textTheme;

    return Drawer(
      key: const Key('writer-mobile-drawer'),
      backgroundColor: tokens.surfaceL1,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: AppBrand(
                    homeLabel: context.tr('workspaceTitle'),
                    showTitle: true,
                    onHome: () {
                      Navigator.of(context).pop();
                      context.go('/v1/write');
                    },
                  ),
                ),
                IconButton(
                  tooltip: context.tr('close'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: AsodyaIcon(
                    AsodyaIcons.close,
                    size: 18,
                    color: tokens.inkMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: tokens.border),
            const SizedBox(height: 14),
            if (account != null)
              ListenableBuilder(
                listenable: account,
                builder: (context, _) {
                  if (account.status == AccountStatus.signedIn) {
                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.surfaceL2,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              AccountAvatar(
                                key: const Key('account-avatar'),
                                letter: account.email.isEmpty
                                    ? '?'
                                    : account.email.characters.first
                                          .toUpperCase(),
                                avatarUrl: account.avatarUri,
                                avatarHeaders: account.headers(),
                                open: false,
                                onTap: () {},
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  account.email,
                                  key: const Key('account-email'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.bodySmall?.copyWith(
                                    color: tokens.inkPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              AsodyaButton(
                                key: const Key('account-profile'),
                                label: context.tr('profile'),
                                size: AsodyaButtonSize.small,
                                variant: AsodyaButtonVariant.secondary,
                                onPressed: () => launchUrl(
                                  Uri.parse(LandingSettings.profile),
                                  mode: LaunchMode.externalApplication,
                                ),
                              ),
                              AsodyaButton(
                                key: const Key('account-support'),
                                label: context.tr('support'),
                                size: AsodyaButtonSize.small,
                                variant: AsodyaButtonVariant.secondary,
                                onPressed: () => launchUrl(
                                  Uri.parse(LandingSettings.support),
                                  mode: LaunchMode.externalApplication,
                                ),
                              ),
                              AsodyaButton(
                                key: const Key('account-log-out'),
                                label: context.tr('logOut'),
                                size: AsodyaButtonSize.small,
                                variant: AsodyaButtonVariant.ghost,
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  account.logOut();
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }
                  if (account.status == AccountStatus.signedOut) {
                    return AsodyaButton(
                      key: const Key('bar-sign-in'),
                      label: context.tr('signIn'),
                      size: AsodyaButtonSize.medium,
                      variant: AsodyaButtonVariant.primary,
                      onPressed: () {
                        Navigator.of(context).pop();
                        context.go('/v1/sign-in');
                      },
                    );
                  }
                  return const SizedBox(
                    key: Key('account-checking'),
                    height: 36,
                  );
                },
              ),
            const SizedBox(height: 16),
            Text(
              context.tr('workspaceTitle').toUpperCase(),
              style: text.labelSmall?.copyWith(
                color: tokens.inkMuted,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
              ),
            ),
            const SizedBox(height: 8),
            ListTile(
              dense: true,
              leading: AsodyaIcon(
                AsodyaIcons.document,
                size: 18,
                color: tokens.inkPrimary,
              ),
              title: Text(context.tr('workspaceTitle')),
              onTap: () {
                Navigator.of(context).pop();
                context.go('/v1/write');
              },
            ),
            if (account?.signedIn == true)
              ListTile(
                dense: true,
                leading: AsodyaIcon(
                  AsodyaIcons.checkCircle,
                  size: 18,
                  color: tokens.inkPrimary,
                ),
                title: Text(context.tr('tasksTitle')),
                onTap: () {
                  Navigator.of(context).pop();
                  context.go('/v1/tasks');
                },
              ),
            if (workspace != null &&
                Features(
                  workspace.profile,
                ).isAvailable(Feature.instantRooms))
              ListTile(
                dense: true,
                leading: AsodyaIcon(
                  AsodyaIcons.users,
                  size: 18,
                  color: tokens.inkPrimary,
                ),
                title: Text(context.tr('instant')),
                onTap: () {
                  Navigator.of(context).pop();
                  context.go('/v1/instant');
                },
              ),
            const SizedBox(height: 14),
            Divider(height: 1, color: tokens.border),
            const SizedBox(height: 14),
            Text(
              context.tr('preferences').toUpperCase(),
              style: text.labelSmall?.copyWith(
                color: tokens.inkMuted,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
              ),
            ),
            const SizedBox(height: 10),
            track(
              'shell.theme.toggle',
              AsodyaThemeToggle.drawerRow(
                key: const Key('theme-toggle'),
                lightLabel: context.tr('lightTheme'),
                darkLabel: context.tr('darkTheme'),
                onPressed: () => prefs.toggle(dark),
              ),
            ),
            const SizedBox(height: 10),
            LanguageSwitch(
              selected: prefs.locale,
              onChanged: prefs.language,
              popover: false,
            ),
          ],
        ),
      ),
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
