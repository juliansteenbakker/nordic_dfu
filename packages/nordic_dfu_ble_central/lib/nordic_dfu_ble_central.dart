import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu_ble_central/src/flutter_ble_central_transport.dart';
import 'package:nordic_dfu_ble_central/src/read_file.dart';

export 'src/flutter_ble_central_transport.dart';

/// Runs `nordic_dfu` over `flutter_ble_central`, with Nordic DFU implemented
/// in Dart.
///
/// On the web, pass `startDfu` an address from [transport]'s
/// `requestDevice`, and a URL as the file path; a `blob:` URL works for a
/// file the user picked.
class NordicDfuBleCentral {
  /// The transport the update runs over; on the web, for picking devices.
  static final FlutterBleCentralTransport transport =
      FlutterBleCentralTransport();

  /// Registers this implementation; called by Flutter at startup.
  static void registerWith() {
    NordicDfuPlatform.instance = DartNordicDfu(
      transport: transport,
      readFile: readFirmware,
    );
  }
}
