import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:nordic_dfu/src/dart/crc32.dart';
import 'package:nordic_dfu/src/dart/dfu_exception.dart';
import 'package:nordic_dfu/src/dart/dfu_responses.dart';
import 'package:nordic_dfu/src/dart/dfu_transport.dart';
import 'package:nordic_dfu/src/dart/dfu_uuids.dart';

const _opCreate = 0x01;
const _opSetPrn = 0x02;
const _opChecksum = 0x03;
const _opExecute = 0x04;
const _opSelect = 0x06;
const _opResponse = 0x60;

const _objectCommand = 0x01;
const _objectData = 0x02;

const _statusSuccess = 0x01;
const _statusOperationNotPermitted = 0x08;
const _statusExtendedError = 0x0B;

const _maxAttempts = 3;
const _firstObjectDelay = Duration(milliseconds: 400);
// A receipt that never comes means the counts drifted apart; the checksum at
// the end of the object still catches any lost bytes.
const _receiptTimeout = Duration(seconds: 2);

const _remoteErrors = {
  0x00: 'Invalid opcode',
  0x02: 'Opcode not supported',
  0x03: 'Invalid parameter',
  0x04: 'Insufficient resources',
  0x05: 'Invalid object',
  0x07: 'Unsupported type',
  0x08: 'Operation not permitted',
  0x0A: 'Operation failed',
};

/// Firmware version too low and SoftDevice version mismatch.
const _versionRejections = {0x05, 0x07};

const _extendedErrors = {
  0x01: 'No error',
  0x02: 'Wrong command format',
  0x03: 'Unknown command',
  0x04: 'Init command invalid',
  0x05: 'Firmware version too low',
  0x06: 'Hardware version mismatch',
  0x07: 'SoftDevice version mismatch',
  0x08: 'Signature missing',
  0x09: 'Wrong hash type',
  0x0A: 'Hash failed',
  0x0B: 'Wrong signature type',
  0x0C: 'Verification failed',
  0x0D: 'Insufficient space',
};

/// Sends images to a Secure DFU bootloader over an open connection.
///
/// Follows Android-DFU-Library's `SecureDfuImpl`: each object is created,
/// written, checked by CRC and executed, and an interrupted transfer resumes
/// from what the bootloader reports it holds.
class SecureDfu {
  /// Creates a [SecureDfu] on [connection].
  SecureDfu(
    this.connection, {
    required this.packetsBeforeReceipt,
    required this.objectDelay,
    required this.isAborted,
    this.log,
    this.responseTimeout = const Duration(seconds: 15),
  });

  /// The bootloader connection.
  final DfuConnection connection;

  /// Packet receipt notification interval; 0 disables receipts.
  int packetsBeforeReceipt;

  /// Delay after creating each data object; when zero, only the object at
  /// offset 0 waits, 400 ms.
  final Duration objectDelay;

  /// Checked between packets; aborting also drops the connection.
  final bool Function() isAborted;

  /// Receives progress messages.
  final void Function(String message)? log;

  /// How long to wait for a Control Point response; the last execute waits
  /// twice as long.
  final Duration responseTimeout;

  static const DfuCharacteristic _controlPoint = (
    service: DfuUuids.secureService,
    characteristic: DfuUuids.secureControlPoint,
  );
  static const DfuCharacteristic _packet = (
    service: DfuUuids.secureService,
    characteristic: DfuUuids.securePacket,
  );

  late DfuResponses _responses;
  late int _chunkSize;

  /// Whether [connection] is to a Secure DFU bootloader.
  static bool isBootloader(DfuConnection connection) =>
      connection.has(_controlPoint) && connection.has(_packet);

  /// Enables Control Point notifications and reads the packet size.
  Future<void> open() async {
    _responses = DfuResponses(
      await connection.subscribe(_controlPoint),
      connection,
    );
    await connection.requestHighConnectionPriority();
    _chunkSize = max(20, await connection.mtu - 3);
  }

  /// Stops listening for notifications.
  Future<void> close() => _responses.close();

  /// Sends and executes the init packet, or only executes it when the
  /// bootloader already holds it and [allowResume] is set.
  Future<void> sendInitPacket(
    Uint8List init, {
    required bool allowResume,
  }) async {
    final (:maxSize, :offset, :crc) = await _select(_objectCommand);
    log?.call('Command object info: max size $maxSize, offset $offset');

    var resumeFrom = 0;
    if (allowResume && offset > 0 && offset <= init.length) {
      if (crc32(init, end: offset) == crc) {
        resumeFrom = offset;
      }
    }

    if (resumeFrom == init.length) {
      log?.call('Init packet was sent before');
    } else {
      // The init packet is sent without receipts; the value may be stored on
      // the device from a previous update.
      await _setReceipts(0);
      for (var attempt = 1;; attempt++) {
        if (resumeFrom == 0) {
          await _request([_opCreate, _objectCommand, ..._uint32(init.length)]);
        }
        await _writePackets(init, resumeFrom, init.length, receipts: 0);
        final checksum = await _checksum();
        if (checksum.offset == init.length && checksum.crc == crc32(init)) {
          break;
        }
        if (attempt == _maxAttempts) {
          throw const DfuException(
            DfuErrors.crcError,
            'Init packet CRC does not match',
          );
        }
        log?.call('Init packet CRC does not match, retrying');
        resumeFrom = 0;
      }
    }

    // Executing twice is harmless; not executing it is not.
    try {
      await _request([_opExecute]);
    } on DfuRemoteException catch (e) {
      // Only a version the bootloader will not take is worth skipping over;
      // anything else, such as a bad signature, fails the update.
      if (e.kind == DfuErrors.remoteSecureExtended &&
          _versionRejections.contains(e.status)) {
        throw DfuInitPacketRejectedException(e.kind, e.status, e.message);
      }
      rethrow;
    }
  }

  /// Sends [firmware] in data objects and executes each; the last execute
  /// makes the bootloader validate and activate the image.
  ///
  /// [onProgress] receives the number of bytes sent so far.
  Future<void> sendFirmware(
    Uint8List firmware, {
    required void Function(int bytesSent) onProgress,
    void Function()? onValidating,
  }) async {
    // Also when 0: a resumed init packet skips the request that turns
    // receipts off, and the bootloader may keep an earlier attempt's value.
    await _setReceipts(packetsBeforeReceipt);

    final (:maxSize, :offset, :crc) = await _select(_objectData);
    log?.call('Data object info: max size $maxSize, offset $offset');
    if (maxSize == 0) {
      throw const DfuException(
        DfuErrors.invalidResponse,
        'The bootloader reported a data object size of 0',
      );
    }

    // CRC of the bytes before the current object, which are executed.
    var objectStart = 0;
    var objectStartCrc = 0;
    var resumeAt = -1;

    if (offset > 0 && offset <= firmware.length) {
      var executed = offset ~/ maxSize * maxSize;
      // A whole object may have been sent without being executed.
      if (executed == offset) executed -= maxSize;
      if (crc32(firmware, end: offset) == crc) {
        log?.call('$offset bytes were sent before, resuming');
        onProgress(offset);
        if (offset == firmware.length) {
          onValidating?.call();
          await _execute(last: true, tolerateNotPermitted: true);
          return;
        }
        if (offset - executed == maxSize) {
          // The object is complete; SDK 15 to 17 refuse to execute it again
          // if it was.
          await _execute(last: false, tolerateNotPermitted: true);
          objectStart = offset;
        } else {
          objectStart = executed;
          resumeAt = offset;
        }
      } else {
        log?.call('$offset bytes were sent before, but the CRC differs');
        objectStart = executed;
      }
      objectStartCrc = crc32(firmware, end: objectStart);
    }

    while (objectStart < firmware.length) {
      final objectEnd = min(objectStart + maxSize, firmware.length);
      var attempt = 1;
      while (true) {
        var from = resumeAt;
        resumeAt = -1;
        if (from < 0) {
          await _request([
            _opCreate,
            _objectData,
            ..._uint32(objectEnd - objectStart),
          ]);
          if (objectDelay > Duration.zero) {
            await Future<void>.delayed(objectDelay);
          } else if (objectStart == 0) {
            await Future<void>.delayed(_firstObjectDelay);
          }
          from = objectStart;
        }

        await _writePackets(
          firmware,
          from,
          objectEnd,
          receipts: packetsBeforeReceipt,
          onSent: onProgress,
        );

        final checksum = await _checksum();
        final expected = crc32(
          firmware,
          crc: objectStartCrc,
          start: objectStart,
          end: min(checksum.offset, objectEnd),
        );

        if (checksum.offset == objectEnd && checksum.crc == expected) break;

        if (attempt == _maxAttempts) {
          throw DfuException(
            DfuErrors.crcError,
            'CRC of the object at $objectStart does not match',
          );
        }
        attempt++;

        if (checksum.offset < objectEnd &&
            checksum.offset > objectStart &&
            checksum.crc == expected) {
          // Bytes were lost but what arrived is intact: continue from there,
          // with a receipt for every packet so it does not happen again.
          log?.call('${objectEnd - checksum.offset} bytes were lost');
          resumeAt = checksum.offset;
          if (packetsBeforeReceipt != 1) {
            packetsBeforeReceipt = 1;
            await _setReceipts(1);
          }
        } else {
          log?.call('CRC of the object at $objectStart does not match');
        }
        onProgress(resumeAt < 0 ? objectStart : resumeAt);
      }

      final last = objectEnd == firmware.length;
      if (last) onValidating?.call();
      await _execute(last: last, tolerateNotPermitted: false);
      objectStartCrc = crc32(
        firmware,
        crc: objectStartCrc,
        start: objectStart,
        end: objectEnd,
      );
      objectStart = objectEnd;
    }
  }

  Future<void> _execute({
    required bool last,
    required bool tolerateNotPermitted,
  }) async {
    try {
      // The bootloader may reset before it answers the last execute.
      await _request(
        [_opExecute],
        timeout: last ? responseTimeout * 2 : responseTimeout,
      );
    } on DfuRemoteException catch (e) {
      if (!tolerateNotPermitted || e.status != _statusOperationNotPermitted) {
        rethrow;
      }
    } on DfuDisconnectedException {
      // A missing answer is only taken as the reset if the link really went.
      if (!last || !await _linkDropped()) rethrow;
    } on DfuException {
      rethrow;
    } on DfuAbortedException {
      rethrow;
    } on Object {
      // Some platforms fail the write instead of reporting the reset.
      if (!last || !await _linkDropped()) rethrow;
    }
  }

  Future<bool> _linkDropped() => connection.disconnected
      .then((_) => true)
      .timeout(const Duration(seconds: 1), onTimeout: () => false);

  Future<void> _setReceipts(int packets) async {
    await _request([_opSetPrn, packets & 0xFF, packets >> 8 & 0xFF]);
  }

  Future<({int maxSize, int offset, int crc})> _select(int type) async {
    final r = await _request([_opSelect, type]);
    if (r.length < 12) throw _invalid(_opSelect);
    final data = ByteData.sublistView(r);
    return (
      maxSize: data.getUint32(0, Endian.little),
      offset: data.getUint32(4, Endian.little),
      crc: data.getUint32(8, Endian.little),
    );
  }

  Future<({int offset, int crc})> _checksum() async {
    // A receipt nobody waited for looks the same as the answer.
    _responses.clear();
    final r = await _request([_opChecksum]);
    return _parseChecksum(r);
  }

  ({int offset, int crc}) _parseChecksum(Uint8List r) {
    if (r.length < 8) throw _invalid(_opChecksum);
    final data = ByteData.sublistView(r);
    return (
      offset: data.getUint32(0, Endian.little),
      crc: data.getUint32(4, Endian.little),
    );
  }

  Future<void> _writePackets(
    Uint8List data,
    int from,
    int to, {
    required int receipts,
    void Function(int sent)? onSent,
  }) async {
    var sinceReceipt = 0;
    for (var start = from; start < to; start += _chunkSize) {
      if (isAborted()) throw const DfuAbortedException();
      final end = min(start + _chunkSize, to);
      await connection.write(
        _packet,
        Uint8List.sublistView(data, start, end),
        withoutResponse: true,
      );
      onSent?.call(end);
      if (receipts > 0 && ++sinceReceipt == receipts) {
        sinceReceipt = 0;
        // Once bytes went missing the rest of the object is wasted; the
        // checksum that follows tells where to continue.
        if (!await _receiptConfirms(end)) return;
      }
    }
  }

  Future<bool> _receiptConfirms(int offset) async {
    try {
      final receipt = _parseChecksum(
        await _response(_opChecksum, _receiptTimeout),
      );
      return receipt.offset == offset;
    } on TimeoutException {
      log?.call('Packet receipt notification not received');
      // Let a late receipt arrive, so it is not taken for the checksum.
      await Future<void>.delayed(_receiptTimeout);
      return false;
    }
  }

  /// Writes [request] to the Control Point and returns the response payload.
  Future<Uint8List> _request(
    List<int> request, {
    Duration? timeout,
  }) async {
    if (isAborted()) throw const DfuAbortedException();
    await connection.write(
      _controlPoint,
      Uint8List.fromList(request),
      withoutResponse: false,
    );
    try {
      return await _response(request[0], timeout ?? responseTimeout);
    } on TimeoutException {
      throw DfuDisconnectedException(
        'No response to opcode 0x${request[0].toRadixString(16)}',
      );
    }
  }

  Future<Uint8List> _response(int opCode, Duration timeout) async {
    while (true) {
      final r = await _responses.next(timeout);
      if (r.length < 3 || r[0] != _opResponse) throw _invalid(opCode);
      // Receipts are checksum responses nobody asked for; skip any that
      // arrive while another request is pending.
      if (r[1] != opCode) {
        if (r[1] == _opChecksum) continue;
        throw _invalid(opCode);
      }
      final status = r[2];
      if (status == _statusSuccess) return Uint8List.sublistView(r, 3);
      if (status == _statusExtendedError && r.length > 3) {
        throw DfuRemoteException(
          DfuErrors.remoteSecureExtended,
          r[3],
          _extendedErrors[r[3]] ?? 'Extended error 0x${r[3].toRadixString(16)}',
        );
      }
      throw DfuRemoteException(
        DfuErrors.remoteSecure,
        status,
        _remoteErrors[status] ?? 'Unknown error 0x${status.toRadixString(16)}',
      );
    }
  }

  DfuException _invalid(int opCode) => DfuException(
        DfuErrors.invalidResponse,
        'Invalid response to opcode 0x${opCode.toRadixString(16)}',
      );

  static List<int> _uint32(int value) =>
      [value & 0xFF, value >> 8 & 0xFF, value >> 16 & 0xFF, value >> 24 & 0xFF];
}
