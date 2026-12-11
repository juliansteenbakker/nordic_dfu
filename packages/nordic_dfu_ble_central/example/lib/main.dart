import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_ble_central/flutter_ble_central.dart';
import 'package:nordic_dfu/nordic_dfu.dart';
import 'package:nordic_dfu_ble_central/nordic_dfu_ble_central.dart';
import 'package:nordic_dfu_ble_central_example/src/package_url.dart';

void main() => runApp(const MaterialApp(home: DfuPage()));

/// Lists devices advertising the Secure DFU service, or any device, and
/// updates the one tapped. On the web the user picks devices instead.
class DfuPage extends StatefulWidget {
  const DfuPage({super.key});

  @override
  State<DfuPage> createState() => _DfuPageState();
}

class _DfuPageState extends State<DfuPage> {
  final _central = FlutterBleCentral();
  final Map<String, ScanResult> _devices = {};
  StreamSubscription<ScanResult>? _scan;
  bool _onlyDfu = false;

  String? _updating;
  int? _percent;
  final List<String> _log = [];

  @override
  void initState() {
    super.initState();
    NordicDfuBleCentral.transport.pickBootloader = _pickBootloader;
  }

  @override
  void dispose() {
    NordicDfuBleCentral.transport.pickBootloader = null;
    if (_scan != null) {
      unawaited(_scan!.cancel());
      unawaited(_central.stop());
    }
    super.dispose();
  }

  Future<void> _selectDevice() async {
    final address = await NordicDfuBleCentral.transport.requestDevice(
      services: _onlyDfu ? dfuServices : const [],
    );
    if (address == null || !mounted) return;
    final device = ScanResult(device: BluetoothDevice(address: address));
    setState(() => _devices[address] = device);
  }

  /// On the web, the bootloader of a device without bond sharing comes up
  /// as a new device the user has to pick, which needs a button press.
  Future<String?> _pickBootloader(List<String> services, String? name) async {
    if (!mounted) return null;
    final pick = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: const Text('The device restarted in DFU mode. Select it.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Select'),
          ),
        ],
      ),
    );
    if (pick != true) return null;
    // A named bootloader is told apart from other devices in DFU mode.
    return await NordicDfuBleCentral.transport.requestDevice(
      services: name == null ? services : const [],
      namePrefix: name,
    );
  }

  Future<void> _startScan() async {
    await _stopScan();
    setState(_devices.clear);
    setState(() {
      _scan = _central.onScanResult.listen((result) {
        final address = result.device?.address;
        if (address == null) return;
        setState(() => _devices[address] = result);
      });
    });
    await _central.start(serviceUuids: _onlyDfu ? const ['fe59'] : null);
  }

  Future<void> _stopScan() async {
    final scan = _scan;
    if (scan == null) return;
    setState(() => _scan = null);
    await scan.cancel();
    await _central.stop();
  }

  Future<void> _update(String address) async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      dialogTitle: 'Select a DFU package (.zip)',
    );
    final path = file == null ? null : await packageUrl(file);
    if (path == null || !mounted) return;

    // The DFU transport scans for the bootloader itself.
    await _stopScan();
    setState(() {
      _updating = address;
      _percent = null;
      _log.clear();
    });

    void log(String message) {
      if (mounted) setState(() => _log.insert(0, message));
    }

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
          onProgressChanged: (_, percent, speed, avgSpeed, part, parts) {
            if (mounted) setState(() => _percent = percent);
          },
          onDfuCompleted: (_) => log('Completed'),
          onDfuAborted: (_) => log('Aborted'),
          onError: (_, error, type, message) =>
              log('Error $error (type $type): $message'),
        ),
      );
    } on Exception catch (e) {
      log('$e');
    } finally {
      releasePackageUrl(path);
      if (mounted) setState(() => _updating = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final updating = _updating;
    return Scaffold(
      appBar: AppBar(
        title: const Text('nordic_dfu over flutter_ble_central'),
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
            if (kIsWeb)
              IconButton(
                icon: const Icon(Icons.add),
                tooltip: 'Select device',
                onPressed: _selectDevice,
              )
            else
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
                    title: Text(result.scanRecord?.deviceName ?? 'Unknown'),
                    subtitle: Text(address),
                    trailing: Text('${result.rssi ?? ''} dBm'),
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
