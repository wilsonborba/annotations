import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/landing_settings.dart';
import '../../../core/tracking_manifest.dart';
import '../../../domain/services/account_service.dart';
import 'controls.dart';
import 'icons.dart';
import 'scope.dart';
import 'theme.dart';
import 'tokens.dart';

/// The page to open after the login, kept across the auth_apps round trip.
const afterLoginKey = 'annotations.after_login';

Future<void> keepAfterLogin(String path) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(afterLoginKey, path);
  } catch (_) {}
}

/// Reads the page kept by [keepAfterLogin] once.
Future<String> takeAfterLogin() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final next = prefs.getString(afterLoginKey);
    await prefs.remove(afterLoginKey);
    return AccountService.safeNext(next);
  } catch (_) {
    return AccountService.myNotesPath;
  }
}

/// Starts the login, or, when signed in, opens [signedInPath] instead: no
/// action ever asks a signed-in user to sign in again (Cortex #75).
void signInOrOpen(BuildContext context, {String? returnTo}) {
  final account = AppScope.of(context).account;
  if (account == null) return;
  if (account.signedIn) {
    context.go(AccountService.safeNext(returnTo));
    return;
  }
  account.signIn(returnTo: returnTo, keepNext: keepAfterLogin);
}

/// The account control of the top bar (H6 section 3 point 2): Sign in when
/// signed out; the avatar with the email, My notes and Log out when signed
/// in. While the live check runs it keeps its place and shows nothing, so
/// a signed-in user never sees Sign in flash.
class AccountControl extends StatelessWidget {
  const AccountControl({
    super.key,
    required this.location,
    this.compact = false,
  });

  /// The current page, to come back to after the login.
  final String location;

  /// On a phone the bar has no room for the Sign in button: it is the
  /// first row of the bar menu instead ([accountMenuEntries]).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final account = AppScope.of(context).account;
    if (account == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) => switch (account.status) {
        AccountStatus.checking => const SizedBox(
          key: Key('account-checking'),
          width: 36,
          height: 36,
        ),
        AccountStatus.signedOut => track(
          'shell.account.sign_in',
          compact
              ? TextButton(
                  key: const Key('bar-sign-in'),
                  onPressed: () => signInOrOpen(
                    context,
                    returnTo: location.startsWith('/v1/') ? location : null,
                  ),
                  style: appButtonStyle(
                    context.colors,
                    Theme.of(context).textTheme,
                    AppButtonKind.subtle,
                  ).copyWith(
                    padding: const WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    ),
                    minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
                  ),
                  child: Text(
                    context.tr('signIn'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              : AppButton.subtle(
                  key: const Key('bar-sign-in'),
                  label: context.tr('signIn'),
                  onPressed: () => signInOrOpen(
                    context,
                    returnTo: location.startsWith('/v1/') ? location : null,
                  ),
                ),
        ),
        AccountStatus.signedIn => _AccountMenu(account: account),
      },
    );
  }
}

class _AccountMenu extends StatelessWidget {
  const _AccountMenu({required this.account});

  final AccountService account;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = account.name.isNotEmpty ? account.name : account.email;
    return MenuAnchor(
      alignmentOffset: const Offset(0, 6),
      menuChildren: [
        Padding(
          key: const Key('account-email'),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (account.name.isNotEmpty)
                Text(
                  account.name,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              Text(
                account.email,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall!.copyWith(color: c.textSecondary),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        track(
          'shell.account.my_notes',
          MenuItemButton(
            key: const Key('account-my-notes'),
            requestFocusOnHover: false,
            leadingIcon: const AppIcon(AppIcons.fileText, size: 18),
            onPressed: () => context.go(AccountService.myNotesPath),
            child: Text(context.tr('myNotes')),
          ),
        ),
        track(
          'shell.navigation.tasks',
          MenuItemButton(
            key: const Key('account-tasks'),
            requestFocusOnHover: false,
            leadingIcon: const AppIcon(AppIcons.checkmarkCircle, size: 18),
            onPressed: () => context.go('/v1/tasks'),
            child: Text(context.tr('tasksTitle')),
          ),
        ),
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
        if (account.isAdmin)
          MenuItemButton(
            key: const Key('account-admin'),
            requestFocusOnHover: false,
            leadingIcon: const AppIcon(AppIcons.lock, size: 18),
            onPressed: () => launchUrl(
              Uri.parse(LandingSettings.admin),
              mode: LaunchMode.externalApplication,
            ),
            child: Text(context.tr('admin')),
          ),
        const Divider(height: 1),
        track(
          'shell.theme.toggle',
          MenuItemButton(
            key: const Key('account-theme-toggle'),
            requestFocusOnHover: false,
            leadingIcon: AsodyaIcon(
              Theme.of(context).brightness == Brightness.dark
                  ? AsodyaIcons.sun
                  : AsodyaIcons.moon,
              size: 18,
              color: context.colors.icon,
            ),
            onPressed: () {
              final dark = Theme.of(context).brightness == Brightness.dark;
              AppScope.of(context).preferences.toggle(dark);
            },
            child: Text(context.tr('theme')),
          ),
        ),
        SubmenuButton(
          key: const Key('account-language-menu'),
          leadingIcon: const AppIcon(AppIcons.translate, size: 18),
          menuChildren: [
            for (final (code, name) in const <(String, String)>[
              ('en', 'English'),
              ('pt-BR', 'Português'),
              ('th', 'ไทย'),
            ])
              MenuItemButton(
                key: Key('account-language-$code'),
                requestFocusOnHover: false,
                trailingIcon: AppScope.of(context).preferences.locale == code
                    ? const AppIcon(AppIcons.checkmarkCircle, size: 16)
                    : null,
                onPressed: () {
                  trackChoice(context, 'shell.language.select', code);
                  AppScope.of(context).preferences.language(code);
                },
                child: Text(name),
              ),
          ],
          child: Text(context.tr('language')),
        ),
        const Divider(height: 1),
        track(
          'shell.account.log_out',
          MenuItemButton(
            key: const Key('account-log-out'),
            requestFocusOnHover: false,
            onPressed: () async {
              final router = GoRouter.of(context);
              final here = router.state.uri.path;
              await account.logOut();
              // A private page has nothing to show signed out.
              if (here == AccountService.myNotesPath ||
                  here.startsWith('${AccountService.myNotesPath}/') ||
                  here == '/v1/tasks' ||
                  here.startsWith('/v1/tasks/')) {
                router.go('/v1/home');
              }
            },
            child: Text(context.tr('logOut')),
          ),
        ),
      ],
      builder: (context, controller, _) => Tooltip(
        message: '${context.tr('account')}: $label',
        child: Semantics(
          button: true,
          label: '${context.tr('account')}: $label',
          child: AccountAvatar(
            key: const Key('account-avatar'),
            letter: label.isEmpty ? '?' : label.characters.first.toUpperCase(),
            avatarUrl: account.avatarUri,
            open: controller.isOpen,
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
          ),
        ),
      ),
    );
  }
}

/// The round account avatar with hover, focus and pressed states: loads the
/// shared avatar from `/user/avatar/v1/{user_uuid_id}` when available and falls
/// back cleanly to the purple circle with the user's initial.
class AccountAvatar extends StatefulWidget {
  const AccountAvatar({
    super.key,
    required this.letter,
    required this.open,
    required this.onTap,
    this.avatarUrl,
    this.avatarHeaders,
  });

  final String letter;
  final bool open;
  final VoidCallback onTap;
  final Uri? avatarUrl;
  final Map<String, String>? avatarHeaders;

  @override
  State<AccountAvatar> createState() => _AvatarState();
}

class _AvatarState extends State<AccountAvatar> {
  bool _hover = false, _focus = false, _pressed = false;

  Widget _initial(AppColors c) => Text(
    widget.letter,
    style: TextStyle(
      color: c.onAccent,
      fontWeight: FontWeight.w700,
      fontSize: 16,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ring = _focus || widget.open;
    final avatarUrl = widget.avatarUrl;
    return FocusableActionDetector(
      onShowFocusHighlight: (v) => setState(() => _focus = v),
      onShowHoverHighlight: (v) => setState(() => _hover = v),
      mouseCursor: SystemMouseCursors.click,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? .94 : 1,
          duration: const Duration(milliseconds: 90),
          child: Container(
            key: const Key('account-avatar-circle'),
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hover ? Color.lerp(c.accent, c.text, .15) : c.accent,
              border: Border.all(
                color: ring ? c.selectionOutline : Colors.transparent,
                width: 2,
              ),
            ),
            child: avatarUrl == null
                ? _initial(c)
                : ClipOval(
                    child: Image.network(
                      avatarUrl.toString(),
                      key: const Key('account-avatar-image'),
                      headers: widget.avatarHeaders,
                      width: 32,
                      height: 32,
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                      errorBuilder: (_, _, _) =>
                          Center(child: _initial(c)),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// The Sign in row of the bar menu on a phone, when signed out.
List<AppMenuEntry> accountMenuEntries(BuildContext context, String location) {
  final account = AppScope.of(context).account;
  if (account == null || account.status != AccountStatus.signedOut) {
    return const [];
  }
  return [
    AppMenuEntry(
      key: const Key('menu-sign-in'),
      label: context.tr('signIn'),
      onSelected: () {
        trackChoice(context, 'shell.account.sign_in', 'menu');
        signInOrOpen(
          context,
          returnTo: location.startsWith('/v1/') ? location : null,
        );
      },
    ),
  ];
}
