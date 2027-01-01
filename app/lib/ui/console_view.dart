import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ecovacs/redact.dart';
import '../ecovacs/robot.dart';
import 'status_view.dart';

/// Lecturas a probar para descubrir qué contesta este modelo. Solo `get`.
const probeCommands = [
  'getStationState', 'getStationInfo', 'getWashInfo', 'getDryingDuration', //
  'getCfState', 'getChargeTime', 'getWorkProgressReport', 'getQuickCommand',
  'getCachedMapInfo', 'getMajorMap', 'getMapTrace', 'getFurnitureInfo_V2',
  'getVideoStats', 'getFillLight', 'getVideoRemind', 'getBorderSpin',
  'getMopAutoWashFrequency', 'getBlock', 'getSleep', 'getSched_V2',
];

class ConsoleView extends StatefulWidget {
  const ConsoleView({super.key, required this.robot});
  final Robot robot;

  @override
  State<ConsoleView> createState() => _ConsoleViewState();
}

class _ConsoleViewState extends State<ConsoleView> {
  final _name = TextEditingController(text: 'getBattery');
  final _args = TextEditingController();
  final _filter = TextEditingController();
  String? _argsError;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _args, _filter]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _send() async {
    final name = _name.text.trim();
    if (name.isEmpty || _busy) return;
    Object? args;
    final text = _args.text.trim();
    if (text.isNotEmpty) {
      try {
        args = jsonDecode(text);
      } on FormatException {
        setState(() => _argsError = 'No es JSON válido');
        return;
      }
      if (args is! Map && args is! List) {
        setState(() => _argsError = 'Tiene que ser un objeto o una lista');
        return;
      }
    }
    setState(() {
      _argsError = null;
      _busy = true;
    });
    await widget.robot.send(name, args);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _probe() async {
    setState(() => _busy = true);
    final supported = <String>[];
    for (final name in probeCommands) {
      if (!mounted || widget.robot.online == false) break;
      if ((await widget.robot.send(name)).ok) supported.add(name);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Contestó ${supported.length} de ${probeCommands.length}'),
        content: SingleChildScrollView(
          child: SelectableText(
            supported.isEmpty ? 'Ninguno' : supported.join('\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  List<LogEntry> get _visible {
    final wanted = _filter.text.trim().toLowerCase();
    return widget.robot.log.reversed
        .where((e) => e.name.toLowerCase().contains(wanted))
        .toList();
  }

  Future<void> _copy() async {
    final text = _visible.reversed
        .map(
          (e) => jsonEncode({
            'hora': e.at.toIso8601String(),
            'tipo': e.kind.name,
            'nombre': e.name,
            'datos': redact(e.data),
          }),
        )
        .join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Registro copiado, sin datos personales')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = _visible;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Comando'),
            onSubmitted: (_) => _send(),
          ),
          TextField(
            controller: _args,
            decoration: InputDecoration(
              labelText: 'Datos en JSON (opcional)',
              errorText: _argsError,
            ),
            onSubmitted: (_) => _send(),
          ),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: _busy ? null : _send,
                child: const Text('Mandar'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : _probe,
                child: const Text('Explorar lecturas'),
              ),
              OutlinedButton(
                onPressed: entries.isEmpty ? null : _copy,
                child: const Text('Copiar registro'),
              ),
            ],
          ),
          TextField(
            controller: _filter,
            decoration: const InputDecoration(
              labelText: 'Filtrar por nombre',
              isDense: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
          Expanded(
            child: entries.isEmpty
                ? const Center(child: Text('Todavía no hay mensajes'))
                : ListView.builder(
                    itemCount: entries.length,
                    itemBuilder: (context, i) =>
                        _LogTile(entries[i], key: ObjectKey(entries[i])),
                  ),
          ),
        ],
      ),
    );
  }
}

class _LogTile extends StatelessWidget {
  const _LogTile(this.entry, {super.key});
  final LogEntry entry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, label) = switch (entry.kind) {
      LogKind.sent => (Icons.north_east, 'Enviado'),
      LogKind.reply => (Icons.south_west, 'Respuesta'),
      LogKind.push => (Icons.podcasts, 'Aviso del robot'),
      LogKind.otherApp => (Icons.devices_other, 'Otra app'),
      LogKind.info => (Icons.info_outline, 'Conexión'),
      LogKind.error => (Icons.error_outline, 'Error'),
    };
    return ExpansionTile(
      dense: true,
      leading: Icon(
        icon,
        size: 18,
        color: entry.kind == LogKind.error ? colors.error : null,
      ),
      title: Text(entry.name),
      subtitle: Text('${clock(entry.at)} · $label'),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedAlignment: Alignment.centerLeft,
      children: [
        SelectableText(
          entry.data == null ? 'Sin datos' : prettyJson(entry.data),
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
        ),
      ],
    );
  }
}
