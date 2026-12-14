import 'dart:io';
import 'dart:typed_data';

/// Reads the firmware package at [path].
Future<Uint8List> readFirmware(String path) => File(path).readAsBytes();
