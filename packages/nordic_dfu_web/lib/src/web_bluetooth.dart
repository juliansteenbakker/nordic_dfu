/// The parts of the Web Bluetooth API the DFU transport uses. `package:web`
/// does not bind them yet.
@JS()
library;

import 'dart:js_interop';

import 'package:web/web.dart';

/// `navigator.bluetooth`, or null where the browser has no Web Bluetooth.
@JS('navigator.bluetooth')
external Bluetooth? get navigatorBluetooth;

/// The `Bluetooth` interface.
extension type Bluetooth._(JSObject _) implements JSObject {
  /// Shows the browser's device picker; needs a user gesture.
  external JSPromise<BluetoothDevice> requestDevice(
    RequestDeviceOptions options,
  );
}

/// Options for [Bluetooth.requestDevice].
extension type RequestDeviceOptions._(JSObject _) implements JSObject {
  /// Creates options listing devices that match any of [filters].
  external factory RequestDeviceOptions({
    JSArray<BluetoothLEScanFilter>? filters,
    JSArray<JSString>? optionalServices,
    bool? acceptAllDevices,
  });
}

/// A filter for [RequestDeviceOptions].
extension type BluetoothLEScanFilter._(JSObject _) implements JSObject {
  /// Creates a filter on advertised [services] or a [namePrefix].
  external factory BluetoothLEScanFilter({
    JSArray<JSString>? services,
    String? namePrefix,
  });
}

/// The `BluetoothDevice` interface.
extension type BluetoothDevice._(JSObject _) implements EventTarget {
  /// An opaque id, stable for this origin.
  external String get id;

  /// The advertised name.
  external String? get name;

  /// The GATT server.
  external BluetoothRemoteGATTServer? get gatt;
}

/// The `BluetoothRemoteGATTServer` interface.
extension type BluetoothRemoteGATTServer._(JSObject _) implements JSObject {
  /// Whether the link is up.
  external bool get connected;

  /// Connects.
  external JSPromise<BluetoothRemoteGATTServer> connect();

  /// Disconnects.
  external void disconnect();

  /// The primary services this origin may access.
  external JSPromise<JSArray<BluetoothRemoteGATTService>> getPrimaryServices();
}

/// The `BluetoothRemoteGATTService` interface.
extension type BluetoothRemoteGATTService._(JSObject _) implements JSObject {
  /// The 128-bit UUID, lowercase.
  external String get uuid;

  /// The characteristics of this service.
  external JSPromise<JSArray<BluetoothRemoteGATTCharacteristic>>
      getCharacteristics();
}

/// The `BluetoothRemoteGATTCharacteristic` interface.
extension type BluetoothRemoteGATTCharacteristic._(JSObject _)
    implements EventTarget {
  /// The 128-bit UUID, lowercase.
  external String get uuid;

  /// The last value read or notified.
  external JSDataView? get value;

  /// Reads the value.
  external JSPromise<JSDataView> readValue();

  /// Writes a request, which the device acknowledges.
  external JSPromise<JSAny?> writeValueWithResponse(JSUint8Array value);

  /// Writes a command, which the device does not acknowledge.
  external JSPromise<JSAny?> writeValueWithoutResponse(JSUint8Array value);

  /// Enables notifications or indications.
  external JSPromise<BluetoothRemoteGATTCharacteristic> startNotifications();
}
