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
  // Starting or stopping; the button waits for it.
  bool _busy = false;
  // Set by the stop button, so the restart after an image does not undo it.
  bool _stopRequested = false;
  int _firmwareSize = 0;
  Uint8List? _sizedCommand;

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

  Future<void> _onStartPressed() async {
    _stopRequested = false;
    await _start();
  }

  Future<void> _onStopPressed() async {
    _stopRequested = true;
    await _stop();
  }

  Future<void> _start() async {
    if (_busy || _running || !mounted) return;
    setState(() => _busy = true);
    try {
      final permission = await _peripheral.requestPermission();
      if (permission != PeripheralBluetoothState.granted &&
          permission != PeripheralBluetoothState.ready) {
        _addLog('Bluetooth permission: ${permission.name}');
        return;
      }
      await _writes?.cancel();
      _writes = _peripheral.onGattWrite.listen(_onWrite);
      final state = await _advertise();
      if (state != PeripheralBluetoothState.ready) {
        await _writes?.cancel();
        _writes = null;
        _addLog('Not advertising: ${state.name}');
        return;
      }
      if (mounted) setState(() => _running = true);
      _addLog('Advertising the Secure DFU service');
    } on Object catch (e) {
      await _writes?.cancel();
      _writes = null;
      _addLog('Starting failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<PeripheralBluetoothState> _advertise() {
    // Android leaves localName out, and the phone's name may not fit next to
    // the 128-bit service UUID, so the advertisement carries the UUID only.
    return _peripheral.start(
      advertiseData: const AdvertiseDataCore(
        serviceUuid: DfuUuids.secureService,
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
    if (!identical(init, _sizedCommand)) {
      _sizedCommand = init;
      _firmwareSize = init == null ? 0 : initPacketFirmwareSize(init);
    }
    // Every Control Point request, and every 4 KB of data.
    if (mounted &&
        (uuid == DfuUuids.secureControlPoint ||
            _bootloader.dataOffset % 4096 < write.data.length)) {
      setState(() {});
    }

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
      _firmwareSize = 0;
      _sizedCommand = null;
      // sendData only queues the notification; stopping at once would drop
      // the response to the last Execute.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // A real bootloader resets here, which drops the link.
      await _stop();
      await Future<void>.delayed(const Duration(seconds: 1));
      if (!mounted || _stopRequested) return;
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
            onPressed: _busy
                ? null
                : _running
                    ? _onStopPressed
                    : _onStartPressed,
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
