import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Firma AWS Signature V4 con las credenciales temporales que da Ecovacs.
class AwsSigner {
  const AwsSigner({
    required this.accessKey,
    required this.secretKey,
    required this.sessionToken,
    required this.region,
  });

  final String accessKey;
  final String secretKey;
  final String sessionToken;
  final String region;
  static const _service = 'kinesisvideo';
  static const _algorithm = 'AWS4-HMAC-SHA256';

  Map<String, String> headers(Uri url, String body, DateTime now) {
    final date = _stamp(now);
    final headers = {
      'content-type': 'application/json',
      'host': url.host,
      'x-amz-date': date,
      'x-amz-security-token': sessionToken,
    };
    final names = headers.keys.toList()..sort();
    final canonical = [
      'POST',
      url.path.isEmpty ? '/' : url.path,
      '',
      for (final n in names) '$n:${headers[n]}',
      '',
      names.join(';'),
      _hash(body),
    ].join('\n');
    return {
      'content-type': headers['content-type']!,
      'x-amz-date': date,
      'x-amz-security-token': sessionToken,
      'authorization':
          '$_algorithm Credential=$accessKey/${_scope(date)}, '
          'SignedHeaders=${names.join(';')}, '
          'Signature=${_sign(canonical, date)}',
    };
  }

  /// Dirección de WebSocket firmada, válida por cinco minutos.
  Uri presign(Uri endpoint, Map<String, String> query, DateTime now) {
    final date = _stamp(now);
    final all = {
      ...query,
      'X-Amz-Algorithm': _algorithm,
      'X-Amz-Credential': '$accessKey/${_scope(date)}',
      'X-Amz-Date': date,
      'X-Amz-Expires': '299',
      'X-Amz-Security-Token': sessionToken,
      'X-Amz-SignedHeaders': 'host',
    };
    final names = all.keys.toList()..sort();
    final text = names
        .map((n) => '${_escape(n)}=${_escape(all[n]!)}')
        .join('&');
    final canonical = [
      'GET',
      '/',
      text,
      'host:${endpoint.authority}',
      '',
      'host',
      _hash(''),
    ].join('\n');
    return Uri.parse(
      '${endpoint.scheme}://${endpoint.authority}/?$text'
      '&X-Amz-Signature=${_sign(canonical, date)}',
    );
  }

  String _scope(String date) =>
      '${date.substring(0, 8)}/$region/$_service/aws4_request';

  String _sign(String canonical, String date) {
    final text = [_algorithm, date, _scope(date), _hash(canonical)].join('\n');
    var key = utf8.encode('AWS4$secretKey') as List<int>;
    for (final part in [
      date.substring(0, 8),
      region,
      _service,
      'aws4_request',
    ]) {
      key = Hmac(sha256, key).convert(utf8.encode(part)).bytes;
    }
    return '${Hmac(sha256, key).convert(utf8.encode(text))}';
  }

  static String _hash(String text) => '${sha256.convert(utf8.encode(text))}';

  static String _stamp(DateTime now) =>
      '${now.toUtc().toIso8601String().substring(0, 19).replaceAll(RegExp('[-:]'), '')}Z';

  // Uri.encodeComponent deja pasar !'()*, que AWS exige escapar.
  static String _escape(String text) => Uri.encodeComponent(text)
      .replaceAllMapped(
        RegExp(r"[!'()*]"),
        (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}',
      );
}
