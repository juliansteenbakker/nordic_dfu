import 'dart:async';
import 'dart:typed_data';

import 'package:fake_dfu_bootloader/init_packet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';

void main() => runApp(const MaterialApp(home: FakeBootloaderPage()));

/// Serves [SecureDfuBootloader] over a real Bluetooth link, so the Dart DFU
/// engine and its transports can be tried against a radio without a Nordic
/// board. The bootloader keeps its state across restarts, like a real one,
/// so resuming can be tested by stopping it mid-transfer.
class FakeBootloaderPage extends StatefulWidget {
  const FakeBootloaderPage({super.key});

  @override
  State<FakeBootloaderPage> createState() => _FakeBootloaderPageState();
}

class _FakeBootloaderPageState extends State<FakeBootloaderPage> {
  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();
  final SecureDfuBootloader _bootloader = SecureDfuBootloader(
    firmwareSizeOf: initPacketFirmwareSize,
  );
  final List<String> _log = [];
  StreamSubscription<GattWrite>? _writes;
  bool _running = false;
  int _firmwareSize = 0;

  @override
  void dispose() {
    unawaited(_writes?.cancel());
    unawaited(_peripheral.stop());
    super.dispose();
  }

  void _addLog(String message) {
    if (!mounted) return;
    setState(() {
      _log.insert(0, message);
      if (_log.length > 200) _log.removeLast();
    });
  }

  Future<void> _start() async {
    await _peripheral.requestPermission();
    await _writes?.cancel();
    _writes = _peripheral.onGattWrite.listen(_onWrite);
    await _peripheral.start(
      advertiseData: const AdvertiseDataCore(
        serviceUuid: DfuUuids.secureService,
        localName: 'DfuTarg',
      ),
      gattServer: const GattServerSettings(
        serviceUuid: DfuUuids.secureService,
        characteristics: [
          GattCharacteristic(
            uuid: DfuUuids.secureControlPoint,
            properties: {
              GattCharacteristicProperty.write,
              GattCharacteristicProperty.notify,
            },
          ),
          GattCharacteristic(
            uuid: DfuUuids.securePacket,
            properties: {GattCharacteristicProperty.writeWithoutResponse},
          ),
        ],
      ),
    );
    setState(() => _running = true);
    _addLog('Advertising as DfuTarg');
  }

  Future<void> _stop() async {
    await _writes?.cancel();
    _writes = null;
    await _peripheral.stop();
    if (mounted) setState(() => _running = false);
  }

  Future<void> _onWrite(GattWrite write) async {
    final uuid = DfuUuids.normalize(write.characteristicUuid);
    final BootloaderOutput output;
    if (uuid == DfuUuids.secureControlPoint) {
      _addLog('Control Point ${_hex(write.data)}');
      output = _bootloader.controlPoint(write.data);
    } else if (uuid == DfuUuids.securePacket) {
      output = _bootloader.packet(write.data);
    } else {
      return;
    }

    final init = _bootloader.executedCommand;
    if (init != null) _firmwareSize = initPacketFirmwareSize(init);
    setState(() {});

    for (final notification in output.notifications) {
      try {
        await _peripheral.sendData(
          notification,
          characteristicUuid: DfuUuids.secureControlPoint,
        );
      } on Object catch (e) {
        _addLog('Notifying failed: $e');
      }
    }

    if (output.reset) {
      final image = _bootloader.installed.last;
      _addLog(
        'Image of ${image.length} bytes installed, CRC32 '
        '${crc32(image).toRadixString(16).padLeft(8, '0')}; restarting',
      );
      // A real bootloader resets here, which drops the link.
      await _stop();
      await Future<void>.delayed(const Duration(seconds: 1));
      await _start();
    }
  }

  static String _hex(Uint8List data) =>
      data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  @override
  Widget build(BuildContext context) {
    final offset = _bootloader.dataOffset;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fake DFU bootloader'),
        actions: [
          IconButton(
            icon: Icon(_running ? Icons.stop : Icons.play_arrow),
            onPressed: _running ? _stop : _start,
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_running ? 'Advertising' : 'Stopped'),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _firmwareSize == 0 ? 0 : offset / _firmwareSize,
            ),
            Text('$offset of $_firmwareSize bytes'),
            const SizedBox(height: 8),
            Text('Installed: ${_bootloader.installed.length} image(s)'),
            const Divider(),
            Expanded(
              child: ListView(
                children: [for (final line in _log) Text(line)],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
