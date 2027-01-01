import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:t50proctrl/ecovacs/account_crypto.dart';
import 'package:t50proctrl/ecovacs/aws_signer.dart';
import 'package:t50proctrl/ecovacs/cloud.dart';
import 'package:t50proctrl/ecovacs/kinesis_signaling.dart';
import 'package:t50proctrl/ecovacs/manual_drive.dart';
import 'package:t50proctrl/ecovacs/robot.dart';

import 'cloud_test.dart' show account, cloudFor;
import 'fake_ecovacs.dart';
import 'robot_test.dart' show robotFor;

void main() {
  test('firma del pedido de video', () {
    expect(
      watchSignature('1767300000000'),
      '49d71c08fa3faeff50f34e4944c0fda99161076a',
    );
  });

  // Resultados calculados con botocore, la librería oficial de AWS.
  group('firma de AWS', () {
    const signer = AwsSigner(
      accessKey: 'AKIDEXAMPLE',
      secretKey: 'secreto/+x',
      sessionToken: 'tok/en+==',
      region: 'eu-central-1',
    );
    final now = DateTime.utc(2027, 1, 1, 12);

    test('pedidos', () {
      final headers = signer.headers(
        Uri.parse(
          'https://kinesisvideo.eu-central-1.amazonaws.com/describeSignalingChannel',
        ),
        '{"ChannelName":"x"}',
        now,
      );
      expect(
        headers['authorization'],
        endsWith(
          'Signature=69ba20bc113d1260ca67f0a1485e2e62e308e365c504f99404d8e54deb90512e',
        ),
      );
    });

    test('dirección del WebSocket', () {
      final url = signer.presign(
        Uri.parse('wss://v-abc.kinesisvideo.eu-central-1.amazonaws.com'),
        {
          'X-Amz-ChannelARN':
              'arn:aws:kinesisvideo:eu-central-1:1:channel/x y/1',
          'X-Amz-ClientId': 'cli-1',
        },
        now,
      );
      expect(
        url.queryParameters['X-Amz-Signature'],
        '1625dbfb626014ff9765b87166808bc70d49c1877f583148c8addb5637e9dcf7',
      );
      expect(url.path, '/');
    });
  });

  test('pide la cámara con el PIN y la mantiene despierta', () async {
    final fake = FakeEcovacs();
    final cloud = cloudFor(fake, account: account);
    final robot = (await cloud.robots()).single;
    expect((await cloud.startWatch(robot, '1234')).clientId, 'visor-1');
    await expectLater(
      cloud.startWatch(robot, '9999'),
      throwsA(
        isA<CloudException>().having(
          (e) => e.kind,
          'motivo',
          CloudErrorKind.videoPin,
        ),
      ),
    );
    await cloud.appPing(robot);
    final ping = fake.requests.last;
    expect(ping.url.host, 'control.ejemplo.net');
    expect(ping.url.queryParameters['apn'], 'appping');
  });

  test('señaliza por Kinesis', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final received = <Map<String, dynamic>>[];
    Uri? opened;
    server.listen((request) async {
      opened = request.uri;
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) {
        received.add(jsonDecode(raw as String) as Map<String, dynamic>);
        socket
          ..add('')
          ..add('no es json')
          ..add(
            jsonEncode({
              'messageType': 'SDP_ANSWER',
              'messagePayload': base64.encode(
                utf8.encode(jsonEncode({'type': 'answer', 'sdp': 'v=0'})),
              ),
            }),
          );
      });
    });
    final signaling = KinesisSignaling(
      const WatchSession(
        region: 'eu-central-1',
        channel: 'canal',
        clientId: 'visor-1',
        accessKey: 'AK',
        secretKey: 'SK',
        sessionToken: 'ST',
      ),
      client: MockClient((r) async {
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(switch (r.url.path) {
            '/describeSignalingChannel' => {
              'ChannelInfo': {'ChannelARN': 'arn:${body['ChannelName']}'},
            },
            '/getSignalingChannelEndpoint' => {
              'ResourceEndpointList': [
                {
                  'Protocol': 'WSS',
                  'ResourceEndpoint': 'ws://127.0.0.1:${server.port}',
                },
                {
                  'Protocol': 'HTTPS',
                  'ResourceEndpoint': 'https://r.ejemplo.net',
                },
              ],
            },
            _ => {
              'IceServerList': [
                {
                  'Uris': ['turn:t.ejemplo.net'],
                  'Username': 'u',
                  'Password': 'p',
                },
              ],
            },
          }),
          200,
        );
      }),
    );
    final servers = await signaling.connect();
    expect(servers.last['credential'], 'p');
    expect(opened!.queryParameters['X-Amz-ChannelARN'], 'arn:canal');
    signaling.sendOffer({'type': 'offer', 'sdp': 'v=0'});
    final answer = await signaling.messages.first;
    expect((answer.type, answer.data['sdp']), ('SDP_ANSWER', 'v=0'));
    expect(received.single['recipientClientId'], 'MASTER');
    expect(received.single['correlationId'], isNotEmpty);
    await signaling.close();
  });

  group('manejo manual', () {
    late FakeEcovacs fake;
    late Robot robot;
    late ManualDrive drive;
    List<Object?> acts() => [
      for (final c in fake.commands)
        if (c.name == 'move') (c.args! as Map)['act'],
    ];
    setUp(() {
      fake = FakeEcovacs();
      robot = robotFor(fake);
      drive = ManualDrive(robot, repeat: const Duration(milliseconds: 40));
    });
    tearDown(() => robot.dispose());

    test('repite mientras se aprieta y frena al soltar', () async {
      drive.hold(Move.forward);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await drive.release();
      final sent = acts();
      expect(sent.where((a) => a == 'forward').length, greaterThan(1));
      expect(sent.sublist(sent.length - 2), ['stop', 'stop']);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(acts(), sent);
    });

    test('un toque corto igual termina frenando', () async {
      drive.hold(Move.left);
      await drive.release();
      expect(acts().last, 'stop');
      expect(drive.moving, isFalse);
    });

    test('si el robot no responde, avisa y no insiste', () async {
      fake.offline = true;
      final errors = <String>[];
      drive
        ..onError = errors.add
        ..hold(Move.forward);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await drive.release();
      expect(errors, isNotEmpty);
      expect(robot.log.where((e) => e.kind == LogKind.sent), hasLength(3));
    });
  });
}
