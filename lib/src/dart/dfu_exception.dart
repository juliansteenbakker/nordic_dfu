/// The kind of a [DfuException], matching the `errorType` the native
/// libraries report.
enum DfuErrorType {
  /// A local error: file, disconnection, unexpected response.
  other(0),

  /// The connection state changed unexpectedly.
  communicationState(1),

  /// A GATT operation failed.
  communication(2),

  /// The DFU target rejected a request.
  dfuRemote(3);

  const DfuErrorType(this.value);

  /// The value reported in `onError`.
  final int value;
}

/// Error codes, numbered as Android-DFU-Library numbers them so an app sees
/// the same codes on every platform.
abstract final class DfuErrors {
  /// The device disconnected, or stopped answering.
  static const deviceDisconnected = 0x1000;

  /// The firmware file could not be found.
  static const fileNotFound = 0x1001;

  /// The firmware file could not be read.
  static const fileError = 0x1002;

  /// The firmware file is not a valid DFU package.
  static const fileInvalid = 0x1003;

  /// The device has no DFU service this library supports.
  static const serviceNotFound = 0x1006;

  /// The device sent a response that does not match the request.
  static const invalidResponse = 0x1008;

  /// The file type is not supported for the DFU service found.
  static const fileTypeUnsupported = 0x1009;

  /// The package has no init packet, which Secure DFU requires.
  static const initPacketRequired = 0x100B;

  /// An object kept failing its CRC check.
  static const crcError = 0x100D;

  /// Remote error from the Legacy DFU bootloader; OR'ed with its status.
  static const remoteLegacy = 0x0100;

  /// Remote error from the Secure DFU bootloader; OR'ed with its status.
  static const remoteSecure = 0x0200;

  /// Extended Secure DFU error; OR'ed with the extended code.
  static const remoteSecureExtended = 0x0400;

  /// Remote error from the buttonless service; OR'ed with its status.
  static const remoteSecureButtonless = 0x0800;
}

/// A DFU failure, reported through `onError` and as the `startDfu` error.
class DfuException implements Exception {
  /// Creates a [DfuException].
  const DfuException(
    this.error,
    this.message, {
    this.type = DfuErrorType.other,
  });

  /// An error code from [DfuErrors], OR'ed with a status for remote errors.
  final int error;

  /// What kind of error this is.
  final DfuErrorType type;

  /// A readable description.
  final String message;

  @override
  String toString() => 'DfuException(0x${error.toRadixString(16)}, $message)';
}

/// A connection failure that another attempt would not fix, such as the user
/// closing a device picker; the update fails without retrying.
class DfuConnectionRefusedException extends DfuException {
  /// Creates a [DfuConnectionRefusedException].
  const DfuConnectionRefusedException(super.error, super.message, {super.type});
}

/// The device disconnected while a request was pending.
class DfuDisconnectedException extends DfuException {
  /// Creates a [DfuDisconnectedException].
  const DfuDisconnectedException([String message = 'Device disconnected'])
      : super(DfuErrors.deviceDisconnected, message);
}

/// The DFU target answered a request with an error status.
class DfuRemoteException extends DfuException {
  /// Creates a [DfuRemoteException] for [status] of a service of [kind], one
  /// of the remote masks in [DfuErrors].
  DfuRemoteException(this.kind, this.status, String message)
      : super(kind | status, message, type: DfuErrorType.dfuRemote);

  /// The remote mask from [DfuErrors].
  final int kind;

  /// The status the target answered with.
  final int status;
}

/// The bootloader refused to execute the init packet, for instance because
/// the image it describes is not newer than the installed one.
class DfuInitPacketRejectedException extends DfuRemoteException {
  /// Creates a [DfuInitPacketRejectedException].
  DfuInitPacketRejectedException(super.kind, super.status, super.message);
}

/// The DFU process was aborted by the app.
class DfuAbortedException implements Exception {
  /// Creates a [DfuAbortedException].
  const DfuAbortedException();
}
