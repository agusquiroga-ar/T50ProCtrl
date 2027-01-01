import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

// Formatos portados de deebot-client (GPL-3.0).

/// Punto en milímetros, en las coordenadas del robot.
typedef MapPoint = ({double x, double y});

/// Punto de una línea; si [joined] es falso, empieza un tramo nuevo.
typedef PathPoint = ({double x, double y, bool joined});

/// Descomprime los datos del mapa: base64 con LZMA o Zstandard adentro.
Uint8List unpack(String value) {
  final bytes = base64.decode(value);
  final view = ByteData.sublistView(bytes);
  if (bytes.length < 9) throw const FormatException('Datos muy cortos');
  if (view.getUint32(0, Endian.little) == 0xFD2FB528) {
    return ZstdDecoder().decodeBytes(bytes);
  }
  // Encabezado: propiedades (1), diccionario (4) y tamaño final (4).
  final properties = bytes[0];
  if (properties >= 225) throw const FormatException('No es LZMA');
  final size = view.getUint32(5, Endian.little);
  if (size > 16 << 20) throw const FormatException('Mapa demasiado grande');
  final decoder = LzmaDecoder()
    ..reset(
      literalContextBits: properties % 9,
      literalPositionBits: properties ~/ 9 % 5,
      positionBits: properties ~/ 45,
      resetDictionary: true,
    );
  return decoder.decode(InputMemoryStream(bytes.sublist(9)), size);
}

Object? unpackJson(String value) => jsonDecode(utf8.decode(unpack(value)));

/// Contorno y ambientes que llegan en `getMapInfo_V2`.
class MapShape {
  const MapShape(this.outlines, this.areas);

  factory MapShape.decode(String info) {
    final outlines = <List<PathPoint>>[];
    final areas = <int, List<MapPoint>>{};
    for (final layer in (unpackJson(info) as List).whereType<List<Object?>>()) {
      if (layer.isEmpty) continue;
      for (final entry in layer.skip(1)) {
        final parts = '$entry'.split(';').where((p) => p.isNotEmpty).toList();
        if (parts.length < 3) continue;
        final points = [for (final part in parts.skip(1)) ?_coordinates(part)];
        switch ('${layer.first}') {
          case '1' when points.length > 1:
            outlines.add([...points, if (points.first.joined) points.first]);
          case '2' when points.length > 2:
            final id = int.tryParse(parts.first);
            if (id != null) {
              areas[id] = [for (final p in points) (x: p.x, y: p.y)];
            }
        }
      }
    }
    return MapShape(outlines, areas);
  }

  final List<List<PathPoint>> outlines;
  final Map<int, List<MapPoint>> areas;
}

PathPoint? _coordinates(String text) {
  final parts = text.split(',');
  if (parts.length < 2) return null;
  final x = double.tryParse(parts[0]);
  final y = double.tryParse(parts[1]);
  if (x == null || y == null) return null;
  return (x: x, y: y, joined: parts.skip(2).join(',').trim() != '3-1-0');
}

/// Recorrido: cinco bytes por punto, en centímetros.
List<PathPoint> decodeTrace(String value) {
  if (value.trim().isEmpty) return const [];
  final bytes = ByteData.sublistView(unpack(value));
  return [
    for (var i = 0; i + 5 <= bytes.lengthInBytes; i += 5)
      (
        x: bytes.getInt16(i, Endian.little) * 10.0,
        y: bytes.getInt16(i + 2, Endian.little) * 10.0,
        joined: bytes.getUint8(i + 4) & 0x80 == 0,
      ),
  ];
}

class MapRoom {
  const MapRoom(this.id, this.name, this.center);
  final int id;
  final String name;
  final MapPoint? center;
}

/// Ambientes de `getMapSet_V2`. Las listas de 10 a 12 campos traen el nombre;
/// las más cortas no, y queda vacío para pedirlo aparte.
List<MapRoom> decodeRooms(String subsets) => [
  for (final s in (unpackJson(subsets) as List).whereType<List<Object?>>())
    if (s.isNotEmpty)
      if (int.tryParse('${s[0]}') case final id?)
        s.length >= 10
            ? MapRoom(id, '${s[1]}'.trim(), _center(s[5], s[6]))
            : MapRoom(id, '', s.length > 5 ? _center(s[4], s[5]) : null),
];

MapPoint? _center(Object? x, Object? y) {
  final px = double.tryParse('$x');
  final py = double.tryParse('$y');
  return px == null || py == null ? null : (x: px, y: py);
}

/// Paredes virtuales (dos puntos) y zonas (más de dos).
List<List<MapPoint>> decodeBarriers(String subsets) {
  final result = <List<MapPoint>>[];
  for (final s in (unpackJson(subsets) as List).whereType<List<Object?>>()) {
    // Id, a veces un "1" de más, y después las coordenadas.
    final numbers = s.skip(s.length.isOdd ? 1 : 2).toList();
    final points = [
      for (var i = 0; i + 1 < numbers.length; i += 2)
        ?_center(numbers[i], numbers[i + 1]),
    ];
    if (points.length > 1) result.add(points);
  }
  return result;
}
