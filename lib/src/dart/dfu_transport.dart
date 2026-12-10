import 'dart:typed_data';

/// A characteristic, identified by normalized 128-bit UUIDs (see
/// `DfuUuids.normalize`).
typedef DfuCharacteristic = ({String service, String characteristic});

/// A device found while scanning.
class DfuScanResult {
  /// Creates a [DfuScanResult].
  const DfuScanResult({required this.address, this.name});

  /// The address to pass to [DfuTransport.connect].
  final String address;

  /// The advertised name, if any.
  final String? name;
}

/// The Bluetooth LE operations the Dart DFU engine needs.
///
/// Implement this on top of a BLE plugin to run DFU on a platform without a
/// native DFU library.
abstract class DfuTransport {
  /// Connects to [address] and discovers its services, failing after
  /// [timeout]. A connection attempt that fails must not be left pending.
  ///
  /// Discovery must not use a cached service list: the bootloader exposes
  /// different services than the application at the same address.
  Future<DfuConnection> connect(String address, {required Duration timeout});

  /// Scans for devices advertising one of [serviceUuids]; the scan stops when
  /// the subscription is cancelled.
  Stream<DfuScanResult> scan({required List<String> serviceUuids});

  /// [address] in the form this transport reports in scan results, so
  /// addresses given in another form still match. Returns it unchanged by
  /// default.
  String normalizeAddress(String address) => address;

  /// The address a bootloader without bond sharing advertises at after a
  /// buttonless jump from [address], or null when this transport can't tell.
  ///
  /// The bootloader adds 1 to the lowest byte of the address, without carry.
  /// This handles `AA:BB:CC:DD:EE:FF` and decimal 48-bit integers.
  String? bootloaderAddress(String address) {
    if (RegExp(r'^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$').hasMatch(address)) {
      final lastByte = int.parse(address.substring(15), radix: 16);
      final incremented = ((lastByte + 1) & 0xFF).toRadixString(16);
      final hex = incremented.padLeft(2, '0');
      final upper =
          address.substring(15) == address.substring(15).toUpperCase();
      return address.substring(0, 15) + (upper ? hex.toUpperCase() : hex);
    }
    final value = int.tryParse(address);
    if (value != null) {
      return ((value & ~0xFF) | ((value + 1) & 0xFF)).toString();
    }
    return null;
  }
}

/// An open connection to a device.
///
/// The engine puts no timeout on GATT operations: once the link drops, every
/// pending operation must fail rather than wait.
abstract class DfuConnection {
  /// The address this connection was opened to.
  String get address;

  /// Characteristic UUIDs by service UUID, normalized.
  Map<String, Set<String>> get services;

  /// The current ATT MTU.
  Future<int> get mtu;

  /// Completes when the link drops, for whatever reason.
  Future<void> get disconnected;

  /// Reads [characteristic]. Only Legacy DFU needs it, so transports
  /// written before it may leave it out.
  Future<Uint8List> read(DfuCharacteristic characteristic) =>
      throw UnsupportedError('This transport cannot read characteristics');

  /// Writes [value] to [characteristic].
  Future<void> write(
    DfuCharacteristic characteristic,
    Uint8List value, {
    required bool withoutResponse,
  });

  /// Enables notifications or indications, whichever [characteristic]
  /// supports, and returns the values it sends.
  Future<Stream<Uint8List>> subscribe(DfuCharacteristic characteristic);

  /// Asks for a short connection interval. Does nothing where unsupported.
  Future<void> requestHighConnectionPriority() async {}

  /// Disconnects. Completes once the link is down.
  Future<void> disconnect();

  /// Whether [characteristic] exists on this device.
  bool has(DfuCharacteristic characteristic) =>
      services[characteristic.service]
          ?.contains(characteristic.characteristic) ??
      false;
}
