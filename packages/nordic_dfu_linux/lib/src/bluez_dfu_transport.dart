import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:bluez/bluez.dart';
import 'package:dbus/dbus.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';

const _bluez = 'org.bluez';
const _deviceInterface = 'org.bluez.Device1';
const _serviceInterface = 'org.bluez.GattService1';
const _characteristicInterface = 'org.bluez.GattCharacteristic1';

/// A [DfuTransport] over BlueZ, the Linux Bluetooth stack, reached through
/// D-Bus.
///
/// Addresses are the `AA:BB:CC:DD:EE:FF` form BlueZ uses. Connection
/// parameters cannot be chosen through BlueZ, so the update runs at the
/// interval the controller picks.
class BlueZDfuTransport extends DfuTransport {
  /// Creates a transport on [bus], the system bus by default.
  BlueZDfuTransport({DBusClient? bus}) : _bus = bus;

  DBusClient? _bus;
  BlueZClient? _client;

  Future<BlueZClient> _connectClient() async {
    final existing = _client;
    if (existing != null) return existing;
    final client = BlueZClient(bus: _bus ??= DBusClient.system());
    await client.connect();
    return _client = client;
  }

  BlueZAdapter _adapter(BlueZClient client) {
    final adapters = client.adapters;
    if (adapters.isEmpty) {
      throw const DfuException(
        DfuErrors.deviceDisconnected,
        'No Bluetooth adapter found',
        type: DfuErrorType.communicationState,
      );
    }
    return adapters.firstWhere((a) => a.powered, orElse: () => adapters.first);
  }

  BlueZDevice? _device(BlueZClient client, String address) {
    final wanted = normalizeAddress(address);
    for (final device in client.devices) {
      if (device.address.toUpperCase() == wanted) return device;
    }
    return null;
  }

  @override
  String normalizeAddress(String address) => address.toUpperCase();

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    final client = await _connectClient();
    final device = _device(client, address) ??
        await _discover(client, address, timeout) ??
        (throw StateError('No device at $address'));

    try {
      await device.connect().timeout(timeout);
      await _until(
        device.propertiesChanged,
        () => device.servicesResolved,
        timeout,
      );
      final gatt = await _gattPaths(_bus!, device.address);
      return _BlueZConnection(_bus!, device, gatt);
    } on Object {
      await device.disconnect().catchError((_) {});
      rethrow;
    }
  }

  /// Scans until BlueZ knows [address]; it only connects to devices it has
  /// seen advertise.
  Future<BlueZDevice?> _discover(
    BlueZClient client,
    String address,
    Duration timeout,
  ) async {
    final adapter = _adapter(client);
    final wanted = normalizeAddress(address);
    await adapter.setDiscoveryFilter(transport: 'le');
    await adapter.startDiscovery();
    try {
      return await client.deviceAdded
          .map<BlueZDevice?>((d) => d)
          .where((d) => d!.address.toUpperCase() == wanted)
          .first
          .timeout(timeout, onTimeout: () => _device(client, address));
    } finally {
      await adapter.stopDiscovery().catchError((_) {});
    }
  }

  @override
  Stream<DfuScanResult> scan({required List<String> serviceUuids}) {
    final wanted = serviceUuids.map(DfuUuids.normalize).toSet();
    final subscriptions = <StreamSubscription<Object?>>[];
    BlueZAdapter? adapter;
    late final StreamController<DfuScanResult> controller;

    void report(BlueZDevice device) {
      final matches = wanted.isEmpty ||
          device.uuids.any((u) => wanted.contains(DfuUuids.normalize('$u')));
      if (!matches || controller.isClosed) return;
      final name = device.name;
      controller.add(
        DfuScanResult(
          address: device.address,
          name: name.isEmpty ? null : name,
        ),
      );
    }

    // BlueZ adds a device once; after that, an advertisement shows up as a
    // change of its signal strength.
    void watch(BlueZDevice device) => subscriptions.add(
          device.propertiesChanged.listen((changed) {
            if (changed.contains('RSSI') || changed.contains('UUIDs')) {
              report(device);
            }
          }),
        );

    controller = StreamController(
      onListen: () async {
        try {
          final client = await _connectClient();
          final current = adapter = _adapter(client);
          subscriptions.add(
            client.deviceAdded.listen((device) {
              watch(device);
              report(device);
            }),
          );
          client.devices.forEach(watch);
          await current.setDiscoveryFilter(
            uuids: wanted.toList(),
            transport: 'le',
            duplicateData: true,
          );
          await current.startDiscovery();
        } on Object catch (e, stack) {
          controller.addError(e, stack);
        }
      },
      onCancel: () async {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        await adapter?.stopDiscovery().catchError((_) {});
      },
    );
    return controller.stream;
  }
}

/// Waits until [condition] holds, checking whenever [changes] emits.
Future<void> _until(
  Stream<Object?> changes,
  bool Function() condition,
  Duration timeout,
) async {
  if (condition()) return;
  await changes.firstWhere((_) => condition()).timeout(timeout);
}

/// The D-Bus paths of the characteristics of the device at [address], by
/// service and characteristic UUID.
///
/// `package:bluez` reports a notification as a changed property name only,
/// so two that arrive together read the same value. The signals of the
/// characteristic objects carry each value, and need their paths.
Future<Map<DfuCharacteristic, DBusObjectPath>> _gattPaths(
  DBusClient bus,
  String address,
) async {
  final objects = await DBusRemoteObjectManager(
    bus,
    name: _bluez,
    path: DBusObjectPath('/'),
  ).getManagedObjects();

  String? property(DBusObjectPath path, String interface, String name) =>
      switch (objects[path]?[interface]?[name]) {
        // An object path is a string too.
        final DBusString value => value.value,
        _ => null,
      };

  final device = objects.keys.where(
    (path) =>
        property(path, _deviceInterface, 'Address')?.toUpperCase() ==
        address.toUpperCase(),
  );
  final services = <String, String>{
    for (final path in objects.keys)
      if (device
          .any((d) => property(path, _serviceInterface, 'Device') == d.value))
        path.value:
            DfuUuids.normalize(property(path, _serviceInterface, 'UUID')!),
  };
  return {
    for (final path in objects.keys)
      if (services[property(path, _characteristicInterface, 'Service')]
          case final service?)
        (
          service: service,
          characteristic: DfuUuids.normalize(
            property(path, _characteristicInterface, 'UUID')!,
          ),
        ): path,
  };
}

class _BlueZConnection extends DfuConnection {
  _BlueZConnection(this._bus, this._device, this._paths) {
    _subscription = _device.propertiesChanged.listen((changed) {
      if (changed.contains('Connected') && !_device.connected) _drop();
    });
    if (!_device.connected) _drop();
  }

  final DBusClient _bus;
  final BlueZDevice _device;
  final Map<DfuCharacteristic, DBusObjectPath> _paths;
  final Completer<void> _disconnected = Completer();
  late final StreamSubscription<List<String>> _subscription;
  final List<StreamSubscription<Object?>> _notifications = [];

  @override
  String get address => _device.address;

  @override
  late final Map<String, Set<String>> services = {
    for (final key in _paths.keys)
      key.service: {
        for (final other in _paths.keys)
          if (other.service == key.service) other.characteristic,
      },
  };

  @override
  Future<int> get mtu async {
    // The MTU property arrived in BlueZ 5.62; older versions report none.
    final values = [
      for (final service in _device.gattServices)
        for (final characteristic in service.characteristics)
          characteristic.mtu ?? 23,
    ];
    return values.isEmpty ? 23 : values.reduce(max);
  }

  @override
  Future<void> get disconnected => _disconnected.future;

  void _drop() {
    if (_disconnected.isCompleted) return;
    _disconnected.complete();
    unawaited(_subscription.cancel());
    for (final subscription in _notifications) {
      unawaited(subscription.cancel());
    }
  }

  DBusRemoteObject _object(DfuCharacteristic characteristic) {
    final path = _paths[characteristic];
    if (path == null || _disconnected.isCompleted) {
      throw StateError(
        _disconnected.isCompleted
            ? 'Disconnected'
            : 'No characteristic ${characteristic.characteristic}',
      );
    }
    return DBusRemoteObject(_bus, name: _bluez, path: path);
  }

  @override
  Future<Uint8List> read(DfuCharacteristic characteristic) async {
    final result = await _object(characteristic).callMethod(
      _characteristicInterface,
      'ReadValue',
      [DBusDict.stringVariant({})],
      replySignature: DBusSignature('ay'),
    );
    return Uint8List.fromList(result.returnValues[0].asByteArray().toList());
  }

  @override
  Future<void> write(
    DfuCharacteristic characteristic,
    Uint8List value, {
    required bool withoutResponse,
  }) async {
    await _object(characteristic).callMethod(
      _characteristicInterface,
      'WriteValue',
      [
        DBusArray.byte(value),
        DBusDict.stringVariant({
          'type': DBusString(withoutResponse ? 'command' : 'request'),
        }),
      ],
      replySignature: DBusSignature(''),
    );
  }

  @override
  Future<Stream<Uint8List>> subscribe(DfuCharacteristic characteristic) async {
    final object = _object(characteristic);
    final controller = StreamController<Uint8List>.broadcast();
    // Listening first registers the match rule before any value can come.
    _notifications.add(
      object.propertiesChanged
          .where((s) => s.propertiesInterface == _characteristicInterface)
          .listen((signal) {
        final value = signal.changedProperties['Value'];
        if (value is DBusArray) {
          controller.add(Uint8List.fromList(value.asByteArray().toList()));
        }
      }),
    );
    await object.callMethod(
      _characteristicInterface,
      'StartNotify',
      [],
      replySignature: DBusSignature(''),
    );
    return controller.stream;
  }

  @override
  Future<void> disconnect() async {
    if (_disconnected.isCompleted) return;
    try {
      await _device.disconnect();
    } on Object {
      // Already gone.
    }
    await _disconnected.future.timeout(
      const Duration(seconds: 5),
      onTimeout: _drop,
    );
  }
}
