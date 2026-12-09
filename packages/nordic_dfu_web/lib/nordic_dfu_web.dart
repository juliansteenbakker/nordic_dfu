import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu_web/src/fetch_firmware.dart';
import 'package:nordic_dfu_web/src/web_bluetooth_dfu_transport.dart';

export 'src/web_bluetooth_dfu_transport.dart'
    show BootloaderPicker, WebBluetoothDfuTransport, dfuServices;

/// The web implementation of `nordic_dfu`: Nordic DFU run in Dart over Web
/// Bluetooth.
///
/// Pass `startDfu` an id from [transport]'s `requestDevice`, and a URL as
/// the file path; a `blob:` URL works for a file the user picked.
class NordicDfuWeb {
  /// The transport the update runs over, for picking devices.
  static final WebBluetoothDfuTransport transport = WebBluetoothDfuTransport();

  /// Registers this implementation; called by Flutter at startup.
  static void registerWith(Registrar registrar) {
    NordicDfuPlatform.instance = DartNordicDfu(
      transport: transport,
      readFile: fetchFirmware,
    );
  }
}
