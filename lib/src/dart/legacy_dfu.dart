import 'dart:async';
import 'dart:typed_data';

import 'package:nordic_dfu/src/dart/dfu_exception.dart';
import 'package:nordic_dfu/src/dart/dfu_package.dart';
import 'package:nordic_dfu/src/dart/dfu_responses.dart';
import 'package:nordic_dfu/src/dart/dfu_transport.dart';
import 'package:nordic_dfu/src/dart/dfu_uuids.dart';

const _opStart = 0x01;
const _opInitParams = 0x02;
const _opReceiveImage = 0x03;
const _opValidate = 0x04;
const _opActivateAndReset = 0x05;
const _opReset = 0x06;
const _opPrnRequest = 0x08;
const _opResponse = 0x10;
const _opReceipt = 0x11;

const _statusSuccess = 1;

/// The Legacy DFU status for a request the bootloader cannot take now.
const legacyStatusInvalidState = 2;
const _statusNotSupported = 3;
const _statusOperationFailed = 6;

const _typeSoftDevice = 0x01;
const _typeBootloader = 0x02;
const _typeApplication = 0x04;

// The Legacy DFU Packet characteristic takes at most 20 bytes whatever the
// MTU, and a longer write fails silently.
const _packetSize = 20;
const _responseTimeout = Duration(seconds: 20);
const _receiptTimeout = Duration(seconds: 5);

const _remoteErrors = {
  2: 'Invalid state',
  3: 'Not supported',
  4: 'Data size exceeds limit',
  5: 'CRC error',
  6: 'Operation failed',
};

/// The Legacy DFU characteristics.
abstract final class LegacyDfuCharacteristics {
  /// Legacy DFU Control Point.
  static const DfuCharacteristic controlPoint = (
    service: DfuUuids.legacyService,
    characteristic: DfuUuids.legacyControlPoint,
  );

  /// Legacy DFU Packet.
  static const DfuCharacteristic packet = (
    service: DfuUuids.legacyService,
    characteristic: DfuUuids.legacyPacket,
  );

  /// Legacy DFU Version; missing before SDK 7.
  static const DfuCharacteristic version = (
    service: DfuUuids.legacyService,
    characteristic: DfuUuids.legacyVersion,
  );
}

/// The bootloader was left in a state it cannot continue from, and has been
/// reset so the update can start over.
class LegacyDfuRestartException extends DfuDisconnectedException {
  /// Creates a [LegacyDfuRestartException].
  const LegacyDfuRestartException()
      : super('The bootloader was reset to restart the update');
}

/// Reads the Legacy DFU Version: 1 for an application that can switch to the
/// bootloader, 5 or more for a bootloader of SDK 7 or later, and 0 when the
/// characteristic is missing.
Future<int> readLegacyDfuVersion(DfuConnection connection) async {
  if (!connection.has(LegacyDfuCharacteristics.version)) return 0;
  final value = await connection.read(LegacyDfuCharacteristics.version);
  if (value.length < 2) return 0;
  return value[0] | value[1] << 8;
}

/// Whether [connection] is to an application rather than a Legacy DFU
/// bootloader, following Android-DFU-Library's `LegacyButtonlessDfuImpl`.
/// With [forceDfu] a device without a version is taken for a bootloader.
bool isLegacyApplication(
  DfuConnection connection,
  int version, {
  bool forceDfu = false,
}) {
  if (version == 1) return true;
  if (version != 0 || forceDfu) return false;
  // A bootloader before SDK 7 has no version, and serves nothing but DFU.
  const ignored = {
    '00001800-0000-1000-8000-00805f9b34fb',
    '00001801-0000-1000-8000-00805f9b34fb',
    DfuUuids.legacyService,
  };
  return connection.services.keys
      .any((uuid) => !ignored.contains(DfuUuids.normalize(uuid)));
}

/// Asks the application on [connection] to restart into its Legacy DFU
/// bootloader. The device resets after this.
Future<void> enterLegacyBootloader(
  DfuConnection connection, {
  void Function(String message)? log,
}) async {
  final responses = DfuResponses(
    await connection.subscribe(LegacyDfuCharacteristics.controlPoint),
    connection,
  );
  try {
    log?.call('Switching to the Legacy DFU bootloader');
    await connection.write(
      LegacyDfuCharacteristics.controlPoint,
      Uint8List.fromList([_opStart, _typeApplication]),
      withoutResponse: false,
    );
  } on Object catch (e) {
    // The device may reset before it acknowledges the write.
    log?.call('Switching to the bootloader ended with: $e');
  } finally {
    await responses.close();
  }
}

/// Sends one image to a Legacy DFU bootloader (nRF5 SDK 11 and older) over
/// an open connection.
///
/// Follows Android-DFU-Library's `LegacyDfuImpl`. Unlike Secure DFU there is
/// nothing to resume: an interrupted transfer starts over.
class LegacyDfu {
  /// Creates a [LegacyDfu] on [connection].
  LegacyDfu(
    this.connection, {
    required this.version,
    required this.packetsBeforeReceipt,
    required this.isAborted,
    this.log,
  });

  /// The bootloader connection.
  final DfuConnection connection;

  /// The bootloader's DFU Version, see [readLegacyDfuVersion].
  final int version;

  /// Packet receipt notification interval; 0 disables receipts.
  final int packetsBeforeReceipt;

  /// Checked between packets; aborting also drops the connection.
  final bool Function() isAborted;

  /// Receives progress messages.
  final void Function(String message)? log;

  late DfuResponses _responses;

  /// Whether [connection] is to a Legacy DFU bootloader or an application
  /// with the Legacy DFU service.
  static bool isSupported(DfuConnection connection) =>
      connection.has(LegacyDfuCharacteristics.controlPoint) &&
      connection.has(LegacyDfuCharacteristics.packet);

  /// Enables Control Point notifications.
  Future<void> open() async {
    _responses = DfuResponses(
      await connection.subscribe(LegacyDfuCharacteristics.controlPoint),
      connection,
    );
    await connection.requestHighConnectionPriority();
  }

  /// Stops listening for notifications.
  Future<void> close() => _responses.close();

  /// Sends [image], validates it and activates it, after which the
  /// bootloader resets.
  ///
  /// [onStarted] runs once the bootloader accepted the image and the
  /// firmware is about to go out.
  Future<void> send(
    DfuImage image, {
    required void Function(int bytes) onProgress,
    void Function()? onStarted,
    void Function()? onValidating,
  }) async {
    final init = image.initPacket;
    if (version >= 5 && init == null) {
      throw const DfuException(
        DfuErrors.initPacketRequired,
        'This Legacy DFU bootloader requires an init packet',
      );
    }

    try {
      final extendedInit = await _start(image);
      if (init != null) await _sendInitPacket(init, extended: extendedInit);

      // Bootloaders before SDK 7 cannot write to flash as fast as the data
      // comes in; 10 packets between receipts is known to work.
      var prn = packetsBeforeReceipt;
      if (!extendedInit && (prn <= 0 || prn > 10)) prn = 10;
      if (prn > 0) {
        await _write([_opPrnRequest, prn & 0xFF, prn >> 8 & 0xFF]);
      }

      await _write([_opReceiveImage]);
      onStarted?.call();
      await _sendFirmware(image.firmware, prn, onProgress);
      final status = await _status(_opReceiveImage);
      if (status == _statusOperationFailed && (prn == 0 || prn > 10)) {
        log?.call('Sending the firmware failed; a receipt interval of 10 '
            'packets or less may help');
      }
      _check(status, 'Device returned error after sending file');

      onValidating?.call();
      await _write([_opValidate]);
      _check(await _status(_opValidate), 'Device returned validation error');

      log?.call('Activating the new firmware');
      await _write([_opActivateAndReset], expectReset: true);
    } on DfuAbortedException {
      await _reset();
      rethrow;
    } on DfuDisconnectedException {
      rethrow;
    } on DfuException {
      await _reset();
      rethrow;
    }
  }

  /// Starts the transfer and reports whether the bootloader takes the init
  /// packet in the extended form of SDK 6.1 and later.
  Future<bool> _start(DfuImage image) async {
    final firmware = image.firmware.length;
    final (type, sizes) = switch (image.type) {
      DfuImageType.softdeviceBootloader => (
          _typeSoftDevice | _typeBootloader,
          [
            image.softDeviceSize ?? 0,
            image.bootloaderSize ?? 0,
            0,
          ],
        ),
      DfuImageType.softdevice => (_typeSoftDevice, [firmware, 0, 0]),
      DfuImageType.bootloader => (_typeBootloader, [0, firmware, 0]),
      DfuImageType.application => (_typeApplication, [0, 0, firmware]),
    };
    if (type == _typeSoftDevice | _typeBootloader &&
        sizes[0] + sizes[1] != firmware) {
      throw const DfuException(
        DfuErrors.fileInvalid,
        'The manifest does not give the SoftDevice and bootloader sizes',
      );
    }

    var status = await _startWith([_opStart, type], sizes);
    if (status == _statusNotSupported && type == _typeApplication) {
      // Bootloaders before SDK 6.1 only update applications, and take the
      // size alone.
      log?.call('Falling back to the DFU protocol of SDK 6.0 and older');
      status = await _startWith([_opStart], [firmware]);
      _check(status, 'Starting DFU failed');
      return false;
    }
    _check(status, 'Starting DFU failed');
    return true;
  }

  Future<int> _startWith(List<int> command, List<int> sizes) async {
    _responses.clear();
    await _write(command);
    await _writePacket(_uint32s(sizes));
    final status = await _status(_opStart);
    if (status == legacyStatusInvalidState) {
      // A previous transfer was interrupted. It could continue, but there is
      // no telling whether it was the same firmware, so start over.
      log?.call('The bootloader is in an invalid state, resetting it');
      await _write([_opReset], expectReset: true);
      throw const LegacyDfuRestartException();
    }
    return status;
  }

  Future<void> _sendInitPacket(Uint8List init, {required bool extended}) async {
    if (extended) {
      await _write([_opInitParams, 0x00]);
      await _writeChunks(init);
      await _write([_opInitParams, 0x01]);
    } else {
      await _write([_opInitParams]);
      await _writeChunks(init);
    }
    final status = await _status(_opInitParams);
    if (status == _statusOperationFailed && init.length > 14) {
      log?.call('The init packet was rejected; it may be meant for Secure '
          'DFU');
    }
    _check(status, 'Device returned error after sending init packet');
  }

  Future<void> _sendFirmware(
    Uint8List firmware,
    int prn,
    void Function(int bytes) onProgress,
  ) async {
    var sent = 0;
    var packets = 0;
    while (sent < firmware.length) {
      if (isAborted()) throw const DfuAbortedException();
      final end = (sent + _packetSize).clamp(0, firmware.length);
      await _writePacket(Uint8List.sublistView(firmware, sent, end));
      sent = end;
      packets++;
      if (prn > 0 && packets % prn == 0 && sent < firmware.length) {
        await _awaitReceipt(sent);
      }
      onProgress(sent);
    }
  }

  Future<void> _awaitReceipt(int sent) async {
    final Uint8List value;
    try {
      value = await _responses.next(_receiptTimeout);
    } on TimeoutException {
      throw const DfuDisconnectedException('No packet receipt notification');
    }
    if (value.isNotEmpty && value[0] == _opReceipt) {
      // Legacy DFU cannot resume, so lost bytes mean starting over; finding
      // out now saves waiting for the end of the image.
      if (value.length >= 5 &&
          ByteData.sublistView(value).getUint32(1, Endian.little) != sent) {
        throw const DfuDisconnectedException('Packets were lost');
      }
      return;
    }
    // A response here means the bootloader gave up on the transfer.
    _check(
        _parse(value, _opReceiveImage),
        'Device returned error during '
        'the transfer');
    throw DfuException(
      DfuErrors.invalidResponse,
      'Unexpected response during the transfer: $value',
    );
  }

  Future<int> _status(int request) async {
    while (true) {
      final Uint8List value;
      try {
        value = await _responses.next(_responseTimeout);
      } on TimeoutException {
        throw const DfuDisconnectedException('No response from the device');
      }
      // A late receipt notification is no answer to anything.
      if (value.isNotEmpty && value[0] == _opReceipt) continue;
      return _parse(value, request);
    }
  }

  int _parse(Uint8List value, int request) {
    if (value.length != 3 ||
        value[0] != _opResponse ||
        value[1] != request ||
        value[2] < 1 ||
        value[2] > 6) {
      throw DfuException(
        DfuErrors.invalidResponse,
        'Invalid response to request 0x${request.toRadixString(16)}: $value',
      );
    }
    return value[2];
  }

  void _check(int status, String message) {
    if (status == _statusSuccess) return;
    throw DfuRemoteException(
      DfuErrors.remoteLegacy,
      status,
      '$message: ${_remoteErrors[status] ?? 'status $status'}',
    );
  }

  Future<void> _write(List<int> value, {bool expectReset = false}) async {
    try {
      await connection.write(
        LegacyDfuCharacteristics.controlPoint,
        Uint8List.fromList(value),
        withoutResponse: false,
      );
    } on Object {
      // The bootloader may reset before it acknowledges the write.
      if (!expectReset) rethrow;
    }
    if (expectReset) {
      await connection.disconnected.timeout(
        const Duration(seconds: 5),
        onTimeout: connection.disconnect,
      );
    }
  }

  Future<void> _writePacket(Uint8List value) => connection.write(
        LegacyDfuCharacteristics.packet,
        value,
        withoutResponse: true,
      );

  Future<void> _writeChunks(Uint8List data) async {
    for (var i = 0; i < data.length; i += _packetSize) {
      final end = (i + _packetSize).clamp(0, data.length);
      await _writePacket(Uint8List.sublistView(data, i, end));
    }
  }

  /// Resets the bootloader after a failure; it is going away regardless.
  Future<void> _reset() async {
    try {
      await connection.write(
        LegacyDfuCharacteristics.controlPoint,
        Uint8List.fromList([_opReset]),
        withoutResponse: false,
      );
    } on Object {
      // Already gone.
    }
  }

  static Uint8List _uint32s(List<int> values) {
    final data = ByteData(values.length * 4);
    for (var i = 0; i < values.length; i++) {
      data.setUint32(i * 4, values[i], Endian.little);
    }
    return data.buffer.asUint8List();
  }
}
