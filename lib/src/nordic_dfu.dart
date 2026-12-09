import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nordic_dfu/src/dfu_event_handler.dart';
import 'package:nordic_dfu/src/nordic_dfu_platform.dart';
import 'package:nordic_dfu/src/parameters/android_parameters.dart';
import 'package:nordic_dfu/src/parameters/dart_parameters.dart';
import 'package:nordic_dfu/src/parameters/darwin_parameters.dart';

/// A singleton class to handle the Nordic DFU process.
class NordicDfu {
  /// Factory for initiating the Singleton
  factory NordicDfu() => _singleton;

  NordicDfu._internal();

  static final NordicDfu _singleton = NordicDfu._internal();

  StreamSubscription<DfuPlatformEvent>? _events;
  final Map<String, DfuEventHandler> _eventHandlerMap = {};

  void _ensureEventStreamSetup() {
    if (_events != null) return;

    _events = NordicDfuPlatform.instance.events.listen(
      _onEvent,
      onError: _onError,
    );
  }

  void _onEvent(DfuPlatformEvent event) {
    final handler = _eventHandlerMap[event.address];
    handler?.dispatchEvent(event.name, event.values, event.address);
  }

  void _onError(dynamic error) {
    debugPrint('Error in event stream: $error');
  }

  /// Starts the DFU process.
  ///
  /// [androidParameters] apply on Android, [darwinParameters] on iOS and
  /// macOS, and [dartParameters] on the platforms that run DFU in Dart.
  Future<String?> startDfu(
    String address,
    String filePath, {
    String? name,
    bool fileInAsset = false,
    bool forceDfu = false,
    int? numberOfPackets,
    bool enableUnsafeExperimentalButtonlessServiceInSecureDfu = false,
    AndroidParameters androidParameters = const AndroidParameters(),
    DarwinParameters darwinParameters = const DarwinParameters(),
    DartParameters dartParameters = const DartParameters(),
    DfuEventHandler? dfuEventHandler,
  }) {
    _eventHandlerMap[address] = DfuEventHandler(
      onDeviceConnected: dfuEventHandler?.onDeviceConnected,
      onDeviceConnecting: dfuEventHandler?.onDeviceConnecting,
      onDeviceDisconnected: dfuEventHandler?.onDeviceDisconnected,
      onDeviceDisconnecting: dfuEventHandler?.onDeviceDisconnecting,
      onDfuAborted: dfuEventHandler?.onDfuAborted,
      onDfuCompleted: dfuEventHandler?.onDfuCompleted,
      onDfuProcessStarted: dfuEventHandler?.onDfuProcessStarted,
      onDfuProcessStarting: dfuEventHandler?.onDfuProcessStarting,
      onEnablingDfuMode: dfuEventHandler?.onEnablingDfuMode,
      onFirmwareValidating: dfuEventHandler?.onFirmwareValidating,
      onError: dfuEventHandler?.onError,
      onProgressChanged: dfuEventHandler?.onProgressChanged,
    );

    _ensureEventStreamSetup();

    return NordicDfuPlatform.instance.startDfu(
      address: address,
      filePath: filePath,
      name: name,
      fileInAsset: fileInAsset,
      forceDfu: forceDfu,
      numberOfPackets: numberOfPackets,
      enableUnsafeExperimentalButtonlessServiceInSecureDfu:
          enableUnsafeExperimentalButtonlessServiceInSecureDfu,
      androidParameters: androidParameters,
      darwinParameters: darwinParameters,
      dartParameters: dartParameters,
    );
  }

  /// Aborts the DFU process.
  Future<String?> abortDfu({String? address}) =>
      NordicDfuPlatform.instance.abortDfu(address: address);

  /// Disposes of the event stream subscription.
  Future<void> dispose() async {
    await _events?.cancel();
    _events = null;
  }
}
