import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';

import 'dfu_test_utils.dart';

const _address = 'C0:FF:EE:00:00:20';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeDfuTransport transport;
  late DartNordicDfu dfu;
  late List<DfuPlatformEvent> events;
  late StreamSubscription<DfuPlatformEvent> subscription;
  late Map<String, Uint8List> files;

  void setUpDevices(List<SimulatedDfuDevice> devices) {
    transport = FakeDfuTransport(devices);
    dfu = DartNordicDfu(
      transport: transport,
      readFile: (path) async => files[path] ?? (throw StateError('missing')),
      retryDelay: Duration.zero,
    );
    events = [];
    subscription = dfu.events.listen(events.add);
  }

  setUp(() => files = {});
  tearDown(() => subscription.cancel());

  Future<String?> start({
    DartParameters parameters = testParameters,
    int? numberOfPackets,
    bool forceDfu = false,
  }) =>
      dfu.startDfu(
        address: _address,
        filePath: 'fw.zip',
        name: null,
        fileInAsset: false,
        forceDfu: forceDfu,
        numberOfPackets: numberOfPackets,
        enableUnsafeExperimentalButtonlessServiceInSecureDfu: false,
        androidParameters: const AndroidParameters(),
        darwinParameters: const DarwinParameters(),
        dartParameters: parameters,
      );

  List<String> names() => events.map((e) => e.name).toList();

  List<String> controlPointWrites() => transport.log
      .where((l) => l.contains(DfuUuids.legacyControlPoint))
      .map((l) => l.split(' ').last)
      .toList();

  Matcher failsWith(int error) => throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', '$error'),
      );

  SimulatedDfuDevice bootloader(LegacyDfuBootloader legacy, {int mtu = 23}) =>
      SimulatedDfuDevice(
        address: _address,
        buttonless: null,
        legacyBootloader: legacy,
        mtu: mtu,
      );

  test('updates a Legacy DFU bootloader in 20-byte packets', () async {
    final legacy = LegacyDfuBootloader();
    setUpDevices([bootloader(legacy, mtu: 247)]);
    final image = testImage(DfuImageType.application, 5000);
    files['fw.zip'] = zipPackage([image]);

    expect(await start(numberOfPackets: 8), _address);

    final installed = legacy.installed.single;
    expect(installed.type, 0x04);
    expect(installed.firmware, image.firmware);
    expect(installed.init, image.initPacket);

    final packets = transport.log
        .where((l) => l.contains(DfuUuids.legacyPacket))
        .map((l) => l.split(' ').last.length ~/ 2);
    expect(packets.reduce((a, b) => a > b ? a : b), 20);
    expect(
      controlPointWrites(),
      ['0104', '0200', '0201', '080800', '03', '04', '05'],
    );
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
  });

  test('switches a Legacy DFU application to its bootloader', () async {
    final legacy = LegacyDfuBootloader();
    final device =
        SimulatedDfuDevice(address: _address, legacyBootloader: legacy);
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 3000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    expect(legacy.installed.single.firmware, image.firmware);
    expect(names(), contains('onEnablingDfuMode'));
    expect(device.connectionCount, 2);
    expect(device.inBootloader, isFalse);
  });

  test('sends the SoftDevice and bootloader, then the application', () async {
    final legacy = LegacyDfuBootloader();
    final device = bootloader(legacy);
    setUpDevices([device]);
    final system = testImage(DfuImageType.softdeviceBootloader, 6000);
    final application = testImage(DfuImageType.application, 2000, seed: 2);
    files['fw.zip'] = zipPackage(
      [system, application],
      manifest: {
        'manifest': {
          'softdevice_bootloader': {
            'bin_file': 'softdevice_bootloader.bin',
            'dat_file': 'softdevice_bootloader.dat',
            'sd_size': 4000,
            'bl_size': 2000,
          },
          'application': {
            'bin_file': 'application.bin',
            'dat_file': 'application.dat',
          },
        },
      },
    );

    await start();

    expect(legacy.installed.map((i) => i.type), [0x03, 0x04]);
    expect(legacy.installed.last.firmware, application.firmware);
    // Start DFU for the system part carries both sizes.
    final sizes = transport.log
        .where((l) => l.contains(DfuUuids.legacyPacket))
        .first
        .split(' ')
        .last;
    expect(sizes, 'a00f0000d007000000000000');
    expect(device.inBootloader, isFalse);
  });

  test('falls back to the protocol of SDK 6.0 and older', () async {
    final legacy = LegacyDfuBootloader(
      version: 0,
      supportsExtendedProtocol: false,
    );
    setUpDevices([bootloader(legacy)]);
    final image = testImage(DfuImageType.application, 2000);
    files['fw.zip'] = zipPackage([image]);

    await start(numberOfPackets: 0);

    expect(legacy.installed.single.firmware, image.firmware);
    // Receipts are forced on for these bootloaders.
    expect(
      controlPointWrites(),
      ['0104', '01', '02', '080a00', '03', '04', '05'],
    );
  });

  test(
      'takes a device without a version that does not switch for the '
      'bootloader', () async {
    final legacy = LegacyDfuBootloader(
      version: 0,
      supportsExtendedProtocol: false,
    );
    final device = bootloader(legacy)
      ..legacyBootloaderHasDeviceInformation = true;
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 2000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    expect(legacy.installed.single.firmware, image.firmware);
  });

  test('takes a device without a version for the bootloader with forceDfu',
      () async {
    final legacy = LegacyDfuBootloader(
      version: 0,
      supportsExtendedProtocol: false,
    );
    final device = bootloader(legacy)
      ..legacyBootloaderHasDeviceInformation = true;
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 2000);
    files['fw.zip'] = zipPackage([image]);

    await start(forceDfu: true);

    expect(legacy.installed.single.firmware, image.firmware);
    expect(names(), isNot(contains('onEnablingDfuMode')));
  });

  test('gives up on a bootloader that stays in an invalid state', () async {
    final legacy = LegacyDfuBootloader()..stuck = true;
    setUpDevices([bootloader(legacy)]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 2000)]);

    await expectLater(
      start(),
      failsWith(DfuErrors.remoteLegacy | 0x02),
    );
    // Three restarts, and no retries as if the link had dropped.
    expect(names().where((n) => n == 'onDeviceConnected'), hasLength(4));
    expect(names().where((n) => n == 'onDeviceDisconnected'), hasLength(1));
  });

  test('resets a bootloader left mid-transfer and starts over', () async {
    final legacy = LegacyDfuBootloader()..inProgress = true;
    final device = bootloader(legacy);
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 2000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    expect(legacy.installed.single.firmware, image.firmware);
    expect(controlPointWrites().take(2), ['0104', '06']);
    expect(device.connectionCount, 2);
  });

  test('restarts a bootloader left mid-transfer without using a retry',
      () async {
    final legacy = LegacyDfuBootloader()..inProgress = true;
    setUpDevices([bootloader(legacy)]);
    final image = testImage(DfuImageType.application, 2000);
    files['fw.zip'] = zipPackage([image]);

    await start(
      parameters: const DartParameters(
        connectionTimeout: Duration(seconds: 1),
        scanTimeout: Duration(milliseconds: 500),
        numberOfRetries: 0,
      ),
    );

    expect(legacy.installed.single.firmware, image.firmware);
  });

  test('aborts while pausing before a restart', () async {
    final legacy = LegacyDfuBootloader()..inProgress = true;
    setUpDevices([bootloader(legacy)]);
    dfu = DartNordicDfu(
      transport: transport,
      readFile: (path) async => files[path]!,
      retryDelay: const Duration(seconds: 30),
    );
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 2000)]);

    final aborted = expectLater(
      start().timeout(const Duration(seconds: 5)),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'DFU_ABORTED'),
      ),
    );
    while (!controlPointWrites().contains('06')) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await dfu.abortDfu(address: _address);

    await aborted;
  });

  test(
    'starts over as soon as a receipt shows lost packets',
    () async {
      final legacy = LegacyDfuBootloader();
      final device = bootloader(legacy);
      var packets = 0;
      device.dropPacket = (_, __) => ++packets == 25;
      setUpDevices([device]);
      final image = testImage(DfuImageType.application, 4000);
      files['fw.zip'] = zipPackage([image]);

      await start(numberOfPackets: 10);

      expect(legacy.installed.single.firmware, image.firmware);
    },
    timeout: const Timeout(Duration(seconds: 10)),
  );

  test('fails when the application does not switch to its bootloader',
      () async {
    final device = SimulatedDfuDevice(
      address: _address,
      legacyBootloader: LegacyDfuBootloader(),
    )..ignoresLegacyJump = true;
    setUpDevices([device]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 500)]);

    await expectLater(start(), failsWith(DfuErrors.deviceDisconnected));
    expect(device.connectionCount, 2);
  });

  test('starts over after losing the link mid-transfer', () async {
    final legacy = LegacyDfuBootloader();
    final device = bootloader(legacy);
    var packets = 0;
    device.dropPacket = (value, _) {
      if (++packets != 60) return false;
      device.dropConnection();
      return true;
    };
    setUpDevices([device]);
    final image = testImage(DfuImageType.application, 4000);
    files['fw.zip'] = zipPackage([image]);

    await start();

    expect(legacy.installed.single.firmware, image.firmware);
    expect(names(), contains('onDeviceDisconnected'));
    expect(controlPointWrites(), contains('06'));
  });

  test('reports a rejected init packet as a remote Legacy error', () async {
    final legacy = LegacyDfuBootloader()..validateInitPacket = (_) => 6;
    setUpDevices([bootloader(legacy)]);
    files['fw.zip'] = zipPackage([testImage(DfuImageType.application, 1000)]);

    await expectLater(start(), failsWith(DfuErrors.remoteLegacy | 6));

    expect(controlPointWrites().last, '06');
    final error = events.lastWhere((e) => e.name == 'onError');
    expect(
      error.values,
      containsPair('errorType', DfuErrorType.dfuRemote.value),
    );
    expect(legacy.installed, isEmpty);
  });

  test('requires an init packet from DFU Version 5 on', () async {
    setUpDevices([bootloader(LegacyDfuBootloader())]);
    final image = testImage(DfuImageType.application, 1000);
    files['fw.zip'] = zipPackage(
      [image],
      manifest: {
        'manifest': {
          'application': {'bin_file': 'application.bin'},
        },
      },
    );

    await expectLater(start(), failsWith(DfuErrors.initPacketRequired));
  });

  test('refuses a SoftDevice and bootloader without their sizes', () async {
    setUpDevices([bootloader(LegacyDfuBootloader())]);
    files['fw.zip'] = zipPackage(
      [testImage(DfuImageType.softdeviceBootloader, 1000)],
    );

    await expectLater(start(), failsWith(DfuErrors.fileInvalid));
  });
}
