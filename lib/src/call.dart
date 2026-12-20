import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';

enum VeycallState { idle, connecting, listening, thinking, speaking, ended }

class VeycallLine {
  const VeycallLine({required this.fromAgent, required this.text, required this.isFinal});

  final bool fromAgent;
  final String text;

  /// False while the sentence is still being said.
  final bool isFinal;
}

/// The microphone and the speaker, apart from the call itself so the call is tested without a phone.
abstract class CallAudio {
  /// Asks for the microphone and starts it (16 kHz, 16-bit, mono). Throws MIC_DENIED when refused.
  Future<void> start({
    required void Function(Uint8List pcm) onFrame,
    required void Function() onDrained,
    required void Function() onInterrupted,
  });

  /// Plays 16-bit mono PCM after what is already waiting.
  void play(Uint8List pcm, int rate);

  /// Drops everything still to play (the caller spoke over the agent).
  void flush();

  bool get playing;

  set muted(bool muted);

  Future<void> stop();
}

/// A voice call with the agent. Listen to it to rebuild your screen. One object makes one call.
class VeycallCall extends ChangeNotifier {
  VeycallCall({required this.api, required this.audio, WebSocketChannel Function(Uri)? connect})
    : _connect = connect ?? WebSocketChannel.connect;

  final VeycallApi api;
  final CallAudio audio;
  final WebSocketChannel Function(Uri) _connect;

  WebSocketChannel? _ws;
  VeycallState _state = VeycallState.idle;
  VeycallState _server = VeycallState.listening;
  List<VeycallLine> _transcript = const [];
  VeycallException? _error;
  String _agentText = '';
  bool _open = false;
  bool _hangup = false;
  bool _muted = false;
  bool _disposed = false;

  VeycallState get state => _state;
  List<VeycallLine> get transcript => _transcript;
  VeycallException? get error => _error;
  bool get inCall => _state != VeycallState.idle && _state != VeycallState.ended;

  bool get muted => _muted;
  set muted(bool muted) {
    _muted = muted;
    audio.muted = muted;
    _changed();
  }

  bool get _ended => _state == VeycallState.ended;

  /// Starts the call. Doesn't throw: a failure ends the call and is in [error].
  Future<void> start() async {
    if (_state != VeycallState.idle) return;
    _set(VeycallState.connecting);
    try {
      // The microphone first: no session is opened (nor paid) when it is refused.
      await audio.start(
        onFrame: (pcm) {
          if (_open) _ws?.sink.add(pcm);
        },
        onDrained: _drained,
        onInterrupted: end,
      );
      if (_ended) return audio.stop();
      final url = await api.createSession();
      if (_ended) return;
      final ws = _ws = _connect(url.replace(queryParameters: {...url.queryParameters, 'audio': 'pcm'}));
      await ws.ready.timeout(const Duration(seconds: 15));
      if (_ended) {
        unawaited(ws.sink.close());
        return;
      }
      _open = true;
      ws.stream.listen(_receive, onError: (Object _) => _finish(), onDone: _finish, cancelOnError: true);
    } catch (e) {
      if (_ended) return;
      _error = e is VeycallException ? e : const VeycallException('CONNECTION_FAILED', "Couldn't connect to the call");
      unawaited(_ws?.sink.close().then((_) {}, onError: (_) {}));
      _finish();
    }
  }

  /// Writes to the agent during the call; it answers out loud.
  void sendText(String text) => _send({'type': 'input.text', 'text': text});

  /// Stops the agent talking.
  void interrupt() {
    audio.flush();
    _send({'type': 'response.cancel'});
    _refresh();
  }

  void end() {
    if (_ended) return;
    _send({'type': 'session.end'});
    _finish();
  }

  @override
  void dispose() {
    end();
    _disposed = true;
    super.dispose();
  }

  void _receive(Object? data) {
    if (data is! String || _ended) return;
    final Map<String, dynamic> ev;
    try {
      ev = jsonDecode(data) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final text = ev['text'] as String? ?? '';
    switch (ev['type']) {
      case 'agent.state':
        switch (ev['state']) {
          case 'interrupted':
            audio.flush();
            _server = VeycallState.listening;
          case 'listening' || 'idle':
            _server = VeycallState.listening;
          case 'thinking':
            _server = VeycallState.thinking;
          case 'speaking':
            _server = VeycallState.speaking;
        }
        _refresh();
      case 'transcript.partial':
        _hangup = false;
        _line(VeycallLine(fromAgent: false, text: text, isFinal: false));
      case 'transcript.final':
        _line(VeycallLine(fromAgent: ev['speaker'] == 'agent', text: text, isFinal: true));
      case 'agent.response.delta':
        _agentText += text;
        _line(VeycallLine(fromAgent: true, text: _agentText, isFinal: false));
      case 'agent.response':
        _agentText = '';
        _line(VeycallLine(fromAgent: true, text: text, isFinal: true));
      case 'audio.output':
        final mime = ev['mime_type'] as String? ?? '';
        if (!mime.startsWith('audio/pcm')) return;
        final rate = int.tryParse(RegExp(r'rate=(\d+)').firstMatch(mime)?.group(1) ?? '') ?? 24000;
        audio.play(base64Decode(ev['data'] as String), rate);
        _refresh();
      case 'agent.hangup':
        // The agent said goodbye: its last words play first.
        _hangup = true;
        if (!audio.playing) _drained();
      case 'session.ended':
        _finish();
      case 'error':
        _error = VeycallException(ev['code'] as String? ?? 'CALL_ERROR', ev['message'] as String? ?? 'Call error');
        _changed();
    }
  }

  void _drained() {
    _refresh();
    if (!_hangup) return;
    Timer(const Duration(milliseconds: 600), () {
      if (_hangup && !audio.playing) end();
    });
  }

  void _line(VeycallLine line) {
    _transcript = addLine(_transcript, line);
    _changed();
  }

  /// While its voice is still playing, the agent is speaking, whatever the server says.
  void _refresh() {
    if (!_ended) _set(audio.playing ? VeycallState.speaking : _server);
  }

  void _set(VeycallState state) {
    if (state == _state) return;
    _state = state;
    _changed();
  }

  void _send(Map<String, Object> event) {
    if (_open) _ws?.sink.add(jsonEncode(event));
  }

  void _finish() {
    if (_ended) return;
    _set(VeycallState.ended);
    // Closing sends what is still waiting first.
    if (_open) unawaited(_ws?.sink.close().then((_) {}, onError: (_) {}));
    _open = false;
    unawaited(audio.stop().catchError((_) {}));
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }
}

/// A partial line replaces the previous partial line of the same speaker.
@visibleForTesting
List<VeycallLine> addLine(List<VeycallLine> all, VeycallLine line) {
  for (var i = all.length - 1; i >= 0 && i >= all.length - 2; i--) {
    if (all[i].fromAgent == line.fromAgent && !all[i].isFinal) return [...all]..[i] = line;
  }
  return [...all, line];
}
