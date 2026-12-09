import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu_web/src/web_bluetooth.dart';
import 'package:web/web.dart';

/// Every DFU service, which a page may only use when it asked for it in
/// [Bluetooth.requestDevice].
const List<String> dfuServices = [
  DfuUuids.secureService,
  DfuUuids.legacyService,
  DfuUuids.experimentalButtonless,
];

const _bootloaderPrefix = 'bootloader:';

/// Lets the user pick the device in DFU mode, see
/// [WebBluetoothDfuTransport.pickBootloader].
typedef BootloaderPicker = Future<String?> Function();

/// A [DfuTransport] over Web Bluetooth.
///
/// Browsers do not let a page scan or connect to a device the user has not
/// picked, so an address is the id [requestDevice] returns, and a bootloader
/// that comes up at a new address has to be picked by the user as well; see
/// [pickBootloader].
class WebBluetoothDfuTransport extends DfuTransport {
  /// Creates a transport on [bluetooth], `navigator.bluetooth` by default.
  ///
  /// Web Bluetooth does not report the MTU, so packets are sized for [mtu];
  /// raise it only for devices known to negotiate a larger one.
  WebBluetoothDfuTransport({Bluetooth? bluetooth, this.mtu = 23})
      : _bluetooth = bluetooth;

  final Bluetooth? _bluetooth;

  /// The MTU packets are sized for.
  final int mtu;

  /// Called when the update needs a bootloader that advertises at a new
  /// address: after buttonless DFU without bond sharing.
  ///
  /// Show the user a button that calls [requestDevice] with
  /// `bootloader: true`, since the browser only shows its picker in
  /// response to a user gesture, and return the id it gives, or null when
  /// the user cancels.
  BootloaderPicker? pickBootloader;

  final Map<String, BluetoothDevice> _devices = {};

  Bluetooth get _api =>
      _bluetooth ??
      navigatorBluetooth ??
      (throw UnsupportedError('This browser has no Web Bluetooth'));

  /// Shows the browser's device picker and returns the id of the device the
  /// user picks, to pass to `NordicDfu.startDfu`. Call it from a user
  /// gesture, such as a button press.
  ///
  /// Lists devices advertising a DFU service, or with [bootloader] unset
  /// and [namePrefix] given, the devices whose name starts with it.
  Future<String> requestDevice({
    bool bootloader = false,
    String? namePrefix,
  }) async {
    final services = bootloader
        ? const [DfuUuids.secureService, DfuUuids.legacyService]
        : dfuServices;
    final device = await _api
        .requestDevice(
          RequestDeviceOptions(
            filters: [
              for (final service in services)
                BluetoothLEScanFilter(services: [service.toJS].toJS),
              if (namePrefix != null && !bootloader)
                BluetoothLEScanFilter(namePrefix: namePrefix),
            ].toJS,
            optionalServices: [for (final s in dfuServices) s.toJS].toJS,
          ),
        )
        .toDart;
    _devices[device.id] = device;
    return device.id;
  }

  /// Bootloaders reached by a picked device are tracked under their own
  /// key, since their id is only known once the user picked them.
  @override
  String? bootloaderAddress(String address) =>
      address.startsWith(_bootloaderPrefix)
          ? address
          : '$_bootloaderPrefix$address';

  /// Browsers do not let a page scan, so the bootloader is never found this
  /// way and [connect] asks [pickBootloader] instead.
  @override
  Stream<DfuScanResult> scan({required List<String> serviceUuids}) =>
      const Stream.empty();

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    final device = _devices[address] ?? await _pick(address);
    final gatt = device.gatt;
    if (gatt == null) throw StateError('$address has no GATT server');

    try {
      await gatt.connect().toDart.timeout(timeout);
      final services = <String, Set<String>>{};
      final characteristics =
          <DfuCharacteristic, BluetoothRemoteGATTCharacteristic>{};
      for (final service in (await gatt.getPrimaryServices().toDart).toDart) {
        final serviceUuid = DfuUuids.normalize(service.uuid);
        final found = (await service.getCharacteristics().toDart).toDart;
        services[serviceUuid] = {
          for (final characteristic in found)
            DfuUuids.normalize(characteristic.uuid),
        };
        for (final characteristic in found) {
          characteristics[(
            service: serviceUuid,
            characteristic: DfuUuids.normalize(characteristic.uuid),
          )] = characteristic;
        }
      }
      return _WebBluetoothConnection(
        address,
        device,
        gatt,
        services,
        characteristics,
        mtu,
      );
    } on Object {
      gatt.disconnect();
      rethrow;
    }
  }

  Future<BluetoothDevice> _pick(String address) async {
    final picker = pickBootloader;
    if (!address.startsWith(_bootloaderPrefix) || picker == null) {
      throw StateError(
        address.startsWith(_bootloaderPrefix)
            ? 'The bootloader advertises at a new address, which the user '
                'has to pick; set pickBootloader'
            : 'Unknown device $address; get its id from requestDevice',
      );
    }
    final id = await picker();
    final device = id == null ? null : _devices[id];
    if (device == null) throw StateError('No bootloader was picked');
    return _devices[address] = device;
  }
}

class _WebBluetoothConnection extends DfuConnection {
  _WebBluetoothConnection(
    this.address,
    this._device,
    this._gatt,
    this.services,
    this._characteristics,
    this._mtu,
  ) {
    final onDisconnected = ((Event _) => _drop()).toJS;
    _device.addEventListener('gattserverdisconnected', onDisconnected);
    _cleanups.add(
      () => _device.removeEventListener(
        'gattserverdisconnected',
        onDisconnected,
      ),
    );
    if (!_gatt.connected) _drop();
  }

  @override
  final String address;

  @override
  final Map<String, Set<String>> services;

  final BluetoothDevice _device;
  final BluetoothRemoteGATTServer _gatt;
  final Map<DfuCharacteristic, BluetoothRemoteGATTCharacteristic>
      _characteristics;
  final int _mtu;
  final Completer<void> _disconnected = Completer();
  final List<void Function()> _cleanups = [];

  @override
  Future<int> get mtu async => _mtu;

  @override
  Future<void> get disconnected => _disconnected.future;

  void _drop() {
    if (_disconnected.isCompleted) return;
    _disconnected.complete();
    for (final cleanup in _cleanups) {
      cleanup();
    }
  }

  BluetoothRemoteGATTCharacteristic _find(DfuCharacteristic characteristic) {
    if (_disconnected.isCompleted) throw StateError('Disconnected');
    return _characteristics[characteristic] ??
        (throw StateError(
          'No characteristic ${characteristic.characteristic}',
        ));
  }

  @override
  Future<Uint8List> read(DfuCharacteristic characteristic) async {
    final value = await _find(characteristic).readValue().toDart;
    return _bytes(value);
  }

  @override
  Future<void> write(
    DfuCharacteristic characteristic,
    Uint8List value, {
    required bool withoutResponse,
  }) async {
    final target = _find(characteristic);
    final data = value.toJS;
    await (withoutResponse
            ? target.writeValueWithoutResponse(data)
            : target.writeValueWithResponse(data))
        .toDart;
  }

  @override
  Future<Stream<Uint8List>> subscribe(DfuCharacteristic characteristic) async {
    final target = _find(characteristic);
    final controller = StreamController<Uint8List>.broadcast();
    // The value is read in the handler, before the next notification
    // replaces it.
    final listener = ((Event _) {
      final value = target.value;
      if (value != null) controller.add(_bytes(value));
    }).toJS;
    target.addEventListener('characteristicvaluechanged', listener);
    _cleanups.add(() {
      target.removeEventListener('characteristicvaluechanged', listener);
      unawaited(controller.close());
    });
    await target.startNotifications().toDart;
    return controller.stream;
  }

  @override
  Future<void> disconnect() async {
    if (_disconnected.isCompleted) return;
    _gatt.disconnect();
    // Not every browser reports a disconnection the page asked for.
    _drop();
  }

  static Uint8List _bytes(JSDataView value) {
    final data = value.toDart;
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }
}
