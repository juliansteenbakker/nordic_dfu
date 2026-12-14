import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:nordic_dfu/src/nordic_dfu_platform.dart';
import 'package:nordic_dfu/src/parameters/android_parameters.dart';
import 'package:nordic_dfu/src/parameters/dart_parameters.dart';
import 'package:nordic_dfu/src/parameters/darwin_parameters.dart';

/// Implementation backed by Nordic's native libraries on Android, iOS and
/// macOS.
class MethodChannelNordicDfu extends NordicDfuPlatform {
  /// The method channel used to start and abort DFU.
  @visibleForTesting
  static const MethodChannel methodChannel =
      MethodChannel('dev.steenbakker.nordic_dfu/method');

  /// The event channel the native side reports progress on.
  @visibleForTesting
  static const EventChannel eventChannel =
      EventChannel('dev.steenbakker.nordic_dfu/event');

  Stream<DfuPlatformEvent>? _events;

  @override
  Stream<DfuPlatformEvent> get events =>
      _events ??= eventChannel.receiveBroadcastStream().expand(_decode);

  // Each message is a map of event name to either a map of values carrying
  // `deviceAddress`, or the bare address.
  static Iterable<DfuPlatformEvent> _decode(dynamic data) sync* {
    if (data is! Map) {
      debugPrint('Return value is not a map but ${data.runtimeType} $data');
      return;
    }

    for (final MapEntry(:key, :value) in data.entries) {
      if (value == null) {
        debugPrint('Value is null for key: $key');
        continue;
      }

      if (value is Map) {
        yield (
          name: key as String,
          address: value['deviceAddress'] as String,
          values: Map<String, dynamic>.from(value),
        );
      } else {
        yield (name: key as String, address: value as String, values: null);
      }
    }
  }

  @override
  Future<String?> startDfu({
    required String address,
    required String filePath,
    required String? name,
    required bool fileInAsset,
    required bool forceDfu,
    required int? numberOfPackets,
    required bool enableUnsafeExperimentalButtonlessServiceInSecureDfu,
    required AndroidParameters androidParameters,
    required DarwinParameters darwinParameters,
    required DartParameters dartParameters,
  }) {
    return methodChannel.invokeMethod('startDfu', {
      'address': address,
      'filePath': filePath,
      'name': name,
      'fileInAsset': fileInAsset,
      'forceDfu': forceDfu,
      'numberOfPackets': numberOfPackets,
      'enableUnsafeExperimentalButtonlessServiceInSecureDfu':
          enableUnsafeExperimentalButtonlessServiceInSecureDfu,
      ...androidParameters.toJson(),
      ...darwinParameters.toJson(),
    });
  }

  @override
  Future<String?> abortDfu({String? address}) {
    if (address != null &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      debugPrint(
        '[NordicDfu:abortDfu] Warning: aborting all DFU processes on Android',
      );
    }

    return methodChannel.invokeMethod(
      'abortDfu',
      address != null ? {'address': address} : <String, dynamic>{},
    );
  }
}
