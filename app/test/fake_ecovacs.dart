import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';
import 'package:t50proctrl/ecovacs/account_crypto.dart';

/// Nube simulada: descifra el login, controla firmas y contesta como el robot.
class FakeEcovacs {
  FakeEcovacs({this.highRisk = false}) {
    final random = FortunaRandom()..seed(KeyParameter(Uint8List(32)));
    final pair =
        (ECKeyGenerator()..init(
              ParametersWithRandom(
                ECKeyGeneratorParameters(ECCurve_secp256r1()),
                random,
              ),
            ))
            .generateKeyPair();
    _private = pair.privateKey;
    final spki = ASN1Sequence(
      elements: [
        ASN1Sequence(
          elements: [
            ASN1ObjectIdentifier.fromIdentifierString('1.2.840.10045.2.1'),
            ASN1ObjectIdentifier.fromIdentifierString('1.2.840.10045.3.1.7'),
          ],
        ),
        ASN1BitString(stringValues: pair.publicKey.Q!.getEncoded(false)),
      ],
    );
    _publicKey = base64.encode(spki.encode());
  }

  final bool highRisk;
  late final ECPrivateKey _private;
  late final String _publicKey;

  final requests = <({Uri url, Map<String, dynamic>? body})>[];
  final commands = <({String name, Object? args})>[];
  int tokenRejections = 0;
  bool offline = false;

  Map<String, Object?> robot = {
    'getBattery': {'value': 82, 'isLow': 0},
    'getWorkState': {
      'robotState': {'state': 'idle'},
      'stationState': {'state': 'idle'},
      'paused': 0,
    },
    'getChargeState': {'isCharging': 1, 'mode': 'slot'},
    'getError': {
      'code': [0],
    },
    'getNetInfo': {'ip': '192.168.0.9', 'ssid': 'casa', 'rssi': '-52'},
    'getLifeSpan': [
      {'type': 'brush', 'left': '9000', 'total': '18000'},
      {'type': 'heap', 'left': '500', 'total': '9000'},
    ],
    'getPos': {
      'deebotPos': {'x': 10, 'y': -20, 'a': 90, 'invalid': 0},
      'chargePos': [
        {'x': 0, 'y': 0, 'a': 0, 'invalid': 0},
      ],
    },
    'getTotalStats': {'area': 1200, 'time': 180000, 'count': 75},
    'getSpeed': {'speed': 0},
    'getWorkMode': {'mode': 0},
    'getWaterInfo': {'enable': 1, 'customAmount': 20},
    'getTrueDetect': {'enable': 1},
    'getChildLock': {'on': 0},
    'getVolume': {'volume': 4, 'total': 10},
  };

  /// Mapa inventado; `tipo` de ambiente que acepta la limpieza.
  Map<String, dynamic>? home;
  String acceptedCleanType = 'spotArea';

  void useMap() => home = jsonDecode(
    File('test/fixtures/mapa_inventado.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  Object? _mapReply(String name, Object? args) {
    final h = home!;
    final a = args is Map ? args : const {};
    return switch (name) {
      'getCachedMapInfo' => {
        'info': [
          {'mid': '77', 'using': 1, 'built': 1, 'name': 'Casa', 'angle': 0},
        ],
      },
      'getMapInfo_V2' when h['info'] != null => {
        'mid': '77',
        'outlineVer': '1',
        'info': h['info'],
      },
      'getMapSet_V2' => {
        'mid': '77',
        'msid': '3',
        'type': a['type'],
        'subsets': switch (a['type']) {
          'ar' => h['rooms'],
          'vw' => h['walls'],
          _ => h['noMop'],
        },
      },
      'getMapTrace' => {
        'totalCount': 201,
        'traceStart': a['traceStart'],
        'traceValue': (h['trace'] as List)[a['traceStart'] == 0 ? 0 : 1],
      },
      'getMajorMap' => {'mid': '77', 'value': h['major']},
      'getMinorMap' => {
        'mid': '77',
        'pieceIndex': a['pieceIndex'],
        'pieceValue': h['piece'],
      },
      _ => null,
    };
  }

  late final http.Client client = MockClient(_handle);

  String _decrypt(String text) {
    final data = base64.decode(text);
    final ephemeral = data.sublist(0, 65);
    final curve = ECCurve_secp256r1();
    final shared = (ECDHBasicAgreement()..init(_private)).calculateAgreement(
      ECPublicKey(curve.curve.decodePoint(ephemeral), curve),
    );
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(
          KeyParameter(eciesKey(shared, ephemeral)),
          128,
          data.sublist(65, 77),
          Uint8List(0),
        ),
      );
    return utf8.decode(cipher.process(data.sublist(77)));
  }

  Future<http.Response> _handle(http.Request request) async {
    final q = request.url.queryParameters;
    final body = request.method == 'POST'
        ? jsonDecode(request.body) as Map<String, dynamic>
        : null;
    requests.add((url: request.url, body: body));
    http.Response json(Object? value) =>
        http.Response.bytes(utf8.encode(jsonEncode(value)), 200);
    http.Response ok(Object? data) => json({'code': '0000', 'data': data});
    const account = {'uid': 'u1', 'accessToken': 'at1'};

    if (request.url.path.endsWith('endpoint/control')) return json({});
    if (request.method == 'GET') {
      final path = request.url.path;
      if (path.endsWith('start_watch/v2')) {
        if (q['pwd'] != md5Hex('eco_1234')) {
          return json({'ret': 'fail', 'code': 20, 'msg': 'pin'});
        }
        return json({
          'ret': 'ok',
          'region': 'eu-central-1',
          'channel': 'canal',
          'client_id': 'visor-1',
          'session': 's',
          'credentials': {
            'AccessKeyId': 'AK',
            'SecretAccessKey': 'SK',
            'SessionToken': 'ST',
          },
        });
      }
      if (path.endsWith('common/getConfig')) {
        return ok([
          {
            'key': 'PUBLIC.KEY.CONFIG',
            'value': jsonEncode({'publicKey': _publicKey}),
          },
        ]);
      }
      if (path.startsWith('/v2/') && path.endsWith('user/login2')) {
        final right =
            _decrypt(q['encryptAccount']!) == 'yo@ejemplo.com' &&
            _decrypt(q['encryptPwd']!) == 'clave+ñ';
        if (!right) return ok({'loginResult': 'PASSWORD_ERROR'});
        return ok(
          highRisk
              ? {'loginResult': 'HIGH_RISK', 'riskTicket': 'rt1'}
              : {'loginResult': 'SUCCESS', ...account},
        );
      }
      if (path.startsWith('/v1/') &&
          path.endsWith('user/sendEmailVerifyCode')) {
        return ok({'verifyId': 'v1'});
      }
      if (path.startsWith('/v2/') && path.endsWith('user/loginByRiskVerify')) {
        final right =
            q['riskTicket'] == 'rt1' &&
            q['verifyId'] == 'v1' &&
            q['verifyCode'] == '123456' &&
            _decrypt(q['encryptEmail']!) == 'yo@ejemplo.com';
        return right ? ok(account) : json({'code': '1012', 'msg': 'bad code'});
      }
      if (path.endsWith('auth/getAuthCode')) return ok({'authCode': 'ac1'});
      return http.Response('', 404);
    }

    switch (body!['todo']) {
      case 'loginByItToken':
        return json({
          'result': 'ok',
          'userId': 'short1',
          'token': 'tk1',
          'last': 604800000,
        });
      case 'GetDeviceList' || 'GetGlobalDeviceList':
        return json({
          'devices': [
            {
              'did': 'd1',
              'class': 'elrxgb',
              'resource': 'r1',
              'company': 'eco-ng',
              'nick': 'Robot',
              'service': {'mqs': 'control.ejemplo.net'},
            },
          ],
        });
    }
    if (tokenRejections > 0) {
      tokenRejections--;
      return json({'ret': 'fail', 'errno': 3, 'error': 'auth error'});
    }
    if (offline) return json({'ret': 'fail', 'errno': 4200});
    final name = body['cmdName'] as String;
    final args = ((body['payload'] as Map)['body'] as Map?)?['data'];
    commands.add((name: name, args: args));
    if (name.startsWith('set') && args is Map) {
      final getter = name.replaceFirst('set', 'get');
      robot[getter] = {...?robot[getter] as Map?, ...args};
    }
    final content = args is Map ? args['content'] : null;
    final type = content is Map ? content['type'] : null;
    if ((type == 'spotArea' || type == 'freeClean') &&
        type != acceptedCleanType) {
      return json({
        'ret': 'ok',
        'resp': {
          'body': {'code': 20011, 'msg': 'fail'},
        },
      });
    }
    final mapReply = home == null ? null : _mapReply(name, args);
    if (mapReply != null) {
      return json({
        'ret': 'ok',
        'resp': {
          'body': {'code': 0, 'msg': 'ok', 'data': mapReply},
        },
      });
    }
    final known = !name.startsWith('get') || robot.containsKey(name);
    return json({
      'ret': 'ok',
      'resp': {
        'body': known
            ? {'code': 0, 'msg': 'ok', 'data': robot[name]}
            : {'code': 20003, 'msg': 'not supported'},
      },
    });
  }
}
