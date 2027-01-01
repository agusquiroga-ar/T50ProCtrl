import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../ecovacs/map_codec.dart';
import '../ecovacs/robot.dart';
import '../ecovacs/robot_map.dart';
import 'home_page.dart';

class MapView extends StatefulWidget {
  const MapView({super.key, required this.robot});
  final Robot robot;

  @override
  State<MapView> createState() => _MapViewState();
}

class _MapViewState extends State<MapView> {
  /// En el orden en que se eligieron, que es el que se le manda al robot.
  final _selected = <int>[];
  Timer? _positionTimer;
  bool _reading = false;

  RobotMap get _map => widget.robot.map;

  @override
  void initState() {
    super.initState();
    if (_map.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _map.load());
    }
    _positionTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _readPosition(),
    );
  }

  @override
  void dispose() {
    _positionTimer?.cancel();
    super.dispose();
  }

  /// Solo pide la posición si el robot se mueve y no la está avisando solo.
  Future<void> _readPosition() async {
    final robot = widget.robot;
    final moving =
        robot.activity == Activity.cleaning ||
        robot.activity == Activity.returning;
    final last = robot.updatedAt['Pos'];
    final fresh =
        last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 5);
    if (!moving || fresh || _reading) return;
    _reading = true;
    await robot.send('getPos', ['chargePos', 'deebotPos']);
    _reading = false;
  }

  void _toggle(int id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  Future<void> _clean() async {
    final ids = List.of(_selected);
    await runCommand(context, () async {
      final result = await widget.robot.cleanRooms(ids);
      if (result.ok && mounted) setState(_selected.clear);
      return result;
    }, done: 'El robot aceptó la orden');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _map,
    builder: (context, _) {
      final text = Theme.of(context).textTheme;
      final robot = widget.robot;
      _selected.removeWhere((id) => !_map.rooms.any((r) => r.id == id));
      final cleaning = robot.activity == Activity.cleaning;
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(robot.activity.label, style: text.titleMedium),
                ),
                IconButton(
                  tooltip: 'Volver a leer el mapa',
                  onPressed: _map.loading ? null : _map.load,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (_map.loading) const LinearProgressIndicator(),
            if (_map.error != null) Text(_map.error!),
            Expanded(
              child: _map.isEmpty
                  ? Center(
                      child: Text(
                        _map.loading ? 'Leyendo el mapa...' : 'Sin mapa',
                      ),
                    )
                  : MapCanvas(
                      map: _map,
                      selected: _selected,
                      onRoomTap: _toggle,
                    ),
            ),
            if (_map.rooms.isNotEmpty) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 120),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final room in _map.rooms)
                        FilterChip(
                          label: Text(room.name),
                          selected: _selected.contains(room.id),
                          onSelected: (_) => _toggle(room.id),
                        ),
                    ],
                  ),
                ),
              ),
              FilledButton(
                onPressed: _selected.isEmpty || cleaning || robot.online != true
                    ? null
                    : _clean,
                child: Text(
                  cleaning
                      ? 'Ya está limpiando'
                      : switch (_selected.length) {
                          0 => 'Elegí ambientes para limpiar',
                          1 => 'Limpiar 1 ambiente',
                          final n => 'Limpiar $n ambientes',
                        },
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}

/// Pasa de milímetros del robot a píxeles de pantalla, con el giro del mapa.
class MapFrame {
  MapFrame._(this._turn, this._bounds, this.scale, this._offset);

  factory MapFrame.fit(Iterable<MapPoint> points, int rotation, Size size) {
    final turn = rotation ~/ 90 % 4;
    final turned = points.map((p) => _turned(p, turn));
    var bounds = Rect.fromPoints(turned.first, turned.first);
    for (final p in turned) {
      bounds = bounds.expandToInclude(Rect.fromPoints(p, p));
    }
    bounds = bounds.inflate(300);
    final scale = min(size.width / bounds.width, size.height / bounds.height);
    final offset = Offset(
      (size.width - bounds.width * scale) / 2,
      (size.height - bounds.height * scale) / 2,
    );
    return MapFrame._(turn, bounds, scale, offset);
  }

  final int _turn;
  final Rect _bounds;
  final double scale;
  final Offset _offset;

  // En el robot, "y" crece hacia arriba; en pantalla, hacia abajo.
  static Offset _turned(MapPoint p, int turn) => switch (turn) {
    1 => Offset(p.y, p.x),
    2 => Offset(-p.x, p.y),
    3 => Offset(-p.y, -p.x),
    _ => Offset(p.x, -p.y),
  };

  Offset call(MapPoint p) =>
      (_turned(p, _turn) - _bounds.topLeft) * scale + _offset;
}

class MapCanvas extends StatefulWidget {
  const MapCanvas({
    super.key,
    required this.map,
    required this.selected,
    required this.onRoomTap,
  });
  final RobotMap map;
  final List<int> selected;
  final ValueChanged<int> onRoomTap;

  @override
  State<MapCanvas> createState() => _MapCanvasState();
}

class _MapCanvasState extends State<MapCanvas> {
  List<(MapPoint, int)>? _pixels;
  Map<int, Uint8List>? _pixelsOf;

  /// Píxeles ocupados del mapa de respaldo, con la esquina de cada uno.
  List<(MapPoint, int)> _occupied() {
    final pieces = widget.map.pieces;
    final cached = _pixelsOf;
    if (cached != null &&
        cached.length == pieces.length &&
        pieces.entries.every((e) => identical(cached[e.key], e.value))) {
      return _pixels!;
    }
    _pixelsOf = Map.of(pieces);
    return _pixels = [
      for (final MapEntry(key: index, value: bytes) in pieces.entries)
        for (var i = 0; i < bytes.length && i < 10000; i++)
          if (bytes[i] != 0)
            (
              (
                x: ((index ~/ 8) * 100 + i ~/ 100 - 400) * 50.0,
                y: ((index % 8) * 100 + i % 100 - 400) * 50.0,
              ),
              bytes[i],
            ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final map = widget.map;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final outlines = map.shape?.outlines ?? const [];
        final pixels = outlines.isEmpty
            ? _occupied()
            : const <(MapPoint, int)>[];
        final points = outlines.isEmpty
            ? [for (final (p, _) in pixels) p]
            : [
                for (final o in outlines)
                  for (final p in o) (x: p.x, y: p.y),
              ];
        if (points.isEmpty) return const SizedBox.expand();
        final frame = MapFrame.fit(points, map.rotation, size);
        return ClipRect(
          child: InteractiveViewer(
            maxScale: 8,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (tap) {
                for (final MapEntry(key: id, value: area)
                    in (map.shape?.areas ?? const {}).entries) {
                  final known = map.rooms.any((r) => r.id == id);
                  if (known &&
                      _polygon(area, frame).contains(tap.localPosition)) {
                    widget.onRoomTap(id);
                    return;
                  }
                }
              },
              child: CustomPaint(
                size: size,
                painter: _MapPainter(
                  map: map,
                  frame: frame,
                  pixels: pixels,
                  selected: widget.selected.toSet(),
                  colors: Theme.of(context).colorScheme,
                  labelStyle: Theme.of(context).textTheme.labelMedium!,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

Path _polygon(List<MapPoint> points, MapFrame frame) =>
    Path()..addPolygon([for (final p in points) frame(p)], true);

const _roomColors = [
  Color(0xFFA2BCE7), Color(0xFFECD099), Color(0xFF9BD4DA), //
  Color(0xFFECC6C9), Color(0xFFD7BCE3), Color(0xFFC3E2B6),
];

class _MapPainter extends CustomPainter {
  _MapPainter({
    required this.map,
    required this.frame,
    required this.pixels,
    required this.selected,
    required this.colors,
    required this.labelStyle,
  });

  final RobotMap map;
  final MapFrame frame;
  final List<(MapPoint, int)> pixels;
  final Set<int> selected;
  final ColorScheme colors;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final wall = Paint()
      ..color = colors.onSurface
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 2;

    _paintPixels(canvas);
    // Lo que está dentro del contorno pero no es de ningún ambiente.
    for (final outline in map.shape?.outlines ?? const <List<PathPoint>>[]) {
      canvas.drawPath(
        _line(outline),
        Paint()..color = colors.surfaceContainerHighest,
      );
    }
    final areas = map.shape?.areas ?? const <int, List<MapPoint>>{};
    for (final (i, MapEntry(key: id, value: area)) in areas.entries.indexed) {
      canvas.drawPath(
        _polygon(area, frame),
        Paint()
          ..color = selected.contains(id)
              ? colors.primary
              : _roomColors[i % _roomColors.length],
      );
    }
    for (final outline in map.shape?.outlines ?? const <List<PathPoint>>[]) {
      canvas.drawPath(_line(outline), wall);
    }

    canvas.drawPath(
      _line(map.trace),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 1.5,
    );
    _paintBarriers(canvas, map.noMopZones, Colors.orange.shade800);
    _paintBarriers(canvas, map.walls, colors.error);

    for (final room in map.rooms) {
      final center = room.center;
      if (center == null) continue;
      _paintLabel(
        canvas,
        frame(center),
        room.name,
        picked: selected.contains(room.id),
      );
    }

    if (map.position('chargePos') case final base?) {
      _paintMarker(canvas, frame(base), Icons.bolt, const Color(0xFF8A6100));
    }
    if (map.position('deebotPos') case final robot?) {
      _paintMarker(
        canvas,
        frame(robot),
        Icons.smart_toy_outlined,
        const Color(0xFF0B3FA8),
      );
    }
  }

  void _paintPixels(Canvas canvas) {
    if (pixels.isEmpty) return;
    final byColor = <Color, List<Offset>>{};
    for (final (p, value) in pixels) {
      final color = switch (value) {
        2 => colors.onSurface,
        1 || 3 || 4 || 5 => _roomColors[0],
        _ => _roomColors[value % _roomColors.length],
      };
      (byColor[color] ??= []).add(frame((x: p.x + 25, y: p.y + 25)));
    }
    byColor.forEach((color, points) {
      canvas.drawPoints(
        ui.PointMode.points,
        points,
        Paint()
          ..color = color
          ..strokeWidth = 50 * frame.scale + .5,
      );
    });
  }

  Path _line(List<PathPoint> points) {
    final path = Path();
    for (final (i, p) in points.indexed) {
      final at = frame((x: p.x, y: p.y));
      i == 0 || !p.joined
          ? path.moveTo(at.dx, at.dy)
          : path.lineTo(at.dx, at.dy);
    }
    return path;
  }

  void _paintBarriers(Canvas canvas, List<List<MapPoint>> items, Color color) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final points in items) {
      final path = _polygon(points, frame);
      if (points.length > 2) {
        canvas.drawPath(path, Paint()..color = color.withValues(alpha: .2));
      }
      canvas.drawPath(path, stroke);
    }
  }

  void _paintLabel(
    Canvas canvas,
    Offset at,
    String text, {
    required bool picked,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: labelStyle.copyWith(
          // Los colores de los ambientes son claros en los dos temas.
          color: picked ? colors.onPrimary : Colors.black87,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, at - painter.size.center(Offset.zero));
    painter.dispose();
  }

  void _paintMarker(Canvas canvas, Offset at, IconData icon, Color color) {
    canvas
      ..drawCircle(at, 11, Paint()..color = Colors.white)
      ..drawCircle(at, 9.5, Paint()..color = color);
    final painter = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: 13,
          color: Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, at - painter.size.center(Offset.zero));
    painter.dispose();
  }

  // El mapa cambia por dentro; quien avisa es RobotMap.
  @override
  bool shouldRepaint(_MapPainter old) => true;
}
