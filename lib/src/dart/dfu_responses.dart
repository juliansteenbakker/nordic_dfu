import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:nordic_dfu/src/dart/dfu_exception.dart';
import 'package:nordic_dfu/src/dart/dfu_transport.dart';

/// Buffers the notifications of one characteristic, so a response that
/// arrives before anyone waits for it is not lost.
class DfuResponses {
  /// Starts collecting [values], failing waits once [connection] drops.
  DfuResponses(Stream<Uint8List> values, DfuConnection connection) {
    _subscription = values.listen(_add, onError: _fail);
    unawaited(
      connection.disconnected.then((_) {
        _disconnected = true;
        _waiter?.completeError(const DfuDisconnectedException());
        _waiter = null;
      }),
    );
  }

  late final StreamSubscription<Uint8List> _subscription;
  final Queue<Uint8List> _buffer = Queue();
  Completer<Uint8List>? _waiter;
  bool _disconnected = false;
  Object? _error;

  void _add(Uint8List value) {
    final waiter = _waiter;
    if (waiter != null) {
      _waiter = null;
      waiter.complete(value);
    } else {
      _buffer.add(value);
    }
  }

  void _fail(Object error) {
    final waiter = _waiter;
    if (waiter != null) {
      _waiter = null;
      waiter.completeError(error);
    } else {
      _error = error;
    }
  }

  /// The next value; throws [TimeoutException] after [timeout] and
  /// [DfuDisconnectedException] when the link drops. An error of the
  /// notification stream is thrown by the wait it interrupts, or the next
  /// one before [clear].
  Future<Uint8List> next(Duration timeout) {
    if (_buffer.isNotEmpty) return Future.value(_buffer.removeFirst());
    final error = _error;
    if (error != null) {
      _error = null;
      return Future.error(error);
    }
    if (_disconnected) {
      return Future.error(const DfuDisconnectedException());
    }
    final waiter = _waiter = Completer<Uint8List>();
    return waiter.future.timeout(
      timeout,
      onTimeout: () {
        if (identical(_waiter, waiter)) _waiter = null;
        throw TimeoutException('No response', timeout);
      },
    );
  }

  /// Drops values and errors nobody waited for.
  void clear() {
    _buffer.clear();
    _error = null;
  }

  /// Stops collecting.
  Future<void> close() => _subscription.cancel();
}
