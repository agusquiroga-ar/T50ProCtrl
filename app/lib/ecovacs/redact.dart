import 'dart:convert';

const _private = {
  'ip', 'ssid', 'bssid', 'mac', 'did', 'sn', 'imageurl', 'token', //
  'userid', 'uid', 'auth', 'accesstoken', 'resource', 'password', 'pwd',
  'email', 'clientid',
};

/// Copia sin datos personales, para compartir un registro o un informe.
Object? redact(Object? value) => switch (value) {
  Map m => {
    for (final e in m.entries)
      '${e.key}': _private.contains('${e.key}'.toLowerCase())
          ? '<oculto>'
          : redact(e.value),
  },
  List l => l.map(redact).toList(),
  _ => value,
};

String prettyJson(Object? value) {
  if (value == null) return '';
  try {
    return const JsonEncoder.withIndent('  ').convert(value);
  } on Object {
    return '$value';
  }
}
