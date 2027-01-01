import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:t50proctrl/ecovacs/cloud.dart';
import 'package:t50proctrl/ecovacs/push_channel.dart';
import 'package:t50proctrl/ecovacs/redact.dart';
import 'package:t50proctrl/ecovacs/robot.dart';

import 'fake_ecovacs.dart';

const info = RobotInfo(
  did: 'd1',
  model: 'elrxgb',
  resource: 'r1',
  name: 'Robot',
);

Robot robotFor(FakeEcovacs fake) => Robot(
  EcovacsCloud(
    deviceId: 'dev1',
    country: 'AR',
    account: const Account(userId: 'u1', accessToken: 'at1'),
    client: fake.client,
  ),
  info,
);

void main() {
  late FakeEcovacs fake;
  late Robot robot;
  setUp(() {
    fake = FakeEcovacs();
    robot = robotFor(fake);
  });
  tearDown(() => robot.dispose());

  void workState(String who, String station, {int paused = 0}) {
    fake.robot['getWorkState'] = {
      'robotState': {'state': who},
      'stationState': {'state': station},
      'paused': paused,
    };
  }

  test('lee el estado y deja anotado lo que no soporta', () async {
    await robot.refreshAll();
    expect(robot.battery, 82);
    expect(robot.wifi, -52);
    expect(robot.errors, isEmpty);
    expect(robot.activity, Activity.charging);
    final failed = robot.log.where((e) => e.kind == LogKind.error);
    expect(failed.map((e) => e.name), contains('getEfficiency'));
  });

  test('leer todo no manda ninguna orden al robot', () async {
    await robot.refreshAll();
    expect(fake.commands.map((c) => c.name), everyElement(startsWith('get')));
  });

  test('interpreta la actividad', () async {
    for (final (who, station, paused, expected) in [
      ('cleaning', 'idle', 0, Activity.cleaning),
      ('cleaning', 'idle', 1, Activity.paused),
      ('cleaning', 'goCharging', 0, Activity.returning),
      ('cleaning', 'washing', 0, Activity.docked),
      ('idle', 'idle', 0, Activity.charging),
    ]) {
      workState(who, station, paused: paused);
      await robot.refreshStatus();
      expect(robot.activity, expected, reason: '$who $station $paused');
    }
  });

  test('limpiar retoma si estaba en pausa', () async {
    await robot.refreshStatus();
    await robot.startCleaning();
    workState('cleaning', 'idle', paused: 1);
    await robot.refreshStatus();
    await robot.startCleaning();
    final acts = fake.commands
        .where((c) => c.name == 'clean_V2')
        .map((c) => (c.args! as Map)['act']);
    expect(acts, ['start', 'resume']);
  });

  test('un ajuste muestra lo que quedó en el robot', () async {
    final speed = settings.firstWhere((s) => s.setter == 'setSpeed');
    await robot.change(speed, 2);
    expect(robot.field('Speed', 'speed'), 2);
  });

  test('desconectado: avisa y no insiste', () async {
    fake.offline = true;
    await robot.refreshAll();
    expect(robot.activity, Activity.offline);
    expect(robot.log.where((e) => e.kind == LogKind.sent), hasLength(1));
  });

  test('interpreta los tópicos MQTT', () {
    final push = PushMessage.parse('iot/atr/onBattery/d1/elrxgb/r1/j', '{}')!;
    expect((push.name, push.fromRobot), ('onBattery', true));
    final other = PushMessage.parse(
      'iot/p2p/setSpeed/app/c/r/d1/elrxgb/r1/q/99/j',
      '{}',
    )!;
    expect((other.name, other.fromRobot), ('setSpeed (pedido)', false));
    expect(PushMessage.parse('cualquiera', ''), isNull);
  });

  test('el registro se comparte sin datos personales', () {
    final text = jsonEncode(
      redact({
        'SSID': 'casa',
        'lista': [
          {'did': 'd1', 'rssi': -50},
        ],
      }),
    );
    expect(text, isNot(contains('casa')));
    expect(text, isNot(contains('d1')));
    expect(text, contains('-50'));
  });
}
