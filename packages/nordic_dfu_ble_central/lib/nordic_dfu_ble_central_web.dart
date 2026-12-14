import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:nordic_dfu_ble_central/nordic_dfu_ble_central.dart';

/// Registers the web implementation; called by Flutter at startup.
class NordicDfuBleCentralWeb {
  /// Registers [NordicDfuBleCentral] for the web.
  static void registerWith(Registrar registrar) =>
      NordicDfuBleCentral.registerWith();
}
