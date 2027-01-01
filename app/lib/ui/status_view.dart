import 'package:material_ui/material_ui.dart';

import '../ecovacs/error_codes.dart';
import '../ecovacs/robot.dart';
import 'control_view.dart';
import 'home_page.dart';
import 'labeled_row.dart';

class StatusView extends StatelessWidget {
  const StatusView({super.key, required this.robot});
  final Robot robot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final wifi = robot.wifi;
    final errors = robot.errors;
    final parts = robot.data['LifeSpan'];

    Widget title(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
      child: Text(text, style: theme.textTheme.titleLarge),
    );

    Widget row(String label, String? value, {String? topic}) {
      final at = topic == null ? null : robot.updatedAt[topic];
      return LabeledRow(
        label: label,
        detail: at == null ? null : 'Leído ${clock(at)}',
        value: Text(
          value ?? 'Sin datos',
          textAlign: TextAlign.end,
          style: theme.textTheme.bodyLarge,
        ),
      );
    }

    String? position(String name) {
      var p = robot.field('Pos', name);
      if (p is List) p = p.firstOrNull;
      if (p is! Map) return null;
      if ('${p['invalid'] ?? 0}' != '0') return 'No ubicada';
      return 'x ${p['x']}, y ${p['y']}, ${p['a'] ?? 0}°';
    }

    String? total(String name, String Function(int) format) {
      final value = robot.intField('TotalStats', name);
      return value == null ? null : format(value);
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        title('Robot'),
        row('Actividad', robot.activity.label, topic: 'WorkState'),
        row(
          'Batería',
          robot.battery == null ? null : '${robot.battery}%',
          topic: 'Battery',
        ),
        row(
          'Errores',
          !robot.data.containsKey('Error')
              ? null
              : errors.isEmpty
              ? 'Ninguno'
              : errors.map(describeError).join('\n'),
          topic: 'Error',
        ),
        row(
          'Wi-Fi',
          wifi == null ? null : '$wifi dBm (${wifi < -75 ? 'débil' : 'bien'})',
          topic: 'NetInfo',
        ),
        row('Posición', position('deebotPos'), topic: 'Pos'),
        row('Mopas puestas', switch (robot.intField('WaterInfo', 'enable')) {
          null => null,
          1 => 'Sí',
          _ => 'No',
        }, topic: 'WaterInfo'),
        row('Firmware', robot.field('Ota', 'ver')?.toString()),
        row(
          'Avisos en vivo',
          robot.pushConnected ? 'Conectados' : 'Sin conexión',
        ),
        title('Base'),
        row('Estado', stationLabel(robot.stationState), topic: 'WorkState'),
        row('Posición', position('chargePos'), topic: 'Pos'),
        title('Accesorios'),
        if (parts is! List) row('Desgaste', null),
        if (parts is List)
          for (final part in parts.whereType<Map<Object?, Object?>>())
            _PartTile(robot: robot, part: part),
        title('Uso total'),
        row('Limpiezas', total('count', (v) => '$v')),
        row('Superficie', total('area', (v) => '$v m²')),
        row('Tiempo', total('time', (v) => '${v ~/ 3600} h')),
      ],
    );
  }
}

class _PartTile extends StatelessWidget {
  const _PartTile({required this.robot, required this.part});
  final Robot robot;
  final Map<Object?, Object?> part;

  Future<void> _reset(BuildContext context, String type, String name) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('¿Cambiaste o limpiaste: $name?'),
        content: const Text(
          'El contador vuelve a 100% y no se puede recuperar el valor actual.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reiniciar contador'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    await runCommand(
      context,
      () => robot.resetLifeSpan(type),
      done: 'Contador reiniciado',
    );
  }

  @override
  Widget build(BuildContext context) {
    final type = '${part['type']}';
    final name = lifeSpanTypes[type] ?? type;
    final left = num.tryParse('${part['left']}');
    final total = num.tryParse('${part['total']}');
    final ratio = left == null || total == null || total <= 0
        ? null
        : (left / total).clamp(0, 1).toDouble();
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      title: Text(name),
      subtitle: ratio == null
          ? const Text('Sin datos')
          : LinearProgressIndicator(
              value: ratio,
              color: ratio <= .1 ? colors.error : null,
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (ratio != null) Text('${(ratio * 100).round()}%'),
          IconButton(
            tooltip: 'Reiniciar contador',
            onPressed: () => _reset(context, type, name),
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
    );
  }
}

String clock(DateTime t) =>
    [t.hour, t.minute, t.second].map((n) => '$n'.padLeft(2, '0')).join(':');
