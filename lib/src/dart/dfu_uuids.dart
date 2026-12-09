/// UUIDs of the Nordic DFU services, in lowercase 128-bit form.
abstract final class DfuUuids {
  /// Secure DFU service, also hosting the buttonless characteristics.
  static const secureService = '0000fe59-0000-1000-8000-00805f9b34fb';

  /// Secure DFU Control Point.
  static const secureControlPoint = '8ec90001-f315-4f60-9fb8-838830daea50';

  /// Secure DFU Packet.
  static const securePacket = '8ec90002-f315-4f60-9fb8-838830daea50';

  /// Buttonless DFU without bond sharing; the bootloader advertises at the
  /// application's address + 1.
  static const buttonlessWithoutBonds = '8ec90003-f315-4f60-9fb8-838830daea50';

  /// Buttonless DFU with bond sharing; the bootloader keeps the address.
  static const buttonlessWithBonds = '8ec90004-f315-4f60-9fb8-838830daea50';

  /// Experimental buttonless DFU from SDK 12, service and characteristic.
  static const experimentalButtonless = '8e400001-f315-4f60-9fb8-838830daea50';

  /// Legacy DFU service.
  static const legacyService = '00001530-1212-efde-1523-785feabcd123';

  /// Legacy DFU Control Point.
  static const legacyControlPoint = '00001531-1212-efde-1523-785feabcd123';

  /// Legacy DFU Packet.
  static const legacyPacket = '00001532-1212-efde-1523-785feabcd123';

  /// Legacy DFU Version.
  static const legacyVersion = '00001534-1212-efde-1523-785feabcd123';

  /// Expands a 16 or 32-bit UUID to 128 bits and lowercases it, so UUIDs from
  /// any transport compare equal.
  static String normalize(String uuid) {
    final value = uuid.trim().toLowerCase().replaceAll(RegExp('[{}]'), '');
    return switch (value.length) {
      4 => '0000$value-0000-1000-8000-00805f9b34fb',
      8 => '$value-0000-1000-8000-00805f9b34fb',
      _ => value,
    };
  }
}
