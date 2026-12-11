import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ble_central/flutter_ble_central.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';

/// The services a DFU target may expose.
const List<String> dfuServices = [
  DfuUuids.secureService,
  DfuUuids.legacyService,
  DfuUuids.experimentalButtonless,
];

/// Asks the user to pick the device that came up in DFU mode, by calling
/// `requestDevice` with [services], or with [name] as the name prefix when
/// the bootloader was given one. Returns the picked device's address, or
/// null when the user closed the picker.
typedef BootloaderPicker = Future<String?> Function(
  List<String> services,
  String? name,
);

/// How a platform names devices in `flutter_ble_central`.
enum DeviceAddressFormat {
  /// The 48-bit address as a decimal number, as on Windows.
  decimal,

  /// `AA:BB:CC:DD:EE:FF`, as on Linux.
  colonHex,

  /// An id the browser makes up for each device it lets the page use.
  browserId,
}

/// A [DfuTransport] over `flutter_ble_central`.
///
/// Addresses are what `flutter_ble_central` reports. On Windows and Linux an
/// address in the other form is accepted too.
///
/// The transport starts and stops scans, so an app should not scan with
/// `flutter_ble_central` itself while an update looks for the bootloader.
///
/// On the web pages cannot scan. Pick the device with [requestDevice] first.
/// When the bootloader comes up at a new address the user has to pick it
/// too, which [pickBootloader] arranges.
class FlutterBleCentralTransport extends DfuTransport {
  /// Creates a transport over [central], the shared instance by default.
  FlutterBleCentralTransport({
    FlutterBleCentral? central,
    DeviceAddressFormat? addressFormat,
    this.mtuSettleTime = const Duration(milliseconds: 500),
    this.pickBootloader,
  })  : _central = central ?? FlutterBleCentral(),
        addressFormat = addressFormat ?? _defaultFormat();

  final FlutterBleCentral _central;
  final Map<String, int> _attempts = {};

  /// How this platform names devices.
  final DeviceAddressFormat addressFormat;

  /// How long to wait after connecting for the MTU to grow beyond 23 bytes.
  /// Windows negotiates it on its own, shortly after the link comes up.
  final Duration mtuSettleTime;

  /// On the web, asks the user to pick the bootloader when it came up at a
  /// new address. Without it such an update fails.
  BootloaderPicker? pickBootloader;

  /// Picked bootloaders, by the key [bootloaderAddress] made for them.
  final Map<String, String> _bootloaders = {};

  /// The names bootloaders advertise, by the same key.
  final Map<String, String?> _bootloaderNames = {};

  // One scan serves every update running over this transport.
  final List<StreamController<DfuScanResult>> _scanListeners = [];
  StreamSubscription<ScanResult>? _scanSubscription;
  Object? _scanFailure;
  Future<void> _scanChange = Future.value();

  static DeviceAddressFormat _defaultFormat() {
    if (kIsWeb) return DeviceAddressFormat.browserId;
    return defaultTargetPlatform == TargetPlatform.windows
        ? DeviceAddressFormat.decimal
        : DeviceAddressFormat.colonHex;
  }

  // flutter_ble_central reports these instead of failing the scan.
  static const Set<CentralBluetoothState> _notScanning = {
    CentralBluetoothState.turnedOff,
    CentralBluetoothState.unsupported,
    CentralBluetoothState.denied,
    CentralBluetoothState.permanentlyDenied,
    CentralBluetoothState.restricted,
  };

  static final _mac = RegExp(r'^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$');
  static const _bootloaderPrefix = 'bootloader:';

  /// Shows the browser's device picker for a device to update, with the DFU
  /// services allowed, and returns its address, or null when the picker was
  /// closed. Web only; needs a user gesture.
  ///
  /// The picker lists devices advertising one of [services], or whose name
  /// starts with [namePrefix], or every device when both are left out.
  Future<String?> requestDevice({
    List<String> services = const [],
    String? namePrefix,
  }) async {
    final device = await _central.requestDevice(
      services: services,
      namePrefix: namePrefix,
      acceptAllDevices: services.isEmpty && namePrefix == null,
      optionalServices: dfuServices,
    );
    return device?.address;
  }

  @override
  String normalizeAddress(String address) {
    switch (addressFormat) {
      case DeviceAddressFormat.decimal:
        if (!_mac.hasMatch(address)) return address;
        return int.parse(address.replaceAll(RegExp('[:-]'), ''), radix: 16)
            .toString();
      case DeviceAddressFormat.colonHex:
        final value = int.tryParse(address);
        if (value == null || _mac.hasMatch(address)) {
          return address.toUpperCase().replaceAll('-', ':');
        }
        final hex = value.toRadixString(16).padLeft(12, '0').toUpperCase();
        return [
          for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2),
        ].join(':');
      case DeviceAddressFormat.browserId:
        return address;
    }
  }

  @override
  String? bootloaderAddress(String address, {String? name}) {
    if (addressFormat != DeviceAddressFormat.browserId) {
      return super.bootloaderAddress(normalizeAddress(address));
    }
    // The browser cannot know the bootloader's id until the user picks it.
    final key = '$_bootloaderPrefix$address';
    _bootloaderNames[key] = name;
    return key;
  }

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    final id = await _resolve(address);
    final elapsed = Stopwatch()..start();

    // A link that dropped stays registered until it is disconnected, and a
    // connect to a registered address is refused.
    await _disconnectQuietly(id);
    // BlueZ keeps the services of a device it saw before, but a bootloader
    // at the application's address has others. Unless it is bonded, it is
    // removed so they are read again.
    if (addressFormat == DeviceAddressFormat.colonHex &&
        _attempts.containsKey(id)) {
      await _forgetUnbonded(id);
    }

    // Listening from the start keeps the connection state events flowing,
    // which Windows drops while nobody listens, and a drop during discovery
    // is not missed.
    final states = _LinkStates(_central, id);
    final attempt = _attempts[id] = (_attempts[id] ?? 0) + 1;
    var abandoned = false;
    try {
      final connecting = _central.connect(
        address: id,
        timeout: max(1, (timeout.inMilliseconds / 1000).ceil()),
      );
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
      // The browser never reports an MTU, so there is nothing to wait for.
      if (addressFormat != DeviceAddressFormat.browserId) {
        await connection._settleMtu(mtuSettleTime);
      }
      return connection;
    } on Object {
      abandoned = true;
      await states.cancel();
      await _disconnectQuietly(id);
      // The user may have picked the wrong device; the next attempt asks
      // again.
      _bootloaders.remove(address);
      rethrow;
    }
  }

  /// The id to connect to for [address]: itself, or on the web the device
  /// the user picks for a bootloader key.
  Future<String> _resolve(String address) async {
    if (!address.startsWith(_bootloaderPrefix)) {
      // An update starts at the application, so a pick from an earlier one,
      // which may have been the wrong device, is not used again.
      _bootloaders.remove('$_bootloaderPrefix$address');
      return normalizeAddress(address);
    }
    final picked = _bootloaders[address];
    if (picked != null) return picked;
    final picker = pickBootloader;
    if (picker == null) {
      throw const DfuConnectionRefusedException(
        DfuErrors.deviceDisconnected,
        'The bootloader came up at a new address; set pickBootloader so the '
        'user can pick it',
        type: DfuErrorType.communicationState,
      );
    }
    final id = await picker(dfuServices, _bootloaderNames[address]);
    if (id == null) {
      throw const DfuConnectionRefusedException(
        DfuErrors.deviceDisconnected,
        'No bootloader was picked',
        type: DfuErrorType.communicationState,
      );
    }
    return _bootloaders[address] = id;
  }

  Future<void> _forgetUnbonded(String id) async {
    try {
      if (await _central.getBondState(id) == BondState.none) {
        await _central.removeBond(id);
      }
    } on Object {
      // BlueZ may not know the device; then nothing is cached either.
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
    // Pages cannot scan; the bootloader is picked when connecting instead.
    if (addressFormat == DeviceAddressFormat.browserId) {
      return const Stream.empty();
    }
    late final StreamController<DfuScanResult> controller;
    controller = StreamController<DfuScanResult>(
      onListen: () => _joinScan(controller),
      onCancel: () => _leaveScan(controller),
    );
    return controller.stream;
  }

  /// Every bootloader advertises one of [dfuServices], so the shared scan
  /// looks for those whatever each update asked for.
  Future<void> _joinScan(StreamController<DfuScanResult> listener) =>
      _serializeScan(() async {
        _scanListeners.add(listener);
        if (_scanListeners.length > 1) {
          // A scan that could not start is tried again, as Bluetooth may be
          // back on.
          if (_scanFailure != null) await _startScan();
          final failure = _scanFailure;
          if (failure != null) listener.addError(failure);
          return;
        }
        _scanSubscription = _central.onScanResult.listen(
          (result) {
            final address = result.device?.address;
            if (address == null || address.isEmpty) return;
            final found = DfuScanResult(
              address: address,
              name: result.scanRecord?.deviceName,
            );
            for (final listener in [..._scanListeners]) {
              listener.add(found);
            }
          },
          onError: (Object e) {
            for (final listener in [..._scanListeners]) {
              listener.addError(e);
            }
          },
        );
        await _startScan();
        final failure = _scanFailure;
        if (failure != null) listener.addError(failure);
      });

  Future<void> _startScan() async {
    _scanFailure = null;
    try {
      final state = await _central.start(serviceUuids: dfuServices);
      if (_notScanning.contains(state)) {
        _scanFailure = StateError('Cannot scan: ${state.name}');
      }
    } on Object catch (e) {
      _scanFailure = e;
    }
  }

  Future<void> _leaveScan(StreamController<DfuScanResult> listener) =>
      _serializeScan(() async {
        if (!_scanListeners.remove(listener) || _scanListeners.isNotEmpty) {
          return;
        }
        await _scanSubscription?.cancel();
        _scanSubscription = null;
        try {
          await _central.stop();
        } on PlatformException {
          // Already stopped.
        }
      });

  /// Runs [change] after the ones before it, even when those failed.
  Future<void> _serializeScan(Future<void> Function() change) {
    final next = _scanChange.then((_) => change());
    _scanChange = next.catchError((_) {});
    return next;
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
      // Optional, and not every platform lets an app choose.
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
