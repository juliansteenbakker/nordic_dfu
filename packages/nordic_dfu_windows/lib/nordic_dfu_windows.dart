import 'dart:io';

import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu_windows/src/flutter_ble_central_transport.dart';

export 'src/flutter_ble_central_transport.dart';

/// The Windows implementation of `nordic_dfu`: Nordic Secure DFU run in Dart
/// over `flutter_ble_central`.
class NordicDfuWindows {
  /// Registers this implementation; called by Flutter at startup.
  static void registerWith() {
    NordicDfuPlatform.instance = DartNordicDfu(
      transport: FlutterBleCentralTransport(),
      readFile: (path) => File(path).readAsBytes(),
    );
  }
}
