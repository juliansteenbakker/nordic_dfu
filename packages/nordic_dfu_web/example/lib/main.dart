import 'dart:async';
import 'dart:js_interop';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:nordic_dfu/nordic_dfu.dart';
import 'package:nordic_dfu_web/nordic_dfu_web.dart';
import 'package:web/web.dart' as web;

void main() => runApp(const MaterialApp(home: DfuPage()));

/// Picks a device with the browser's picker and updates it.
class DfuPage extends StatefulWidget {
  const DfuPage({super.key});

  @override
  State<DfuPage> createState() => _DfuPageState();
}

class _DfuPageState extends State<DfuPage> {
  final WebBluetoothDfuTransport _transport = NordicDfuWeb.transport;
  String? _device;
  String? _updating;
  int? _percent;
  final List<String> _log = [];

  @override
  void initState() {
    super.initState();
    _transport.pickBootloader = _pickBootloader;
  }

  // The browser shows its picker only in response to a user gesture, so the
  // update waits for the user to press the button in this dialog.
  Future<String?> _pickBootloader() => showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('Select the device in DFU mode'),
          content: const Text(
            'The device restarted in DFU mode and now has a different '
            'address. Select it to continue the update.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final navigator = Navigator.of(context);
                try {
                  final id = await _transport.requestDevice(bootloader: true);
                  navigator.pop(id);
                } on Object {
                  // The user closed the browser's picker; they may try again.
                }
              },
              child: const Text('Select'),
            ),
          ],
        ),
      );

  Future<void> _selectDevice() async {
    try {
      final id = await _transport.requestDevice();
      setState(() => _device = id);
    } on Object catch (e) {
      _show('No device selected: $e');
    }
  }

  Future<void> _update() async {
    final device = _device;
    if (device == null) return;
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (file == null) return;

    final bytes = await file.readAsBytes();
    final url = web.URL.createObjectURL(web.Blob([bytes.toJS].toJS));
    setState(() {
      _updating = device;
      _percent = null;
      _log.clear();
    });

    void log(String message) => setState(() => _log.insert(0, message));

    try {
      await NordicDfu().startDfu(
        device,
        url,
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
      web.URL.revokeObjectURL(url);
      setState(() => _updating = null);
    }
  }

  void _show(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  @override
  Widget build(BuildContext context) {
    final updating = _updating;
    return Scaffold(
      appBar: AppBar(
        title: const Text('nordic_dfu on the web'),
        actions: [
          if (updating != null)
            TextButton(
              onPressed: () => NordicDfu().abortDfu(address: updating),
              child: const Text('Abort'),
            ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                FilledButton(
                  onPressed: updating == null ? _selectDevice : null,
                  child: const Text('Select device'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed:
                      updating == null && _device != null ? _update : null,
                  child: const Text('Update'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(_device == null ? 'No device selected' : 'Device $_device'),
            if (updating != null) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: _percent == null ? null : _percent! / 100,
              ),
            ],
            const SizedBox(height: 16),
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
