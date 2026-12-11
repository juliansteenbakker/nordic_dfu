import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:nordic_dfu/src/dart/buttonless_dfu.dart';
import 'package:nordic_dfu/src/dart/dfu_package.dart';
import 'package:nordic_dfu/src/dart/dfu_transport.dart';
import 'package:nordic_dfu/src/dart/dfu_uuids.dart';
import 'package:nordic_dfu/src/testing/legacy_dfu_bootloader.dart';
import 'package:nordic_dfu/src/testing/secure_dfu_bootloader.dart';

/// A device for [FakeDfuTransport]: an application with an optional
/// buttonless DFU service, which reboots into a [SecureDfuBootloader], or
/// into [legacyBootloader] when that is given.
class SimulatedDfuDevice {
  /// Creates a device advertising at [address].
  ///
  /// With [buttonless] null the device starts in its bootloader. A Legacy
  /// device offers buttonless DFU through its Legacy DFU service whatever
  /// kind [buttonless] names, and keeps its address in the bootloader.
  SimulatedDfuDevice({
    required this.address,
    this.name = 'Device',
    this.buttonless = ButtonlessDfuKind.withoutBonds,
    SecureDfuBootloader? bootloader,
    this.legacyBootloader,
    this.mtu = 23,
    this.supportsSettingName = true,
  }) : bootloader = bootloader ?? SecureDfuBootloader() {
    inBootloader = buttonless == null;
    if (inBootloader) _bootloaderAddress = address;
  }

  /// The application's address.
  final String address;

  /// The application's advertised name.
  final String name;

  /// The buttonless service of the application, or null for none.
  final ButtonlessDfuKind? buttonless;

  /// The bootloader.
  final SecureDfuBootloader bootloader;

  /// The Legacy DFU bootloader, which replaces [bootloader] when set.
  final LegacyDfuBootloader? legacyBootloader;

  /// The ATT MTU of connections.
  int mtu;

  /// Whether the buttonless service accepts a bootloader name.
  bool supportsSettingName;

  /// Whether the device runs its bootloader rather than the application.
  late bool inBootloader;

  /// Drops a Packet write when this returns true for its bytes and the data
  /// offset before it.
  bool Function(Uint8List value, int offset)? dropPacket;

  /// Drops the link once, when this returns true for the data offset after a
  /// Packet write.
  bool Function(int offset)? disconnectAfter;

  /// Whether the bootloader resets before answering the execute that
  /// completes an image.
  bool resetBeforeLastResponse = false;

  /// Whether the bootloader neither answers nor resets on the execute that
  /// completes an image, while staying connected.
  bool ignoreLastExecute = false;

  /// Whether the image started with an init packet is an application, after which
  /// the device boots the application rather than the bootloader. By
  /// default byte 4 of the init packet holds the `DfuImageType` index.
  bool Function(Uint8List init) bootsApplication =
      (init) => init.length > 4 && init[4] == DfuImageType.application.index;

  /// Whether the Legacy DFU application ignores the request to restart into
  /// its bootloader.
  bool ignoresLegacyJump = false;

  /// Whether the Legacy DFU bootloader serves Device Information too.
  bool legacyBootloaderHasDeviceInformation = false;

  /// Delay before the device advertises again after a reset.
  Duration rebootDelay = const Duration(milliseconds: 20);

  String? _bootloaderName;
  String? _bootloaderAddress;
  bool _rebooting = false;
  _FakeConnection? _connection;
  int _connections = 0;

  /// How often a connection was opened.
  int get connectionCount => _connections;

  /// The address the device advertises at now.
  String get currentAddress =>
      inBootloader ? _bootloaderAddress ?? address : address;

  /// The name the device advertises now.
  String get currentName => inBootloader ? _bootloaderName ?? 'DfuTarg' : name;

  /// Drops the current connection, as if the link was lost.
  void dropConnection() => _connection?._drop();

  Map<String, Set<String>> get _services {
    final legacy = legacyBootloader;
    if (legacy == null) return _secureServices;
    return {
      if (inBootloader || buttonless != null)
        DfuUuids.legacyService: {
          DfuUuids.legacyControlPoint,
          DfuUuids.legacyPacket,
          if (!inBootloader || legacy.version != 0) DfuUuids.legacyVersion,
        },
      if (!inBootloader || legacyBootloaderHasDeviceInformation)
        '0000180a-0000-1000-8000-00805f9b34fb': {
          '00002a29-0000-1000-8000-00805f9b34fb',
        },
    };
  }

  Map<String, Set<String>> get _secureServices => inBootloader
      ? {
          DfuUuids.secureService: {
            DfuUuids.secureControlPoint,
            DfuUuids.securePacket,
          },
        }
      : {
          if (buttonless != null)
            buttonless!.service: {
              buttonless!.characteristic,
            },
          '0000180a-0000-1000-8000-00805f9b34fb': {
            '00002a29-0000-1000-8000-00805f9b34fb',
          },
        };

  void _reboot({required bool toBootloader, String? newAddress}) {
    _connection?._drop();
    _rebooting = true;
    inBootloader = toBootloader;
    if (toBootloader) {
      _bootloaderAddress = newAddress ?? _bootloaderAddress ?? address;
    }
    Timer(rebootDelay, () => _rebooting = false);
  }
}

/// A [DfuTransport] over [SimulatedDfuDevice]s, for testing the DFU engine
/// without Bluetooth.
class FakeDfuTransport extends DfuTransport {
  /// Creates a transport that can reach [devices].
  FakeDfuTransport(this.devices);

  /// The devices in range.
  final List<SimulatedDfuDevice> devices;

  /// Every write, as `address characteristic hex` lines, for assertions.
  final List<String> log = [];

  SimulatedDfuDevice? _at(String address) {
    for (final device in devices) {
      if (!device._rebooting &&
          device.currentAddress.toUpperCase() == address.toUpperCase()) {
        return device;
      }
    }
    return null;
  }

  @override
  Future<DfuConnection> connect(
    String address, {
    required Duration timeout,
  }) async {
    await Future<void>.delayed(Duration.zero);
    final device = _at(address);
    if (device == null) throw StateError('No device at $address');
    device._connection?._drop();
    device._connections++;
    return device._connection = _FakeConnection(this, device, address);
  }

  @override
  Stream<DfuScanResult> scan({required List<String> serviceUuids}) async* {
    final wanted = serviceUuids.map(DfuUuids.normalize).toSet();
    while (true) {
      for (final device in devices) {
        if (device._rebooting) continue;
        if (device._services.keys.any(wanted.contains)) {
          yield DfuScanResult(
            address: device.currentAddress,
            name: device.currentName,
          );
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

class _FakeConnection extends DfuConnection {
  _FakeConnection(this._transport, this._device, this.address)
      : services = _device._services;

  final FakeDfuTransport _transport;
  final SimulatedDfuDevice _device;
  final Completer<void> _disconnected = Completer();
  final Map<String, StreamController<Uint8List>> _subscriptions = {};

  @override
  final String address;

  @override
  final Map<String, Set<String>> services;

  @override
  Future<int> get mtu async => _device.mtu;

  @override
  Future<void> get disconnected => _disconnected.future;

  bool get _connected => !_disconnected.isCompleted;

  void _drop() {
    if (!_connected) return;
    _disconnected.complete();
    for (final controller in _subscriptions.values) {
      unawaited(controller.close());
    }
    if (identical(_device._connection, this)) _device._connection = null;
  }

  void _notify(String characteristic, Uint8List value) {
    final controller = _subscriptions[characteristic];
    if (controller != null && !controller.isClosed) controller.add(value);
  }

  @override
  Future<Stream<Uint8List>> subscribe(DfuCharacteristic characteristic) async {
    _check(characteristic);
    final controller = _subscriptions[characteristic.characteristic] ??=
        StreamController<Uint8List>.broadcast();
    return controller.stream;
  }

  @override
  Future<Uint8List> read(DfuCharacteristic characteristic) async {
    _check(characteristic);
    await Future<void>.delayed(Duration.zero);
    if (characteristic.characteristic != DfuUuids.legacyVersion) {
      throw StateError('${characteristic.characteristic} is not readable');
    }
    final version =
        _device.inBootloader ? _device.legacyBootloader!.version : 1;
    return Uint8List.fromList([version & 0xFF, version >> 8]);
  }

  @override
  Future<void> write(
    DfuCharacteristic characteristic,
    Uint8List value, {
    required bool withoutResponse,
  }) async {
    _check(characteristic);
    final hex = value.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    _transport.log.add('$address ${characteristic.characteristic} $hex');
    await Future<void>.delayed(Duration.zero);
    if (!_connected) throw StateError('Disconnected');

    final uuid = characteristic.characteristic;
    if (uuid == DfuUuids.secureControlPoint) {
      _handleBootloader(_device.bootloader.controlPoint(value), uuid);
    } else if (uuid == DfuUuids.securePacket) {
      final offset = _device.bootloader.dataOffset;
      if (_device.dropPacket?.call(value, offset) ?? false) return;
      _handleBootloader(_device.bootloader.packet(value), uuid);
      final drop = _device.disconnectAfter;
      if (drop != null && drop(_device.bootloader.dataOffset)) {
        _device.disconnectAfter = null;
        _drop();
      }
    } else if (uuid == DfuUuids.legacyControlPoint ||
        uuid == DfuUuids.legacyPacket) {
      _handleLegacy(uuid, value);
    } else {
      _handleButtonless(uuid, value);
    }
  }

  void _handleLegacy(String uuid, Uint8List value) {
    final legacy = _device.legacyBootloader!;
    if (!_device.inBootloader) {
      // The application's only command: restart into the bootloader.
      if (uuid == DfuUuids.legacyControlPoint &&
          !_device.ignoresLegacyJump &&
          value.length == 2 &&
          value[0] == 0x01 &&
          value[1] == 0x04) {
        Timer(const Duration(milliseconds: 1), () {
          _device._reboot(toBootloader: true, newAddress: _device.address);
        });
      }
      return;
    }

    final BootloaderOutput output;
    if (uuid == DfuUuids.legacyControlPoint) {
      output = legacy.controlPoint(value);
    } else {
      if (_device.dropPacket?.call(value, 0) ?? false) return;
      output = legacy.packet(value);
    }
    for (final notification in output.notifications) {
      scheduleMicrotask(
        () => _notify(DfuUuids.legacyControlPoint, notification),
      );
    }
    if (output.reset) {
      // Activating an application boots it; anything else, including a
      // plain reset, restarts the bootloader.
      final application =
          value[0] == 0x05 && legacy.installed.last.type & 4 != 0;
      Timer(const Duration(milliseconds: 1), () {
        _device._reboot(toBootloader: !application);
      });
    }
  }

  void _handleBootloader(BootloaderOutput output, String uuid) {
    if (output.reset && _device.ignoreLastExecute) return;
    final lastResponseLost = output.reset && _device.resetBeforeLastResponse;
    if (!lastResponseLost) {
      for (final notification in output.notifications) {
        scheduleMicrotask(
          () => _notify(DfuUuids.secureControlPoint, notification),
        );
      }
    }
    if (output.reset) {
      // An application image boots the application; a SoftDevice or
      // bootloader image restarts the bootloader.
      final init = _device.bootloader.installedInitPackets.last;
      final application = _device.bootsApplication(init);
      Timer(const Duration(milliseconds: 1), () {
        _device._reboot(toBootloader: !application);
      });
    }
  }

  void _handleButtonless(String uuid, Uint8List value) {
    final kind = _device.buttonless;
    if (kind == null || value.isEmpty) return;
    switch (value[0]) {
      case 0x02:
        if (!_device.supportsSettingName ||
            kind != ButtonlessDfuKind.withoutBonds) {
          _respondButtonless(uuid, 0x02, 0x02);
          return;
        }
        _device._bootloaderName = utf8.decode(value.sublist(2, 2 + value[1]));
        _respondButtonless(uuid, 0x02, 0x01);
      case 0x01:
        _respondButtonless(uuid, 0x01, 0x01);
        Timer(const Duration(milliseconds: 1), () {
          _device._reboot(
            toBootloader: true,
            newAddress: kind.newAddressExpected
                ? _transport.bootloaderAddress(_device.address)
                : _device.address,
          );
        });
      default:
        _respondButtonless(uuid, value[0], 0x02);
    }
  }

  void _respondButtonless(String uuid, int op, int status) {
    final response = Uint8List.fromList([0x20, op, status]);
    scheduleMicrotask(() => _notify(uuid, response));
  }

  void _check(DfuCharacteristic characteristic) {
    if (!_connected) throw StateError('Disconnected');
    if (!has(characteristic)) {
      throw StateError('No characteristic ${characteristic.characteristic}');
    }
  }

  @override
  Future<void> disconnect() async {
    await Future<void>.delayed(Duration.zero);
    _drop();
  }
}
