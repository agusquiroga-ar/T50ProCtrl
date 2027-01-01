import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter/foundation.dart';

import 'map_codec.dart';
import 'robot.dart';

/// Crc de una pieza vacía del mapa en píxeles.
const _emptyPiece = 1295764014;
const _tracePage = 200;

const _roomTypes = {
  '0': 'Ambiente', '1': 'Living', '2': 'Comedor', '3': 'Dormitorio', //
  '4': 'Estudio', '5': 'Cocina', '6': 'Baño', '7': 'Lavadero', '8': 'Sala',
  '9': 'Depósito', '10': 'Cuarto de los chicos', '11': 'Galería',
  '12': 'Pasillo', '13': 'Balcón', '14': 'Gimnasio',
};

/// Mapa en uso de un robot. Se carga al abrir la pantalla y después se
/// actualiza con los avisos que llegan solos.
class RobotMap extends ChangeNotifier {
  RobotMap(this._robot);
  final Robot _robot;

  String? id;
  String? _roomSetId;

  /// Giro elegido en la app oficial: 0, 90, 180 o 270 grados.
  int rotation = 0;
  MapShape? shape;
  List<MapRoom> rooms = const [];
  List<List<MapPoint>> walls = const [];
  List<List<MapPoint>> noMopZones = const [];
  List<PathPoint> trace = const [];

  /// Respaldo en píxeles, para robots que no mandan el contorno. Son 64
  /// piezas de 100x100, cada píxel de 5 cm.
  final Map<int, Uint8List> pieces = {};
  final Map<int, int> _crc = {};

  bool loading = false;
  String? error;
  bool _disposed = false;

  bool get isEmpty => (shape?.outlines.isEmpty ?? true) && pieces.isEmpty;

  Future<void> load() async {
    if (loading) return;
    loading = true;
    error = null;
    _changed();
    try {
      await _load();
    } on Object catch (e) {
      error = 'El mapa llegó en un formato que la app no entiende';
      _robot.note('Mapa', '$e');
    }
    loading = false;
    _changed();
  }

  Future<void> _load() async {
    final cached = await _robot.send('getCachedMapInfo');
    if (!cached.ok) {
      error = cached.message;
      return;
    }
    final info = cached.data is Map ? (cached.data as Map)['info'] : null;
    final current = (info is List ? info : const [])
        .whereType<Map<Object?, Object?>>()
        .where((m) => '${m['using']}' == '1' && '${m['mid']}' != '0')
        .firstOrNull;
    if (current == null) {
      error = 'El robot todavía no tiene un mapa en uso';
      return;
    }
    final newId = '${current['mid']}';
    if (newId != id) _clear();
    id = newId;
    rotation = int.tryParse('${current['angle'] ?? 0}') ?? 0;

    await _robot.send('getMapInfo_V2', {'mid': newId, 'type': '0'});
    if (shape?.outlines.isEmpty ?? true) await _loadPieces();
    _changed();
    for (final type in ['ar', 'vw', 'mw']) {
      if (_disposed) return;
      await _robot.send('getMapSet_V2', {'mid': newId, 'type': type});
    }
    await _nameRooms();
    await _robot.send('getPos', ['chargePos', 'deebotPos']);
    await _loadTrace();
    if (isEmpty) error = 'El robot no mandó el dibujo del mapa';
  }

  void _clear() {
    shape = null;
    rooms = const [];
    walls = const [];
    noMopZones = const [];
    trace = const [];
    pieces.clear();
    _crc.clear();
  }

  Future<void> _loadPieces() async {
    final major = await _robot.send('getMajorMap');
    final value = major.data is Map ? (major.data as Map)['value'] : null;
    if (!major.ok || value == null) return;
    final crcs = '$value'.split(',');
    for (var i = 0; i < crcs.length && i < 64 && !_disposed; i++) {
      final crc = int.tryParse(crcs[i]);
      if (crc == null || crc == _crc[i]) continue;
      if (crc == _emptyPiece) {
        pieces.remove(i);
        _crc[i] = crc;
      } else {
        await _robot.send('getMinorMap', {
          'mid': id,
          'type': 'ol',
          'pieceIndex': i,
        });
      }
    }
  }

  Future<void> _nameRooms() async {
    final named = <MapRoom>[];
    for (final room in rooms) {
      var name = room.name;
      if (name.isEmpty && _roomSetId != null) {
        final sub = await _robot.send('getMapSubSet', {
          'mid': id,
          'msid': _roomSetId,
          'type': 'ar',
          'mssid': '${room.id}',
        });
        if (sub.data case final Map<Object?, Object?> data when sub.ok) {
          name = '${data['name'] ?? ''}'.trim();
          if (name.isEmpty) {
            name = _roomTypes['${data['subtype'] ?? data['subType']}'] ?? '';
          }
        }
      }
      named.add(
        MapRoom(
          room.id,
          name.isEmpty ? 'Ambiente ${room.id}' : name,
          room.center,
        ),
      );
    }
    rooms = named;
  }

  Future<void> _loadTrace() async {
    for (var start = 0; !_disposed;) {
      final page = await _robot.send('getMapTrace', {
        'pointCount': _tracePage,
        'traceStart': start,
      });
      final data = page.data;
      if (!page.ok || data is! Map) return;
      start += _tracePage;
      if (start >= (int.tryParse('${data['totalCount']}') ?? 0)) return;
    }
  }

  /// Recibe cada dato nuevo del robot, pedido o espontáneo.
  void handle(String topic, Object? value, {required bool pushed}) {
    if (value is! Map || id == null) return;
    final mid = value['mid'];
    if (mid != null && '$mid' != id) return;
    try {
      switch (topic) {
        case 'MapInfo' when value['info'] is String:
          // "0" es la versión que mandan los mapas que no están en uso.
          if ('${value['outlineVer']}' != '1') return;
          shape = MapShape.decode(value['info'] as String);
        case 'MapSet' when value['subsets'] is String:
          final subsets = value['subsets'] as String;
          switch (value['type']) {
            case 'ar':
              _roomSetId = value['msid']?.toString();
              final names = {for (final r in rooms) r.id: r.name};
              rooms = [
                for (final r in decodeRooms(subsets))
                  MapRoom(
                    r.id,
                    r.name.isEmpty ? names[r.id] ?? '' : r.name,
                    r.center,
                  ),
              ];
            case 'vw':
              walls = decodeBarriers(subsets);
            case 'mw':
              noMopZones = decodeBarriers(subsets);
          }
        case 'MapTrace' when value['traceValue'] is String:
          final start = int.tryParse('${value['traceStart']}') ?? 0;
          // Un aviso que no empalma con lo que hay se ignora; las páginas
          // pedidas llegan en orden y se agregan igual.
          if (pushed && start > trace.length) return;
          trace = [
            ...trace.take(start),
            ...decodeTrace(value['traceValue'] as String),
          ];
        case 'MinorMap' when value['pieceValue'] is String:
          final index = int.parse('${value['pieceIndex']}');
          final pixels = unpack(value['pieceValue'] as String);
          _crc[index] = getCrc32(pixels);
          if (_crc[index] == _emptyPiece) {
            pieces.remove(index);
          } else {
            pieces[index] = pixels;
          }
        case 'Pos':
          break;
        default:
          return;
      }
    } on Object catch (e) {
      _robot.note('Mapa: $topic', '$e');
      if (!pushed) error = 'Una parte del mapa no se pudo leer';
      return;
    }
    _changed();
  }

  MapPoint? position(String name) {
    var p = _robot.field('Pos', name);
    if (p is List) p = p.firstOrNull;
    if (p is! Map || '${p['invalid'] ?? 0}' != '0') return null;
    final x = double.tryParse('${p['x']}');
    final y = double.tryParse('${p['y']}');
    return x == null || y == null ? null : (x: x, y: y);
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
