import 'dart:convert';

const _private = {
  'ip', 'ssid', 'bssid', 'mac', 'did', 'sn', 'imageurl', 'token', //
  'userid', 'uid', 'auth', 'accesstoken', 'resource', 'password', 'pwd',
  'email', 'clientid',
};

/// El dibujo de la casa, el recorrido y los nombres de los ambientes.
const _home = {
  'info', 'subsets', 'tracevalue', 'piecevalue', 'name', 'nick', //
};

/// Copia sin datos personales, para compartir un registro o un informe.
Object? redact(Object? value) => switch (value) {
  Map m => {
    for (final e in m.entries)
      '${e.key}': switch ('${e.key}'.toLowerCase()) {
        final k when _private.contains(k) => '<oculto>',
        final k when _home.contains(k) && e.value is String =>
          '<oculto, ${(e.value as String).length} caracteres>',
        // Coordenadas de un ambiente o de una zona.
        'value' when e.value is String && m.containsKey('mssid') => '<oculto>',
        _ => redact(e.value),
      },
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
