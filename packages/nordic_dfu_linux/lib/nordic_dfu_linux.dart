import 'dart:io';

import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu_linux/src/bluez_dfu_transport.dart';

export 'src/bluez_dfu_transport.dart';

/// The Linux implementation of `nordic_dfu`: Nordic DFU run in Dart over
/// BlueZ.
class NordicDfuLinux {
  /// Registers this implementation; called by Flutter at startup.
  static void registerWith() {
    NordicDfuPlatform.instance = DartNordicDfu(
      transport: BlueZDfuTransport(),
      readFile: (path) => File(path).readAsBytes(),
    );
  }
}
