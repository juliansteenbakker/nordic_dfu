import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';
import 'package:nordic_dfu_web/src/web_bluetooth.dart';

/// A `navigator.bluetooth` that reaches the simulated devices of
/// [devices], so the transport's JS interop runs as it does in a browser.
class FakeWebBluetooth {
  /// Creates a fake over [devices].
  FakeWebBluetooth(this.devices);

  /// The simulated devices.
  final FakeDfuTransport devices;

  /// The address the picker returns next; null cancels.
  String? nextPick;

  /// The services the last picker was filtered on.
  List<String> lastFilter = [];

  final Map<String, _Device> _devices = {};

  /// The JS object to pass as `bluetooth`.
  late final Bluetooth js =
      createJSInteropWrapper(_Bluetooth(this)) as Bluetooth;
}

@JSExport()
class _Bluetooth {
  _Bluetooth(this._fake);

  final FakeWebBluetooth _fake;

  JSPromise<JSObject> requestDevice(JSObject options) {
    final filters = options.getProperty<JSArray<JSObject>>('filters'.toJS);
    _fake.lastFilter = [
      for (final filter in filters.toDart)
        if (filter.getProperty<JSArray<JSString>?>('services'.toJS)
            case final services?)
          for (final service in services.toDart) service.toDart,
    ];
    final address = _fake.nextPick;
    if (address == null) {
      return Future<JSObject>.error(StateError('NotFoundError')).toJS;
    }
    final device = _fake._devices[address] ??= _Device(_fake, address);
    return Future.value(device.js).toJS;
  }
}

class _Listeners {
  final Map<String, List<JSFunction>> _byType = {};

  void add(String type, JSFunction listener) =>
      (_byType[type] ??= []).add(listener);

  void remove(String type, JSFunction listener) =>
      _byType[type]?.remove(listener);

  void dispatch(String type) {
    for (final listener in [...?_byType[type]]) {
      listener.callAsFunction(null, JSObject());
    }
  }
}

@JSExport()
class _Device {
  _Device(this._fake, this.id);

  final FakeWebBluetooth _fake;
  final _Listeners _listeners = _Listeners();
  DfuConnection? _connection;

  late final JSObject js = createJSInteropWrapper(this);
  late final JSObject _server = createJSInteropWrapper(_Server(this));

  final String id;

  String? get name => 'Device';

  JSObject get gatt => _server;

  void addEventListener(String type, JSFunction listener) =>
      _listeners.add(type, listener);

  void removeEventListener(String type, JSFunction listener) =>
      _listeners.remove(type, listener);
}

@JSExport()
class _Server {
  _Server(this._device);

  final _Device _device;

  bool get connected => _device._connection != null;

  JSPromise<JSObject> connect() => () async {
        final connection = await _device._fake.devices.connect(
          _device.id,
          timeout: const Duration(seconds: 1),
        );
        _device._connection = connection;
        unawaited(
          connection.disconnected.then((_) {
            if (!identical(_device._connection, connection)) return;
            _device._connection = null;
            _device._listeners.dispatch('gattserverdisconnected');
          }),
        );
        return createJSInteropWrapper(this);
      }()
          .toJS;

  void disconnect() {
    final connection = _device._connection;
    if (connection != null) unawaited(connection.disconnect());
  }

  JSPromise<JSArray<JSObject>> getPrimaryServices() {
    final connection = _device._connection!;
    return Future.value(
      [
        for (final MapEntry(key: uuid, value: characteristics)
            in connection.services.entries)
          createJSInteropWrapper(
            _Service(connection, uuid, characteristics),
          ),
      ].toJS,
    ).toJS;
  }
}

@JSExport()
class _Service {
  _Service(this._connection, this.uuid, this._characteristics);

  final DfuConnection _connection;
  final Set<String> _characteristics;

  final String uuid;

  JSPromise<JSArray<JSObject>> getCharacteristics() => Future.value(
        [
          for (final characteristic in _characteristics)
            _Characteristic(
              _connection,
              (service: uuid, characteristic: characteristic),
            ).js,
        ].toJS,
      ).toJS;
}

@JSExport()
class _Characteristic {
  _Characteristic(this._connection, this._characteristic);

  final DfuConnection _connection;
  final DfuCharacteristic _characteristic;
  final _Listeners _listeners = _Listeners();
  bool _notifying = false;

  late final JSObject js = createJSInteropWrapper(this);

  String get uuid => _characteristic.characteristic;

  JSDataView? value;

  JSPromise<JSDataView> readValue() => () async {
        final bytes = await _connection.read(_characteristic);
        return ByteData.sublistView(bytes).toJS;
      }()
          .toJS;

  JSPromise<JSAny?> writeValueWithResponse(JSUint8Array data) =>
      _write(data, withoutResponse: false);

  JSPromise<JSAny?> writeValueWithoutResponse(JSUint8Array data) =>
      _write(data, withoutResponse: true);

  JSPromise<JSAny?> _write(
    JSUint8Array data, {
    required bool withoutResponse,
  }) =>
      () async {
        await _connection.write(
          _characteristic,
          Uint8List.fromList(data.toDart),
          withoutResponse: withoutResponse,
        );
        return null;
      }()
          .toJS;

  JSPromise<JSObject> startNotifications() => () async {
        final values = await _connection.subscribe(_characteristic);
        if (!_notifying) {
          _notifying = true;
          // The stream ends when the connection drops.
          values.listen((bytes) {
            value = ByteData.sublistView(Uint8List.fromList(bytes)).toJS;
            _listeners.dispatch('characteristicvaluechanged');
          });
        }
        return js;
      }()
          .toJS;

  void addEventListener(String type, JSFunction listener) =>
      _listeners.add(type, listener);

  void removeEventListener(String type, JSFunction listener) =>
      _listeners.remove(type, listener);
}
