import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ble_central/flutter_ble_central.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nordic_dfu/nordic_dfu_platform_interface.dart';
import 'package:nordic_dfu/nordic_dfu_testing.dart';
import 'package:nordic_dfu_ble_central/nordic_dfu_ble_central.dart';

/// `FlutterBleCentral` as the Windows plugin behaves, over simulated devices:
/// decimal addresses, connect resolving before the link is up, and a dropped
/// link staying registered until it is disconnected.
class _SimulatedCentral extends Fake implements FlutterBleCentral {
  _SimulatedCentral(this._devices);

  final FakeDfuTransport _devices;
  final Map<String, DfuConnection> _connections = {};
  final List<String> calls = [];

  final _states = StreamController<ConnectionStateChange>.broadcast();
  final _values = StreamController<CharacteristicValue>.broadcast();
  final _scan = StreamController<ScanResult>.broadcast();
  StreamSubscription<DfuScanResult>? _scanning;

  bool refuseConnection = false;

  /// Completes [connect] only once this completes, when set.
  Completer<void>? connectGate;

  /// Thrown by [disconnect] for an unknown device, like BlueZ's D-Bus errors.
  Exception? unknownDeviceError;

  /// Called by [discoverServices].
  void Function(String address)? onDiscover;

  /// Completes [discoverServices] only once this completes, when set.
  Completer<void>? discoverGate;

  /// The timeout of the last [connect], in seconds.
  int? connectTimeout;

  /// Reported by [getBondState].
  BondState bondState = BondState.none;

  /// Thrown by [requestConnectionPriority].
  Exception priorityError = PlatformException(code: 'unsupported');

  CentralBluetoothState scanState = CentralBluetoothState.ready;

  @override
  Stream<ConnectionStateChange> get onConnectionStateChanged => _states.stream;

  @override
  Stream<CharacteristicValue> get onCharacteristicValueChanged =>
      _values.stream;

  @override
  Stream<ScanResult> get onScanResult => _scan.stream;

  @override
  Future<void> connect({
    required String address,
    bool autoConnect = false,
    int timeout = 15,
  }) async {
    calls.add('connect $address');
    connectTimeout = timeout;
    await connectGate?.future;
    if (_connections.containsKey(address)) {
      throw PlatformException(code: 'CONNECTION_ERROR');
    }
    if (refuseConnection) return;
    final connection = await _devices.connect(
      address,
      timeout: const Duration(seconds: 1),
    );
    _connections[address] = connection;
    unawaited(
      connection.disconnected.then(
        (_) => _states.add(
          ConnectionStateChange(
            address: address,
            state: GattConnectionState.disconnected,
          ),
        ),
      ),
    );
    scheduleMicrotask(
      () => _states.add(
        ConnectionStateChange(
          address: address,
          state: GattConnectionState.connected,
        ),
      ),
    );
  }

  @override
  Future<void> disconnect(String address) async {
    calls.add('disconnect $address');
    final connection = _connections.remove(address);
    if (connection == null) {
      throw unknownDeviceError ?? PlatformException(code: 'DISCONNECT_ERROR');
    }
    await connection.disconnect();
  }

  DfuConnection _connection(String address) =>
      _connections[address] ?? (throw PlatformException(code: 'NOT_CONNECTED'));

  @override
  Future<List<GattService>> discoverServices(String address) async {
    onDiscover?.call(address);
    await discoverGate?.future;
    await pumpEventQueue();
    return _services(address);
  }

  List<GattService> _services(String address) => [
        for (final MapEntry(key: service, value: characteristics)
            in _connection(address).services.entries)
          GattService(
            uuid: service.toUpperCase(),
            isPrimary: true,
            characteristics: [
              for (final uuid in characteristics)
                GattCharacteristic(
                  uuid: uuid,
                  serviceUuid: service,
                  properties: GattCharacteristicProperties(),
                ),
            ],
          ),
      ];

  @override
  Future<int> requestMtu({required String address, required int mtu}) =>
      _connection(address).mtu;

  @override
  Future<void> requestConnectionPriority({
    required String address,
    required ConnectionPriority priority,
  }) async =>
      throw priorityError;

  @override
  Future<void> setCharacteristicNotification({
    required String address,
    required String serviceUuid,
    required String characteristicUuid,
    required bool enable,
  }) async {
    final values = await _connection(address).subscribe(
      (service: serviceUuid, characteristic: characteristicUuid),
    );
    values.listen(
      (value) => _values.add(
        CharacteristicValue(
          address: address,
          serviceUuid: serviceUuid,
          characteristicUuid: characteristicUuid.toUpperCase(),
          value: value,
        ),
      ),
    );
  }

  @override
  Future<Uint8List> readCharacteristic({
    required String address,
    required String serviceUuid,
    required String characteristicUuid,
  }) async {
    try {
      return await _connection(address)
          .read((service: serviceUuid, characteristic: characteristicUuid));
    } on Object catch (e) {
      throw PlatformException(code: 'READ_ERROR', message: '$e');
    }
  }

  @override
  Future<void> writeCharacteristic({
    required String address,
    required String serviceUuid,
    required String characteristicUuid,
    required Uint8List value,
    bool withoutResponse = false,
  }) async {
    try {
      await _connection(address).write(
        (service: serviceUuid, characteristic: characteristicUuid),
        value,
        withoutResponse: withoutResponse,
      );
    } on Object catch (e) {
      throw PlatformException(code: 'WRITE_ERROR', message: '$e');
    }
  }

  @override
  Future<CentralBluetoothState> start({
    ScanSettings? scanSettings,
    List<String>? serviceUuids,
  }) async {
    calls.add('start ${serviceUuids?.join(',')}');
    if (scanState != CentralBluetoothState.ready) return scanState;
    _scanning = _devices.scan(serviceUuids: serviceUuids ?? []).listen(
          (r) => _scan.add(
            ScanResult(
              device: BluetoothDevice(address: r.address),
              scanRecord: ScanRecord(deviceName: r.name),
            ),
          ),
        );
    return CentralBluetoothState.ready;
  }

  @override
  Future<BondState> getBondState(String address) async => bondState;

  @override
  Future<void> removeBond(String address) async {
    calls.add('removeBond $address');
  }

  @override
  Future<CentralBluetoothState> stop() async {
    calls.add('stop');
    await _scanning?.cancel();
    return CentralBluetoothState.ready;
  }
}

// 0xC0FFEE000010
const _address = '212205442170896';

Uint8List _package(int size) {
  final random = Random(1);
  final init = Uint8List(32);
  ByteData.sublistView(init).setUint32(0, size, Endian.little);
  init[4] = DfuImageType.application.index;
  final firmware = Uint8List.fromList(
    List.generate(size, (_) => random.nextInt(256)),
  );
  final manifest = utf8.encode(
    jsonEncode({
      'manifest': {
        'application': {'bin_file': 'app.bin', 'dat_file': 'app.dat'},
      },
    }),
  );
  final archive = Archive()
    ..addFile(ArchiveFile('app.bin', firmware.length, firmware))
    ..addFile(ArchiveFile('app.dat', init.length, init))
    ..addFile(ArchiveFile('manifest.json', manifest.length, manifest));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizeAddress turns a MAC address into the decimal form', () {
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: _SimulatedCentral(FakeDfuTransport([])),
    );
    expect(transport.normalizeAddress('C0:FF:EE:00:00:10'), _address);
    expect(transport.normalizeAddress(_address), _address);
  });

  test('connect clears a stale link and gives up after the timeout', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    )..refuseConnection = true;
    final transport = FlutterBleCentralTransport(
      central: central,
      addressFormat: DeviceAddressFormat.decimal,
    );

    await expectLater(
      transport.connect(_address, timeout: const Duration(milliseconds: 50)),
      throwsA(isA<TimeoutException>()),
    );
    expect(central.calls, [
      'disconnect $_address',
      'connect $_address',
      'disconnect $_address',
    ]);
  });

  test('connect ignores any error clearing a stale link', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    )..unknownDeviceError = Exception('org.bluez.Error.UnknownObject');
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
      mtuSettleTime: Duration.zero,
    );

    final connection = await transport.connect(
      _address,
      timeout: const Duration(seconds: 1),
    );
    expect(central.calls, ['disconnect $_address', 'connect $_address']);
    await connection.disconnect();
    await connection.disconnect();
  });

  test('connect gives up when connecting itself takes too long', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    )..connectGate = Completer();
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
    );

    await expectLater(
      transport.connect(_address, timeout: const Duration(milliseconds: 50)),
      throwsA(isA<TimeoutException>()),
    );
    expect(central.calls.last, 'disconnect $_address');
    // Connecting completes late; the link it brings up is dropped.
    central.connectGate!.complete();
    await pumpEventQueue();
    expect(central.calls, [
      'disconnect $_address',
      'connect $_address',
      'disconnect $_address',
      'disconnect $_address',
    ]);
    expect(central._connections, isEmpty);
  });

  test('a late connect leaves the link to a newer connect', () async {
    final first = Completer<void>();
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    )..connectGate = first;
    final transport = FlutterBleCentralTransport(central: central);

    await expectLater(
      transport.connect(_address, timeout: const Duration(milliseconds: 50)),
      throwsA(isA<TimeoutException>()),
    );
    central.connectGate = Completer();
    final second = transport.connect(
      _address,
      timeout: const Duration(milliseconds: 200),
    );
    await pumpEventQueue();
    final calls = central.calls.length;

    first.complete();
    await pumpEventQueue();
    expect(central.calls.skip(calls), isEmpty);

    await expectLater(second, throwsA(isA<TimeoutException>()));
  });

  test('connect gives up when service discovery takes too long', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    )..discoverGate = Completer();
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
    );

    await expectLater(
      transport.connect(_address, timeout: const Duration(milliseconds: 200)),
      throwsA(isA<TimeoutException>()),
    );
    expect(central._connections, isEmpty);
  });

  test('ignores a connection priority the plugin does not implement', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    )..priorityError = MissingPluginException();
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
      mtuSettleTime: Duration.zero,
    );

    final connection = await transport.connect(
      _address,
      timeout: const Duration(seconds: 1),
    );
    await connection.requestHighConnectionPriority();
    await connection.disconnect();
  });

  test('sees the link drop during service discovery', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    final central = _SimulatedCentral(FakeDfuTransport([device]))
      ..onDiscover = (_) => device.dropConnection();
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
      mtuSettleTime: Duration.zero,
    );

    final connection = await transport.connect(
      _address,
      timeout: const Duration(seconds: 1),
    );
    await expectLater(
      connection.disconnected.timeout(const Duration(seconds: 1)),
      completes,
    );
  });

  test('scan fails when Bluetooth is off', () async {
    final central = _SimulatedCentral(FakeDfuTransport([]))
      ..scanState = CentralBluetoothState.turnedOff;
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
    );

    await expectLater(
      transport.scan(serviceUuids: [DfuUuids.secureService]).first,
      throwsStateError,
    );
  });

  test('scan fails for an update joining a scan that could not start',
      () async {
    final central = _SimulatedCentral(FakeDfuTransport([]))
      ..scanState = CentralBluetoothState.turnedOff;
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
    );

    final first = transport.scan(serviceUuids: [DfuUuids.secureService]).listen(
      (_) {},
      onError: (Object _) {},
    );
    await pumpEventQueue();

    await expectLater(
      transport
          .scan(serviceUuids: [DfuUuids.secureService])
          .first
          .timeout(const Duration(seconds: 1)),
      throwsStateError,
    );
    await first.cancel();
  });

  test('updates a device through buttonless DFU', () async {
    final device = SimulatedDfuDevice(address: _address, mtu: 185);
    final central = _SimulatedCentral(FakeDfuTransport([device]));
    final dfu = DartNordicDfu(
      transport: FlutterBleCentralTransport(
        addressFormat: DeviceAddressFormat.decimal,
        central: central,
        mtuSettleTime: Duration.zero,
      ),
      readFile: (_) async => _package(9000),
      retryDelay: Duration.zero,
    );
    final events = <String>[];
    final subscription = dfu.events.listen((e) => events.add(e.name));

    final result = await dfu.startDfu(
      address: 'C0:FF:EE:00:00:10',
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
      ),
    );
    await subscription.cancel();

    expect(result, 'C0:FF:EE:00:00:10');
    expect(device.bootloader.installed.single, hasLength(9000));
    expect(events, contains('onEnablingDfuMode'));
    expect(events.last, 'onDfuCompleted');
    // The bootloader was found by scanning and reached at address + 1.
    expect(central.calls, contains('start ${dfuServices.join(',')}'));
    expect(central.calls, contains('stop'));
    expect(central.calls, contains('connect ${0xC0FFEE000011}'));
  });

  test('normalizeAddress keeps the colon form BlueZ reports', () {
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.colonHex,
      central: _SimulatedCentral(FakeDfuTransport([])),
    );
    expect(
      transport.normalizeAddress('c0:ff:ee:00:00:10'),
      'C0:FF:EE:00:00:10',
    );
    expect(transport.normalizeAddress(_address), 'C0:FF:EE:00:00:10');
    expect(
      transport.bootloaderAddress('C0:FF:EE:00:00:10'),
      'C0:FF:EE:00:00:11',
    );
  });

  Future<void> reconnect(_SimulatedCentral central) async {
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.colonHex,
      central: central,
      mtuSettleTime: Duration.zero,
    );
    for (var i = 0; i < 2; i++) {
      final connection = await transport.connect(
        'C0:FF:EE:00:00:10',
        timeout: const Duration(seconds: 1),
      );
      await connection.disconnect();
    }
  }

  test('removes an unbonded device from BlueZ before connecting again',
      () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: 'C0:FF:EE:00:00:10')]),
    );
    await reconnect(central);

    expect(
      central.calls
          .where((c) => c.startsWith('removeBond') || c.startsWith('connect')),
      [
        'connect C0:FF:EE:00:00:10',
        'removeBond C0:FF:EE:00:00:10',
        'connect C0:FF:EE:00:00:10',
      ],
    );
  });

  test('keeps a bonded device in BlueZ', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: 'C0:FF:EE:00:00:10')]),
    )..bondState = BondState.bonded;
    await reconnect(central);

    expect(central.calls.where((c) => c.startsWith('removeBond')), isEmpty);
  });

  test('rounds the connect timeout up to whole seconds', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    );
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
      mtuSettleTime: Duration.zero,
    );

    final connection = await transport.connect(
      _address,
      timeout: const Duration(milliseconds: 2500),
    );
    await connection.disconnect();
    expect(central.connectTimeout, 3);
  });

  test('scans again for an update joining once Bluetooth is back', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    )..scanState = CentralBluetoothState.turnedOff;
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
    );

    final first = transport.scan(serviceUuids: [DfuUuids.secureService]).listen(
      (_) {},
      onError: (Object _) {},
    );
    await pumpEventQueue();
    central.scanState = CentralBluetoothState.ready;

    final found = await transport
        .scan(serviceUuids: [DfuUuids.secureService])
        .first
        .timeout(const Duration(seconds: 1));
    expect(found.address, _address);
    await first.cancel();
  });

  test('shares one scan between updates', () async {
    // A scan of the fake only ends once it has something to report.
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    );
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
    );

    final first =
        transport.scan(serviceUuids: [DfuUuids.secureService]).listen((_) {});
    final second =
        transport.scan(serviceUuids: [DfuUuids.legacyService]).listen((_) {});
    await pumpEventQueue();
    await first.cancel();
    expect(central.calls.where((c) => c.startsWith('start')), hasLength(1));
    expect(central.calls, isNot(contains('stop')));

    await second.cancel();
    expect(central.calls.last, 'stop');
  });

  Future<String?> startWeb(DartNordicDfu dfu) => dfu.startDfu(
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
        ),
      );

  test('asks the user for the bootloader on the web', () async {
    final device = SimulatedDfuDevice(address: _address);
    final central = _SimulatedCentral(FakeDfuTransport([device]));
    final picks = <List<String>>[];
    final names = <String?>[];
    final dfu = DartNordicDfu(
      transport: FlutterBleCentralTransport(
        addressFormat: DeviceAddressFormat.browserId,
        central: central,
        pickBootloader: (services, name) async {
          picks.add(services);
          names.add(name);
          // The browser lists the bootloader once it advertises.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return '${0xC0FFEE000011}';
        },
      ),
      readFile: (_) async => _package(3000),
      retryDelay: Duration.zero,
    );

    expect(await startWeb(dfu), _address);

    expect(device.bootloader.installed.single, hasLength(3000));
    expect(picks, [dfuServices]);
    // The name the bootloader was given, so the user can tell it apart.
    expect(names.single, startsWith('Dfu'));
    expect(central.calls.where((c) => c.startsWith('start')), isEmpty);
  });

  test('asks again for a bootloader that cannot be connected to', () async {
    final device = SimulatedDfuDevice(address: _address);
    final central = _SimulatedCentral(FakeDfuTransport([device]));
    final picked = ['1', '${0xC0FFEE000011}'];
    var picks = 0;
    final dfu = DartNordicDfu(
      transport: FlutterBleCentralTransport(
        addressFormat: DeviceAddressFormat.browserId,
        central: central,
        pickBootloader: (_, __) async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return picked[picks++];
        },
      ),
      readFile: (_) async => _package(3000),
      retryDelay: Duration.zero,
    );

    expect(await startWeb(dfu), _address);
    expect(picks, 2);
  });

  test('fails at once when the user closes the bootloader picker', () async {
    final central = _SimulatedCentral(
      FakeDfuTransport([SimulatedDfuDevice(address: _address)]),
    );
    var picks = 0;
    final dfu = DartNordicDfu(
      transport: FlutterBleCentralTransport(
        addressFormat: DeviceAddressFormat.browserId,
        central: central,
        pickBootloader: (_, __) async {
          picks++;
          return null;
        },
      ),
      readFile: (_) async => _package(3000),
      retryDelay: Duration.zero,
    );

    await expectLater(
      startWeb(dfu),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', '4096')),
    );
    expect(picks, 1);
  });

  test('reports the link dropping', () async {
    final device = SimulatedDfuDevice(address: _address, buttonless: null);
    final central = _SimulatedCentral(FakeDfuTransport([device]));
    final transport = FlutterBleCentralTransport(
      addressFormat: DeviceAddressFormat.decimal,
      central: central,
      mtuSettleTime: Duration.zero,
    );

    final connection = await transport.connect(
      _address,
      timeout: const Duration(seconds: 1),
    );
    const controlPoint = (
      service: DfuUuids.secureService,
      characteristic: DfuUuids.secureControlPoint,
    );
    expect(connection.has(controlPoint), isTrue);

    device.dropConnection();
    await connection.disconnected;
    await pumpEventQueue();
    // The registration is cleared, so a new connect is not refused.
    expect(central.calls.last, 'disconnect $_address');
    await transport.connect(_address, timeout: const Duration(seconds: 1));
  });
}
