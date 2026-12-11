import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('dev.steenbakker.nordic_dfu/method');
  const eventChannelName = 'dev.steenbakker.nordic_dfu/event';
  const address = 'AA:BB:CC:DD:EE:FF';

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final running = <String, Completer<String?>>{};

  Future<void> sendEvent(Map<String, Object?> event) async {
    await messenger.handlePlatformMessage(
      eventChannelName,
      const StandardMethodCodec().encodeSuccessEnvelope(event),
      (_) {},
    );
    await pumpEventQueue();
  }

  setUp(() {
    messenger
      ..setMockMethodCallHandler(methodChannel, (call) {
        final address = (call.arguments as Map)['address'] as String;
        if (running.containsKey(address)) {
          throw PlatformException(code: 'DFU_ALREADY_RUNNING');
        }
        return (running[address] = Completer<String?>()).future;
      })
      ..setMockMethodCallHandler(
        const MethodChannel(eventChannelName),
        (_) async => null,
      );
  });

  tearDown(() {
    messenger
      ..setMockMethodCallHandler(methodChannel, null)
      ..setMockMethodCallHandler(const MethodChannel(eventChannelName), null);
  });

  test('a rejected second start keeps the running handler', () async {
    final first = <String>[];
    final second = <String>[];

    final firstResult = NordicDfu().startDfu(
      address,
      'firmware.zip',
      dfuEventHandler: DfuEventHandler(onDfuCompleted: first.add),
    );
    await expectLater(
      NordicDfu().startDfu(
        address,
        'firmware.zip',
        dfuEventHandler: DfuEventHandler(onDfuCompleted: second.add),
      ),
      throwsA(
        isA<PlatformException>()
            .having((e) => e.code, 'code', 'DFU_ALREADY_RUNNING'),
      ),
    );

    await sendEvent({'onDfuCompleted': address});
    running.remove(address)!.complete(address);
    expect(await firstResult, address);

    expect(first, [address]);
    expect(second, isEmpty);
  });

  test('events after the start completes still reach the handler', () async {
    final progress = <String>[];
    final completed = <String>[];

    final result = NordicDfu().startDfu(
      address,
      'firmware.zip',
      dfuEventHandler: DfuEventHandler(
        onDfuProcessStarting: progress.add,
        onDfuCompleted: completed.add,
      ),
    );
    running.remove(address)!.complete(address);
    expect(await result, address);

    await sendEvent({'onDfuProcessStarting': address});
    await sendEvent({'onDfuCompleted': address});
    await sendEvent({'onDfuCompleted': address});

    expect(progress, [address]);
    expect(completed, [address]);
  });

  test('the handler is removed when a start fails', () async {
    final first = <String>[];
    final third = <String>[];

    final firstResult = NordicDfu().startDfu(
      address,
      'firmware.zip',
      dfuEventHandler: DfuEventHandler(onDfuAborted: first.add),
    );
    running.remove(address)!.completeError(
          PlatformException(code: 'DFU_ABORTED'),
        );
    await expectLater(firstResult, throwsA(isA<PlatformException>()));

    await sendEvent({'onDfuAborted': address});
    expect(first, isEmpty);

    final thirdResult = NordicDfu().startDfu(
      address,
      'firmware.zip',
      dfuEventHandler: DfuEventHandler(onDfuAborted: third.add),
    );
    await sendEvent({'onDfuAborted': address});
    expect(third, [address]);

    running.remove(address)!.complete(null);
    await thirdResult;
  });
}
