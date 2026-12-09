import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu_linux/nordic_dfu_linux.dart';

void main() => runApp(const MaterialApp(home: DfuPage()));

/// Lists devices advertising the Secure DFU service, or any device, and
/// updates the one tapped.
class DfuPage extends StatefulWidget {
  const DfuPage({super.key});

  @override
  State<DfuPage> createState() => _DfuPageState();
}

class _DfuPageState extends State<DfuPage> {
  final _scanner = BlueZDfuTransport();
  final Map<String, DfuScanResult> _devices = {};
  StreamSubscription<DfuScanResult>? _scan;
  bool _onlyDfu = false;

  String? _updating;
  int? _percent;
  final List<String> _log = [];

  @override
  void dispose() {
    unawaited(_scan?.cancel());
    super.dispose();
  }

  Future<void> _startScan() async {
    await _stopScan();
    setState(_devices.clear);
    final services = _onlyDfu
        ? const [DfuUuids.secureService, DfuUuids.legacyService]
        : const <String>[];
    setState(() {
      _scan = _scanner.scan(serviceUuids: services).listen(
            (result) => setState(() => _devices[result.address] = result),
          );
    });
  }

  Future<void> _stopScan() async {
    final scan = _scan;
    if (scan == null) return;
    setState(() => _scan = null);
    await scan.cancel();
  }

  Future<void> _update(String address) async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      dialogTitle: 'Select a DFU package (.zip)',
    );
    final path = file?.path;
    if (path == null) return;

    // The DFU transport scans for the bootloader itself.
    await _stopScan();
    setState(() {
      _updating = address;
      _percent = null;
      _log.clear();
    });

    void log(String message) => setState(() => _log.insert(0, message));

    try {
      await NordicDfu().startDfu(
        address,
        path,
        dfuEventHandler: DfuEventHandler(
          onDeviceConnecting: (_) => log('Connecting'),
          onDeviceConnected: (_) => log('Connected'),
          onEnablingDfuMode: (_) => log('Switching to the bootloader'),
          onDfuProcessStarted: (_) => log('Sending firmware'),
          onFirmwareValidating: (_) => log('Validating'),
          onDeviceDisconnected: (_) => log('Disconnected'),
          onProgressChanged: (_, percent, speed, avgSpeed, part, parts) =>
              setState(() => _percent = percent),
          onDfuCompleted: (_) => log('Completed'),
          onDfuAborted: (_) => log('Aborted'),
          onError: (_, error, type, message) =>
              log('Error $error (type $type): $message'),
        ),
      );
    } on Exception catch (e) {
      log('$e');
    } finally {
      setState(() => _updating = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final updating = _updating;
    return Scaffold(
      appBar: AppBar(
        title: const Text('nordic_dfu on Linux'),
        actions: [
          if (updating != null)
            TextButton(
              onPressed: () => NordicDfu().abortDfu(address: updating),
              child: const Text('Abort'),
            )
          else ...[
            Row(
              children: [
                const Text('DFU service only'),
                Switch(
                  value: _onlyDfu,
                  onChanged: (value) => setState(() => _onlyDfu = value),
                ),
              ],
            ),
            IconButton(
              icon: Icon(_scan == null ? Icons.search : Icons.stop),
              onPressed: _scan == null ? _startScan : _stopScan,
            ),
          ],
        ],
      ),
      body: updating != null
          ? _progress(updating)
          : ListView(
              children: [
                for (final MapEntry(key: address, value: result)
                    in _devices.entries)
                  ListTile(
                    title: Text(result.name ?? 'Unknown'),
                    subtitle: Text(address),
                    onTap: () => _update(address),
                  ),
              ],
            ),
    );
  }

  Widget _progress(String address) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Updating $address'),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _percent == null ? null : _percent! / 100,
            ),
            const SizedBox(height: 16),
            Expanded(
              child: ListView(children: [for (final line in _log) Text(line)]),
            ),
          ],
        ),
      );
}
