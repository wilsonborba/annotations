/// Opens a stored file in the apps of an Android device (annotations#89).
/// The browser has no device apps: it saves a copy instead.
library;

export 'native_open/native_open_stub.dart'
    if (dart.library.io) 'native_open/native_open_io.dart';
