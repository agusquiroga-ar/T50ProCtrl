import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import 'cloud.dart';

class PushMessage {
  const PushMessage(this.name, this.payload, {required this.fromRobot});

  /// Interpreta un tópico `iot/atr/...` o `iot/p2p/...`.
  static PushMessage? parse(String topic, String payload) {
    final parts = topic.split('/');
    if (parts.length < 4 || parts[0] != 'iot') return null;
    return switch (parts[1]) {
      'atr' => PushMessage(parts[2], payload, fromRobot: true),
      // Pedidos y respuestas entre el robot y otra app, como la oficial.
      'p2p' when parts.length > 9 => PushMessage(
        '${parts[2]} ${parts[9] == 'q' ? '(pedido)' : '(respuesta)'}',
        payload,
        fromRobot: false,
      ),
      _ => null,
    };
  }

  final String name;
  final String payload;
  final bool fromRobot;
}

/// Mensajes que el robot publica solo, por el MQTT de Ecovacs.
class PushChannel {
  PushChannel(
    this._cloud,
    this._robot, {
    String? host,
    this.port = 443,
    this.secure = true,
  }) : _host = host ?? _cloud.mqttHost;

  final EcovacsCloud _cloud;
  final RobotInfo _robot;
  final String _host;
  final int port;
  final bool secure;

  final connected = ValueNotifier(false);
  final _messages = StreamController<PushMessage>.broadcast();
  Stream<PushMessage> get messages => _messages.stream;

  MqttServerClient? _client;
  bool _disposed = false;

  List<String> get topics {
    final path = '${_robot.did}/${_robot.model}/${_robot.resource}';
    return [
      'iot/atr/+/$path/j',
      'iot/p2p/+/+/+/+/$path/q/+/j',
      'iot/p2p/+/$path/+/+/+/p/+/j',
    ];
  }

  /// Conecta y reconecta hasta que se llame a [dispose].
  Future<void> start() async {
    var wait = 5;
    while (!_disposed) {
      try {
        await _session();
        wait = 5;
      } on Object catch (e) {
        debugPrint('MQTT: ${e.runtimeType}');
        wait = (wait * 2).clamp(5, 120);
      }
      if (_disposed) return;
      connected.value = false;
      await Future<void>.delayed(Duration(seconds: wait));
    }
  }

  Future<void> _session() async {
    final creds = await _cloud.credentials();
    if (_disposed) return;
    final closed = Completer<void>();
    final client =
        MqttServerClient.withPort(
            _host,
            '${creds.userId}@ecouser/${_cloud.deviceId}',
            port,
            maxConnectionAttempts: 1,
          )
          ..setProtocolV311()
          ..logging(on: false)
          ..keepAlivePeriod = 60
          ..connectTimeoutPeriod = 15000
          ..secure = secure
          ..onDisconnected = () {
            if (!closed.isCompleted) closed.complete();
          };
    if (secure) {
      client.securityContext = SecurityContext.defaultContext;
      // Igual que deebot-client: el certificado de este servidor no se
      // controla. Solo acá; el login y los comandos sí lo validan.
      client.onBadCertificate = (Object _) => true;
    }
    _client = client;
    StreamSubscription<void>? updates;
    try {
      await client.connect(creds.userId, creds.token);
      if (_disposed) return;
      updates = client.updates!.listen((batch) {
        for (final received in batch) {
          final payload = received.payload;
          if (payload is! MqttPublishMessage || _messages.isClosed) continue;
          final message = PushMessage.parse(
            received.topic,
            utf8.decode(payload.payload.message, allowMalformed: true),
          );
          if (message != null) _messages.add(message);
        }
      });
      for (final topic in topics) {
        client.subscribe(topic, MqttQos.atMostOnce);
      }
      connected.value = true;
      await closed.future;
    } finally {
      await updates?.cancel();
      client.disconnect();
    }
  }

  void dispose() {
    _disposed = true;
    _client?.disconnect();
    _messages.close();
  }
}
