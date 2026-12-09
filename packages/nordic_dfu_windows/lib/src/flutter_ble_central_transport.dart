import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_ble_central/flutter_ble_central.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';

/// A [DfuTransport] over `flutter_ble_central`.
///
/// `flutter_ble_central` identifies Windows devices by their 48-bit address
/// as a decimal string, which is what its scan results carry. Addresses in
/// the `AA:BB:CC:DD:EE:FF` form are accepted too.
///
/// The transport starts and stops scans, so an app should not scan with
/// `flutter_ble_central` itself while an update looks for the bootloader.
class FlutterBleCentralTransport extends DfuTransport {
  /// Creates a transport over [central], the shared instance by default.
  FlutterBleCentralTransport({
    FlutterBleCentral? central,
    this.mtuSettleTime = const Duration(milliseconds: 500),
  }) : _central = central ?? FlutterBleCentral();

  final FlutterBleCentral _central;

  /// How long to wait after connecting for the MTU to grow beyond 23 bytes.
  /// Windows negotiates it on its own, shortly after the link comes up.
  final Duration mtuSettleTime;

  static final _mac = RegExp(r'^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$');

  @override
  String normalizeAddress(String address) {
    if (!_mac.hasMatch(address)) return address;
    return int.parse(address.replaceAll(RegExp('[:-]'), ''), radix: 16)
        .toString();
  }

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    final id = normalizeAddress(address);

    // A link that dropped stays registered until it is disconnected, and a
    // connect to a registered address is refused.
    await _disconnectQuietly(id);

    final connected = _central.onConnectionStateChanged
        .firstWhere(
          (e) => e.address == id && e.state == GattConnectionState.connected,
        )
        .timeout(timeout);
    try {
      await _central.connect(address: id);
      await connected;
      final services = await _central.discoverServices(id);
      final connection = _FlutterBleCentralConnection(
        _central,
        address,
        id,
        {
          for (final service in services)
            DfuUuids.normalize(service.uuid): {
              for (final characteristic
                  in service.characteristics ?? const <GattCharacteristic>[])
                DfuUuids.normalize(characteristic.uuid),
            },
        },
      );
      await connection._settleMtu(mtuSettleTime);
      return connection;
    } on Object {
      unawaited(connected.then((_) {}, onError: (_) {}));
      await _disconnectQuietly(id);
      rethrow;
    }
  }

  Future<void> _disconnectQuietly(String id) async {
    try {
      await _central.disconnect(id);
    } on PlatformException {
      // Not connected.
    }
  }

  @override
  Stream<DfuScanResult> scan({required List<String> serviceUuids}) {
    StreamSubscription<ScanResult>? subscription;
    late final StreamController<DfuScanResult> controller;
    controller = StreamController<DfuScanResult>(
      onListen: () async {
        subscription = _central.onScanResult.listen(
          (result) {
            final address = result.device?.address;
            if (address == null || address.isEmpty) return;
            controller.add(
              DfuScanResult(
                address: address,
                name: result.scanRecord?.deviceName,
              ),
            );
          },
          onError: controller.addError,
        );
        try {
          await _central.start(serviceUuids: serviceUuids);
        } on Object catch (e) {
          controller.addError(e);
        }
      },
      onCancel: () async {
        await subscription?.cancel();
        await _central.stop();
      },
    );
    return controller.stream;
  }
}

class _FlutterBleCentralConnection extends DfuConnection {
  _FlutterBleCentralConnection(
    this._central,
    this.address,
    this._id,
    this.services,
  ) {
    _stateSubscription = _central.onConnectionStateChanged.listen((e) {
      if (e.address == _id && e.state == GattConnectionState.disconnected) {
        _lost();
      }
    });
  }

  final FlutterBleCentral _central;
  final String _id;
  final Completer<void> _disconnected = Completer();
  late final StreamSubscription<ConnectionStateChange> _stateSubscription;

  @override
  final String address;

  @override
  final Map<String, Set<String>> services;

  @override
  Future<void> get disconnected => _disconnected.future;

  void _lost() {
    if (_disconnected.isCompleted) return;
    _disconnected.complete();
    unawaited(_stateSubscription.cancel());
    // Windows keeps trying to restore the link until it is disconnected.
    unawaited(
      _central.disconnect(_id).then((_) {}, onError: (Object _) {}),
    );
  }

  Future<void> _settleMtu(Duration settleTime) async {
    final deadline = DateTime.now().add(settleTime);
    while (await mtu <= 23 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  @override
  Future<int> get mtu => _central.requestMtu(address: _id, mtu: 517);

  @override
  Future<Uint8List> read(DfuCharacteristic characteristic) =>
      _central.readCharacteristic(
        address: _id,
        serviceUuid: characteristic.service,
        characteristicUuid: characteristic.characteristic,
      );

  @override
  Future<void> write(
    DfuCharacteristic characteristic,
    Uint8List value, {
    required bool withoutResponse,
  }) =>
      _central.writeCharacteristic(
        address: _id,
        serviceUuid: characteristic.service,
        characteristicUuid: characteristic.characteristic,
        value: value,
        withoutResponse: withoutResponse,
      );

  @override
  Future<Stream<Uint8List>> subscribe(
    DfuCharacteristic characteristic,
  ) async {
    final values = _central.onCharacteristicValueChanged
        .where(
          (e) =>
              e.address == _id &&
              DfuUuids.normalize(e.characteristicUuid) ==
                  characteristic.characteristic,
        )
        .map((e) => e.value);
    await _central.setCharacteristicNotification(
      address: _id,
      serviceUuid: characteristic.service,
      characteristicUuid: characteristic.characteristic,
      enable: true,
    );
    return values;
  }

  @override
  Future<void> requestHighConnectionPriority() async {
    try {
      await _central.requestConnectionPriority(
        address: _id,
        priority: ConnectionPriority.high,
      );
    } on PlatformException {
      // Not available on every Windows version.
    }
  }

  @override
  Future<void> disconnect() async {
    if (!_disconnected.isCompleted) {
      _disconnected.complete();
      await _stateSubscription.cancel();
    }
    try {
      await _central.disconnect(_id);
    } on PlatformException {
      // Already gone.
    }
  }
}
