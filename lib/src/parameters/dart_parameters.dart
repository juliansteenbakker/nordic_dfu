/// Parameters for the platforms that run DFU in Dart: Windows, Linux and web.
class DartParameters {
  /// Creates [DartParameters].
  const DartParameters({
    this.packetReceiptNotificationParameter = 12,
    this.dataObjectPreparationDelay = const Duration(milliseconds: 400),
    this.numberOfRetries = 10,
    this.connectionTimeout = const Duration(seconds: 15),
    this.scanTimeout = const Duration(seconds: 10),
    this.rebootTime = Duration.zero,
    this.alternativeAdvertisingNameEnabled = true,
    this.alternativeAdvertisingName,
    this.disableResume = false,
    this.forceScanningForNewAddressInLegacyDfu = false,
  });

  /// Number of packets sent before the target must confirm what it received;
  /// 0 disables these receipts. `numberOfPackets` of `startDfu` overrides it.
  ///
  /// Receipts pace the transfer, so the target's buffer cannot overflow. When
  /// bytes still get lost, the library falls back to a receipt per packet.
  final int packetReceiptNotificationParameter;

  /// Delay after creating each Secure DFU data object, before sending its
  /// data. DFU bootloaders from SDK 15 and 16 need about 400 ms to prepare
  /// the flash, and lose packets without it. With [Duration.zero] the first
  /// object still waits 400 ms, as on Android and iOS.
  final Duration dataObjectPreparationDelay;

  /// How often DFU is restarted after an unexpected disconnection. A restart
  /// resumes where the transfer stopped.
  final int numberOfRetries;

  /// How long connecting may take.
  final Duration connectionTimeout;

  /// How long to scan for the bootloader after the device reboots into it.
  final Duration scanTimeout;

  /// Time the device needs to reboot into the bootloader, waited before
  /// scanning for it.
  final Duration rebootTime;

  /// Whether to give the bootloader a unique name before a buttonless jump
  /// without bond sharing, so it can be found by name as well as by address.
  /// Only bootloaders from SDK 14 on support it; older ones are found by
  /// address alone.
  final bool alternativeAdvertisingNameEnabled;

  /// The name for [alternativeAdvertisingNameEnabled]; at most 20 bytes.
  /// Defaults to `Dfu` and five random digits.
  final String? alternativeAdvertisingName;

  /// Whether to send a Secure DFU init packet again even when the target
  /// already has it from an interrupted update.
  final bool disableResume;

  /// Whether to scan for the Legacy DFU bootloader at a new address after a
  /// buttonless jump, instead of reconnecting to the same address. Needed for
  /// bootloaders that change address, which the library can't detect.
  final bool forceScanningForNewAddressInLegacyDfu;
}
