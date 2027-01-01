import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'account_crypto.dart';
import 'regions.dart';

// Protocolo portado de deebot-client (GPL-3.0). Las claves son las de la app
// oficial, públicas en esa librería; no identifican a ningún usuario.
const _clientKey = '1520391301804';
const _clientSecret = '6c319b2a5cd3e66e39159c2e28f2fce9';
const _authClientKey = '1520391491841';
const _authClientSecret = '77ef58ce3afbe337da74aa8c5ab963a9';
const _publicKeyConfig = 'PUBLIC.KEY.CONFIG';
const _realm = 'ecouser.net';
const _timeout = Duration(seconds: 60);

enum CloudErrorKind { credentials, badCode, needsVerification, expired, other }

class CloudException implements Exception {
  CloudException(this.message, [this.kind = CloudErrorKind.other]);
  final String message;
  final CloudErrorKind kind;
  @override
  String toString() => message;
}

final _wrongCredentials = CloudException(
  'Email o contraseña incorrectos',
  CloudErrorKind.credentials,
);

/// Lo que se guarda para renovar la sesión sin volver a pedir la contraseña.
class Account {
  const Account({required this.userId, required this.accessToken});
  final String userId;
  final String accessToken;
}

class Credentials {
  const Credentials(this.userId, this.token, this.expiresAt);
  final String userId;
  final String token;
  final DateTime expiresAt;
}

class RobotInfo {
  const RobotInfo({
    required this.did,
    required this.model,
    required this.resource,
    required this.name,
  });

  factory RobotInfo.fromJson(Map<String, dynamic> json) => RobotInfo(
    did: '${json['did']}',
    model: '${json['class']}',
    resource: '${json['resource']}',
    name: [
      json['nick'],
      json['deviceName'],
      'Robot',
    ].firstWhere((n) => n is String && n.isNotEmpty) as String,
  );

  final String did;
  final String model;
  final String resource;
  final String name;
}

class EcovacsCloud {
  EcovacsCloud({
    required this.deviceId,
    required String country,
    this._account,
    http.Client? client,
    Uri? overrideUrl,
    DateTime Function()? clock,
  }) : country = switch (country.toUpperCase()) {
         'GB' => 'UK',
         final c => c,
       },
       _region = regionPostfix(country),
       _http = client ?? http.Client(),
       _override = overrideUrl,
       _now = clock ?? DateTime.now;

  final String deviceId;
  final String country;
  final String _region;
  final http.Client _http;
  final Uri? _override;
  final DateTime Function() _now;

  String? _riskTicket;
  String? _verifyId;
  Uint8List? _publicKey;
  Account? _account;
  Account? get account => _account;
  Credentials? _credentials;
  Future<Credentials>? _renewing;

  bool get _china => country == 'CN';
  String get _tld => _china ? 'cn' : 'com';
  String get mqttHost => 'mq$_region.ecouser.net';
  Uri get _portal => _override ?? Uri.https('portal$_region.ecouser.net');
  Uri get _loginHost =>
      _override ?? Uri.https('gl-${country.toLowerCase()}-api.ecovacs.$_tld');
  Uri get _authHost =>
      _override ??
      Uri.https('gl-${country.toLowerCase()}-openapi.ecovacs.$_tld');

  Map<String, String> get _meta => {
    'lang': 'EN',
    'appCode': 'global_e',
    'appVersion': '3.16.1',
    'channel': 'google_play',
    'deviceType': '1',
    'country': country.toLowerCase(),
    'deviceId': deviceId,
  };

  /// Login de la app actual. Si tira [CloudErrorKind.needsVerification], hay
  /// que pedir el código con [requestVerificationCode] y seguir con [verify].
  Future<void> login(String email, String password) async {
    _riskTicket = _verifyId = null;
    final data = await _privateApi('v2', 'user/login2', {
      'encryptAccount': await _encrypt(email),
      'encryptPwd': await _encrypt(password),
    });
    switch (data is Map ? data['loginResult'] : null) {
      case 'HIGH_RISK':
        _riskTicket = '${(data as Map)['riskTicket']}';
        throw CloudException(
          'Ecovacs pide verificar este equipo',
          CloudErrorKind.needsVerification,
        );
      case 'SUCCESS' || null:
        await _completeLogin(data);
      case 'PASSWORD_ERROR':
        throw _wrongCredentials;
      case final other:
        throw CloudException('Ecovacs rechazó el login: $other');
    }
  }

  Future<void> requestVerificationCode(String email) async {
    final data = await _privateApi('v1', 'user/sendEmailVerifyCode', {
      'encryptEmail': await _encrypt(email),
      'verifyType': 'EMAIL_LOGIN_RISK_CHECK',
      'supportChar': 'N',
      'isForce': 'N',
    });
    final id = data is Map ? data['verifyId'] : null;
    if (id == null) throw CloudException('Ecovacs no mandó el código');
    _verifyId = '$id';
  }

  Future<void> verify(String email, String code) async {
    final data = await _privateApi('v2', 'user/loginByRiskVerify', {
      'riskTicket': _riskTicket!,
      'encryptEmail': await _encrypt(email),
      'verifyId': _verifyId!,
      'verifyCode': code.trim(),
    });
    await _completeLogin(data);
    _riskTicket = _verifyId = null;
  }

  /// Credenciales vigentes; las renueva si vencieron.
  Future<Credentials> credentials({bool force = false}) {
    final current = _credentials;
    if (!force && current != null && current.expiresAt.isAfter(_now())) {
      return Future.value(current);
    }
    final account = _account;
    if (account == null) {
      throw CloudException('No hay sesión iniciada', CloudErrorKind.expired);
    }
    return _renewing ??= _loginWithAccount(account)
        .whenComplete(() => _renewing = null);
  }

  Future<List<RobotInfo>> robots() async {
    final userId = (await credentials()).userId;
    final robots = <String, RobotInfo>{};
    for (final (path, todo) in [
      ('users/user.do', 'GetDeviceList'),
      ('appsvr/app.do', 'GetGlobalDeviceList'),
    ]) {
      final response = await post(path, {'userid': userId, 'todo': todo});
      for (final device in (response['devices'] as List? ?? const [])) {
        // Los "eco-legacy" usan otro protocolo (XMPP), que esta app no habla.
        if (device is Map<String, dynamic> && device['company'] == 'eco-ng') {
          final robot = RobotInfo.fromJson(device);
          robots[robot.did] = robot;
        }
      }
    }
    return robots.values.toList();
  }

  /// Manda un comando al robot y devuelve la respuesta cruda de la nube.
  Future<Map<String, dynamic>> command(
    RobotInfo robot,
    String name, [
    Object? args,
  ]) async {
    final hasArgs = switch (args) {
      null => false,
      Map m => m.isNotEmpty,
      List l => l.isNotEmpty,
      _ => true,
    };
    return post(
      'iot/devmanager.do',
      {
        'cmdName': name,
        'payload': {
          'header': {
            'pri': '1',
            'ts': _now().millisecondsSinceEpoch / 1000,
            'tzm': 480,
            'ver': '0.0.50',
          },
          if (hasArgs) 'body': {'data': args},
        },
        'payloadType': 'j',
        'td': 'q',
        'toId': robot.did,
        'toRes': robot.resource,
        'toType': robot.model,
      },
      query: {'mid': robot.model, 'did': robot.did, 'td': 'q'},
    );
  }

  Future<List<Map<String, dynamic>>> cleanLogs(RobotInfo robot) async {
    final response = await post(
      'lg/log.do',
      {'td': 'GetCleanLogs', 'did': robot.did, 'resource': robot.resource},
      query: {'td': 'GetCleanLogs'},
    );
    return (response['logs'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  /// POST autenticado. Si el servidor rechaza el token, lo renueva una vez.
  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body, {
    Map<String, String>? query,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final creds = await credentials(force: attempt > 0);
      final response = await _portalPost(
        path,
        {
          ...body,
          'auth': {
            'with': 'users',
            'userid': creds.userId,
            'realm': _realm,
            'token': creds.token,
            'resource': deviceId,
          },
        },
        query == null
            ? null
            : {
                ...query,
                'u': creds.userId,
                'cv': '1.67.3',
                't': 'a',
                'av': '1.3.1',
              },
      );
      if (attempt == 0 && '${response['errno']}' == '3') continue;
      return response;
    }
  }

  void close() => _http.close();

  Future<void> _completeLogin(Object? data) async {
    if (data case {
      'uid': final Object uid,
      'accessToken': final Object token,
    }) {
      final account = Account(userId: '$uid', accessToken: '$token');
      await _loginWithAccount(account);
      _account = account;
    } else {
      throw CloudException('Ecovacs respondió algo inesperado al login');
    }
  }

  Future<Credentials> _loginWithAccount(Account account) async {
    final auth = await _signedGet(
      _authHost.replace(path: '/v1/global/auth/getAuthCode'),
      signParams(
        {
          'uid': account.userId,
          'accessToken': account.accessToken,
          'bizType': 'ECOVACS_IOT',
          'deviceId': deviceId,
          'authTimespan': '${_now().millisecondsSinceEpoch}',
        },
        {'openId': 'global'},
        _authClientKey,
        _authClientSecret,
      ),
    );
    final code = auth is Map ? auth['authCode'] : null;
    if (code == null) throw CloudException('Ecovacs no devolvió el código');

    for (var attempt = 0; attempt < 3; attempt++) {
      final r = await _portalPost('users/user.do', {
        'edition': 'ECOGLOBLE',
        'userId': account.userId,
        'token': '$code',
        'realm': _realm,
        'resource': deviceId,
        'org': _china ? 'ECOCN' : 'ECOWW',
        'last': '',
        'country': _china ? 'Chinese' : country,
        'todo': 'loginByItToken',
      }, null);
      if (r['result'] == 'ok') {
        final life = int.tryParse('${r['last']}') ?? 604800000;
        return _credentials = Credentials(
          '${r['userId']}',
          '${r['token']}',
          _now().add(Duration(milliseconds: life * 99 ~/ 100)),
        );
      }
      if (r['error'] != 'set token error.') {
        throw CloudException('Ecovacs rechazó la sesión: ${r['error']}');
      }
    }
    throw CloudException('Ecovacs no pudo crear la sesión, probá de nuevo');
  }

  Future<String> _encrypt(String text) async =>
      encryptText(text, _publicKey ??= await _fetchPublicKey());

  Future<Uint8List> _fetchPublicKey() async {
    final config = await _privateApi('v1', 'common/getConfig', {
      'keys': _publicKeyConfig,
    });
    for (final entry in config is List ? config : const []) {
      if (entry case {'key': _publicKeyConfig, 'value': final String value}) {
        return base64.decode((jsonDecode(value) as Map)['publicKey'] as String);
      }
    }
    throw CloudException('Ecovacs no publicó la clave para iniciar sesión');
  }

  Future<Object?> _privateApi(
    String version,
    String endpoint,
    Map<String, String> params,
  ) {
    final now = _now().millisecondsSinceEpoch;
    final m = _meta;
    return _signedGet(
      _loginHost.replace(
        path:
            '/$version/private/${m['country']}/${m['lang']}/$deviceId/'
            '${m['appCode']}/${m['appVersion']}/${m['channel']}/'
            '${m['deviceType']}/$endpoint',
      ),
      signParams(
        {
          ...params,
          'requestId': md5Hex('${now / 1000}'),
          'authTimespan': '$now',
          'authTimeZone': 'GMT-8',
        },
        m,
        _clientKey,
        _clientSecret,
      ),
    );
  }

  Future<Object?> _signedGet(Uri url, Map<String, String> params) async {
    final response = await _http
        .get(url.replace(queryParameters: params))
        .timeout(_timeout);
    final json = _decode(response, url);
    final message = '${json['msg'] ?? ''}';
    return switch (json['code']) {
      '0000' => json['data'],
      '1005' || '1010' => throw _wrongCredentials,
      '1012' => throw CloudException(
        'El código no es válido o venció',
        CloudErrorKind.badCode,
      ),
      final code => throw CloudException('Ecovacs devolvió $code: $message'),
    };
  }

  Future<Map<String, dynamic>> _portalPost(
    String path,
    Map<String, dynamic> body,
    Map<String, String>? query,
  ) async {
    final url = _portal.replace(path: '/api/$path', queryParameters: query);
    final response = await _http
        .post(
          url,
          headers: const {
            'Content-Type': 'application/json',
            'User-Agent':
                'Dalvik/2.1.0 (Linux; U; Android 5.1.1; A5010 Build/LMY48Z)',
          },
          body: jsonEncode(body),
        )
        .timeout(_timeout);
    return _decode(response, url);
  }

  Map<String, dynamic> _decode(http.Response response, Uri url) {
    if (response.statusCode != 200) {
      throw CloudException('${url.host} respondió HTTP ${response.statusCode}');
    }
    try {
      return jsonDecode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } on Object {
      throw CloudException('${url.host} respondió algo que no es JSON');
    }
  }
}
