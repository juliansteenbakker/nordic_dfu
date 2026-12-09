import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dbus/dbus.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';

const _adapterInterface = 'org.bluez.Adapter1';
const _deviceInterface = 'org.bluez.Device1';
const _serviceInterface = 'org.bluez.GattService1';
const _characteristicInterface = 'org.bluez.GattCharacteristic1';

/// What the mock scans for when discovery has no UUID filter.
const List<String> _allServices = [
  DfuUuids.secureService,
  DfuUuids.legacyService,
  DfuUuids.experimentalButtonless,
  '0000180a-0000-1000-8000-00805f9b34fb',
];

/// A BlueZ daemon on a private D-Bus, serving the [SimulatedDfuDevice]s of
/// [devices] the way BlueZ serves real peripherals.
class MockBlueZ {
  MockBlueZ._(this.devices, this._server, this._address, this._client);

  /// Starts the mock; connect to it with [connect].
  static Future<MockBlueZ> start(FakeDfuTransport devices) async {
    final server = DBusServer();
    final address = await server.listenAddress(
      DBusAddress.unix(dir: Directory.systemTemp),
    );
    final client = DBusClient(address);
    final mock = MockBlueZ._(devices, server, address, client);
    await client.requestName('org.bluez');
    await client.registerObject(
      DBusObject(DBusObjectPath('/'), isObjectManager: true),
    );
    await client.registerObject(mock._adapter = _Adapter(mock));
    return mock;
  }

  /// The simulated devices.
  final FakeDfuTransport devices;

  final DBusServer _server;
  final DBusAddress _address;
  final DBusClient _client;
  late final _Adapter _adapter;
  final Map<String, _Device> _devices = {};
  final List<DBusClient> _clients = [];

  /// A client on the mock's bus.
  DBusClient connect() {
    final client = DBusClient(_address);
    _clients.add(client);
    return client;
  }

  /// Stops the mock and every client from [connect].
  Future<void> close() async {
    await _adapter.stop();
    for (final client in _clients) {
      await client.close();
    }
    await _client.close();
    await _server.close();
  }

  Future<void> _seen(String address, List<String> uuids) async {
    final device = _devices[address];
    if (device != null) {
      await device.emitPropertiesChanged(
        _deviceInterface,
        changedProperties: {'RSSI': const DBusInt16(-50)},
      );
      return;
    }
    final added = _devices[address] = _Device(this, address, uuids);
    await _client.registerObject(added);
  }
}

class _Adapter extends DBusObject {
  _Adapter(this._mock) : super(DBusObjectPath('/org/bluez/hci0'));

  final MockBlueZ _mock;
  List<String> _filter = const [];
  StreamSubscription<DfuScanResult>? _scan;

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        _adapterInterface: {
          'Address': const DBusString('00:11:22:33:44:55'),
          'Powered': const DBusBoolean(true),
          'Discovering': DBusBoolean(_scan != null),
        },
      };

  Future<void> stop() async {
    await _scan?.cancel();
    _scan = null;
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != _adapterInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (call.name) {
      case 'SetDiscoveryFilter':
        final filter = call.values[0].asStringVariantDict();
        _filter = filter['UUIDs']?.asStringArray().toList() ?? const [];
        return DBusMethodSuccessResponse();
      case 'StartDiscovery':
        final uuids = _filter.isEmpty ? _allServices : _filter;
        await _scan?.cancel();
        _scan = _mock.devices.scan(serviceUuids: uuids).listen(
              (result) => _mock._seen(
                _mock.devices.normalizeAddress(result.address),
                _filter,
              ),
            );
        return DBusMethodSuccessResponse();
      case 'StopDiscovery':
        await stop();
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}

class _Device extends DBusObject {
  _Device(this._mock, this._address, this._uuids)
      : super(
          DBusObjectPath(
            '/org/bluez/hci0/dev_${_address.replaceAll(':', '_')}',
          ),
        );

  final MockBlueZ _mock;
  final String _address;
  final List<String> _uuids;
  DfuConnection? _connection;
  final List<_Service> _services = [];
  final List<_Characteristic> _characteristics = [];

  bool get _connected => _connection != null;

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        _deviceInterface: {
          'Address': DBusString(_address),
          'Name': const DBusString('Device'),
          'Adapter': DBusObjectPath('/org/bluez/hci0'),
          'UUIDs': DBusArray.string(_uuids),
          'Connected': DBusBoolean(_connected),
          'ServicesResolved': DBusBoolean(_connected),
          'RSSI': const DBusInt16(-50),
        },
      };

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != _deviceInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (call.name) {
      case 'Connect':
        if (_connected) return DBusMethodSuccessResponse();
        try {
          final connection = await _mock.devices.connect(
            _address,
            timeout: const Duration(seconds: 1),
          );
          await _resolve(connection);
          return DBusMethodSuccessResponse();
        } on Object catch (e) {
          return DBusMethodErrorResponse(
            'org.bluez.Error.Failed',
            [DBusString('$e')],
          );
        }
      case 'Disconnect':
        await _connection?.disconnect();
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }

  Future<void> _resolve(DfuConnection connection) async {
    _connection = connection;
    final client = this.client!;
    final mtu = await connection.mtu;
    var serviceIndex = 0;
    for (final MapEntry(key: uuid, value: characteristics)
        in connection.services.entries) {
      final service = _Service(this, serviceIndex++, uuid);
      _services.add(service);
      await client.registerObject(service);
      var characteristicIndex = 0;
      for (final characteristic in characteristics) {
        final object = _Characteristic(
          service,
          characteristicIndex++,
          (service: uuid, characteristic: characteristic),
          connection,
          mtu,
        );
        _characteristics.add(object);
        await client.registerObject(object);
      }
    }
    await emitPropertiesChanged(
      _deviceInterface,
      changedProperties: {
        'Connected': const DBusBoolean(true),
        'ServicesResolved': const DBusBoolean(true),
      },
    );
    unawaited(connection.disconnected.then((_) => _drop(connection)));
  }

  Future<void> _drop(DfuConnection connection) async {
    if (!identical(_connection, connection)) return;
    _connection = null;
    final client = this.client!;
    for (final characteristic in _characteristics) {
      await characteristic.stop();
      await client.unregisterObject(characteristic);
    }
    for (final service in _services) {
      await client.unregisterObject(service);
    }
    _characteristics.clear();
    _services.clear();
    await emitPropertiesChanged(
      _deviceInterface,
      changedProperties: {
        'ServicesResolved': const DBusBoolean(false),
        'Connected': const DBusBoolean(false),
      },
    );
  }
}

class _Service extends DBusObject {
  _Service(this.device, int index, this.uuid)
      : super(
          DBusObjectPath(
            '${device.path.value}/service${index.toRadixString(16).padLeft(4, '0')}',
          ),
        );

  final _Device device;
  final String uuid;

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        _serviceInterface: {
          'UUID': DBusString(uuid),
          'Device': device.path,
          'Primary': const DBusBoolean(true),
        },
      };
}

class _Characteristic extends DBusObject {
  _Characteristic(
    this._service,
    int index,
    this._characteristic,
    this._connection,
    this._mtu,
  ) : super(
          DBusObjectPath(
            '${_service.path.value}/char${index.toRadixString(16).padLeft(4, '0')}',
          ),
        );

  final _Service _service;
  final DfuCharacteristic _characteristic;
  final DfuConnection _connection;
  final int _mtu;
  StreamSubscription<List<int>>? _notifications;

  Future<void> stop() async {
    await _notifications?.cancel();
    _notifications = null;
  }

  @override
  Map<String, Map<String, DBusValue>> get interfacesAndProperties => {
        _characteristicInterface: {
          'UUID': DBusString(_characteristic.characteristic),
          'Service': _service.path,
          'Value': DBusArray.byte(const []),
          'Notifying': DBusBoolean(_notifications != null),
          'Flags': DBusArray.string(const ['read', 'write', 'notify']),
          'MTU': DBusUint16(_mtu),
        },
      };

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != _characteristicInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    try {
      switch (call.name) {
        case 'ReadValue':
          final value = await _connection.read(_characteristic);
          return DBusMethodSuccessResponse([DBusArray.byte(value)]);
        case 'WriteValue':
          final options = call.values[1].asStringVariantDict();
          await _connection.write(
            _characteristic,
            Uint8List.fromList(call.values[0].asByteArray().toList()),
            withoutResponse: options['type']?.asString() == 'command',
          );
          return DBusMethodSuccessResponse();
        case 'StartNotify':
          final values = await _connection.subscribe(_characteristic);
          _notifications ??= values.listen(
            (value) => emitPropertiesChanged(
              _characteristicInterface,
              changedProperties: {'Value': DBusArray.byte(value)},
            ),
          );
          return DBusMethodSuccessResponse();
        default:
          return DBusMethodErrorResponse.unknownMethod();
      }
    } on Object catch (e) {
      return DBusMethodErrorResponse(
        'org.bluez.Error.Failed',
        [DBusString('$e')],
      );
    }
  }
}
