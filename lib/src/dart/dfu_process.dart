import 'dart:async';
import 'dart:math';

import 'package:nordic_dfu/src/dart/buttonless_dfu.dart';
import 'package:nordic_dfu/src/dart/dfu_exception.dart';
import 'package:nordic_dfu/src/dart/dfu_package.dart';
import 'package:nordic_dfu/src/dart/dfu_transport.dart';
import 'package:nordic_dfu/src/dart/dfu_uuids.dart';
import 'package:nordic_dfu/src/dart/legacy_dfu.dart';
import 'package:nordic_dfu/src/dart/secure_dfu.dart';
import 'package:nordic_dfu/src/parameters/dart_parameters.dart';

/// Receives the events of a [DfuProcess], named as `DfuEventHandler`'s
/// callbacks.
typedef DfuEventSink = void Function(
  String name, [
  Map<String, Object?> values,
]);

/// Updates one device: connects, switches it to the bootloader when needed,
/// sends every image of the package and retries after disconnections.
class DfuProcess {
  /// Creates a [DfuProcess] for the device at [address].
  DfuProcess({
    required this.transport,
    required this.address,
    required this.package,
    required this.emit,
    this.parameters = const DartParameters(),
    int? numberOfPackets,
    this.allowExperimentalButtonless = false,
    this.forceDfu = false,
    this.log,
    this.retryDelay = const Duration(seconds: 1),
    Random? random,
  })  : _packetsBeforeReceipt =
            numberOfPackets ?? parameters.packetReceiptNotificationParameter,
        _random = random ?? Random(),
        _target = address;

  /// The transport to the device.
  final DfuTransport transport;

  /// The address the update was started for; events carry this address.
  final String address;

  /// What to send.
  final DfuPackage package;

  /// Receives the progress events.
  final DfuEventSink emit;

  /// Tuning.
  final DartParameters parameters;

  /// Whether to use the experimental buttonless service of SDK 12.
  final bool allowExperimentalButtonless;

  /// Whether a Legacy DFU device without a DFU Version is taken for its
  /// bootloader even when it serves other services too.
  final bool forceDfu;

  /// Receives log messages.
  final void Function(String message)? log;

  /// Pause before reconnecting after a disconnection.
  final Duration retryDelay;

  final int _packetsBeforeReceipt;
  final Random _random;

  String _target;
  int _image = 0;
  int _skipped = 0;
  bool _started = false;
  bool _aborted = false;
  bool _legacyJumped = false;
  final Completer<void> _abortRequested = Completer();
  DfuConnection? _connection;
  Completer<DfuScanResult?>? _scan;

  // Progress of the current image.
  int _partSize = 1;
  int _percent = -1;
  int _bytesAtStart = 0;
  DateTime _startTime = DateTime.now();
  int _lastBytes = 0;
  DateTime _lastTime = DateTime.now();

  /// Runs the update; throws [DfuException] when it fails and
  /// [DfuAbortedException] when [abort] was called.
  Future<void> run() async {
    var retries = 0;
    var restarts = 0;
    var restartedImage = _image;
    while (true) {
      try {
        await _runOnce();
        return;
      } on Object catch (e) {
        final error = await _translate(e);
        if (error is DfuAbortedException) throw error;
        await _connection?.disconnect().catchError((_) {});
        // A planned restart is not a lost connection, but is limited too.
        if (error is LegacyDfuRestartException) {
          if (_image != restartedImage) {
            restarts = 0;
            restartedImage = _image;
          }
          if (restarts == 3) {
            throw DfuRemoteException(
              DfuErrors.remoteLegacy,
              legacyStatusInvalidState,
              'The bootloader stayed in an invalid state after resets',
            );
          }
          restarts++;
          log?.call('Restarting the transfer');
          await _pause(retryDelay);
          continue;
        }
        if (error is DfuDisconnectedException &&
            retries < parameters.numberOfRetries) {
          retries++;
          log?.call('Disconnected, retrying ($retries/'
              '${parameters.numberOfRetries})');
          emit('onDeviceDisconnected');
          await _pause(retryDelay);
          continue;
        }
        throw error;
      }
    }
  }

  /// Stops the update; [run] then throws [DfuAbortedException].
  ///
  /// A Secure DFU bootloader that was interrupted stays in DFU mode, and a
  /// new update resumes where this one stopped. A Legacy DFU bootloader is
  /// reset and starts over.
  void abort() {
    _aborted = true;
    if (!_abortRequested.isCompleted) _abortRequested.complete();
    final scan = _scan;
    if (scan != null && !scan.isCompleted) scan.complete(null);
    unawaited(_connection?.disconnect().catchError((_) {}));
  }

  /// Completes with [future], or throws [DfuAbortedException] as soon as
  /// [abort] is called.
  Future<T> _unlessAborted<T>(Future<T> future) {
    if (_aborted) return Future.error(const DfuAbortedException());
    return Future.any([
      future,
      _abortRequested.future.then<T>((_) => throw const DfuAbortedException()),
    ]);
  }

  Future<void> _pause(Duration duration) =>
      _unlessAborted(Future<void>.delayed(duration));

  Future<Exception> _translate(Object e) async {
    if (_aborted) return const DfuAbortedException();
    if (e is DfuException) return e;
    if (e is DfuAbortedException) return e;
    if (e is TimeoutException) return const DfuDisconnectedException();
    // A Bluetooth operation usually fails before the transport reports that
    // the link dropped; such a failure counts as a disconnection.
    final connection = _connection;
    if (connection == null) return _failure(e);
    final dropped = await connection.disconnected.then((_) => true).timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => false,
        );
    if (dropped) return const DfuDisconnectedException();
    return _failure(e);
  }

  DfuException _failure(Object e) => DfuException(
        DfuErrors.deviceDisconnected,
        'Bluetooth operation failed: $e',
        type: DfuErrorType.communication,
      );

  Future<void> _runOnce() async {
    while (true) {
      final connection = await _connect(_target);

      if (SecureDfu.isBootloader(connection)) {
        await _sendImages(connection);
        if (_image == package.images.length) return;
        // The bootloader resets after each image; the next one goes to the
        // bootloader started from the image just sent.
        await _awaitDisconnection(connection);
        _target = await _findBootloader(
          previous: _target,
          name: null,
          newAddressExpected: true,
          mayKeepAddress: true,
        );
        continue;
      }

      final kind = ButtonlessDfuKind.of(
        connection,
        allowExperimental: allowExperimentalButtonless,
      );
      if (kind != null) {
        emit('onEnablingDfuMode');
        final name = parameters.alternativeAdvertisingNameEnabled &&
                kind.newAddressExpected
            ? parameters.alternativeAdvertisingName ??
                'Dfu${_random.nextInt(100000).toString().padLeft(5, '0')}'
            : null;
        final nameSet = await enterBootloader(
          connection,
          kind,
          name: name,
          log: log,
        );
        _target = await _findBootloader(
          previous: _target,
          name: nameSet ? name : null,
          newAddressExpected: kind.newAddressExpected,
        );
        continue;
      }

      if (connection.has(LegacyDfuCharacteristics.controlPoint)) {
        final version = await readLegacyDfuVersion(connection);
        // A bootloader from SDK 6.1 may advertise at an incremented address,
        // and has no version to tell it apart.
        final scan =
            version == 0 || parameters.forceScanningForNewAddressInLegacyDfu;
        var application =
            isLegacyApplication(connection, version, forceDfu: forceDfu);
        if (application && _legacyJumped && version == 0) {
          // A bootloader before SDK 7 that serves more than DFU looks like an
          // application, and takes the switch for the start of an update.
          log?.call('The device did not switch, so it is taken for the '
              'bootloader');
          application = false;
        }
        if (application) {
          if (_legacyJumped) {
            await connection.disconnect();
            throw const DfuException(
              DfuErrors.deviceDisconnected,
              'The device did not switch to its bootloader',
              type: DfuErrorType.communicationState,
            );
          }
          _legacyJumped = true;
          emit('onEnablingDfuMode');
          await enterLegacyBootloader(connection, log: log);
          await _awaitDisconnection(connection);
        } else {
          _legacyJumped = false;
          await _sendLegacyImage(connection, version);
          if (_image == package.images.length) return;
        }
        _target = await _findBootloader(
          previous: _target,
          name: null,
          newAddressExpected: scan,
          // SDK 6 bootloaders may or may not move; without a sighting the
          // address most likely stayed, as Android assumes.
          mayKeepAddress: true,
          service: DfuUuids.legacyService,
        );
        continue;
      }

      await connection.disconnect();
      throw const DfuException(
        DfuErrors.serviceNotFound,
        'The device has no DFU service',
      );
    }
  }

  Future<DfuConnection> _connect(String address) async {
    emit('onDeviceConnecting');
    Object? lastError;
    for (var attempt = 1; attempt <= 3; attempt++) {
      if (_aborted) throw const DfuAbortedException();
      final pending = transport.connect(
        address,
        timeout: parameters.connectionTimeout,
      );
      try {
        final connection = await _unlessAborted(pending);
        _connection = connection;
        if (_aborted) throw const DfuAbortedException();
        emit('onDeviceConnected');
        return connection;
      } on DfuAbortedException {
        // A connection that completes after the abort is not used.
        unawaited(
          pending.then((c) => c.disconnect()).then((_) {}, onError: (_) {}),
        );
        rethrow;
      } on DfuException {
        // The transport's own verdict, such as no device picked; another
        // attempt would only ask again.
        rethrow;
      } on Object catch (e) {
        lastError = e;
        log?.call('Connection attempt $attempt failed: $e');
        if (attempt < 3) await _pause(const Duration(seconds: 1));
      }
    }
    throw DfuException(
      DfuErrors.deviceDisconnected,
      'Unable to connect to $address: $lastError',
      type: DfuErrorType.communicationState,
    );
  }

  Future<void> _sendImages(DfuConnection connection) async {
    if (!_started) {
      _started = true;
      emit('onDfuProcessStarting');
    }

    final dfu = SecureDfu(
      connection,
      packetsBeforeReceipt: _packetsBeforeReceipt,
      objectDelay: parameters.dataObjectPreparationDelay,
      isAborted: () => _aborted,
      log: log,
    );
    await dfu.open();
    try {
      while (true) {
        final image = package.images[_image];
        final init = image.initPacket;
        if (init == null) {
          throw const DfuException(
            DfuErrors.initPacketRequired,
            'Secure DFU requires an init packet',
          );
        }

        try {
          await dfu.sendInitPacket(
            init,
            allowResume: !parameters.disableResume,
          );
        } on DfuInitPacketRejectedException catch (e) {
          // The SoftDevice and bootloader may already be up to date, in which
          // case the bootloader refuses them; the application may still fit.
          final application = package.images
              .indexWhere((i) => i.type == DfuImageType.application);
          if (image.type == DfuImageType.application || application < 0) {
            rethrow;
          }
          log?.call('${image.type.manifestKey} rejected (${e.message}), '
              'sending the application only');
          _skipped += application - _image;
          _image = application;
          continue;
        }

        emit('onDfuProcessStarted');
        _startProgress(image.firmware.length);
        await dfu.sendFirmware(
          image.firmware,
          onProgress: _progress,
          onValidating: () => emit('onFirmwareValidating'),
        );
        _image++;
        break;
      }
    } finally {
      await dfu.close();
    }

    if (_image == package.images.length) {
      emit('onDeviceDisconnecting');
      await _awaitDisconnection(connection);
      emit('onDeviceDisconnected');
    }
  }

  Future<void> _sendLegacyImage(DfuConnection connection, int version) async {
    if (!LegacyDfu.isSupported(connection)) {
      await connection.disconnect();
      throw const DfuException(
        DfuErrors.serviceNotFound,
        'The Legacy DFU service has no Packet characteristic',
      );
    }
    if (!_started) {
      _started = true;
      emit('onDfuProcessStarting');
    }

    final dfu = LegacyDfu(
      connection,
      version: version,
      packetsBeforeReceipt: _packetsBeforeReceipt,
      isAborted: () => _aborted,
      log: log,
    );
    await dfu.open();
    try {
      final image = package.images[_image];
      _startProgress(image.firmware.length);
      await dfu.send(
        image,
        onStarted: () => emit('onDfuProcessStarted'),
        onProgress: _progress,
        onValidating: () => emit('onFirmwareValidating'),
      );
      _image++;
    } finally {
      await dfu.close();
    }

    if (_image == package.images.length) {
      emit('onDeviceDisconnecting');
      emit('onDeviceDisconnected');
    }
  }

  Future<void> _awaitDisconnection(DfuConnection connection) =>
      connection.disconnected.timeout(
        const Duration(seconds: 5),
        onTimeout: connection.disconnect,
      );

  Future<String> _findBootloader({
    required String previous,
    required String? name,
    required bool newAddressExpected,
    bool mayKeepAddress = false,
    String service = DfuUuids.secureService,
  }) async {
    if (parameters.rebootTime > Duration.zero) {
      await _pause(parameters.rebootTime);
    }
    if (_aborted) throw const DfuAbortedException();
    if (!newAddressExpected) return previous;

    final incremented = transport.bootloaderAddress(previous);
    String key(String address) =>
        transport.normalizeAddress(address).toUpperCase();
    // After a buttonless jump the application's address may still show up
    // in the scan, so it only counts when there is nothing else to match.
    final addresses = {
      if (mayKeepAddress || incremented == null) key(previous),
      if (incremented != null) key(incremented),
    };
    log?.call('Scanning for the bootloader');

    final found = await _scanFor(
      service,
      (r) =>
          addresses.contains(key(r.address)) ||
          (name != null && r.name == name),
    );
    if (_aborted) throw const DfuAbortedException();

    if (found != null) {
      log?.call('Bootloader found at ${found.address}');
      return found.address;
    }
    // As on Android: the bootloader may simply not have been seen yet.
    // Between images it most likely kept its address.
    final fallback = mayKeepAddress ? previous : incremented ?? previous;
    log?.call('Bootloader not found, trying $fallback');
    return fallback;
  }

  Future<DfuScanResult?> _scanFor(
    String service,
    bool Function(DfuScanResult) matches,
  ) async {
    final completer = _scan = Completer<DfuScanResult?>();
    final subscription = transport.scan(serviceUuids: [service]).listen(
      (result) {
        if (matches(result) && !completer.isCompleted) {
          completer.complete(result);
        }
      },
      onError: (Object e) {
        log?.call('Scan failed: $e');
        if (!completer.isCompleted) completer.complete(null);
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(null);
      },
    );
    try {
      return await completer.future
          .timeout(parameters.scanTimeout, onTimeout: () => null);
    } finally {
      _scan = null;
      await subscription.cancel();
    }
  }

  void _startProgress(int size) {
    _partSize = max(size, 1);
    _percent = -1;
    _bytesAtStart = -1;
  }

  void _progress(int bytes) {
    final now = DateTime.now();
    if (_bytesAtStart < 0) {
      _bytesAtStart = bytes;
      _startTime = _lastTime = now;
      _lastBytes = bytes;
    }
    final percent = bytes * 100 ~/ _partSize;
    if (percent == _percent) return;
    _percent = percent;

    final elapsed = now.difference(_lastTime).inMicroseconds / 1000;
    final total = now.difference(_startTime).inMicroseconds / 1000;
    // Bytes per millisecond, as the native libraries report it.
    final speed = elapsed > 0 ? (bytes - _lastBytes) / elapsed : 0.0;
    final avgSpeed = total > 0 ? (bytes - _bytesAtStart) / total : 0.0;
    _lastBytes = bytes;
    _lastTime = now;

    emit('onProgressChanged', {
      'percent': percent,
      'speed': speed,
      'avgSpeed': avgSpeed,
      'currentPart': _image - _skipped + 1,
      'partsTotal': package.images.length - _skipped,
    });
  }
}
