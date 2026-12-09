import 'dart:typed_data';

import 'package:fake_dfu_bootloader/init_packet.dart';
import 'package:flutter_test/flutter_test.dart';

/// A protobuf field: [number] with a varint [value] or bytes.
List<int> _field(int number, Object value) => switch (value) {
      final int v => [number << 3, ..._varint(v)],
      final List<int> bytes => [
          number << 3 | 2,
          ..._varint(bytes.length),
          ...bytes,
        ],
      _ => throw ArgumentError(value),
    };

List<int> _varint(int value) {
  final bytes = <int>[];
  var rest = value;
  while (rest >= 0x80) {
    bytes.add(rest & 0x7F | 0x80);
    rest >>= 7;
  }
  return bytes..add(rest);
}

void main() {
  // InitCommand: fw_version, hw_version, sd_req (packed), type, sizes, hash.
  List<int> init({int sd = 0, int bl = 0, int app = 0}) => [
        ..._field(1, 1),
        ..._field(2, 52),
        ..._field(3, [0xCA, 0x01]),
        ..._field(4, app > 0 ? 0 : 3),
        if (sd > 0) ..._field(5, sd),
        if (bl > 0) ..._field(6, bl),
        if (app > 0) ..._field(7, app),
        ..._field(8, [..._field(1, 3), ..._field(2, List.filled(32, 7))]),
      ];
  List<int> command(List<int> init) => [..._field(1, 1), ..._field(2, init)];

  test('reads the size from a signed init packet', () {
    final packet = _field(2, [
      ..._field(1, command(init(app: 53624))),
      ..._field(2, 0),
      ..._field(3, List.filled(64, 1)),
    ]);
    expect(initPacketFirmwareSize(Uint8List.fromList(packet)), 53624);
  });

  test('adds up SoftDevice and bootloader sizes', () {
    final packet = _field(1, command(init(sd: 153140, bl: 24212)));
    expect(initPacketFirmwareSize(Uint8List.fromList(packet)), 177352);
  });

  test('returns 0 for a Legacy DFU init packet', () {
    // Device type and revision, application version, SoftDevice list, CRC.
    final legacy = Uint8List.fromList(
      List.filled(8, 0xFF) + [1, 0, 0x64, 0, 0x91, 0xBB],
    );
    expect(initPacketFirmwareSize(legacy), 0);
  });
}
