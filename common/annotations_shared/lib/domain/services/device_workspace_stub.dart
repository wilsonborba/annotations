import '../../core/platform_profile.dart';
import 'installed_account.dart';
import 'local_workspace.dart';

/// Opens the local device workspace on native platforms.
Future<LocalWorkspace> openDeviceWorkspace(PlatformProfile profile) {
  throw UnsupportedError('Device workspace requires a local platform.');
}

/// True when the first-start intro was seen on this device.
Future<bool> introWasSeen() async => true;

/// Opens the installed-app account on native platforms.
InstalledAccount openInstalledAccount(PlatformProfile profile) {
  throw UnsupportedError('Installed account requires a local platform.');
}
