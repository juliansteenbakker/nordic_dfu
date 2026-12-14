import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';
import 'package:nordic_dfu/src/dart/secure_dfu.dart';

import 'dfu_test_utils.dart';

const _address = 'C0:FF:EE:00:00:10';
const _firstObjectDelay = Duration(milliseconds: 400);

void main() {
  final image = testImage(DfuImageType.application, 9000);
  late SimulatedDfuDevice device;
  late FakeDfuTransport transport;

  setUp(() {
    device = SimulatedDfuDevice(address: _address, buttonless: null);
    transport = FakeDfuTransport([device]);
  });

  // Sends the image and returns, for each data object created, the time
  // until its first packet.
  Future<List<Duration>> send() async {
    final connection = _TimedConnection(
      await transport.connect(_address, timeout: const Duration(seconds: 1)),
    );
    final dfu = SecureDfu(
      connection,
      packetsBeforeReceipt: 0,
      objectDelay: Duration.zero,
      isAborted: () => false,
    );
    await dfu.open();
    try {
      await dfu.sendInitPacket(image.initPacket!, allowResume: true);
      await dfu.sendFirmware(image.firmware, onProgress: (_) {});
    } finally {
      await dfu.close();
    }
    return connection.createToFirstPacket;
  }

  test('fails when the last execute is not answered on a live link', () async {
    device.ignoreLastExecute = true;
    final connection =
        await transport.connect(_address, timeout: const Duration(seconds: 1));
    final dfu = SecureDfu(
      connection,
      packetsBeforeReceipt: 0,
      objectDelay: Duration.zero,
      isAborted: () => false,
      responseTimeout: const Duration(milliseconds: 200),
    );
    await dfu.open();
    await dfu.sendInitPacket(image.initPacket!, allowResume: true);

    await expectLater(
      dfu.sendFirmware(image.firmware, onProgress: (_) {}),
      throwsA(isA<DfuDisconnectedException>()),
    );
    await dfu.close();
  });

  test('without a delay, waits before the object at offset 0 only', () async {
    final waits = await send();

    expect(waits, hasLength(3));
    expect(waits.first, greaterThanOrEqualTo(_firstObjectDelay));
    expect(waits.skip(1), everyElement(lessThan(_firstObjectDelay)));
  });

  test('without a delay, does not wait when resuming at a later object',
      () async {
    device.disconnectAfter = (offset) => offset >= 5000;
    await expectLater(send(), throwsA(anything));

    final waits = await send();

    expect(device.bootloader.installed.single, image.firmware);
    expect(waits, hasLength(1));
    expect(waits.single, lessThan(_firstObjectDelay));
  });
}

/// Records, for each data object created, the time until its first packet.
class _TimedConnection extends DfuConnection {
  _TimedConnection(this._inner);

  final DfuConnection _inner;
  final Stopwatch _sinceCreate = Stopwatch();
  final List<Duration> createToFirstPacket = [];

  @override
  String get address => _inner.address;

  @override
  Map<String, Set<String>> get services => _inner.services;

  @override
  Future<int> get mtu => _inner.mtu;

  @override
  Future<void> get disconnected => _inner.disconnected;

  @override
  Future<Uint8List> read(DfuCharacteristic characteristic) =>
      _inner.read(characteristic);

  @override
  Future<void> write(
    DfuCharacteristic characteristic,
    Uint8List value, {
    required bool withoutResponse,
  }) {
    final uuid = characteristic.characteristic;
    if (uuid == DfuUuids.secureControlPoint &&
        value.length > 1 &&
        value[0] == 0x01 &&
        value[1] == 0x02) {
      _sinceCreate
        ..reset()
        ..start();
    } else if (uuid == DfuUuids.securePacket && _sinceCreate.isRunning) {
      createToFirstPacket.add(_sinceCreate.elapsed);
      _sinceCreate.stop();
    }
    return _inner.write(
      characteristic,
      value,
      withoutResponse: withoutResponse,
    );
  }

  @override
  Future<Stream<Uint8List>> subscribe(DfuCharacteristic characteristic) =>
      _inner.subscribe(characteristic);

  @override
  Future<void> disconnect() => _inner.disconnect();
}
