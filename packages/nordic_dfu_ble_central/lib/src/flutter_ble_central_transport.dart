import 'dart:async';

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
/// `requestDevice` with [services]. Returns the picked device's address, or
/// null when the user closed the picker.
typedef BootloaderPicker = Future<String?> Function(List<String> services);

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

  // One scan serves every update running over this transport.
  final List<StreamController<DfuScanResult>> _scanListeners = [];
  StreamSubscription<ScanResult>? _scanSubscription;
  Future<void> _scanChange = Future.value();

  static DeviceAddressFormat _defaultFormat() {
    if (kIsWeb) return DeviceAddressFormat.browserId;
    return defaultTargetPlatform == TargetPlatform.windows
        ? DeviceAddressFormat.decimal
        : DeviceAddressFormat.colonHex;
  }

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
  String? bootloaderAddress(String address) {
    if (addressFormat != DeviceAddressFormat.browserId) {
      return super.bootloaderAddress(normalizeAddress(address));
    }
    // The browser cannot know the bootloader's id until the user picks it.
    return '$_bootloaderPrefix$address';
  }

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    final id = await _resolve(address);

    // A link that dropped stays registered until it is disconnected, and a
    // connect to a registered address is refused.
    await _disconnectQuietly(id);

    final connected = _central.onConnectionStateChanged
        .firstWhere(
          (e) => e.address == id && e.state == GattConnectionState.connected,
        )
        .timeout(timeout);
    try {
      await _central.connect(
        address: id,
        timeout: timeout.inSeconds < 1 ? 1 : timeout.inSeconds,
      );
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
      // The browser never reports an MTU, so there is nothing to wait for.
      if (addressFormat != DeviceAddressFormat.browserId) {
        await connection._settleMtu(mtuSettleTime);
      }
      return connection;
    } on Object {
      unawaited(connected.then((_) {}, onError: (_) {}));
      await _disconnectQuietly(id);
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
      throw const DfuException(
        DfuErrors.deviceDisconnected,
        'The bootloader came up at a new address; set pickBootloader so the '
        'user can pick it',
        type: DfuErrorType.communicationState,
      );
    }
    final id = await picker(dfuServices);
    if (id == null) {
      throw const DfuException(
        DfuErrors.deviceDisconnected,
        'No bootloader was picked',
        type: DfuErrorType.communicationState,
      );
    }
    return _bootloaders[address] = id;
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
        if (_scanListeners.length > 1) return;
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
        try {
          await _central.start(serviceUuids: dfuServices);
        } on Object catch (e) {
          listener.addError(e);
        }
      });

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
      // Not every platform lets an app choose.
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
