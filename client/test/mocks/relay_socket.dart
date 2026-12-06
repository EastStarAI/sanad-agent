/// Socket double for the hosted relay envelopes.
///
/// It records every emitted envelope, replays inbound relay events to the
/// listeners the connection controller registered, and lets a test wait for the
/// next emit of a named event. It is a plain `Socket` implementation, so the
/// service, the connection controller, and the hosted media relay client all
/// observe their real code paths.
library;

import 'dart:async';

import 'package:socket_io_client/socket_io_client.dart' as socket_io;

final class RelaySocket implements socket_io.Socket {
  final listeners = <String, List<Function>>{};
  final emitted = <(String, dynamic)>[];
  final _emitWaiters = <String, List<Completer<dynamic>>>{};

  /// Every emit of [event], in order.
  List<dynamic> emittedAll(String event) => [
    for (final entry in emitted)
      if (entry.$1 == event) entry.$2,
  ];

  @override
  Function() on(String event, Function fn) {
    listeners.putIfAbsent(event, () => []).add(fn);
    return () {};
  }

  @override
  socket_io.Socket onAny(dynamic Function(String, dynamic) handler) => this;

  @override
  void emit(String event, [dynamic data]) {
    emitted.add((event, data));
    final waiters = _emitWaiters[event];
    if (waiters != null && waiters.isNotEmpty) {
      waiters.removeAt(0).complete(data);
    }
  }

  Future<dynamic> nextEmit(String event) {
    final completer = Completer<dynamic>();
    _emitWaiters.putIfAbsent(event, () => []).add(completer);
    return completer.future.timeout(const Duration(seconds: 2));
  }

  Future<void> receive(String event, dynamic data) async {
    for (final listener in listeners[event] ?? const <Function>[]) {
      final result = Function.apply(listener, [data]);
      if (result is Future) await result;
    }
  }

  @override
  socket_io.Socket connect() {
    scheduleMicrotask(() async {
      await receive('connect', null);
      await receive('auth_success', <String, dynamic>{});
    });
    return this;
  }

  @override
  socket_io.Socket disconnect() => this;

  /// A disposed socket drops every listener, as the Socket.IO client does.
  /// The controller registers its relay handlers again on the next connection,
  /// so a double that kept them would deliver each frame twice.
  @override
  socket_io.Socket dispose() {
    listeners.clear();
    return this;
  }

  @override
  bool get connected => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
