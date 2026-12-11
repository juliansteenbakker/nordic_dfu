import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart';

/// Loads the firmware package at [url], which may be a `blob:` URL for a file
/// the user picked.
Future<Uint8List> readFirmware(String url) async {
  final response = await window.fetch(url.toJS).toDart;
  if (!response.ok) {
    throw StateError('Fetching $url failed with status ${response.status}');
  }
  final buffer = await response.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}
