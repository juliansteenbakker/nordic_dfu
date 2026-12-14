import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';

/// Parameters that keep the simulated updates fast.
const testParameters = DartParameters(
  // Any delay above zero replaces the 400 ms wait before the first object.
  dataObjectPreparationDelay: Duration(microseconds: 1),
  connectionTimeout: Duration(seconds: 1),
  scanTimeout: Duration(milliseconds: 500),
  numberOfRetries: 2,
);

/// An image whose init packet is what `SecureDfuBootloader` and
/// `SimulatedDfuDevice` expect: the size, then the image type.
DfuImage testImage(DfuImageType type, int size, {int seed = 1}) {
  final random = Random(seed);
  final init = Uint8List(32);
  ByteData.sublistView(init).setUint32(0, size, Endian.little);
  init[4] = type.index;
  for (var i = 5; i < init.length; i++) {
    init[i] = random.nextInt(256);
  }
  final firmware = Uint8List.fromList(
    List.generate(size, (_) => random.nextInt(256)),
  );
  return DfuImage(type: type, firmware: firmware, initPacket: init);
}

/// Zips [images] the way `nrfutil pkg generate` does.
Uint8List zipPackage(List<DfuImage> images, {Map<String, Object?>? manifest}) {
  final archive = Archive();
  final entries = <String, Object?>{};
  for (final image in images) {
    final key = image.type.manifestKey;
    final init = image.initPacket!;
    archive
      ..addFile(ArchiveFile('$key.bin', image.firmware.length, image.firmware))
      ..addFile(
        ArchiveFile('$key.dat', init.length, init),
      );
    entries[key] = {'bin_file': '$key.bin', 'dat_file': '$key.dat'};
  }
  final json = utf8.encode(jsonEncode(manifest ?? {'manifest': entries}));
  archive.addFile(ArchiveFile('manifest.json', json.length, json));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
