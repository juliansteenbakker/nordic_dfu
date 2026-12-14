import 'dart:typed_data';

final Uint32List _table = () {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c;
  }
  return table;
}();

/// CRC-32 (IEEE 802.3), as the DFU bootloader computes it.
///
/// Pass the result of an earlier call as [crc] to continue over more bytes.
int crc32(List<int> bytes, {int crc = 0, int start = 0, int? end}) {
  var c = crc ^ 0xFFFFFFFF;
  final stop = end ?? bytes.length;
  for (var i = start; i < stop; i++) {
    c = _table[(c ^ bytes[i]) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}
