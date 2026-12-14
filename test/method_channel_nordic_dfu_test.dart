import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu.dart';
import 'package:nordic_dfu/src/method_channel_nordic_dfu.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(
      MethodChannelNordicDfu.methodChannel,
      (call) async {
        calls.add(call);
        return null;
      },
    );
  });

  tearDown(() {
    messenger
      ..setMockMethodCallHandler(MethodChannelNordicDfu.methodChannel, null)
      ..setMockStreamHandler(MethodChannelNordicDfu.eventChannel, null);
  });

  test('startDfu sends every argument the native side reads', () async {
    await MethodChannelNordicDfu().startDfu(
      address: 'AA:BB',
      filePath: 'fw.zip',
      name: 'Device',
      fileInAsset: true,
      forceDfu: true,
      numberOfPackets: 12,
      enableUnsafeExperimentalButtonlessServiceInSecureDfu: true,
      androidParameters: const AndroidParameters(),
      darwinParameters: const DarwinParameters(),
      dartParameters: const DartParameters(),
    );

    expect(calls.single.method, 'startDfu');
    expect(calls.single.arguments, {
      'address': 'AA:BB',
      'filePath': 'fw.zip',
      'name': 'Device',
      'fileInAsset': true,
      'forceDfu': true,
      'numberOfPackets': 12,
      'enableUnsafeExperimentalButtonlessServiceInSecureDfu': true,
      ...const AndroidParameters().toJson(),
      ...const DarwinParameters().toJson(),
    });
  });

  test('abortDfu sends the address, or nothing to abort all', () async {
    final platform = MethodChannelNordicDfu();
    await platform.abortDfu(address: 'AA:BB');
    await platform.abortDfu();

    expect(calls.map((c) => c.method), ['abortDfu', 'abortDfu']);
    expect(calls[0].arguments, {'address': 'AA:BB'});
    expect(calls[1].arguments, <String, dynamic>{});
  });

  test('events reach the handler of their device only', () async {
    messenger.setMockStreamHandler(
      MethodChannelNordicDfu.eventChannel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events
            ..success({'onDfuProcessStarting': 'AA:BB'})
            ..success({'onDfuCompleted': 'CC:DD'})
            ..success({
              'onProgressChanged': {
                'deviceAddress': 'AA:BB',
                'percent': 42,
                'speed': 1.5,
                'avgSpeed': 1.25,
                'currentPart': 1,
                'partsTotal': 2,
              },
            })
            ..success({
              'onError': {
                'deviceAddress': 'AA:BB',
                'error': 4,
                'errorType': 1,
                'message': 'failed',
              },
            })
            ..success('not a map')
            ..success({'onDfuAborted': null});
        },
      ),
    );

    final received = <String>[];
    final dfu = NordicDfu();
    await dfu.startDfu(
      'AA:BB',
      'fw.zip',
      dfuEventHandler: DfuEventHandler(
        onDfuProcessStarting: (address) => received.add('starting $address'),
        onDfuCompleted: (address) => received.add('completed $address'),
        onDfuAborted: (address) => received.add('aborted $address'),
        onProgressChanged: (address, percent, speed, avgSpeed, part, total) =>
            received.add('progress $address $percent $speed $avgSpeed '
                '$part/$total'),
        onError: (address, error, errorType, message) =>
            received.add('error $address $error $errorType $message'),
      ),
    );
    await pumpEventQueue();
    await dfu.dispose();

    expect(received, [
      'starting AA:BB',
      'progress AA:BB 42 1.5 1.25 1/2',
      'error AA:BB 4 1 failed',
    ]);
  });
}
