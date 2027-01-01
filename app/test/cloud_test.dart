import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';
import 'package:t50proctrl/ecovacs/account_crypto.dart';
import 'package:t50proctrl/ecovacs/cloud.dart';

import 'fake_ecovacs.dart';

EcovacsCloud cloudFor(FakeEcovacs fake, {Account? account}) => EcovacsCloud(
  deviceId: 'dev1',
  country: 'AR',
  account: account,
  client: fake.client,
);

const account = Account(userId: 'u1', accessToken: 'at1');

Matcher failsWith(CloudErrorKind kind) =>
    throwsA(isA<CloudException>().having((e) => e.kind, 'kind', kind));

void main() {
  test('la firma coincide con el vector del protocolo', () {
    final signed = signParams(
      {
        'encryptAccount': 'QUJD+/==',
        'encryptPwd': 'REVG+/==',
        'requestId': '0' * 32,
        'authTimespan': '1767300000000',
        'authTimeZone': 'GMT-8',
      },
      {
        'country': 'ar',
        'lang': 'EN',
        'deviceId': '0123456789abcdef0123456789abcdef',
        'appCode': 'global_e',
        'appVersion': '3.16.1',
        'channel': 'google_play',
        'deviceType': '1',
      },
      '1520391301804',
      '6c319b2a5cd3e66e39159c2e28f2fce9',
    );
    expect(signed['authSign'], '59fa4644e9ecf98c749819e44b81ddbf');
    expect(signed.containsKey('country'), isFalse);
  });

  test('cifra con RSA PKCS#1 v1.5', () {
    final random = FortunaRandom()..seed(KeyParameter(Uint8List(32)));
    final pair =
        (RSAKeyGenerator()..init(
              ParametersWithRandom(
                RSAKeyGeneratorParameters(BigInt.from(65537), 1024, 16),
                random,
              ),
            ))
            .generateKeyPair();
    final der = ASN1Sequence(
      elements: [
        ASN1Sequence(
          elements: [
            ASN1ObjectIdentifier.fromIdentifierString('1.2.840.113549.1.1.1'),
            ASN1Null(),
          ],
        ),
        ASN1BitString(
          stringValues: ASN1Sequence(
            elements: [
              ASN1Integer(pair.publicKey.modulus),
              ASN1Integer(pair.publicKey.exponent),
            ],
          ).encode(),
        ),
      ],
    ).encode();
    final cipher = PKCS1Encoding(RSAEngine())
      ..init(false, PrivateKeyParameter<RSAPrivateKey>(pair.privateKey));
    final plain = cipher.process(base64.decode(encryptText('clave+ñ', der)));
    expect(utf8.decode(plain), 'clave+ñ');
  });

  // Los pedidos fueron capturados de deebot-client 17.1.0 con el reloj fijo.
  test('después del login, pide lo mismo que deebot-client', () async {
    final golden =
        (jsonDecode(
              File('test/fixtures/deebot_client_requests.json')
                  .readAsStringSync(),
            ) as List)
            .skip(1) // El login viejo, que ya no se usa.
            .cast<Map<String, dynamic>>();
    final seen = <Map<String, dynamic>>[];
    final fake = FakeEcovacs();
    final cloud = EcovacsCloud(
      deviceId: 'dev1',
      country: 'AR',
      account: account,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1767225600000),
      client: MockClient((r) async {
        seen.add({
          'method': r.method,
          'path': r.url.path,
          'query': r.url.queryParameters,
          'body': r.method == 'POST' ? jsonDecode(r.body) : null,
        });
        final copy = http.Request(r.method, r.url)..body = r.body;
        return http.Response.fromStream(await fake.client.send(copy));
      }),
    );
    final robot = (await cloud.robots()).single;
    await cloud.command(robot, 'getBattery');
    await cloud.command(robot, 'clean_V2', {
      'act': 'start',
      'content': {'type': 'auto'},
    });
    expect(seen, unorderedEquals(golden.map(equals)));
  });

  test('usa los servidores de la región de la cuenta', () async {
    final fake = FakeEcovacs();
    await cloudFor(fake).login('yo@ejemplo.com', 'clave+ñ');
    expect(fake.requests.map((r) => r.url.host).toSet(), {
      'gl-ar-api.ecovacs.com',
      'gl-ar-openapi.ecovacs.com',
      'portal-ww.ecouser.net',
    });
    expect(cloudFor(fake).mqttHost, 'mq-ww.ecouser.net');
  });

  test('la contraseña nunca viaja en claro', () async {
    final fake = FakeEcovacs();
    await cloudFor(fake).login('yo@ejemplo.com', 'clave+ñ');
    for (final r in fake.requests) {
      final all = '${Uri.decodeFull('${r.url}')} ${r.body}';
      expect(all, isNot(contains('clave')));
      expect(all, isNot(contains('yo@ejemplo.com')));
    }
  });

  test('contraseña equivocada', () {
    expect(
      cloudFor(FakeEcovacs()).login('yo@ejemplo.com', 'otra'),
      failsWith(CloudErrorKind.credentials),
    );
  });

  test('verifica el equipo con el código del mail', () async {
    final cloud = cloudFor(FakeEcovacs(highRisk: true));
    await expectLater(
      cloud.login('yo@ejemplo.com', 'clave+ñ'),
      failsWith(CloudErrorKind.needsVerification),
    );
    await cloud.requestVerificationCode('yo@ejemplo.com');
    await expectLater(
      cloud.verify('yo@ejemplo.com', '000'),
      failsWith(CloudErrorKind.badCode),
    );
    await cloud.verify('yo@ejemplo.com', ' 123456 ');
    expect(cloud.account!.accessToken, 'at1');
  });

  test('renueva el token una sola vez si lo rechazan', () async {
    final fake = FakeEcovacs()..tokenRejections = 1;
    final cloud = cloudFor(fake, account: account);
    final robot = (await cloud.robots()).single;
    expect((await cloud.command(robot, 'getBattery'))['ret'], 'ok');

    fake.tokenRejections = 5;
    expect((await cloud.command(robot, 'getBattery'))['ret'], 'fail');
    expect(fake.tokenRejections, 3);
  });

  test('dos pedidos juntos comparten la renovación', () async {
    final fake = FakeEcovacs();
    final cloud = cloudFor(fake, account: account);
    await Future.wait([cloud.credentials(), cloud.credentials()]);
    expect(
      fake.requests.where((r) => r.body?['todo'] == 'loginByItToken').length,
      1,
    );
  });
}
