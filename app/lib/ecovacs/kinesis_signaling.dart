import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'aws_signer.dart';
import 'cloud.dart';

/// Lo que intercambian la app y el robot para abrir el video. Es una interfaz
/// para poder sumar otra vía sin tocar el resto.
abstract interface class VideoSignaling {
  /// Servidores STUN/TURN en el formato de WebRTC.
  Future<List<Map<String, dynamic>>> connect();
  Stream<SignalingMessage> get messages;
  void sendOffer(Map<String, dynamic> offer);
  void sendCandidate(Map<String, dynamic> candidate);
  Future<void> close();
}

class SignalingMessage {
  const SignalingMessage(this.type, this.data);
  final String type;
  final Map<String, dynamic> data;

  static SignalingMessage? parse(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (json is! Map) return null;
    final type = (json['messageType'] ?? json['action']) as String?;
    if (type == null) return null;
    final payload = json['messagePayload'] as String? ?? '';
    final text = payload.isEmpty
        ? '{}'
        : utf8.decode(base64.decode(base64.normalize(payload)));
    final data = text.startsWith('{') ? jsonDecode(text) : {'text': text};
    return SignalingMessage(type, data as Map<String, dynamic>);
  }
}

/// Señalización por AWS Kinesis Video, la que usan los proyectos que ya
/// lograron ver la cámara.
class KinesisSignaling implements VideoSignaling {
  KinesisSignaling(
    this._watch, {
    http.Client? client,
    DateTime Function()? clock,
  }) : _http = client ?? http.Client(),
       _now = clock ?? DateTime.now;

  final WatchSession _watch;
  final http.Client _http;
  final DateTime Function() _now;
  WebSocketChannel? _socket;
  final _messages = StreamController<SignalingMessage>();

  late final _signer = AwsSigner(
    accessKey: _watch.accessKey,
    secretKey: _watch.secretKey,
    sessionToken: _watch.sessionToken,
    region: _watch.region,
  );

  @override
  Stream<SignalingMessage> get messages => _messages.stream;

  @override
  Future<List<Map<String, dynamic>>> connect() async {
    final control = Uri.https('kinesisvideo.${_watch.region}.amazonaws.com');
    final described = await _post(
      control.replace(path: '/describeSignalingChannel'),
      {'ChannelName': _watch.channel},
    );
    final arn = (described['ChannelInfo'] as Map)['ChannelARN'] as String;
    final found = await _post(
      control.replace(path: '/getSignalingChannelEndpoint'),
      {
        'ChannelARN': arn,
        'SingleMasterChannelEndpointConfiguration': {
          'Protocols': ['WSS', 'HTTPS'],
          'Role': 'VIEWER',
        },
      },
    );
    final endpoints = {
      for (final e in found['ResourceEndpointList'] as List)
        (e as Map)['Protocol'] as String: Uri.parse(
          e['ResourceEndpoint'] as String,
        ),
    };
    final ice = await _iceServers(endpoints['HTTPS'], arn);
    final socket = _socket = IOWebSocketChannel.connect(
      _signer.presign(endpoints['WSS']!, {
        'X-Amz-ChannelARN': arn,
        'X-Amz-ClientId': _watch.clientId,
      }, _now()),
      pingInterval: const Duration(seconds: 20),
    );
    await socket.ready.timeout(const Duration(seconds: 20));
    socket.stream.listen(
      (raw) {
        try {
          final message = SignalingMessage.parse(raw);
          if (message != null && !_messages.isClosed) _messages.add(message);
        } on Object catch (e) {
          if (!_messages.isClosed) _messages.addError(e);
        }
      },
      onError: (Object e) {
        if (!_messages.isClosed) _messages.addError(e);
      },
      onDone: () {
        if (!_messages.isClosed) _messages.close();
      },
    );
    return ice;
  }

  Future<List<Map<String, dynamic>>> _iceServers(Uri? host, String arn) async {
    final servers = <Map<String, dynamic>>[
      {'urls': 'stun:stun.kinesisvideo.${_watch.region}.amazonaws.com:443'},
    ];
    if (host == null) return servers;
    try {
      final config = await _post(
        host.replace(path: '/v1/get-ice-server-config'),
        {'ChannelARN': arn, 'ClientId': _watch.clientId, 'Service': 'TURN'},
      );
      for (final s in config['IceServerList'] as List? ?? const []) {
        servers.add({
          'urls': (s as Map)['Uris'],
          'username': s['Username'],
          'credential': s['Password'],
        });
      }
    } on CloudException {
      // Sin TURN igual anda en la misma red que el robot.
    }
    return servers;
  }

  @override
  void sendOffer(Map<String, dynamic> offer) =>
      _send('SDP_OFFER', offer, correlationId: const Uuid().v4());

  @override
  void sendCandidate(Map<String, dynamic> candidate) =>
      _send('ICE_CANDIDATE', candidate);

  void _send(
    String action,
    Map<String, dynamic> payload, {
    String? correlationId,
  }) => _socket?.sink.add(
    jsonEncode({
      'action': action,
      'correlationId': ?correlationId,
      'recipientClientId': 'MASTER',
      'messagePayload': base64.encode(utf8.encode(jsonEncode(payload))),
    }),
  );

  Future<Map<String, dynamic>> _post(Uri url, Map<String, dynamic> body) async {
    final text = jsonEncode(body);
    final response = await _http
        .post(
          url,
          headers: _signer.headers(url, text, _now()),
          body: utf8.encode(text),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw CloudException(
        'El servidor de video respondió HTTP ${response.statusCode}',
      );
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  @override
  Future<void> close() async {
    unawaited(_messages.close());
    unawaited(_socket?.sink.close());
    _http.close();
  }
}
