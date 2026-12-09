import 'dart:io';

import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu_ble_central/src/flutter_ble_central_transport.dart';

export 'src/flutter_ble_central_transport.dart';

/// Runs `nordic_dfu` over `flutter_ble_central`, with Nordic DFU implemented
/// in Dart.
class NordicDfuBleCentral {
  /// Registers this implementation; called by Flutter at startup.
  static void registerWith() {
    NordicDfuPlatform.instance = DartNordicDfu(
      transport: FlutterBleCentralTransport(),
      readFile: (path) => File(path).readAsBytes(),
    );
  }
}
