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
  final Map<String, int> _attempts = {};

  /// How long to wait after connecting for the MTU to grow beyond 23 bytes.
  /// Windows negotiates it on its own, shortly after the link comes up.
  final Duration mtuSettleTime;

  // flutter_ble_central reports these instead of failing the scan.
  static const Set<CentralBluetoothState> _notScanning = {
    CentralBluetoothState.turnedOff,
    CentralBluetoothState.unsupported,
    CentralBluetoothState.denied,
    CentralBluetoothState.permanentlyDenied,
    CentralBluetoothState.restricted,
  };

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
    final elapsed = Stopwatch()..start();

    // A link that dropped stays registered until it is disconnected, and a
    // connect to a registered address is refused.
    await _disconnectQuietly(id);

    // Listening from the start keeps the connection state events flowing,
    // which Windows drops while nobody listens, and a drop during discovery
    // is not missed.
    final states = _LinkStates(_central, id);
    final attempt = _attempts[id] = (_attempts[id] ?? 0) + 1;
    var abandoned = false;
    try {
      final connecting = _central.connect(address: id);
      // Windows keeps restoring a link until it is disconnected, so one that
      // comes up after the deadline is dropped, unless a newer connect owns it.
      unawaited(
        connecting.then(
          (_) async {
            if (abandoned && _attempts[id] == attempt) {
              await _disconnectQuietly(id);
            }
          },
          onError: (Object _) {},
        ),
      );
      final link = () async {
        await connecting;
        await states.connected;
      }();
      unawaited(link.then((_) {}, onError: (_) {}));
      await link.timeout(timeout);
      final services = await _central
          .discoverServices(id)
          .timeout(timeout - elapsed.elapsed);
      final connection = _FlutterBleCentralConnection(
        _central,
        address,
        id,
        states,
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
      abandoned = true;
      await states.cancel();
      await _disconnectQuietly(id);
      rethrow;
    }
  }

  Future<void> _disconnectQuietly(String id) async {
    try {
      await _central.disconnect(id);
    } on Object {
      // Not connected; on Linux the device may also be gone from BlueZ.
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
          final state = await _central.start(serviceUuids: serviceUuids);
          if (_notScanning.contains(state)) {
            controller.addError(StateError('Cannot scan: ${state.name}'));
          }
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

/// The connection state events of one device, from before it connects.
class _LinkStates {
  _LinkStates(FlutterBleCentral central, this._id) {
    _subscription = central.onConnectionStateChanged.listen(_onState);
  }

  final String _id;
  late final StreamSubscription<ConnectionStateChange> _subscription;
  final Completer<void> _connected = Completer();
  void Function()? _onLost;
  bool _lost = false;

  /// Completes when the link comes up.
  Future<void> get connected => _connected.future;

  void _onState(ConnectionStateChange e) {
    if (e.address != _id) return;
    if (e.state == GattConnectionState.connected) {
      if (!_connected.isCompleted) _connected.complete();
    } else if (e.state == GattConnectionState.disconnected &&
        _connected.isCompleted) {
      _lost = true;
      _onLost?.call();
    }
  }

  /// Calls [onLost] once the link drops, at once if it already did.
  void listen(void Function() onLost) {
    _onLost = onLost;
    if (_lost) onLost();
  }

  Future<void> cancel() => _subscription.cancel();
}

class _FlutterBleCentralConnection extends DfuConnection {
  _FlutterBleCentralConnection(
    this._central,
    this.address,
    this._id,
    this._states,
    this.services,
  ) {
    _states.listen(_lost);
  }

  final FlutterBleCentral _central;
  final String _id;
  final _LinkStates _states;
  final Completer<void> _disconnected = Completer();

  @override
  final String address;

  @override
  final Map<String, Set<String>> services;

  @override
  Future<void> get disconnected => _disconnected.future;

  void _lost() {
    if (_disconnected.isCompleted) return;
    _disconnected.complete();
    unawaited(_states.cancel());
    // Windows keeps trying to restore the link until it is disconnected.
    unawaited(
      _central.disconnect(_id).then((_) {}, onError: (Object _) {}),
    );
  }

  Future<void> _settleMtu(Duration settleTime) async {
    final deadline = DateTime.now().add(settleTime);
    try {
      while (!_disconnected.isCompleted &&
          await mtu.timeout(deadline.difference(DateTime.now())) <= 23 &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    } on TimeoutException {
      // Writes use whatever MTU the link ends up with.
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
    } on Object {
      // Optional, and not available on every platform or Windows version.
    }
  }

  @override
  Future<void> disconnect() async {
    if (!_disconnected.isCompleted) {
      _disconnected.complete();
      await _states.cancel();
    }
    try {
      await _central.disconnect(_id);
    } on Object {
      // Already gone.
    }
  }
}
