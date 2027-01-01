import 'dart:async';

import 'robot.dart';

enum Move {
  forward('forward'),
  backward('backward'),
  left('SpinLeft'),
  right('SpinRight');

  const Move(this.act);
  final String act;
}

/// Manejo manual "mientras se aprieta".
///
/// Una orden de avanzar dura unos 4 segundos si no llega otra, así que se
/// repite mientras se mantiene el botón. Las órdenes salen de a una: si no,
/// un "avanzar" demorado podría llegar después del "frenar".
class ManualDrive {
  ManualDrive(this._robot, {this.repeat = const Duration(seconds: 1)});

  final Robot _robot;
  final Duration repeat;

  Move? _wanted;
  bool _sending = false;
  Completer<void>? _wake;
  Future<void>? _running;

  bool get moving => _running != null;

  /// Último error, para avisar en pantalla.
  void Function(String message)? onError;

  void hold(Move move) {
    _wanted = move;
    _poke();
    _running ??= _run().whenComplete(() => _running = null);
  }

  /// Frena. Termina cuando el robot recibió la orden.
  Future<void> release() async {
    _wanted = null;
    // Ya mismo, por si la orden en curso está demorada; cuando termine, el
    // ciclo manda otros dos.
    if (_sending) unawaited(_robot.send('move', {'act': 'stop'}));
    _poke();
    await _running;
  }

  void _poke() {
    final wake = _wake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  Future<void> _run() async {
    while (true) {
      while (_wanted != null) {
        final wake = _wake = Completer<void>();
        final result = await _send(_wanted!.act);
        if (!result.ok) {
          _wanted = null;
          onError?.call(result.message);
          break;
        }
        await Future.any([wake.future, Future<void>.delayed(repeat)]);
      }
      // Dos veces: un "frenar" suelto a veces se pierde.
      for (var i = 0; i < 2 && _wanted == null; i++) {
        final result = await _send('stop');
        if (!result.ok) onError?.call('No se pudo frenar: ${result.message}');
      }
      if (_wanted == null) return;
    }
  }

  Future<CommandResult> _send(String act) async {
    _sending = true;
    final result = await _robot.send('move', {'act': act});
    _sending = false;
    return result;
  }
}
