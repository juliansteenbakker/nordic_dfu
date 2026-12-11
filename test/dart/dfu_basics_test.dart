import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/src/dart/crc32.dart';
import 'package:nordic_dfu/src/dart/dfu_responses.dart';

import 'dfu_test_utils.dart';

class _Transport extends DfuTransport {
  @override
  Future<DfuConnection> connect(String address, {required Duration timeout}) =>
      throw UnimplementedError();

  @override
  Stream<DfuScanResult> scan({required List<String> serviceUuids}) =>
      const Stream.empty();
}

class _Connection extends Fake implements DfuConnection {
  @override
  final Future<void> disconnected = Completer<void>().future;
}

void main() {
  test('crc32 matches the IEEE check value, also in parts', () {
    final bytes = utf8.encode('123456789');
    expect(crc32(bytes), 0xCBF43926);
    expect(crc32(bytes, crc: crc32(bytes, end: 4), start: 4), 0xCBF43926);
  });

  test('bootloaderAddress adds 1 to the lowest byte without carry', () {
    final transport = _Transport();
    const cases = {
      'AA:BB:CC:DD:EE:10': 'AA:BB:CC:DD:EE:11',
      'AA:BB:CC:DD:EE:FF': 'AA:BB:CC:DD:EE:00',
      'aa:bb:cc:dd:ee:0f': 'aa:bb:cc:dd:ee:10',
      '187723572702975': '187723572702720',
    };
    cases.forEach((address, bootloader) {
      expect(transport.bootloaderAddress(address), bootloader);
    });
    expect(transport.bootloaderAddress('some-web-id'), isNull);
  });

  test('DfuResponses fails a pending wait on a notification error', () async {
    final values = StreamController<Uint8List>();
    final responses = DfuResponses(values.stream, _Connection());

    final next = responses.next(const Duration(seconds: 5));
    values.addError(StateError('notifications failed'));
    await expectLater(next, throwsStateError);

    values.addError(StateError('again'));
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      responses.next(const Duration(seconds: 5)),
      throwsStateError,
    );
    await responses.close();
  });

  test('DfuResponses.clear drops an error nobody waited for', () async {
    final values = StreamController<Uint8List>();
    final responses = DfuResponses(values.stream, _Connection());

    values.addError(StateError('stray'));
    await Future<void>.delayed(Duration.zero);
    responses.clear();

    final next = responses.next(const Duration(seconds: 5));
    values.add(Uint8List.fromList([1]));
    expect(await next, [1]);
    await responses.close();
  });

  test('normalize expands short UUIDs', () {
    expect(DfuUuids.normalize('FE59'), DfuUuids.secureService);
    expect(
      DfuUuids.normalize('{8EC90001-F315-4F60-9FB8-838830DAEA50}'),
      DfuUuids.secureControlPoint,
    );
  });

  group('DfuPackage.fromZip', () {
    test('reads the SoftDevice and bootloader sizes', () {
      final system = testImage(DfuImageType.softdeviceBootloader, 50);
      Map<String, Object?> manifest(Map<String, Object?> sizes) => {
            'manifest': {
              'softdevice_bootloader': {
                'bin_file': 'softdevice_bootloader.bin',
                'dat_file': 'softdevice_bootloader.dat',
                ...sizes,
              },
            },
          };

      final legacy = DfuPackage.fromZip(
        zipPackage(
          [system],
          manifest: manifest({'sd_size': 30, 'bl_size': 20}),
        ),
      ).images.single;
      final secure = DfuPackage.fromZip(
        zipPackage(
          [system],
          manifest: manifest({
            'info_read_only_metadata': {'sd_size': 31, 'bl_size': 19},
          }),
        ),
      ).images.single;

      expect((legacy.softDeviceSize, legacy.bootloaderSize), (30, 20));
      expect((secure.softDeviceSize, secure.bootloaderSize), (31, 19));
    });

    test('orders SoftDevice and bootloader before the application', () {
      final application = testImage(DfuImageType.application, 100);
      final system = testImage(DfuImageType.softdeviceBootloader, 50);
      final package = DfuPackage.fromZip(zipPackage([application, system]));

      expect(package.images.map((i) => i.type), [
        DfuImageType.softdeviceBootloader,
        DfuImageType.application,
      ]);
      expect(package.images.last.firmware, application.firmware);
      expect(package.images.last.initPacket, application.initPacket);
    });

    TypeMatcher<DfuException> dfuError(int error) =>
        isA<DfuException>().having((e) => e.error, 'error', error);

    test('rejects files that are not DFU packages', () {
      expect(
        () => DfuPackage.fromZip(Uint8List.fromList([1, 2, 3])),
        throwsA(dfuError(DfuErrors.fileInvalid)),
      );
      expect(
        () => DfuPackage.fromZip(zipPackage([], manifest: {'other': 1})),
        throwsA(dfuError(DfuErrors.fileTypeUnsupported)),
      );
      expect(
        () => DfuPackage.fromZip(
          zipPackage(
            [],
            manifest: {
              'manifest': {
                'application': {'bin_file': 'app.bin', 'dat_file': 'app.dat'},
              },
            },
          ),
        ),
        throwsA(dfuError(DfuErrors.fileInvalid)),
      );
      expect(
        () => DfuPackage.fromZip(
          zipPackage(
            [testImage(DfuImageType.application, 100)],
            manifest: {
              'manifest': {
                'application': {'bin_file': 'application.bin', 'dat_file': 1},
              },
            },
          ),
        ),
        throwsA(dfuError(DfuErrors.fileInvalid)),
      );
    });

    test('rejects an empty image', () {
      expect(
        () => DfuPackage.fromZip(
          zipPackage([testImage(DfuImageType.application, 0)]),
        ),
        throwsA(dfuError(DfuErrors.fileInvalid)),
      );
    });

    test('points MCUboot packages to SMP', () {
      expect(
        () => DfuPackage.fromZip(zipPackage([], manifest: {'files': []})),
        throwsA(
          dfuError(DfuErrors.fileTypeUnsupported).having(
            (e) => e.message,
            'message',
            contains('SMP'),
          ),
        ),
      );
    });
  });
}
