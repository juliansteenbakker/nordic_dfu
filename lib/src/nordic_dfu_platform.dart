import 'package:nordic_dfu/src/method_channel_nordic_dfu.dart';
import 'package:nordic_dfu/src/parameters/android_parameters.dart';
import 'package:nordic_dfu/src/parameters/dart_parameters.dart';
import 'package:nordic_dfu/src/parameters/darwin_parameters.dart';

/// An event reported by a platform implementation for one device.
///
/// `name` matches a callback of `DfuEventHandler`, such as `onProgressChanged`.
typedef DfuPlatformEvent = ({
  String name,
  String address,
  Map<String, dynamic>? values,
});

/// The interface each platform implementation of `NordicDfu` provides.
abstract class NordicDfuPlatform {
  /// The implementation in use. Defaults to [MethodChannelNordicDfu]; a
  /// platform with its own implementation replaces it when registering.
  static NordicDfuPlatform instance = MethodChannelNordicDfu();

  /// Events of every running DFU process.
  Stream<DfuPlatformEvent> get events;

  /// Starts a DFU process on the device at [address].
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
  });

  /// Aborts the DFU process of [address], or all of them when it is null.
  Future<String?> abortDfu({String? address});
}
