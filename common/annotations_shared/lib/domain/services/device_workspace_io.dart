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
