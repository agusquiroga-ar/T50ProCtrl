import 'package:material_ui/material_ui.dart';

import '../ecovacs/error_codes.dart';
import '../ecovacs/robot.dart';
import 'home_page.dart';

class ControlView extends StatelessWidget {
  const ControlView({super.key, required this.robot});
  final Robot robot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final battery = robot.battery;
    final reachable = robot.online ?? false;
    final running = robot.activity == Activity.cleaning;

    Widget action(
      IconData icon,
      String label,
      Future<CommandResult> Function() command, {
      bool main = false,
      String? done,
    }) {
      final onPressed = reachable
          ? () => runCommand(context, command, done: done)
          : null;
      return main
          ? FilledButton.icon(
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(label),
            )
          : OutlinedButton.icon(
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(label),
            );
    }

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(robot.activity.label, style: theme.textTheme.headlineMedium),
        const SizedBox(height: 4),
        Text(
          battery == null ? 'Batería sin datos' : 'Batería $battery%',
          style: theme.textTheme.titleMedium,
        ),
        for (final code in robot.errors)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              spacing: 8,
              children: [
                Icon(Icons.error_outline, color: theme.colorScheme.error),
                Expanded(child: Text('${describeError(code)} ($code)')),
              ],
            ),
          ),
        const SizedBox(height: 24),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            running
                ? action(Icons.pause, 'Pausar', robot.pause, main: true)
                : action(
                    Icons.play_arrow,
                    robot.activity == Activity.paused ? 'Seguir' : 'Limpiar',
                    robot.startCleaning,
                    main: true,
                  ),
            action(Icons.stop, 'Detener', robot.stop),
            action(Icons.home_outlined, 'Volver a la base', robot.dock),
            action(
              Icons.volume_up_outlined,
              'Hacer sonar',
              robot.locate,
              done: 'El robot debería estar sonando',
            ),
          ],
        ),
        const SizedBox(height: 32),
        Text('Base', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(stationLabel(robot.stationState)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            action(
              Icons.delete_outline,
              'Vaciar polvo',
              () => robot.station(StationAction.emptyDustbin),
            ),
            action(
              Icons.water_drop_outlined,
              'Lavar mopas',
              () => robot.station(StationAction.washMop),
            ),
            action(
              Icons.air,
              'Secar mopas',
              () => robot.station(StationAction.dryMop),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Lavar y secar están sin confirmar en este modelo.',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

String stationLabel(String? state) => switch (state) {
  null => 'Sin datos',
  'idle' => 'En reposo',
  'emptying' => 'Vaciando polvo',
  'washing' => 'Lavando mopas',
  'drying' => 'Secando mopas',
  'goCharging' || 'goEmptying' => 'Esperando al robot',
  _ => state,
};
