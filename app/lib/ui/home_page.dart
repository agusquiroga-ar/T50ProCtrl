import 'package:material_ui/material_ui.dart';

import '../ecovacs/robot.dart';
import '../session_store.dart';
import 'camera_view.dart';
import 'console_view.dart';
import 'control_view.dart';
import 'map_view.dart';
import 'settings_view.dart';
import 'status_view.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.robot,
    required this.onLogout,
    this.store = const SessionStore(),
  });
  final Robot robot;
  final SessionStore store;
  final VoidCallback onLogout;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _index = 0;

  static const _sections = [
    (Icons.play_circle_outline, 'Control'),
    (Icons.map_outlined, 'Mapa'),
    (Icons.videocam_outlined, 'Cámara'),
    (Icons.sensors, 'Estado'),
    (Icons.tune, 'Ajustes'),
    (Icons.terminal, 'Consola'),
  ];

  static const _console = 5;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.robot,
    builder: (context, _) {
      final robot = widget.robot;
      final wide = MediaQuery.sizeOf(context).width >= 700;
      final view = switch (_index) {
        0 => ControlView(robot: robot),
        1 => MapView(robot: robot),
        2 => CameraView(robot: robot, store: widget.store),
        3 => StatusView(robot: robot),
        4 => SettingsView(robot: robot),
        _ => ConsoleView(robot: robot),
      };
      return Scaffold(
        appBar: AppBar(
          title: Text(robot.info.name),
          actions: [
            // En pantallas angostas no entran seis secciones abajo.
            if (!wide)
              IconButton(
                tooltip: _index == _console ? 'Cerrar consola' : 'Consola',
                isSelected: _index == _console,
                onPressed: () =>
                    setState(() => _index = _index == _console ? 0 : _console),
                icon: const Icon(Icons.terminal),
              ),
            IconButton(
              tooltip: 'Leer todo de nuevo',
              onPressed: robot.refreshAll,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: 'Cerrar sesión',
              onPressed: widget.onLogout,
              icon: const Icon(Icons.logout),
            ),
          ],
        ),
        body: SafeArea(
          child: Row(
            children: [
              if (wide)
                NavigationRail(
                  selectedIndex: _index,
                  onDestinationSelected: (i) => setState(() => _index = i),
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final (icon, label) in _sections)
                      NavigationRailDestination(
                        icon: Icon(icon),
                        label: Text(label),
                      ),
                  ],
                ),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: view,
                  ),
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                // Con la consola abierta no se marca ninguna sección.
                selectedIndex: _index == _console ? 0 : _index,
                indicatorColor: _index == _console ? Colors.transparent : null,
                onDestinationSelected: (i) => setState(() => _index = i),
                destinations: [
                  for (final (icon, label) in _sections.take(_console))
                    NavigationDestination(icon: Icon(icon), label: label),
                ],
              ),
      );
    },
  );
}

/// Ejecuta una orden y, si falla, muestra por qué.
Future<void> runCommand(
  BuildContext context,
  Future<CommandResult> Function() command, {
  String? done,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final result = await command();
  final text = result.ok ? done : result.message;
  if (text == null || !messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}
