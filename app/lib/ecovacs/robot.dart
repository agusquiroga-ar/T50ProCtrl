import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'cloud.dart';
import 'live_view.dart';
import 'push_channel.dart';
import 'robot_map.dart';

enum LogKind { sent, reply, push, otherApp, info, error }

class LogEntry {
  LogEntry(this.kind, this.name, this.data) : at = DateTime.now();
  final DateTime at;
  final LogKind kind;
  final String name;
  final Object? data;
}

class CommandResult {
  const CommandResult({
    required this.ok,
    this.data,
    this.message = '',
    this.code,
  });
  final bool ok;

  /// Código con el que contestó el robot; nulo si no llegó a contestar.
  final int? code;
  final Object? data;
  final String message;
}

enum Activity {
  unknown('Sin datos'),
  offline('Desconectado'),
  idle('En reposo'),
  cleaning('Limpiando'),
  paused('En pausa'),
  returning('Volviendo a la base'),
  docked('En la base'),
  charging('Cargando en la base');

  const Activity(this.label);
  final String label;
}

/// Acciones de la base (comando `stationAction`).
enum StationAction {
  emptyDustbin(1),
  dryMop(2),
  cleanBase(3),
  washMop(4);

  const StationAction(this.code);
  final int code;
}

const lifeSpanTypes = {
  'brush': 'Cepillo principal',
  'sideBrush': 'Cepillo lateral',
  'heap': 'Filtro',
  'handFilter': 'Filtro de mano',
  'unitCare': 'Limpieza de sensores',
  'cleaningSolution': 'Solución de limpieza',
  'roundMop': 'Mopas',
};

/// Estado en vivo de un robot: junta lo que se lee por pedido y lo que llega
/// solo por MQTT, y guarda el tráfico para la consola.
class Robot extends ChangeNotifier {
  Robot(this._cloud, this.info, {this._push});

  final EcovacsCloud _cloud;
  final RobotInfo info;
  final PushChannel? _push;
  StreamSubscription<PushMessage>? _messages;
  Timer? _timer;
  bool _disposed = false;

  static const maxLog = 1000;
  final List<LogEntry> log = [];

  late final map = RobotMap(this);
  late final live = LiveView(_cloud, this);

  /// Último dato de cada tema, sin prefijo: `Battery`, `WorkState`, `Pos`...
  final Map<String, Object?> data = {};
  final Map<String, DateTime> updatedAt = {};
  bool? online;
  bool pushConnected = false;

  Future<void> start() async {
    final push = _push;
    if (push != null) {
      _messages = push.messages.listen(_onPush);
      push.connected.addListener(_onConnection);
      unawaited(push.start());
    }
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => refreshStatus());
    await refreshAll();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _messages?.cancel();
    _push?.connected.removeListener(_onConnection);
    _push?.dispose();
    map.dispose();
    live.dispose();
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // --- Lectura -------------------------------------------------------------

  Future<void> refreshStatus() async {
    // Si la batería no contesta, el robot está desconectado: no insistir.
    await send('getBattery');
    if (online != true || _disposed) return;
    for (final name in ['getWorkState', 'getChargeState', 'getError']) {
      await send(name);
    }
  }

  Future<void> refreshAll() async {
    await refreshStatus();
    if (online != true || _disposed) return;
    await readLifeSpan();
    await send('getPos', ['chargePos', 'deebotPos']);
    for (final name in [
      'getNetInfo',
      'getStats',
      'getTotalStats',
      'getOta',
      ...{for (final s in settings) s.getter},
    ]) {
      if (_disposed) return;
      await send(name);
    }
  }

  Future<CommandResult> readLifeSpan() =>
      send('getLifeSpan', lifeSpanTypes.keys.toList());

  // --- Órdenes -------------------------------------------------------------

  Future<CommandResult> startCleaning() => _act(
    'clean_V2',
    activity == Activity.paused
        ? {'act': 'resume', 'content': <String, Object>{}}
        : {
            'act': 'start',
            'content': {'type': 'auto'},
          },
  );

  Future<CommandResult> pause() => _act('clean_V2', {
    'act': 'pause',
    'content': {'type': ''},
  });

  Future<CommandResult> stop() => _act('clean_V2', {
    'act': 'stop',
    'content': {'type': ''},
  });

  /// Limpia ambientes del mapa, en el orden dado.
  Future<CommandResult> cleanRooms(List<int> ids) async {
    Future<CommandResult> start(String type, String value) => _act('clean_V2', {
      'act': 'start',
      'content': {'type': type, 'value': value},
    });
    final result = await start('spotArea', ids.join(','));
    // Otra T50 Pro Omni rechaza `spotArea` con 20011 y usa `freeClean`. Solo
    // se reintenta si el robot dijo que no: sin respuesta pudo haber arrancado.
    if (const {20003, 20011, 20012}.contains(result.code)) {
      return start('freeClean', ids.map((id) => '1,$id').join(';'));
    }
    return result;
  }

  Future<CommandResult> dock() => _act('charge', {'act': 'go'});
  Future<CommandResult> locate() => send('playSound', {'count': 1, 'sid': 30});
  Future<CommandResult> station(StationAction action) =>
      _act('stationAction', {'act': 1, 'type': action.code});

  Future<CommandResult> resetLifeSpan(String type) async {
    final result = await send('resetLifeSpan', {'type': type});
    if (result.ok) await readLifeSpan();
    return result;
  }

  Future<CommandResult> change(Setting setting, Object value) async {
    final result = await send(setting.setter, {setting.field: value});
    // Se vuelve a leer: lo que vale es lo que quedó en el robot.
    await send(setting.getter);
    return result;
  }

  Future<CommandResult> _act(String name, Object args) async {
    final result = await send(name, args);
    if (result.ok) await send('getWorkState');
    return result;
  }

  /// Manda cualquier comando. No tira excepciones: el error va en el resultado.
  Future<CommandResult> send(String name, [Object? args]) async {
    _add(LogKind.sent, name, args);
    final CommandResult result;
    try {
      result = _parse(await _cloud.command(info, name, args));
    } on Object catch (e) {
      final message = e is CloudException
          ? e.message
          : 'No se pudo hablar con Ecovacs (${e.runtimeType})';
      _add(LogKind.error, name, message);
      _changed();
      return CommandResult(ok: false, message: message);
    }
    _add(
      result.ok ? LogKind.reply : LogKind.error,
      name,
      result.ok
          ? result.data
          : {'mensaje': result.message, 'data': result.data},
    );
    if (result.ok && name.startsWith('get')) {
      _store(name, result.data, pushed: false);
    }
    _changed();
    return result;
  }

  CommandResult _parse(Map<String, dynamic> r) {
    if (r['ret'] != 'ok') {
      final errno = '${r['errno']}';
      if (errno == '4200') {
        online = false;
        return const CommandResult(
          ok: false,
          message: 'El robot está desconectado',
        );
      }
      return CommandResult(
        ok: false,
        data: r,
        message: errno == '500'
            ? 'El robot no contestó (puede no soportar este comando)'
            : 'Ecovacs devolvió: ${r['error'] ?? errno}',
      );
    }
    online = true;
    final resp = r['resp'];
    final body = resp is Map ? resp['body'] : null;
    if (body is! Map) return CommandResult(ok: true, data: resp);
    final code = int.tryParse('${body['code'] ?? 0}') ?? -1;
    // 30007: se le pidió volver a la base y ya está cargando.
    final ok = code == 0 || code == 30007;
    return CommandResult(
      ok: ok,
      code: code,
      data: body['data'],
      message: ok
          ? ''
          : code == 20003
          ? 'Este modelo no soporta el comando'
          : 'El robot lo rechazó: $code ${body['msg'] ?? ''}'.trim(),
    );
  }

  // --- Mensajes que llegan solos -------------------------------------------

  void _onConnection() {
    pushConnected = _push!.connected.value;
    _add(LogKind.info, 'MQTT', pushConnected ? 'conectado' : 'desconectado');
    _changed();
  }

  void _onPush(PushMessage message) {
    Object? payload;
    try {
      payload = jsonDecode(message.payload);
    } on FormatException {
      payload = message.payload;
    }
    final body = payload is Map ? payload['body'] : null;
    final content = body is Map ? body['data'] ?? body : payload;
    _add(
      message.fromRobot ? LogKind.push : LogKind.otherApp,
      message.name,
      content,
    );
    if (message.fromRobot) {
      online = true;
      if (body is Map) {
        _store(message.name, body['data'], pushed: true);
      }
    }
    _changed();
  }

  void _store(String name, Object? value, {required bool pushed}) {
    if (value == null) return;
    final key = topicOf(name);
    final previous = data[key];
    data[key] = switch ((previous, value)) {
      // Estos pueden llegar por partes.
      (final Map a, final Map b) when key == 'Pos' || key == 'WaterInfo' => {
        ...a,
        ...b,
      },
      (final List a, final List b) when key == 'LifeSpan' => {
        for (final item in [...a, ...b])
          if (item is Map) item['type']: item,
      }.values.toList(),
      _ => value,
    };
    updatedAt[key] = DateTime.now();
    map.handle(key, value, pushed: pushed);
  }

  static String topicOf(String name) =>
      name.replaceFirst(RegExp('^(get|on|report)'), '').replaceFirst('_V2', '');

  /// Anota algo de la app en la consola.
  void note(String name, String text, {bool error = true}) {
    _add(error ? LogKind.error : LogKind.info, name, text);
    _changed();
  }

  void _add(LogKind kind, String name, Object? content) {
    log.add(LogEntry(kind, name, content));
    if (log.length > maxLog) log.removeRange(0, log.length - maxLog);
  }

  // --- Datos interpretados -------------------------------------------------

  Object? field(String topic, String name) {
    final value = data[topic];
    return value is Map ? value[name] : null;
  }

  int? intField(String topic, String name) =>
      num.tryParse('${field(topic, name)}')?.toInt();

  int? get battery => intField('Battery', 'value');
  bool get isCharging => intField('ChargeState', 'isCharging') == 1;
  int? get wifi => intField('NetInfo', 'rssi');

  String? _workState(String who) {
    final state = field('WorkState', who);
    return state is Map ? state['state'] as String? : null;
  }

  String? get stationState => _workState('stationState');

  Activity get activity {
    if (online == false) return Activity.offline;
    final robot = _workState('robotState');
    if (robot != null && intField('WorkState', 'paused') == 1) {
      return Activity.paused;
    }
    return switch ((robot, stationState)) {
      (_, 'goCharging' || 'goEmptying') => Activity.returning,
      (_, 'emptying' || 'washing' || 'drying') => Activity.docked,
      ('cleaning', _) => Activity.cleaning,
      _ when isCharging => Activity.charging,
      ('idle', _) => Activity.idle,
      _ => Activity.unknown,
    };
  }

  List<int> get errors {
    final codes = field('Error', 'code');
    return [
      for (final c in codes is List ? codes : [?codes])
        if (int.tryParse('$c') case final code? when code != 0 && code != 100)
          code,
    ];
  }
}

enum SettingKind { toggle, choice, number }

/// Un ajuste del robot: cómo se lee, cómo se escribe y qué valores acepta.
class Setting {
  const Setting.toggle(this.label, String topic, {this.field = 'enable'})
    : getter = 'get$topic',
      setter = 'set$topic',
      kind = SettingKind.toggle,
      options = const {},
      min = 0,
      max = 1;
  const Setting.choice(this.label, String topic, this.field, this.options)
    : getter = 'get$topic',
      setter = 'set$topic',
      kind = SettingKind.choice,
      min = 0,
      max = 0;
  const Setting.number(this.label, String topic, this.field, this.min, this.max)
    : getter = 'get$topic',
      setter = 'set$topic',
      kind = SettingKind.number,
      options = const {};

  final String label;
  final String getter;
  final String setter;
  final String field;
  final SettingKind kind;
  final Map<Object, String> options;
  final int min;
  final int max;
}

/// Los que deebot-client declara para `elrxgb`. `CarpertPressure` va escrito
/// así, con el error, en el protocolo.
const settings = [
  Setting.choice('Modo', 'WorkMode', 'mode', {
    0: 'Aspirar y trapear',
    1: 'Solo aspirar',
    2: 'Solo trapear',
    3: 'Aspirar y después trapear',
  }),
  Setting.choice('Succión', 'Speed', 'speed', {
    1000: 'Silenciosa',
    0: 'Normal',
    1: 'Fuerte',
    2: 'Máxima',
  }),
  Setting.number('Agua de las mopas', 'WaterInfo', 'customAmount', 0, 50),
  Setting.choice('Pasadas', 'CleanCount', 'count', {1: 'Una', 2: 'Dos'}),
  Setting.choice('Eficiencia', 'Efficiency', 'efficiency', {
    0: 'Estándar',
    1: 'Ahorro de energía',
  }),
  Setting.choice('Vaciado automático', 'AutoEmpty', 'frequency', {
    'auto': 'Automático',
    'smart': 'Inteligente',
  }),
  Setting.toggle('Más succión en alfombras', 'CarpertPressure'),
  Setting.toggle('Esquivar obstáculos con IA', 'TrueDetect'),
  Setting.toggle('Retomar limpieza interrumpida', 'BreakPoint'),
  Setting.toggle('Preferencias por ambiente', 'CleanPreference'),
  Setting.toggle('Barrido más fino', 'SweepMode', field: 'type'),
  Setting.toggle('Modo avanzado', 'AdvancedMode'),
  Setting.toggle('Varios mapas', 'MultiMapState'),
  Setting.toggle('Asistente de voz', 'VoiceAssistantState'),
  Setting.toggle('Bloqueo para niños', 'ChildLock', field: 'on'),
  Setting.toggle('Actualizar firmware solo', 'Ota', field: 'autoSwitch'),
  Setting.number('Volumen', 'Volume', 'volume', 0, 10),
];
