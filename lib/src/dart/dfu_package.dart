import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:nordic_dfu/src/dart/dfu_exception.dart';

/// What an image in a DFU package updates.
enum DfuImageType {
  /// SoftDevice and bootloader together.
  softdeviceBootloader('softdevice_bootloader'),

  /// SoftDevice only.
  softdevice('softdevice'),

  /// Bootloader only.
  bootloader('bootloader'),

  /// Application.
  application('application');

  const DfuImageType(this.manifestKey);

  /// The key of this image in `manifest.json`.
  final String manifestKey;
}

/// One firmware image and its init packet.
class DfuImage {
  /// Creates a [DfuImage].
  const DfuImage({
    required this.type,
    required this.firmware,
    this.initPacket,
    this.softDeviceSize,
    this.bootloaderSize,
  });

  /// What this image updates.
  final DfuImageType type;

  /// The init packet (`.dat`), which Secure DFU requires.
  final Uint8List? initPacket;

  /// The firmware (`.bin`).
  final Uint8List firmware;

  /// For [DfuImageType.softdeviceBootloader], the size of the SoftDevice at
  /// the start of [firmware]. Legacy DFU needs it; Secure DFU does not.
  final int? softDeviceSize;

  /// For [DfuImageType.softdeviceBootloader], the size of the bootloader
  /// that follows the SoftDevice.
  final int? bootloaderSize;
}

/// A DFU package, as `nrfutil pkg generate` builds it.
class DfuPackage {
  /// Creates a [DfuPackage] of [images], sent in the given order.
  const DfuPackage(this.images);

  /// Reads a DFU zip.
  ///
  /// Images are ordered SoftDevice and bootloader first, then the
  /// application, which is validated against them.
  factory DfuPackage.fromZip(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } on Object catch (e) {
      throw DfuException(DfuErrors.fileInvalid, 'Not a zip file: $e');
    }

    Uint8List? read(String name) {
      final file = archive.findFile(name);
      if (file == null) return null;
      try {
        return Uint8List.fromList(file.content as List<int>);
      } on Object catch (e) {
        throw DfuException(DfuErrors.fileInvalid, 'Cannot read $name: $e');
      }
    }

    final manifestBytes = read('manifest.json');
    if (manifestBytes == null) {
      throw const DfuException(
        DfuErrors.fileInvalid,
        'manifest.json is missing from the DFU package',
      );
    }

    final Object? document;
    try {
      document = jsonDecode(utf8.decode(manifestBytes));
    } on FormatException catch (e) {
      throw DfuException(DfuErrors.fileInvalid, 'Invalid manifest.json: $e');
    }
    if (document is! Map<String, dynamic>) {
      throw const DfuException(DfuErrors.fileInvalid, 'Invalid manifest.json');
    }
    final manifest = document['manifest'];
    if (manifest is! Map<String, dynamic>) {
      // nRF Connect SDK packages list `files` instead; they are updated over
      // SMP (MCUmgr), not Nordic DFU.
      throw DfuException(
        DfuErrors.fileTypeUnsupported,
        document.containsKey('files')
            ? 'This is an MCUboot package, which is updated over SMP, not '
                'Nordic DFU'
            : 'manifest.json has no manifest section',
      );
    }

    final images = <DfuImage>[];
    for (final type in DfuImageType.values) {
      final entry = manifest[type.manifestKey];
      if (entry == null) continue;
      if (entry is! Map<String, dynamic> ||
          entry['bin_file'] is! String ||
          entry['dat_file'] is! String?) {
        throw DfuException(
          DfuErrors.fileInvalid,
          'The ${type.manifestKey} entry has no valid bin_file and dat_file',
        );
      }
      final binName = entry['bin_file'] as String;
      final datName = entry['dat_file'] as String?;
      final firmware = read(binName);
      final initPacket = datName == null ? null : read(datName);
      if (firmware == null || (datName != null && initPacket == null)) {
        throw DfuException(
          DfuErrors.fileInvalid,
          '${firmware == null ? binName : datName} is listed in the manifest '
          'but missing from the package',
        );
      }
      if (firmware.isEmpty) {
        throw DfuException(DfuErrors.fileInvalid, '$binName is empty');
      }
      // Legacy packages list the sizes in the entry, Secure ones in its
      // info_read_only_metadata.
      final metadata = entry['info_read_only_metadata'];
      int? size(String key) => switch ((entry[key], metadata)) {
            (final int value, _) => value,
            (_, final Map<String, dynamic> info) when info[key] is int =>
              info[key] as int,
            _ => null,
          };
      images.add(
        DfuImage(
          type: type,
          firmware: firmware,
          initPacket: initPacket,
          softDeviceSize: size('sd_size'),
          bootloaderSize: size('bl_size'),
        ),
      );
    }

    if (images.isEmpty) {
      throw const DfuException(
        DfuErrors.fileInvalid,
        'The DFU package contains no images',
      );
    }
    return DfuPackage(images);
  }

  /// The images, in the order they are sent.
  final List<DfuImage> images;
}
