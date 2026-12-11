import 'dart:typed_data';

/// The firmware size a Secure DFU init packet announces: the sum of its
/// `sd_size`, `bl_size` and `app_size`, or 0 when it has none or is not a
/// Secure DFU init packet.
///
/// The init packet is the protobuf `Packet` of the nRF5 SDK's `dfu-cc.proto`;
/// only the fields leading to `InitCommand` are read.
int initPacketFirmwareSize(Uint8List packet) {
  try {
    return _firmwareSize(packet);
  } on Object {
    return 0;
  }
}

int _firmwareSize(Uint8List packet) {
  // Packet.command (1) or Packet.signed_command (2) -> SignedCommand.command
  // (1), then Command.init (2).
  final command = _field(packet, 1) ??
      switch (_field(packet, 2)) {
        final signed? => _field(signed, 1),
        null => null,
      };
  final init = command == null ? null : _field(command, 2);
  if (init == null) return 0;

  var size = 0;
  _forEach(init, (number, value) {
    // sd_size, bl_size and app_size.
    if (number >= 5 && number <= 7 && value is int) size += value;
  });
  return size;
}

Uint8List? _field(Uint8List message, int wanted) {
  Uint8List? found;
  _forEach(message, (number, value) {
    if (number == wanted && value is Uint8List) found = value;
  });
  return found;
}

/// Calls [visit] with each field of [message]: an `int` for varints and
/// fixed-size values, a `Uint8List` for length-delimited ones.
void _forEach(
  Uint8List message,
  void Function(int number, Object value) visit,
) {
  var i = 0;
  int varint() {
    var result = 0;
    var shift = 0;
    while (i < message.length) {
      final byte = message[i++];
      result |= (byte & 0x7F) << shift;
      if (byte & 0x80 == 0) return result;
      shift += 7;
    }
    throw const FormatException('Truncated varint');
  }

  while (i < message.length) {
    final key = varint();
    final number = key >> 3;
    switch (key & 7) {
      case 0:
        visit(number, varint());
      case 1:
        final data = ByteData.sublistView(message, i, i + 8);
        visit(number, data.getUint64(0, Endian.little));
        i += 8;
      case 2:
        final length = varint();
        visit(number, Uint8List.sublistView(message, i, i + length));
        i += length;
      case 5:
        final data = ByteData.sublistView(message, i, i + 4);
        visit(number, data.getUint32(0, Endian.little));
        i += 4;
      default:
        throw FormatException('Unsupported wire type ${key & 7}');
    }
  }
}
