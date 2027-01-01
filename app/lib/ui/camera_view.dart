import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../ecovacs/live_view.dart';
import '../ecovacs/manual_drive.dart';
import '../ecovacs/robot.dart';
import '../session_store.dart';
import 'home_page.dart';

class CameraView extends StatefulWidget {
  const CameraView({super.key, required this.robot, required this.store});
  final Robot robot;
  final SessionStore store;

  @override
  State<CameraView> createState() => _CameraViewState();
}

class _CameraViewState extends State<CameraView> with WidgetsBindingObserver {
  final _renderer = RTCVideoRenderer();
  late final _drive = ManualDrive(widget.robot);
  bool _ready = false;

  LiveView get _live => widget.robot.live;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _live.addListener(_showStream);
    _drive.onError = (message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    };
  }

  /// Al salir de la pantalla o de la app, el robot frena y la cámara se apaga.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _leave();
    }
  }

  void _leave() {
    if (_drive.moving) _drive.release();
    if (_live.active) _live.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _live.removeListener(_showStream);
    // Después de este cuadro: avisar a otros widgets mientras se desarma la
    // pantalla no está permitido.
    Future.microtask(_leave);
    if (_ready) _renderer.srcObject = null;
    _renderer.dispose();
    super.dispose();
  }

  void _showStream() {
    if (_ready) _renderer.srcObject = _live.stream;
    if (mounted) setState(() {});
  }

  Future<void> _start({bool askPin = false}) async {
    var pin = askPin ? null : await widget.store.videoPin();
    if (!mounted) return;
    pin ??= await showDialog<String>(
      context: context,
      builder: (_) => const _PinDialog(),
    );
    if (pin == null || pin.isEmpty || !mounted) return;
    if (!_ready) {
      await _renderer.initialize();
      _ready = true;
    }
    if (!mounted) return;
    await _live.start(pin);
    // Solo se guarda un PIN aceptado; si no, se vuelve a pedir la próxima vez.
    switch (_live.pinAccepted) {
      case true:
        await widget.store.saveVideoPin(pin);
      case false:
        await widget.store.forgetVideoPin();
      case null:
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final online = widget.robot.online ?? false;
    final video = [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ColoredBox(
            color: Colors.black,
            child: _live.state == LiveState.live && _ready
                ? RTCVideoView(_renderer)
                : Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _live.error ?? _live.state.label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          _live.active
              ? FilledButton.icon(
                  onPressed: _live.stop,
                  icon: const Icon(Icons.videocam_off_outlined),
                  label: const Text('Apagar cámara'),
                )
              : FilledButton.icon(
                  onPressed: online ? _start : null,
                  icon: const Icon(Icons.videocam_outlined),
                  label: const Text('Ver cámara'),
                ),
          if (_live.state == LiveState.live)
            OutlinedButton.icon(
              onPressed: () =>
                  runCommand(context, () => _live.listen(!_live.listening)),
              icon: Icon(
                _live.listening
                    ? Icons.volume_off_outlined
                    : Icons.hearing_outlined,
              ),
              label: Text(
                _live.listening ? 'Dejar de escuchar' : 'Escuchar (a prueba)',
              ),
            ),
          if (!_live.active)
            TextButton(
              onPressed: online ? () => _start(askPin: true) : null,
              child: const Text('Cambiar PIN'),
            ),
        ],
      ),
    ];
    final manual = [
      Text('Manejo manual', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      const Text(
        'Mantené apretado para mover y soltá para frenar. Puede tardar un '
        'momento en frenar: no lo uses cerca de una escalera.',
      ),
      const SizedBox(height: 16),
      Center(
        child: _DrivePad(drive: _drive, enabled: online),
      ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 700;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: wide
              // Lado a lado, para manejar mirando el video.
              ? [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 24,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: video,
                        ),
                      ),
                      SizedBox(
                        width: 260,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: manual,
                        ),
                      ),
                    ],
                  ),
                ]
              : [...video, const SizedBox(height: 24), ...manual],
        );
      },
    );
  }
}

class _PinDialog extends StatefulWidget {
  const _PinDialog();

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _pin = TextEditingController();

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  void _accept() => Navigator.pop(context, _pin.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('PIN de video'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        const Text(
          'Es el que creaste en la app de Ecovacs para ver la cámara. Queda '
          'guardado solo en este equipo.',
        ),
        TextField(
          controller: _pin,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'PIN'),
          onSubmitted: (_) => _accept(),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: _accept, child: const Text('Ver cámara')),
    ],
  );
}

class _DrivePad extends StatelessWidget {
  const _DrivePad({required this.drive, required this.enabled});
  final ManualDrive drive;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    Widget button(Move move, IconData icon, String label) => _HoldButton(
      icon: icon,
      label: label,
      onDown: enabled ? () => drive.hold(move) : null,
      onUp: drive.release,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        button(Move.forward, Icons.arrow_upward, 'Avanzar'),
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 80,
          children: [
            button(Move.left, Icons.rotate_left, 'Girar a la izquierda'),
            button(Move.right, Icons.rotate_right, 'Girar a la derecha'),
          ],
        ),
        button(Move.backward, Icons.arrow_downward, 'Retroceder'),
      ],
    );
  }
}

class _HoldButton extends StatefulWidget {
  const _HoldButton({
    required this.icon,
    required this.label,
    required this.onDown,
    required this.onUp,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onDown;
  final VoidCallback onUp;

  @override
  State<_HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<_HoldButton> {
  bool _held = false;

  void _set(bool held) {
    if (held == _held || (held && widget.onDown == null)) return;
    setState(() => _held = held);
    held ? widget.onDown!() : widget.onUp();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = widget.onDown != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      // Gana el gesto apenas se apoya el dedo, para que la lista no se corra.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) {},
        onHorizontalDragStart: (_) {},
        child: Listener(
          onPointerDown: (_) => _set(true),
          onPointerUp: (_) => _set(false),
          onPointerCancel: (_) => _set(false),
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: !enabled
                  ? colors.surfaceContainerHighest
                  : _held
                  ? colors.primary
                  : colors.secondaryContainer,
            ),
            child: Icon(
              widget.icon,
              size: 32,
              color: !enabled
                  ? colors.outline
                  : _held
                  ? colors.onPrimary
                  : colors.onSecondaryContainer,
            ),
          ),
        ),
      ),
    );
  }
}
