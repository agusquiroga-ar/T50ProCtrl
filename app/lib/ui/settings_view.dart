import 'package:material_ui/material_ui.dart';

import '../ecovacs/robot.dart';
import 'home_page.dart';
import 'labeled_row.dart';

class SettingsView extends StatelessWidget {
  const SettingsView({super.key, required this.robot});
  final Robot robot;

  @override
  Widget build(BuildContext context) {
    bool known(Setting s) =>
        robot.field(Robot.topicOf(s.getter), s.field) != null;
    final missing = settings.where((s) => !known(s)).toList();
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        for (final s in settings.where(known))
          _SettingTile(robot: robot, setting: s),
        if (missing.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'El robot no informó: '
              '${missing.map((s) => s.label.toLowerCase()).join(', ')}.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

class _SettingTile extends StatefulWidget {
  const _SettingTile({required this.robot, required this.setting});
  final Robot robot;
  final Setting setting;

  @override
  State<_SettingTile> createState() => _SettingTileState();
}

class _SettingTileState extends State<_SettingTile> {
  double? _dragging;
  bool _busy = false;

  Future<void> _change(Object value) async {
    setState(() => _busy = true);
    await runCommand(context, () => widget.robot.change(widget.setting, value));
    if (mounted) {
      setState(() {
        _busy = false;
        _dragging = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.setting;
    final topic = Robot.topicOf(s.getter);
    final raw = widget.robot.field(topic, s.field);
    switch (s.kind) {
      case SettingKind.toggle:
        return SwitchListTile(
          title: Text(s.label),
          value: '$raw' == '1',
          onChanged: _busy ? null : (on) => _change(on ? 1 : 0),
        );
      case SettingKind.choice:
        final current = s.options.keys.where((k) => '$k' == '$raw').firstOrNull;
        return LabeledRow(
          label: s.label,
          value: DropdownButton<Object>(
            isExpanded: true,
            value: current,
            hint: Text('$raw'),
            onChanged: _busy ? null : (v) => _change(v!),
            items: [
              for (final MapEntry(:key, :value) in s.options.entries)
                DropdownMenuItem(value: key, child: Text(value)),
            ],
          ),
        );
      case SettingKind.number:
        // El robot informa su propio máximo en algunos ajustes (volumen).
        final max = (widget.robot.intField(topic, 'total') ?? s.max).toDouble();
        final value = (_dragging ?? num.tryParse('$raw')?.toDouble() ?? 0)
            .clamp(s.min.toDouble(), max);
        return ListTile(
          title: Text(s.label),
          subtitle: Slider(
            value: value,
            min: s.min.toDouble(),
            max: max,
            divisions: (max - s.min).round(),
            label: '${value.round()}',
            onChanged: _busy ? null : (v) => setState(() => _dragging = v),
            onChangeEnd: (v) => _change(v.round()),
          ),
          trailing: Text('${value.round()}'),
        );
    }
  }
}
