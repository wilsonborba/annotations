import 'dart:io';

import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/platform_profile.dart';
import '../../core/settings.dart';
import '../../dal/local/device_note_store.dart';
import '../../dal/remote/aes_cbc.dart';
import 'installed_account.dart';
import 'local_workspace.dart';
import 'native_auth_service.dart';
import 'note_sync_service.dart';

/// Opens the workspace of this device (installed apps only).
Future<LocalWorkspace> openDeviceWorkspace(PlatformProfile profile) async {
  await AsodyaDesktopUpdater().migrateMacosSandboxDataIfNeeded(
    macosBundleId: 'com.asodya.annotations',
    appSupportSubdir: 'com.asodya.annotations',
  );
  final store = await openDeviceNoteStore();
  final support = await getApplicationSupportDirectory();
  return LocalWorkspace(
    store: store,
    catalog: ProjectTagCatalog(
      persistenceFile: File('${support.path}/projects_tags.json'),
    ),
    profile: profile,
  );
}

/// True when the first-start intro was seen on this device.
Future<bool> introWasSeen() async {
  try {
    return (await SharedPreferences.getInstance()).getBool(
          'annotations.intro_seen',
        ) ??
        false;
  } catch (_) {
    return false;
  }
}

const _lastNativeRouteKey = 'annotations.last_native_route.v1';

/// Restores the last visited installed-app route (note editor, tasks, instant,
/// or sign-in), falling back to `/v1/write` if missing or invalid.
Future<String?> savedNativeRoute(LocalWorkspace workspace) async {
  try {
    final saved = (await SharedPreferences.getInstance()).getString(
      _lastNativeRouteKey,
    );
    if (saved == null || saved.trim().isEmpty) return null;
    final path = Uri.tryParse(saved.trim())?.path ?? '';
    if (path == '/v1/write' ||
        path == '/v1/tasks' ||
        path == '/v1/instant' ||
        path.startsWith('/v1/instant/')) {
      return saved.trim();
    }
    if (path.startsWith('/v1/write/')) {
      final id = path.substring('/v1/write/'.length);
      if (id.isNotEmpty && !id.contains('/')) {
        final notes = await workspace.store.notes();
        if (notes.any((n) => n.id == id)) return saved.trim();
      }
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Persists the current installed-app route so OS background eviction and
/// relaunches reopen the exact screen the user left.
Future<void> persistNativeRoute(String location) async {
  try {
    final path = Uri.tryParse(location.trim())?.path ?? '';
    final allowed =
        path == '/v1/write' ||
        path.startsWith('/v1/write/') ||
        path == '/v1/tasks' ||
        path == '/v1/instant' ||
        path.startsWith('/v1/instant/');
    if (!allowed) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastNativeRouteKey, location.trim());
  } catch (_) {
    // Non-fatal persistence failure.
  }
}

/// The installed-app account with the OS secure storage (annotations#36).
InstalledAccount openInstalledAccount(PlatformProfile profile) {
  final client = http.Client();
  return InstalledAccount(
    auth: NativeAuthService(
      client: client,
      storage: OsSecureSessionStorage(),
      gatewayBaseUrl: Uri.parse(Settings.current.apiBase).origin,
    ),
    client: client,
    platform: handoffPlatform(
      defaultTargetPlatform,
      fullWriter: profile == PlatformProfile.fullWriter,
    ),
    open: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
    aes: aesCbcEncrypt,
    appContextKey: Settings.current.appContextKey,
    authBase: Settings.current.authBase,
  );
}
