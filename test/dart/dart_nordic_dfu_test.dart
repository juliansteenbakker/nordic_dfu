import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';
import 'package:nordic_dfu/src/dart/buttonless_dfu.dart';

import 'dfu_test_utils.dart';

const _address = 'C0:FF:EE:00:00:10';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeDfuTransport transport;
  late DartNordicDfu dfu;
  late List<DfuPlatformEvent> events;
  late StreamSubscription<DfuPlatformEvent> subscription;
  late Map<String, Uint8List> files;

  void setUpDevices(
    List<SimulatedDfuDevice> devices, {
    FakeDfuTransport? fakeTransport,
    DfuFileReader? readFile,
  }) {
    transport = fakeTransport ?? FakeDfuTransport(devices);
    dfu = DartNordicDfu(
      transport: transport,
      readFile: readFile ??
          (path) async => files[path] ?? (throw StateError('missing')),
      retryDelay: Duration.zero,
    );
    events = [];
    subscription = dfu.events.listen(events.add);
  }

  setUp(() => files = {});
  tearDown(() => subscription.cancel());

  Future<String?> start({
    String address = _address,
    DartParameters parameters = testParameters,
    int? numberOfPackets,
  }) =>
      dfu.startDfu(
        address: address,
        filePath: 'fw.zip',
        name: null,
        fileInAsset: false,
        forceDfu: false,
        numberOfPackets: numberOfPackets,
        enableUnsafeExperimentalButtonlessServiceInSecureDfu: false,
        androidParameters: const AndroidParameters(),
        darwinParameters: const DarwinParameters(),
        dartParameters: parameters,
      );

  List<String> names() => events.map((e) => e.name).toList();

  Matcher failsWith(int error) => throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', '$error'),
      );

  test('updates a device that is already in its bootloader', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 10000);
    files['fw.zip'] = zipPackage([image]);

    expect(await start(), _address);

    expect(device.bootloader.installed.single, image.firmware);
    expect(
      names().where((n) => n != 'onProgressChanged'),
      [
        'onDeviceConnecting',
        'onDeviceConnected',
        'onDfuProcessStarting',
        'onDfuProcessStarted',
        'onFirmwareValidating',
        'onDeviceDisconnecting',
        'onDeviceDisconnected',
        'onDfuCompleted',
      ],
    );
    final progress = events.where((e) => e.name == 'onProgressChanged');
    expect(progress.last.values, containsPair('percent', 100));
    expect(progress.last.values, containsPair('deviceAddress', _address));
    expect(events.every((e) => e.address == _address), isTrue);
  });

  test('uses the MTU for the packet size', () async {
    final device =
        SimulatedDfuDevice(address: _address, buttonless: null, mtu: 247);
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 5000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    final packets = transport.log
        .where((l) => l.contains(DfuUuids.securePacket))
        .map((l) => l.split(' ').last.length ~/ 2);
    expect(packets.reduce((a, b) => a > b ? a : b), 244);
    expect(device.bootloader.installed.single, image.firmware);
  });

  test('jumps to the bootloader at address + 1 and finds it by name', () async {
    final device = SimulatedDfuDevice(address: _address);
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 6000);
    files['fw.zip'] = zipPackage([image]);

    await start(
      parameters: const DartParameters(
        dataObjectPreparationDelay: Duration.zero,
        scanTimeout: Duration(milliseconds: 500),
        alternativeAdvertisingName: 'DfuTest',
      ),
    );

    expect(device.bootloader.installed.single, image.firmware);
    expect(names(), contains('onEnablingDfuMode'));
    expect(
      transport.log.any((l) => l.startsWith('C0:FF:EE:00:00:11 ')),
      isTrue,
    );
    expect(device.inBootloader, isFalse);
  });

  test('finds the bootloader by address when it cannot be renamed', () async {
    final device = SimulatedDfuDevice(address: _address)
      ..supportsSettingName = false;
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    await start();

    expect(device.bootloader.installed, hasLength(1));
  });

  test('finds the bootloader by address when the name is too long', () async {
    final device = SimulatedDfuDevice(address: _address);
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    await start(
      parameters: const DartParameters(
        dataObjectPreparationDelay: Duration.zero,
        scanTimeout: Duration(milliseconds: 500),
        alternativeAdvertisingName: 'AVeryLongBootloaderName',
      ),
    );

    expect(device.bootloader.installed, hasLength(1));
    // The name is not sent: opcode 0x02 with its length, 23.
    expect(transport.log.where((l) => l.contains(' 0217')), isEmpty);
  });

  test('keeps the address with bond sharing', () async {
    final device = SimulatedDfuDevice(
      address: _address,
      buttonless: ButtonlessDfuKind.withBonds,
    );
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    await start();

    expect(device.bootloader.installed, hasLength(1));
    expect(transport.log.every((l) => l.startsWith('$_address ')), isTrue);
  });

  test('sends SoftDevice and bootloader, then the application', () async {
    final device = SimulatedDfuDevice(address: _address);
    setUpDevices([device]);
    final system = testImage(DfuImageType.softdeviceBootloader, 9000, seed: 2);
    final application = testImage(DfuImageType.application, 5000, seed: 3);
    files['fw.zip'] = zipPackage([application, system]);

    await start();

    expect(device.bootloader.installed, [
      system.firmware,
      application.firmware,
    ]);
    final parts = events
        .where((e) => e.name == 'onProgressChanged')
        .map((e) => '${e.values!['currentPart']}/${e.values!['partsTotal']}')
        .toSet();
    expect(parts, {'1/2', '2/2'});
    expect(device.inBootloader, isFalse);
  });

  test('sends only the application when the system part is refused', () async {
    final device = SimulatedDfuDevice(
      address: _address,
      bootloader: SecureDfuBootloader(
        validateInitPacket: (init) =>
            init[4] == DfuImageType.softdeviceBootloader.index ? 0x07 : null,
      ),
    );
    setUpDevices([device]);
    final application = testImage(DfuImageType.application, 5000, seed: 3);
    files['fw.zip'] = zipPackage([
      testImage(DfuImageType.softdeviceBootloader, 9000, seed: 2),
      application,
    ]);

    await start();

    expect(device.bootloader.installed, [application.firmware]);
    final parts = events
        .where((e) => e.name == 'onProgressChanged')
        .map((e) => '${e.values!['currentPart']}/${e.values!['partsTotal']}')
        .toSet();
    expect(parts, {'1/1'});
  });

  test('does not skip a system part that fails verification', () async {
    final device = SimulatedDfuDevice(
      address: _address,
      bootloader: SecureDfuBootloader(
        validateInitPacket: (init) =>
            init[4] == DfuImageType.softdeviceBootloader.index ? 0x0C : null,
      ),
    );
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([
      testImage(DfuImageType.softdeviceBootloader, 9000, seed: 2),
      testImage(DfuImageType.application, 5000, seed: 3),
    ]);

    await expectLater(
      start(),
      failsWith(DfuErrors.remoteSecureExtended | 0x0C),
    );
    expect(device.bootloader.installed, isEmpty);
  });

  test('does not skip the system part when creating its object fails',
      () async {
    final device = SimulatedDfuDevice(
      address: _address,
      bootloader: SecureDfuBootloader(maxCommandSize: 40),
    );
    setUpDevices([device]);
    final small = testImage(DfuImageType.softdeviceBootloader, 9000, seed: 2);
    final system = DfuImage(
      type: small.type,
      firmware: small.firmware,
      initPacket:
          Uint8List.fromList([...small.initPacket!, ...List.filled(32, 0)]),
    );
    files['fw.zip'] = zipPackage([
      system,
      testImage(DfuImageType.application, 5000, seed: 3),
    ]);

    await expectLater(start(), failsWith(DfuErrors.remoteSecure | 0x04));
    expect(device.bootloader.installed, isEmpty);
  });

  test('keeps the bootloader address between images it does not see', () async {
    // Longer than the scan, so the bootloader is never seen after a reset.
    final device = SimulatedDfuDevice(address: _address)
      ..rebootDelay = const Duration(milliseconds: 800);
    setUpDevices([device]);
    final system = testImage(DfuImageType.softdeviceBootloader, 9000, seed: 2);
    final application = testImage(DfuImageType.application, 5000, seed: 3);
    files['fw.zip'] = zipPackage([system, application]);

    await start();

    expect(device.bootloader.installed, [
      system.firmware,
      application.firmware,
    ]);
  });

  test('resumes within an object when its last packet is lost', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    var dropped = false;
    // 4096 is not a multiple of 20, so the object ends with a short packet.
    device.dropPacket = (value, offset) {
      if (dropped || offset + value.length != 4096) return false;
      return dropped = true;
    };
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 10000);
    files['fw.zip'] = zipPackage([image]);

    await start(numberOfPackets: 0);

    expect(dropped, isTrue);
    expect(device.bootloader.installed.single, image.firmware);
    // Receipts are switched on after bytes got lost.
    expect(
      transport.log.where((l) => l.endsWith(' 020100')),
      isNotEmpty,
    );
  });

  test('sends an object again when a packet in its middle is lost', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    var dropped = false;
    device.dropPacket = (value, offset) {
      if (dropped || offset < 5000) return false;
      return dropped = true;
    };
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 10000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    expect(device.bootloader.installed.single, image.firmware);
  });

  test('fails after repeated CRC errors', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null)
      ..dropPacket = (value, offset) => offset == 100;
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    await expectLater(start(), failsWith(DfuErrors.crcError));
    expect(names().last, 'onError');
    expect(events.last.values, containsPair('errorType', 0));
  });

  test('reconnects and resumes after an unexpected disconnection', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null)
      ..disconnectAfter = (offset) => offset >= 6000;
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 10000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    expect(device.bootloader.installed.single, image.firmware);
    expect(device.connectionCount, 2);
    final sent = transport.log
        .where((l) => l.contains(DfuUuids.securePacket))
        .map((l) => l.split(' ').last.length ~/ 2)
        .reduce((a, b) => a + b);
    // Only the interrupted object is sent twice.
    expect(sent, lessThan(10000 + 32 + 4096 + 100));
  });

  test('executes a complete object the bootloader already executed', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    var once = true;
    device.disconnectAfter = (offset) {
      if (!once || offset != 4096) return false;
      once = false;
      return true;
    };
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 10000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    expect(device.bootloader.installed.single, image.firmware);
  });

  test('gives up after the configured number of retries', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 10000)]);
    var drops = 0;
    void dropLater() {
      device.disconnectAfter = (offset) {
        if (offset < 1000) return false;
        drops++;
        scheduleMicrotask(dropLater);
        return true;
      };
    }

    dropLater();

    await expectLater(start(), failsWith(DfuErrors.deviceDisconnected));
    expect(drops, testParameters.numberOfRetries + 1);
  });

  test('accepts a bootloader that resets before its last response', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null)
      ..resetBeforeLastResponse = true;
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    expect(await start(), _address);
  });

  test('reports an init packet the bootloader rejects', () async {
    final device = SimulatedDfuDevice(
      address: _address,
      buttonless: null,
      bootloader: SecureDfuBootloader(validateInitPacket: (_) => 0x05),
    );
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    await expectLater(
      start(),
      failsWith(DfuErrors.remoteSecureExtended | 0x05),
    );
    expect(names().sublist(names().length - 2), [
      'onDeviceDisconnected',
      'onError',
    ]);
    expect(events.last.values, containsPair('errorType', 3));
    expect(events.last.values!['message'], 'Firmware version too low');
  });

  test('fails when the device has no DFU service', () async {
    setUpDevices([
      SimulatedDfuDevice(address: _address, buttonless: null)
        ..inBootloader = false,
    ]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 100)]);

    await expectLater(start(), failsWith(DfuErrors.serviceNotFound));
  });

  test('aborts, and a new update resumes', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 20000);
    files['fw.zip'] = zipPackage([image]);

    final first = start();
    await dfu.events.firstWhere(
      (e) =>
          e.name == 'onProgressChanged' && (e.values!['percent']! as int) >= 50,
    );
    await dfu.abortDfu(address: _address);
    await expectLater(
      first,
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'DFU_ABORTED'),
      ),
    );
    expect(names().last, 'onDfuAborted');
    expect(device.bootloader.installed, isEmpty);

    transport.log.clear();
    await start();

    expect(device.bootloader.installed.single, image.firmware);
    final sent = transport.log
        .where((l) => l.contains(DfuUuids.securePacket))
        .map((l) => l.split(' ').last.length ~/ 2)
        .reduce((a, b) => a + b);
    expect(sent, lessThan(image.firmware.length ~/ 2 + 4096));
  });

  test('aborts while waiting for the bootloader to reboot', () async {
    setUpDevices([SimulatedDfuDevice(address: _address)]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    final first = start(
      parameters: const DartParameters(
        dataObjectPreparationDelay: Duration.zero,
        scanTimeout: Duration(seconds: 30),
        rebootTime: Duration(seconds: 30),
      ),
    );
    await dfu.events.firstWhere((e) => e.name == 'onEnablingDfuMode');
    // Past the jump, in the wait for the reboot.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await dfu.abortDfu(address: _address);

    await expectLater(
      first.timeout(const Duration(seconds: 5)),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'DFU_ABORTED'),
      ),
    );
  });

  test('tries to connect again after a failed attempt', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    final failing =
        _FailingTransport([device], const DfuDisconnectedException());
    setUpDevices([], fakeTransport: failing);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    expect(await start(), _address);
    expect(failing.attempts, 2);
    // Retried as a connection attempt, not as a link lost mid-update.
    expect(names().where((n) => n == 'onDeviceConnecting'), hasLength(1));
  });

  test('does not connect again after a refused connection', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    final failing = _FailingTransport(
      [device],
      const DfuConnectionRefusedException(
        DfuErrors.deviceDisconnected,
        'No device was picked',
      ),
    );
    setUpDevices([], fakeTransport: failing);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    await expectLater(start(), failsWith(DfuErrors.deviceDisconnected));
    expect(failing.attempts, 1);
  });

  test('aborts while connecting', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    final hanging = _HangingTransport([device]);
    setUpDevices([], fakeTransport: hanging);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 3000)]);

    final first = start();
    await dfu.events.firstWhere((e) => e.name == 'onDeviceConnecting');
    await Future<void>.delayed(Duration.zero);
    await dfu.abortDfu(address: _address);

    await expectLater(
      first.timeout(const Duration(seconds: 5)),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'DFU_ABORTED'),
      ),
    );
    // The connection that completes late is closed again.
    hanging.release.complete();
    await expectLater(
      hanging.connected.future
          .then((c) => c.disconnected)
          .timeout(const Duration(seconds: 1)),
      completes,
    );
  });

  test('aborts while the firmware file is read', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    final file = Completer<Uint8List>();
    setUpDevices([device], readFile: (_) => file.future);

    final first = start();
    await Future<void>.delayed(Duration.zero);
    await dfu.abortDfu(address: _address);
    file.complete(zipPackage([testImage(DfuImageType.application, 3000)]));

    await expectLater(
      first,
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'DFU_ABORTED'),
      ),
    );
    expect(names(), ['onDfuAborted']);
    expect(device.connectionCount, 0);
  });

  test('refuses a second update of the same device', () async {
    setUpDevices([SimulatedDfuDevice(address: _address, buttonless: null)]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 5000)]);

    final first = start();
    await expectLater(
      start(),
      throwsA(
        isA<PlatformException>()
            .having((e) => e.code, 'code', 'DFU_IN_PROGRESS'),
      ),
    );
    await first;
  });

  test('reports a missing file and an invalid package', () async {
    setUpDevices([SimulatedDfuDevice(address: _address, buttonless: null)]);

    await expectLater(
      start(),
      throwsA(
        isA<PlatformException>()
            .having((e) => e.code, 'code', 'FILE_NOT_FOUND'),
      ),
    );

    files['fw.zip'] = Uint8List.fromList([1, 2, 3]);
    await expectLater(start(), failsWith(DfuErrors.fileInvalid));
    expect(names().last, 'onError');
  });
}

/// A transport whose connections complete only once [release] completes.
class _HangingTransport extends FakeDfuTransport {
  _HangingTransport(super.devices);

  final Completer<void> release = Completer();
  final Completer<DfuConnection> connected = Completer();

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    await release.future;
    final connection = await super.connect(address, timeout: timeout);
    connected.complete(connection);
    return connection;
  }
}

/// A transport whose first connect fails with [error].
class _FailingTransport extends FakeDfuTransport {
  _FailingTransport(super.devices, this.error);

  final Exception error;
  int attempts = 0;

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    if (++attempts == 1) throw error;
    return await super.connect(address, timeout: timeout);
  }
}
