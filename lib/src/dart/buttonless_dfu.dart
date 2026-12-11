import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:nordic_dfu/src/dart/dfu_exception.dart';
import 'package:nordic_dfu/src/dart/dfu_responses.dart';
import 'package:nordic_dfu/src/dart/dfu_transport.dart';
import 'package:nordic_dfu/src/dart/dfu_uuids.dart';

const _opEnterBootloader = 0x01;
const _opSetName = 0x02;
const _opResponse = 0x20;
const _statusSuccess = 0x01;
const _statusOpCodeNotSupported = 0x02;
const _statusInvalidName = 0x05;
const _maxNameLength = 20;

const _buttonlessErrors = {
  0x02: 'Opcode not supported',
  0x04: 'Operation failed',
  0x05: 'Invalid advertisement name',
  0x06: 'Busy',
  0x07: 'Not bonded',
};

/// The buttonless DFU service variants.
enum ButtonlessDfuKind {
  /// SDK 13 and later, without bond sharing: the bootloader advertises at
  /// address + 1.
  withoutBonds(DfuUuids.secureService, DfuUuids.buttonlessWithoutBonds),

  /// SDK 14 and later, with bond sharing: the bootloader keeps the address.
  withBonds(DfuUuids.secureService, DfuUuids.buttonlessWithBonds),

  /// Experimental, from SDK 12: the bootloader advertises at address + 1.
  experimental(
    DfuUuids.experimentalButtonless,
    DfuUuids.experimentalButtonless,
  );

  const ButtonlessDfuKind(this.service, this.characteristic);

  /// The service UUID.
  final String service;

  /// The characteristic UUID.
  final String characteristic;

  /// Whether the bootloader advertises at a new address.
  bool get newAddressExpected => this != withBonds;

  /// The variant [connection] offers, if any. The experimental one is only
  /// considered when [allowExperimental] is set.
  static ButtonlessDfuKind? of(
    DfuConnection connection, {
    required bool allowExperimental,
  }) {
    for (final kind in values) {
      if (kind == experimental && !allowExperimental) continue;
      final characteristic = (
        service: kind.service,
        characteristic: kind.characteristic,
      );
      if (connection.has(characteristic)) {
        return kind;
      }
    }
    return null;
  }
}

/// Switches an application with the buttonless DFU service to its
/// bootloader, then waits for the device to drop the link.
///
/// Returns whether the bootloader accepted [name] to advertise with.
Future<bool> enterBootloader(
  DfuConnection connection,
  ButtonlessDfuKind kind, {
  String? name,
  void Function(String message)? log,
}) async {
  final characteristic = (
    service: kind.service,
    characteristic: kind.characteristic,
  );
  final responses = DfuResponses(
    await connection.subscribe(characteristic),
    connection,
  );

  Future<int?> request(List<int> payload) async {
    await connection.write(
      characteristic,
      Uint8List.fromList(payload),
      withoutResponse: false,
    );
    final r = await responses.next(const Duration(seconds: 5));
    if (r.length < 3 || r[0] != _opResponse || r[1] != payload[0]) {
      throw const DfuException(
        DfuErrors.invalidResponse,
        'Invalid response from the buttonless DFU service',
      );
    }
    return r[2];
  }

  DfuRemoteException remoteError(int status) => DfuRemoteException(
        DfuErrors.remoteSecureButtonless,
        status,
        _buttonlessErrors[status] ??
            'Unknown error 0x${status.toRadixString(16)}',
      );

  var nameSet = false;
  try {
    // Only the variant without bond sharing can rename the bootloader.
    final bytes = name == null ? null : utf8.encode(name);
    if (bytes != null && bytes.length > _maxNameLength) {
      log?.call('The bootloader name "$name" is longer than '
          '$_maxNameLength bytes, so it is not set');
    } else if (bytes != null && kind == ButtonlessDfuKind.withoutBonds) {
      final status = await request([_opSetName, bytes.length, ...bytes]);
      if (status == _statusSuccess) {
        nameSet = true;
        log?.call('Bootloader will advertise as $name');
      } else if (status == _statusOpCodeNotSupported ||
          status == _statusInvalidName) {
        log?.call('The bootloader name was not set: '
            '${_buttonlessErrors[status]}');
      } else {
        throw remoteError(status!);
      }
    }

    log?.call('Jumping to the bootloader');
    try {
      final status = await request([_opEnterBootloader]);
      if (status != _statusSuccess) throw remoteError(status!);
    } on DfuDisconnectedException {
      // The device may reset before it answers.
    } on TimeoutException {
      // As above, when the transport reports the drop late.
    } on DfuRemoteException {
      rethrow;
    } on DfuException {
      rethrow;
    } on Object {
      // The write itself may fail as the device resets.
    }
  } finally {
    await responses.close();
  }

  await connection.disconnected
      .timeout(const Duration(seconds: 5), onTimeout: connection.disconnect);
  return nameSet;
}
