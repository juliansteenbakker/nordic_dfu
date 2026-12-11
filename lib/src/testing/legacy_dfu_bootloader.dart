import 'dart:typed_data';

import 'package:nordic_dfu/src/testing/secure_dfu_bootloader.dart';

enum _State { idle, sizes, init, ready, firmware, received }

/// A Legacy DFU bootloader of the nRF5 SDK 11 and older as a state machine,
/// for tests; see [SecureDfuBootloader] for how to drive it.
class LegacyDfuBootloader {
  /// Creates a bootloader reporting [version] as its DFU Version; 0 leaves
  /// the characteristic out, as bootloaders before SDK 7 did.
  LegacyDfuBootloader({
    this.version = 8,
    this.supportsExtendedProtocol = true,
    this.validateInitPacket,
  });

  /// The DFU Version; 5 and up require an init packet.
  final int version;

  /// Whether the bootloader takes the image type with Start DFU and an
  /// init packet framed by start and complete, as SDK 6.1 and later do.
  final bool supportsExtendedProtocol;

  /// Returns the status for an init packet; success when null.
  int Function(Uint8List init)? validateInitPacket;

  /// The images activated so far, as (type, firmware, init packet).
  final List<({int type, Uint8List firmware, Uint8List init})> installed = [];

  /// The receipt interval asked for.
  int prn = 0;

  /// Whether an image was started and not yet activated or reset. A new
  /// Start DFU is refused while this is set, also after a reconnection.
  bool inProgress = false;

  /// Whether every Start DFU is refused with Invalid State, even after a
  /// reset.
  bool stuck = false;

  _State _state = _State.idle;
  int _type = 0;
  int _expected = 0;
  bool _extended = true;
  final BytesBuilder _init = BytesBuilder();
  final BytesBuilder _firmware = BytesBuilder();
  int _packets = 0;

  /// The type of the image in progress: 1 SoftDevice, 2 bootloader,
  /// 4 application, OR'ed.
  int get type => _type;

  /// Handles a Control Point write.
  BootloaderOutput controlPoint(Uint8List value) {
    if (value.isEmpty) return BootloaderOutput([]);
    switch (value[0]) {
      case 0x01:
        if (inProgress || stuck) return _respond(0x01, 2);
        _extended = value.length > 1;
        if (_extended && !supportsExtendedProtocol) {
          // An old bootloader still reads the sizes, then refuses.
          _state = _State.sizes;
          _type = -1;
          return BootloaderOutput([]);
        }
        _type = _extended ? value[1] : 0x04;
        _state = _State.sizes;
        return BootloaderOutput([]);
      case 0x02:
        if (value.length == 1 || value[1] == 0x00) {
          _init.clear();
          _state = _State.init;
          return BootloaderOutput([]);
        }
        _state = _State.ready;
        return _respond(0x02, validateInitPacket?.call(_init.toBytes()) ?? 1);
      case 0x08:
        prn = value[1] | value[2] << 8;
        return BootloaderOutput([]);
      case 0x03:
        if (version >= 5 && _init.isEmpty) return _respond(0x03, 2);
        _state = _State.firmware;
        _firmware.clear();
        _packets = 0;
        return BootloaderOutput([]);
      case 0x04:
        if (_state != _State.received) return _respond(0x04, 2);
        return _respond(0x04, _firmware.length == _expected ? 1 : 5);
      case 0x05:
        installed.add(
          (type: _type, firmware: _firmware.toBytes(), init: _init.toBytes()),
        );
        _finish();
        return BootloaderOutput([], reset: true);
      case 0x06:
        _finish();
        return BootloaderOutput([], reset: true);
      default:
        return _respond(value[0], 3);
    }
  }

  /// Handles a Packet write.
  BootloaderOutput packet(Uint8List value) {
    switch (_state) {
      case _State.sizes:
        final data = ByteData.sublistView(value);
        if (_type < 0) {
          _state = _State.idle;
          _type = 0;
          return _respond(0x01, 3);
        }
        _expected = _extended
            ? data.getUint32(0, Endian.little) +
                data.getUint32(4, Endian.little) +
                data.getUint32(8, Endian.little)
            : data.getUint32(0, Endian.little);
        inProgress = true;
        _init.clear();
        _state = _State.ready;
        return _respond(0x01, 1);
      case _State.init:
        _init.add(value);
        if (_extended) return BootloaderOutput([]);
        _state = _State.ready;
        return _respond(0x02, validateInitPacket?.call(_init.toBytes()) ?? 1);
      case _State.firmware:
        _firmware.add(value);
        _packets++;
        if (_firmware.length > _expected) {
          _state = _State.received;
          return _respond(0x03, 4);
        }
        if (_firmware.length == _expected) {
          _state = _State.received;
          return _respond(0x03, 1);
        }
        if (prn > 0 && _packets % prn == 0) {
          final receipt = ByteData(5)
            ..setUint8(0, 0x11)
            ..setUint32(1, _firmware.length, Endian.little);
          return BootloaderOutput([receipt.buffer.asUint8List()]);
        }
        return BootloaderOutput([]);
      case _State.idle:
      case _State.ready:
      case _State.received:
        return BootloaderOutput([]);
    }
  }

  void _finish() {
    inProgress = false;
    _state = _State.idle;
    prn = 0;
  }

  BootloaderOutput _respond(int request, int status) => BootloaderOutput([
        Uint8List.fromList([0x10, request, status]),
      ]);
}
