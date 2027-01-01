import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:t50proctrl/ecovacs/map_codec.dart';
import 'package:t50proctrl/ecovacs/redact.dart';
import 'package:t50proctrl/ecovacs/robot.dart';
import 'package:t50proctrl/ui/map_view.dart';

import 'fake_ecovacs.dart';
import 'robot_test.dart' show robotFor;

void main() {
  late FakeEcovacs fake;
  late Robot robot;
  setUp(() {
    fake = FakeEcovacs()..useMap();
    robot = robotFor(fake);
  });
  tearDown(() => robot.dispose());

  // Muestra y resultado tomados de las pruebas de deebot-client.
  test('lee un recorrido real', () {
    final trace = decodeTrace(
      'XQAABACvAAAAAAAAAEINQkt4BfqEvt9Pow7YU9KWRVBcSBosIDAOtACCicHy+vmfexxcutQU'
      'hqkAPQlBawOeXo/VSrOqF7yhdJ1JPICUs3IhIebU62Qego0vdk8oObiLh3VY/PVkqQyvR4dH'
      'xUDzMhX7HAguZVn3yC17+cQ18N4kaydN3LfSUtV/zejrBM4=',
    );
    expect(trace, hasLength(35));
    expect(trace[0], (x: 0.0, y: 10.0, joined: false));
    expect(trace[1], (x: -100.0, y: 10.0, joined: true));
    expect(trace.last, (x: 700.0, y: -470.0, joined: true));
  });

  test('carga contorno, ambientes, zonas y recorrido por páginas', () async {
    await robot.map.load();
    final map = robot.map;
    expect(map.error, isNull);
    expect(map.shape!.areas.keys, [1, 2, 3, 5]);
    expect(map.rooms.map((r) => r.name), [
      'Living',
      'Cocina',
      'Pasillo',
      'Dormitorio',
    ]);
    expect(map.walls.single, hasLength(2));
    expect(map.noMopZones.single, hasLength(4));
    expect(fake.commands.where((c) => c.name == 'getMapTrace'), hasLength(2));
    expect(map.trace, hasLength(33));
    expect(map.position('deebotPos'), (x: 10.0, y: -20.0));
    expect(fake.commands.map((c) => c.name), everyElement(startsWith('get')));
  });

  test('sin contorno usa el mapa en píxeles', () async {
    fake.home!['info'] = null;
    await robot.map.load();
    expect(robot.map.pieces.keys, [36]);
    expect(fake.commands.where((c) => c.name == 'getMinorMap'), hasLength(1));
  });

  test('un dato roto no rompe la app', () async {
    fake.home!['info'] = base64.encode(List.filled(40, 7));
    await robot.map.load();
    expect(robot.map.error, isNotNull);
    expect(robot.map.rooms, hasLength(4));
  });

  test('si rechaza spotArea prueba con freeClean', () async {
    fake.acceptedCleanType = 'freeClean';
    expect((await robot.cleanRooms([5, 2])).ok, isTrue);
    final sent = fake.commands.where((c) => c.name == 'clean_V2');
    expect(sent.map((c) => ((c.args! as Map)['content'] as Map)['value']), [
      '5,2',
      '1,5;1,2',
    ]);
  });

  test('desconectado no repite la orden de limpiar', () async {
    fake.offline = true;
    expect((await robot.cleanRooms([5])).ok, isFalse);
    expect(robot.log.where((e) => e.kind == LogKind.sent), hasLength(1));
  });

  test('gira el mapa como la app oficial', () {
    const corners = [(x: 0.0, y: 0.0), (x: 2000.0, y: 1000.0)];
    Offset at(int rotation) =>
        MapFrame.fit(corners, rotation, const Size(100, 100))(corners[1]) -
        MapFrame.fit(corners, rotation, const Size(100, 100))(corners[0]);
    expect(at(0).dx > 0 && at(0).dy < 0, isTrue);
    expect(at(90).dx > 0 && at(90).dy > 0, isTrue);
    expect(at(180).dx < 0 && at(180).dy > 0, isTrue);
    expect(at(270).dx < 0 && at(270).dy < 0, isTrue);
  });

  test('el registro compartido no lleva el plano de la casa', () async {
    await robot.map.load();
    final text = jsonEncode([for (final e in robot.log) redact(e.data)]);
    for (final secret in [
      fake.home!['info'],
      fake.home!['rooms'],
      (fake.home!['trace'] as List).first,
      'Casa',
    ]) {
      expect(text, isNot(contains(secret)));
    }
  });
}
