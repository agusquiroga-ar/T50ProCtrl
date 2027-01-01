import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'cloud.dart';
import 'kinesis_signaling.dart';
import 'robot.dart';

enum LiveState {
  off('Cámara apagada'),
  asking('Pidiendo permiso a Ecovacs...'),
  connecting('Conectando con el robot...'),
  live('En vivo'),
  failed('No se pudo ver la cámara');

  const LiveState(this.label);
  final String label;
}

/// Sesión de cámara: del PIN al video. Una por vez.
class LiveView extends ChangeNotifier {
  LiveView(
    this._cloud,
    this._robot, {
    VideoSignaling Function(WatchSession)? signaling,
  }) : _newSignaling = signaling ?? KinesisSignaling.new;

  final EcovacsCloud _cloud;
  final Robot _robot;
  final VideoSignaling Function(WatchSession) _newSignaling;

  LiveState state = LiveState.off;
  String? error;

  /// Qué dijo Ecovacs del último PIN; `null` si no llegó a contestar.
  bool? pinAccepted;
  MediaStream? stream;

  /// Si se le pidió al robot que mande audio.
  bool listening = false;
  String? _clientId;

  RTCPeerConnection? _peer;
  VideoSignaling? _signaling;
  StreamSubscription<SignalingMessage>? _messages;
  Timer? _keepAlive;
  Timer? _deadline;

  /// Cambia en cada arranque y cada corte: lo que llegue de una sesión vieja
  /// se descarta.
  int _session = 0;
  bool _answered = false;
  final _early = <RTCIceCandidate>[];
  bool _disposed = false;

  bool get active => switch (state) {
    LiveState.asking || LiveState.connecting || LiveState.live => true,
    _ => false,
  };

  Future<void> start(String pin) async {
    await _close();
    final session = _session;
    bool stale() => session != _session;
    error = null;
    pinAccepted = null;
    _set(LiveState.asking);
    try {
      final watch = await _cloud.startWatch(_robot.info, pin);
      if (stale()) return;
      pinAccepted = true;
      _clientId = watch.clientId;
      _set(LiveState.connecting);
      await _ping();
      if (stale()) return;
      _keepAlive = Timer.periodic(const Duration(seconds: 35), (_) => _ping());
      _deadline = Timer(const Duration(seconds: 45), () {
        _fail('El robot no mandó video. Probá de nuevo en unos segundos.');
      });

      final signaling = _signaling = _newSignaling(watch);
      final servers = await signaling.connect();
      if (stale()) return await signaling.close();
      final peer = await createPeerConnection({
        'iceServers': servers,
        'sdpSemantics': 'unified-plan',
      });
      if (stale()) return await peer.close();
      _peer = peer;
      var offered = false;
      final own = <Map<String, dynamic>>[];
      _listen(peer, signaling, session, (candidate) {
        // Aparecen apenas se fija la oferta, a veces antes de mandarla, y el
        // robot no puede usarlos sin ella.
        offered ? signaling.sendCandidate(candidate) : own.add(candidate);
      });

      await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv),
      );
      await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      final offer = await peer.createOffer();
      await peer.setLocalDescription(offer);
      if (stale()) return;
      signaling.sendOffer({'type': 'offer', 'sdp': offer.sdp});
      offered = true;
      own.forEach(signaling.sendCandidate);
    } on Object catch (e) {
      if (stale()) return;
      if (e is CloudException && e.kind == CloudErrorKind.videoPin) {
        pinAccepted = false;
      }
      _fail(_describe(e));
    }
  }

  void _listen(
    RTCPeerConnection peer,
    VideoSignaling signaling,
    int session,
    void Function(Map<String, dynamic>) onCandidate,
  ) {
    peer
      ..onIceCandidate = (candidate) {
        if (session != _session || (candidate.candidate ?? '').isEmpty) return;
        onCandidate(Map<String, dynamic>.from(candidate.toMap() as Map));
      }
      ..onTrack = (event) {
        if (session != _session || event.streams.isEmpty) return;
        stream = event.streams.first;
        if (event.track.kind == 'video') {
          _deadline?.cancel();
          _set(LiveState.live);
        }
      }
      ..onConnectionState = (value) {
        if (session != _session) return;
        _robot.note('Cámara', value.name, error: false);
        if (value == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          _fail('Se cortó la conexión con la cámara');
        }
      };
    _messages = signaling.messages.listen(
      (message) async {
        if (session != _session) return;
        // Solo el tipo: el contenido lleva direcciones de la red de la casa.
        _robot.note('Cámara', message.type, error: false);
        try {
          await _receive(peer, message);
        } on Object catch (e) {
          if (session == _session) _fail(_describe(e));
        }
      },
      onError: (Object e) {
        if (session == _session && !_answered) _fail(_describe(e));
      },
      onDone: () {
        // Después de la respuesta, el video ya no depende de este servidor.
        if (session == _session && !_answered) {
          _fail('El servidor de video cerró la conexión');
        }
      },
    );
  }

  Future<void> _receive(RTCPeerConnection peer, SignalingMessage m) async {
    switch (m.type) {
      case 'SDP_ANSWER' when !_answered:
        await peer.setRemoteDescription(
          RTCSessionDescription(m.data['sdp'] as String?, 'answer'),
        );
        _answered = true;
        for (final candidate in _early) {
          await peer.addCandidate(candidate);
        }
        _early.clear();
      case 'ICE_CANDIDATE':
        final candidate = RTCIceCandidate(
          m.data['candidate'] as String?,
          m.data['sdpMid']?.toString(),
          (m.data['sdpMLineIndex'] as num?)?.toInt(),
        );
        // Pueden llegar antes que la respuesta.
        _answered ? await peer.addCandidate(candidate) : _early.add(candidate);
      case 'GO_AWAY' when !_answered:
        _fail('El servidor de video pidió empezar de nuevo');
    }
  }

  Future<void> _ping() async {
    try {
      await _cloud.appPing(_robot.info);
    } on Object catch (e) {
      _robot.note('Cámara: mantener prendida', _describe(e));
    }
  }

  /// Abre o cierra el canal de audio. En otra T50 no está confirmado que el
  /// micrófono se oiga.
  Future<CommandResult> listen(bool on) async {
    final session = _session;
    final result = await _robot.send(
      'setAudioCallState',
      on ? {'state': 1, 'clientId': _clientId} : {'state': 0},
    );
    if (result.ok && session == _session) {
      listening = on;
      _set(state);
    }
    return result;
  }

  Future<void> stop() async {
    if (listening) {
      await listen(false).timeout(
        const Duration(seconds: 5),
        onTimeout: () => const CommandResult(ok: false),
      );
    }
    await _close();
    _set(LiveState.off);
  }

  Future<void> _close() async {
    _session++;
    _keepAlive?.cancel();
    _deadline?.cancel();
    _answered = false;
    listening = false;
    _clientId = null;
    _early.clear();
    final (peer, signaling, messages) = (_peer, _signaling, _messages);
    _peer = null;
    _signaling = null;
    _messages = null;
    stream = null;
    unawaited(messages?.cancel());
    await signaling?.close();
    await peer?.close();
    await peer?.dispose();
  }

  void _fail(String message) {
    unawaited(_close());
    error = message;
    _robot.note('Cámara', message);
    _set(LiveState.failed);
  }

  String _describe(Object e) => e is CloudException
      ? e.message
      : 'Falló la conexión de video (${e.runtimeType})';

  void _set(LiveState value) {
    state = value;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_close());
    super.dispose();
  }
}
