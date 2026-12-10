import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:nordic_dfu/src/dart/dfu_exception.dart';
import 'package:nordic_dfu/src/dart/dfu_package.dart';
import 'package:nordic_dfu/src/dart/dfu_process.dart';
import 'package:nordic_dfu/src/dart/dfu_transport.dart';
import 'package:nordic_dfu/src/nordic_dfu_platform.dart';
import 'package:nordic_dfu/src/parameters/android_parameters.dart';
import 'package:nordic_dfu/src/parameters/dart_parameters.dart';
import 'package:nordic_dfu/src/parameters/darwin_parameters.dart';

/// Reads a firmware file that is not a Flutter asset.
typedef DfuFileReader = Future<Uint8List> Function(String path);

/// Implementation that runs DFU in Dart over a [DfuTransport], for platforms
/// without a native DFU library.
///
/// `startDfu` and the events behave as on Android: the future completes with
/// the address once the update succeeds, and fails with a
/// [PlatformException] whose code is the error number, or `DFU_ABORTED`.
class DartNordicDfu extends NordicDfuPlatform {
  /// Creates a [DartNordicDfu] that talks to devices over [transport] and
  /// reads firmware files with [readFile].
  DartNordicDfu({
    required this.transport,
    required this.readFile,
    this.log,
    @visibleForTesting this.retryDelay = const Duration(seconds: 1),
  });

  /// The Bluetooth LE transport.
  final DfuTransport transport;

  /// Reads firmware files given by path.
  final DfuFileReader readFile;

  /// Receives log messages of every update.
  final void Function(String address, String message)? log;

  /// Pause before reconnecting after a disconnection.
  final Duration retryDelay;

  final StreamController<DfuPlatformEvent> _events =
      StreamController.broadcast(sync: true);
  final Map<String, DfuProcess> _processes = {};
  // Addresses whose firmware file is being read, and whether that update
  // was aborted meanwhile.
  final Map<String, bool> _loading = {};

  @override
  Stream<DfuPlatformEvent> get events => _events.stream;

  @override
  Future<String?> startDfu({
    required String address,
    required String filePath,
    required String? name,
    required bool fileInAsset,
    required bool forceDfu,
    required int? numberOfPackets,
    required bool enableUnsafeExperimentalButtonlessServiceInSecureDfu,
    required AndroidParameters androidParameters,
    required DarwinParameters darwinParameters,
    required DartParameters dartParameters,
  }) async {
    _checkNotRunning(address);
    final Uint8List bytes;
    _loading[address] = false;
    final bool aborted;
    try {
      bytes = fileInAsset
          ? (await rootBundle.load(filePath)).buffer.asUint8List()
          : await readFile(filePath);
    } on Object catch (e) {
      throw PlatformException(
        code: 'FILE_NOT_FOUND',
        message: 'Firmware file not found',
        details: '$filePath: $e',
      );
    } finally {
      aborted = _loading.remove(address)!;
    }
    if (aborted) {
      _emit(address, 'onDfuAborted');
      throw _abortedError(address);
    }

    // Not `return await`: older and newer lint sets disagree on it.
    final result = await startDfuWithData(
      address: address,
      data: bytes,
      forceDfu: forceDfu,
      numberOfPackets: numberOfPackets,
      enableUnsafeExperimentalButtonlessServiceInSecureDfu:
          enableUnsafeExperimentalButtonlessServiceInSecureDfu,
      dartParameters: dartParameters,
    );
    return result;
  }

  /// Starts DFU of the device at [address] with the DFU zip in [data].
  Future<String?> startDfuWithData({
    required String address,
    required Uint8List data,
    bool forceDfu = false,
    int? numberOfPackets,
    bool enableUnsafeExperimentalButtonlessServiceInSecureDfu = false,
    DartParameters dartParameters = const DartParameters(),
  }) async {
    _checkNotRunning(address);
    void emit(String name, [Map<String, Object?>? values]) =>
        _emit(address, name, values);

    try {
      final package = DfuPackage.fromZip(data);
      final process = _processes[address] = DfuProcess(
        transport: transport,
        address: address,
        package: package,
        parameters: dartParameters,
        numberOfPackets: numberOfPackets,
        allowExperimentalButtonless:
            enableUnsafeExperimentalButtonlessServiceInSecureDfu,
        forceDfu: forceDfu,
        emit: emit,
        log: log == null ? null : (message) => log!(address, message),
        retryDelay: retryDelay,
      );
      await process.run();
      emit('onDfuCompleted');
      return address;
    } on DfuAbortedException {
      emit('onDfuAborted');
      throw _abortedError(address);
    } on DfuException catch (e) {
      emit('onDeviceDisconnected');
      emit('onError', {
        'error': e.error,
        'errorType': e.type.value,
        'message': e.message,
      });
      throw PlatformException(
        code: '${e.error}',
        message: 'DFU FAILED: ${e.message}',
        details: 'Address: $address, Error Type: ${e.type.value}',
      );
    } finally {
      _processes.remove(address);
    }
  }

  @override
  Future<String?> abortDfu({String? address}) async {
    if (address == null) {
      for (final process in _processes.values) {
        process.abort();
      }
      _loading.updateAll((_, __) => true);
    } else {
      _processes[address]?.abort();
      if (_loading.containsKey(address)) _loading[address] = true;
    }
    return null;
  }

  void _checkNotRunning(String address) {
    if (_processes.containsKey(address) || _loading.containsKey(address)) {
      throw PlatformException(
        code: 'DFU_IN_PROGRESS',
        message: 'A DFU process is already running for $address',
      );
    }
  }

  void _emit(String address, String name, [Map<String, Object?>? values]) {
    final event = (
      name: name,
      address: address,
      values: values == null ? null : {...values, 'deviceAddress': address},
    );
    _events.add(event);
  }

  PlatformException _abortedError(String address) => PlatformException(
        code: 'DFU_ABORTED',
        message: 'DFU ABORTED by user',
        details: 'device address: $address',
      );
}
