@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';
import 'package:nordic_dfu_web/nordic_dfu_web.dart';
import 'package:nordic_dfu_web/src/fetch_firmware.dart';
import 'package:web/web.dart' as web;

import 'fake_web_bluetooth.dart';

const _address = 'C0:FF:EE:00:00:40';
const _bootloader = 'C0:FF:EE:00:00:41';

/// An application image whose init packet the simulated bootloaders accept.
({Uint8List zip, Uint8List firmware}) _package(int size) {
  final firmware = Uint8List.fromList(List.generate(size, (i) => i * 3));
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
  final archive = Archive()
    ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
    ..addFile(ArchiveFile('app.bin', firmware.length, firmware))
    ..addFile(ArchiveFile('app.dat', init.length, init));
  return (
    zip: Uint8List.fromList(ZipEncoder().encode(archive)),
    firmware: firmware,
  );
}

void main() {
  late FakeWebBluetooth bluetooth;
  late WebBluetoothDfuTransport transport;
  late DartNordicDfu dfu;
  late List<String> events;
  late Uint8List zip;

  void setUpDevices(List<SimulatedDfuDevice> devices) {
    bluetooth = FakeWebBluetooth(FakeDfuTransport(devices));
    transport = WebBluetoothDfuTransport(bluetooth: bluetooth.js);
    dfu = DartNordicDfu(
      transport: transport,
      readFile: (_) async => zip,
      retryDelay: Duration.zero,
    );
    events = [];
    dfu.events.listen((e) => events.add(e.name));
  }

  Future<String?> start(String address) => dfu.startDfu(
        address: address,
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
          scanTimeout: Duration(milliseconds: 200),
          numberOfRetries: 2,
        ),
      );

  test('updates a device the user picked in its bootloader', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    setUpDevices([device]);
    final package = _package(5000);
    zip = package.zip;

    bluetooth.nextPick = _address;
    final id = await transport.requestDevice();
    expect(id, _address);
    expect(bluetooth.lastFilter, containsAll(dfuServices));

    expect(await start(id), _address);
    expect(device.bootloader.installed.single, package.firmware);
    expect(events.last, 'onDfuCompleted');
  });

  test('asks the user to pick a bootloader at a new address', () async {
    final device = SimulatedDfuDevice(address: _address);
    setUpDevices([device]);
    final package = _package(3000);
    zip = package.zip;

    bluetooth.nextPick = _address;
    final id = await transport.requestDevice();
    var picks = 0;
    transport.pickBootloader = () async {
      picks++;
      bluetooth.nextPick = _bootloader;
      return await transport.requestDevice(bootloader: true);
    };

    await start(id);

    expect(picks, 1);
    expect(
      bluetooth.lastFilter,
      [DfuUuids.secureService, DfuUuids.legacyService],
    );
    expect(device.bootloader.installed.single, package.firmware);
  });

  test('fails clearly when no bootloader picker is set', () async {
    setUpDevices([SimulatedDfuDevice(address: _address)]);
    zip = _package(1000).zip;

    bluetooth.nextPick = _address;
    final id = await transport.requestDevice();

    await expectLater(
      start(id),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.message,
          'message',
          contains('set pickBootloader'),
        ),
      ),
    );
  });

  test('updates a Legacy DFU application at the same address', () async {
    final legacy = LegacyDfuBootloader();
    setUpDevices([
      SimulatedDfuDevice(address: _address, legacyBootloader: legacy),
    ]);
    final package = _package(2000);
    zip = package.zip;

    bluetooth.nextPick = _address;
    await start(await transport.requestDevice());

    expect(legacy.installed.single.firmware, package.firmware);
  });

  test('fetches a firmware package from a blob URL', () async {
    final bytes = Uint8List.fromList(List.generate(300, (i) => i % 256));
    final url = web.URL.createObjectURL(
      web.Blob([bytes.toJS].toJS),
    );

    expect(await fetchFirmware(url), bytes);
  });
}
