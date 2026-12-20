import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:veycall_flutter/src/api.dart';
import 'package:veycall_flutter/src/call.dart';
import 'package:veycall_flutter/src/chat.dart';

class FakeAudio implements CallAudio {
  late void Function(Uint8List) onFrame;
  late void Function() onDrained;
  late void Function() onInterrupted;
  bool denied = false;
  bool stopped = false;
  int flushed = 0;
  final played = <(int, int)>[];

  @override
  bool playing = false;
  @override
  bool muted = false;

  @override
  Future<void> start({
    required void Function(Uint8List pcm) onFrame,
    required void Function() onDrained,
    required void Function() onInterrupted,
  }) async {
    if (denied) throw const VeycallException('MIC_DENIED', 'no');
    this.onFrame = onFrame;
    this.onDrained = onDrained;
    this.onInterrupted = onInterrupted;
  }

  @override
  void play(Uint8List pcm, int rate) {
    playing = true;
    played.add((pcm.length, rate));
  }

  void drain() {
    playing = false;
    onDrained();
  }

  @override
  void flush() {
    playing = false;
    flushed++;
  }

  @override
  Future<void> stop() async {
    playing = false;
    stopped = true;
  }
}

/// A real server on this computer, speaking like VeyCall: what is tested goes through real sockets.
class Server {
  Server(this._http, {this.refuseSocket = false}) {
    _http.listen((req) async {
      if (req.uri.path.startsWith('/rt')) {
        connectedTo = req.uri;
        if (refuseSocket) {
          req.response.statusCode = 500;
          await req.response.close();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(req);
        ws.listen(received.add, onDone: () => closed.complete());
        socket.complete(ws);
      } else {
        sessions++;
        origin = req.headers.value('origin');
        body = await utf8.decodeStream(req);
        req.response
          ..statusCode = 201
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'data': {'session_id': 's', 'realtime_url': 'ws://127.0.0.1:${_http.port}/rt?token=t%2B1'},
            }),
          );
        await req.response.close();
      }
    });
  }

  static Future<Server> start({bool refuseSocket = false}) async =>
      Server(await HttpServer.bind('127.0.0.1', 0), refuseSocket: refuseSocket);

  final HttpServer _http;
  final bool refuseSocket;
  final socket = Completer<WebSocket>();
  final closed = Completer<void>();
  final received = <Object?>[];
  Uri? connectedTo;
  String? origin;
  String? body;
  int sessions = 0;

  String get url => 'http://127.0.0.1:${_http.port}';
  Future<void> say(Map<String, Object?> ev) async => (await socket.future).add(jsonEncode(ev));
  Future<void> close() => _http.close(force: true);
}

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 300 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ok(), isTrue);
}

const voice = {'type': 'audio.output', 'data': 'AAD/fw==', 'mime_type': 'audio/pcm;rate=24000'};

void main() {
  group('call', () {
    late Server server;
    late FakeAudio audio;
    late VeycallCall call;

    Future<void> begin({bool refuseSocket = false}) async {
      server = await Server.start(refuseSocket: refuseSocket);
      addTearDown(server.close);
      audio = FakeAudio();
      call = VeycallCall(
        api: VeycallApi(agentId: 'a1', appId: 'com.example.shop', apiUrl: server.url),
        audio: audio,
      );
    }

    test('opens a session as an app and streams the microphone', () async {
      await begin();
      await call.start();
      expect(server.origin, 'https://com.example.shop');
      expect(jsonDecode(server.body!), {'source': 'app'});
      expect(server.connectedTo!.queryParameters, {'token': 't+1', 'audio': 'pcm'});
      audio.onFrame(Uint8List(640));
      await until(() => server.received.isNotEmpty);
      expect((server.received.single! as List<int>).length, 640);
    });

    test('is speaking until the voice has finished playing', () async {
      await begin();
      await call.start();
      await server.say(voice);
      await server.say({'type': 'agent.state', 'state': 'listening'});
      await until(() => audio.played.isNotEmpty);
      expect(audio.played, [(4, 24000)]);
      expect(call.state, VeycallState.speaking);
      audio.drain();
      expect(call.state, VeycallState.listening);
    });

    test('goes quiet at once when the caller speaks over it', () async {
      await begin();
      await call.start();
      await server.say(voice);
      await server.say({'type': 'agent.state', 'state': 'interrupted'});
      await until(() => audio.flushed == 1);
      expect(call.state, VeycallState.listening);
    });

    test('hangs up only after the goodbye has been heard', () async {
      await begin();
      await call.start();
      await server.say(voice);
      await server.say({'type': 'agent.hangup'});
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(call.state, VeycallState.speaking);
      audio.drain();
      await until(() => call.state == VeycallState.ended);
      await server.closed.future.timeout(const Duration(seconds: 5));
      expect(server.received, ['{"type":"session.end"}']);
      expect(audio.stopped, isTrue);
    });

    test('stays on the line when the caller speaks again after the goodbye', () async {
      await begin();
      await call.start();
      await server.say(voice);
      await server.say({'type': 'agent.hangup'});
      await until(() => audio.playing);
      audio.drain();
      await server.say({'type': 'transcript.partial', 'text': 'wait'});
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(call.state, VeycallState.listening);
      expect(call.transcript.single.text, 'wait');
    });

    test('releases the microphone when the line drops', () async {
      await begin();
      await call.start();
      await (await server.socket.future).close();
      await until(() => call.state == VeycallState.ended && audio.stopped);
      expect(call.error, isNull);
    });

    test('ends when a phone call comes in', () async {
      await begin();
      await call.start();
      audio.onInterrupted();
      expect([call.state, audio.stopped], [VeycallState.ended, true]);
    });

    test('says when the connection fails and releases the microphone', () async {
      await begin(refuseSocket: true);
      await call.start();
      expect([call.state, call.error?.code, audio.stopped], [VeycallState.ended, 'CONNECTION_FAILED', true]);
    });

    test('ending while connecting is not an error', () async {
      await begin();
      final started = call.start();
      call.end();
      await started;
      expect([call.state, call.error, audio.stopped], [VeycallState.ended, null, true]);
    });

    test('opens no session when the microphone is refused', () async {
      await begin();
      audio.denied = true;
      await call.start();
      expect([call.error?.code, server.sessions], ['MIC_DENIED', 0]);
    });

    test('can be thrown away during a call', () async {
      await begin();
      await call.start();
      call.dispose();
      await server.closed.future.timeout(const Duration(seconds: 5));
      expect(audio.stopped, isTrue);
    });
  });

  group('chat', () {
    Map<String, Object?> line(String id, String from, String text) => {
      'id': id,
      'from': from,
      'text': text,
      'at': '2026-12-19T10:00:00+00:00',
    };
    http.Response ok(Object data) => http.Response.bytes(utf8.encode(jsonEncode({'data': data})), 200);

    test('sends, then shows the answer, accents included', () async {
      final lines = <Map<String, Object?>>[];
      final client = MockClient((req) async {
        if (req.method == 'GET') return ok({'messages': lines, 'team': false});
        final b = jsonDecode(req.body) as Map;
        expect(b.keys, containsAll(['visitor_id', 'message_id', 'text', 'name']));
        expect(b.containsKey('email'), isFalse);
        lines.addAll([line('1', 'visitor', b['text'] as String), line('2', 'agent', 'Livré à Noël')]);
        return ok({'status': 'reply'});
      });
      final chat = VeycallChat(
        api: VeycallApi(agentId: 'a', client: client),
        contact: const VeycallContact(name: 'Tom'),
      );
      addTearDown(chat.dispose);
      expect(await chat.send(' Bonjour '), isTrue);
      expect(chat.messages.map((m) => m.text), ['Bonjour', 'Livré à Noël']);
      expect(chat.sending, isFalse);
    });

    test('takes a message back when it could not be sent', () async {
      final client = MockClient(
        (req) async => req.method == 'GET'
            ? ok({'messages': <Object>[], 'team': false})
            : http.Response('{"error":{"code":"RATE_LIMITED","message":"slow down"}}', 429),
      );
      final chat = VeycallChat(
        api: VeycallApi(agentId: 'a', client: client),
      );
      addTearDown(chat.dispose);
      expect(await chat.send('ok'), isFalse);
      expect([chat.messages, chat.error?.code, chat.sending], [isEmpty, 'RATE_LIMITED', false]);
    });

    test('shows the same text written twice, twice', () {
      VeycallMessage m(String id, {bool sending = false}) =>
          VeycallMessage(id: id, from: VeycallSender.visitor, text: 'ok', at: DateTime(2026), sending: sending);
      expect(mergeMessages([m('x', sending: true)], [m('a')]), hasLength(1));
      expect(mergeMessages([m('a'), m('x', sending: true)], [m('a')]), hasLength(2));
      expect(mergeMessages([m('a'), m('x', sending: true)], [m('a'), m('b')]).map((e) => e.id), ['a', 'b']);
    });
  });

  test('no network gives a clear error', () async {
    final api = VeycallApi(agentId: 'a', client: MockClient((_) async => throw http.ClientException('x')));
    await expectLater(api.agent(), throwsA(isA<VeycallException>().having((e) => e.code, 'code', 'NETWORK')));
  });

  test('visitor ids are what the server accepts', () => expect(newVisitorId(), matches(RegExp(r'^[a-f0-9]{32}$'))));
}
