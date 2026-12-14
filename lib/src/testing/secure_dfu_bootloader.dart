import 'dart:math';
import 'dart:typed_data';

import 'package:nordic_dfu/src/dart/crc32.dart';

const _opCreate = 0x01;
const _opSetPrn = 0x02;
const _opChecksum = 0x03;
const _opExecute = 0x04;
const _opSelect = 0x06;
const _opResponse = 0x60;

const _success = 0x01;
const _opCodeNotSupported = 0x02;
const _invalidParameter = 0x03;
const _insufficientResources = 0x04;
const _invalidObject = 0x05;
const _unsupportedType = 0x07;
const _operationNotPermitted = 0x08;
const _extendedError = 0x0B;

/// What a simulated bootloader does after a request; see
/// [SecureDfuBootloader].
class BootloaderOutput {
  /// Creates a [BootloaderOutput].
  BootloaderOutput(this.notifications, {this.reset = false});

  /// Control Point notifications to send, in order.
  final List<Uint8List> notifications;

  /// Whether the bootloader resets after sending [notifications]: an image
  /// was completed and activated.
  final bool reset;
}

/// The Secure DFU bootloader of the nRF5 SDK as a state machine, for tests.
///
/// Feed it what a host writes to the Control Point and Packet
/// characteristics; it answers with the notifications the real bootloader
/// sends. State survives disconnections, as it does in the bootloader, so
/// resuming can be tested.
///
/// The firmware size is read from the init packet by [firmwareSizeOf]; by
/// default the first four bytes, little endian.
class SecureDfuBootloader {
  /// Creates a [SecureDfuBootloader].
  SecureDfuBootloader({
    this.maxCommandSize = 512,
    this.maxDataSize = 4096,
    this.firmwareSizeOf = defaultFirmwareSize,
    this.validateInitPacket,
    this.refuseExecutingTwice = true,
  });

  /// Reads the first four bytes of [init] as the firmware size.
  static int defaultFirmwareSize(Uint8List init) => init.length < 4
      ? 0
      : ByteData.sublistView(init).getUint32(0, Endian.little);

  /// Largest init packet accepted.
  final int maxCommandSize;

  /// Size of a data object.
  final int maxDataSize;

  /// The firmware size the init packet announces.
  final int Function(Uint8List init) firmwareSizeOf;

  /// Returns an extended error code to reject an init packet with, or null.
  final int? Function(Uint8List init)? validateInitPacket;

  /// Whether executing an already executed data object fails with
  /// "operation not permitted", as in the bootloaders of SDK 15 to 17.
  bool refuseExecutingTwice;

  /// Images completed so far, in order.
  final List<Uint8List> installed = [];

  /// The init packets of [installed].
  final List<Uint8List> installedInitPackets = [];

  /// Packet receipt notification interval.
  int prn = 0;

  final BytesBuilder _command = BytesBuilder(copy: false);
  int _commandSize = 0;
  bool _commandExecuted = false;
  Uint8List? _executedCommand;

  final List<int> _data = [];
  int _objectType = 0;
  int _objectStart = 0;
  int _objectSize = 0;
  int _executedOffset = 0;
  int _firmwareSize = 0;
  int _sinceReceipt = 0;

  /// The init packet the current image was started with.
  Uint8List? get executedCommand => _executedCommand;

  /// Firmware bytes received for the current image.
  int get dataOffset => _data.length;

  /// Handles a write to the Control Point.
  BootloaderOutput controlPoint(Uint8List request) {
    if (request.isEmpty) return _respond(0, _opCodeNotSupported);
    final op = request[0];
    switch (op) {
      case _opCreate:
        if (request.length < 6) return _respond(op, _invalidParameter);
        final size = ByteData.sublistView(request).getUint32(2, Endian.little);
        return _create(request[1], size);
      case _opSetPrn:
        if (request.length < 3) return _respond(op, _invalidParameter);
        prn = request[1] | request[2] << 8;
        _sinceReceipt = 0;
        return _respond(op, _success);
      case _opChecksum:
        return BootloaderOutput([_checksumResponse()]);
      case _opExecute:
        return _execute();
      case _opSelect:
        if (request.length < 2) return _respond(op, _invalidParameter);
        return _select(request[1]);
      default:
        return _respond(op, _opCodeNotSupported);
    }
  }

  /// Handles a write to the Packet characteristic.
  BootloaderOutput packet(Uint8List value) {
    if (_objectType == 0x01) {
      final room = _commandSize - _command.length;
      _command.add(value.sublist(0, min(room, value.length)));
    } else if (_objectType == 0x02) {
      final room = _objectStart + _objectSize - _data.length;
      _data.addAll(value.take(max(0, room)));
    }
    if (prn > 0 && ++_sinceReceipt >= prn) {
      _sinceReceipt = 0;
      return BootloaderOutput([_checksumResponse()]);
    }
    return BootloaderOutput([]);
  }

  BootloaderOutput _create(int type, int size) {
    _sinceReceipt = 0;
    if (type == 0x01) {
      if (size > maxCommandSize) {
        return _respond(_opCreate, _insufficientResources);
      }
      _command.clear();
      _commandSize = size;
      _commandExecuted = false;
      _objectType = 0x01;
      // A new init packet starts a new image.
      _data.clear();
      _executedOffset = 0;
      return _respond(_opCreate, _success);
    }
    if (type == 0x02) {
      if (!_commandExecuted) {
        return _respond(_opCreate, _operationNotPermitted);
      }
      if (size == 0 || size > maxDataSize) {
        return _respond(_opCreate, _invalidParameter);
      }
      if (_executedOffset + size > _firmwareSize) {
        return _respond(_opCreate, _insufficientResources);
      }
      // Anything received after the last executed object is dropped.
      _data.length = _executedOffset;
      _objectType = 0x02;
      _objectStart = _executedOffset;
      _objectSize = size;
      return _respond(_opCreate, _success);
    }
    return _respond(_opCreate, _unsupportedType);
  }

  BootloaderOutput _select(int type) {
    if (type == 0x01) {
      _objectType = 0x01;
      final bytes = _command.toBytes();
      return _respond(_opSelect, _success, [
        ..._uint32(maxCommandSize),
        ..._uint32(bytes.length),
        ..._uint32(crc32(bytes)),
      ]);
    }
    if (type == 0x02) {
      _objectType = 0x02;
      return _respond(_opSelect, _success, [
        ..._uint32(maxDataSize),
        ..._uint32(_data.length),
        ..._uint32(crc32(_data)),
      ]);
    }
    return _respond(_opSelect, _unsupportedType);
  }

  BootloaderOutput _execute() {
    if (_objectType == 0x01) {
      final command = _command.toBytes();
      if (command.length != _commandSize || _commandSize == 0) {
        return _respond(_opExecute, _operationNotPermitted);
      }
      final error = validateInitPacket?.call(command);
      if (error != null) {
        return _respond(_opExecute, _extendedError, [error]);
      }
      if (!_commandExecuted) {
        _commandExecuted = true;
        _executedCommand = command;
        _firmwareSize = firmwareSizeOf(command);
      }
      return _respond(_opExecute, _success);
    }
    if (_objectType == 0x02) {
      final objectEnd = _objectStart + _objectSize;
      if (_data.length == _executedOffset && _executedOffset > 0) {
        return refuseExecutingTwice
            ? _respond(_opExecute, _operationNotPermitted)
            : _respond(_opExecute, _success);
      }
      if (_data.length != objectEnd) {
        return _respond(_opExecute, _operationNotPermitted);
      }
      _executedOffset = objectEnd;
      if (_executedOffset == _firmwareSize) {
        installed.add(Uint8List.fromList(_data));
        installedInitPackets.add(_executedCommand!);
        _reset();
        return BootloaderOutput(
          [_response(_opExecute, _success)],
          reset: true,
        );
      }
      return _respond(_opExecute, _success);
    }
    return _respond(_opExecute, _invalidObject);
  }

  void _reset() {
    _command.clear();
    _commandSize = 0;
    _commandExecuted = false;
    _executedCommand = null;
    _data.clear();
    _objectType = 0;
    _objectStart = 0;
    _objectSize = 0;
    _executedOffset = 0;
    _firmwareSize = 0;
    prn = 0;
  }

  Uint8List _checksumResponse() {
    final bytes = _objectType == 0x01 ? _command.toBytes() : _data;
    return _response(_opChecksum, _success, [
      ..._uint32(bytes.length),
      ..._uint32(crc32(bytes)),
    ]);
  }

  BootloaderOutput _respond(
    int op,
    int status, [
    List<int> payload = const [],
  ]) =>
      BootloaderOutput([_response(op, status, payload)]);

  Uint8List _response(int op, int status, [List<int> payload = const []]) =>
      Uint8List.fromList([_opResponse, op, status, ...payload]);

  static List<int> _uint32(int value) =>
      [value & 0xFF, value >> 8 & 0xFF, value >> 16 & 0xFF, value >> 24 & 0xFF];
}
