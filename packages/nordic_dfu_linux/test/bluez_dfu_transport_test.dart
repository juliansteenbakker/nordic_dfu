// package:dbus authenticates to the bus with the Unix user id, which only
// works on Linux.
@TestOn('linux')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';
import 'package:nordic_dfu_linux/nordic_dfu_linux.dart';

import 'mock_bluez.dart';

const _address = 'C0:FF:EE:00:00:30';

/// An application image whose init packet the simulated bootloaders accept.
({Uint8List zip, Uint8List firmware}) _package(int size) {
  final firmware = Uint8List.fromList(List.generate(size, (i) => i * 7));
  final init = Uint8List(32);
  ByteData.sublistView(init).setUint32(0, size, Endian.little);
  init[4] = DfuImageType.application.index;
  final manifest = utf8.encode(
    jsonEncode({
      'manifest': {
        'application': {'bin_file': 'app.bin', 'dat_file': 'app.dat'},
      },
    }),
  );
  return (
    zip:
        _zip({'manifest.json': manifest, 'app.bin': firmware, 'app.dat': init}),
    firmware: firmware,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockBlueZ bluez;
  late DartNordicDfu dfu;
  late List<String> events;
  late Uint8List zip;

  Future<void> setUpDevices(List<SimulatedDfuDevice> devices) async {
    bluez = await MockBlueZ.start(FakeDfuTransport(devices));
    dfu = DartNordicDfu(
      transport: BlueZDfuTransport(bus: bluez.connect()),
      readFile: (_) async => zip,
      retryDelay: Duration.zero,
    );
    events = [];
    dfu.events.listen((e) => events.add(e.name));
  }

  tearDown(() => bluez.close());

  Future<String?> start() => dfu.startDfu(
        address: _address,
        filePath: 'fw.zip',
        name: null,
        fileInAsset: false,
        forceDfu: false,
        numberOfPackets: null,
        enableUnsafeExperimentalButtonlessServiceInSecureDfu: false,
        androidParameters: const AndroidParameters(),
        darwinParameters: const DarwinParameters(),
        dartParameters: const DartParameters(
          dataObjectPreparationDelay: Duration.zero,
          connectionTimeout: Duration(seconds: 2),
          scanTimeout: Duration(seconds: 2),
          numberOfRetries: 2,
        ),
      );

  test('updates through buttonless DFU at an incremented address', () async {
    final device = SimulatedDfuDevice(address: _address, mtu: 247);
    await setUpDevices([device]);
    final package = _package(6000);
    zip = package.zip;

    expect(await start(), _address);

    expect(device.bootloader.installed.single, package.firmware);
    expect(events, containsAllInOrder(['onEnablingDfuMode', 'onDfuCompleted']));
    expect(device.inBootloader, isFalse);
  });

  test('updates a Legacy DFU application', () async {
    final legacy = LegacyDfuBootloader();
    final device = SimulatedDfuDevice(
      address: _address,
      legacyBootloader: legacy,
    );
    await setUpDevices([device]);
    final package = _package(3000);
    zip = package.zip;

    await start();

    expect(legacy.installed.single.firmware, package.firmware);
  });

  test('resumes after the link drops', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null)
      ..disconnectAfter = (offset) => offset >= 4096;
    await setUpDevices([device]);
    final package = _package(9000);
    zip = package.zip;

    await start();

    expect(device.bootloader.installed.single, package.firmware);
    expect(events, contains('onDeviceDisconnected'));
    expect(device.connectionCount, 2);
  });
}

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final MapEntry(key: name, value: data) in files.entries) {
    archive.addFile(ArchiveFile(name, data.length, data));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
