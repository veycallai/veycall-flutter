import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

const defaultApiUrl = 'https://api.veycall.com';

/// An error from VeyCall or from the phone. [code] is stable, [message] is for people.
class VeycallException implements Exception {
  const VeycallException(this.code, this.message, [this.status = 0]);

  final String code;
  final String message;
  final int status;

  @override
  String toString() => 'VeycallException($code): $message';
}

/// The agent's public details.
class VeycallAgent {
  VeycallAgent.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['name'] as String,
      avatar = j['avatar'] as String?,
      language = j['language'] as String,
      greeting = j['greeting'] as String?,
      primaryColor = (j['theme'] as Map?)?['primary_color'] as String?,
      branding = j['branding'] as bool? ?? true,
      acceptingCalls = j['accepting_calls'] as bool? ?? true,
      acceptingMessages = j['accepting_messages'] as bool? ?? true;

  final String id;
  final String name;
  final String? avatar;
  final String language;
  final String? greeting;

  /// Like `#34145F`.
  final String? primaryColor;

  /// "Powered by VeyCall" must be shown while true.
  final bool branding;

  /// Hide the call button while false.
  final bool acceptingCalls;
  final bool acceptingMessages;
}

enum VeycallSender {
  visitor,
  agent,

  /// The business, answering by hand.
  team,
}

class VeycallMessage {
  const VeycallMessage({
    required this.id,
    required this.from,
    required this.text,
    required this.at,
    this.sending = false,
  });

  VeycallMessage.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      from = VeycallSender.values.firstWhere((s) => s.name == j['from'], orElse: () => VeycallSender.agent),
      text = j['text'] as String,
      at = DateTime.parse(j['at'] as String),
      sending = false;

  final String id;
  final VeycallSender from;
  final String text;
  final DateTime at;

  /// Not confirmed by the server yet.
  final bool sending;
}

/// Who is writing, when the app already knows.
class VeycallContact {
  const VeycallContact({this.name, this.email, this.phone});

  final String? name;
  final String? email;
  final String? phone;
}

/// The public VeyCall API, as used by a website's widget: no key, only the agent's id.
class VeycallApi {
  /// [appId] (like `com.example.shop`) is only needed when the agent has a list of allowed
  /// websites: add the same id to that list.
  VeycallApi({required this.agentId, this.appId, String apiUrl = defaultApiUrl, http.Client? client})
    : _base = '${apiUrl.replaceFirst(RegExp(r'/$'), '')}/api/v1/public/agents/${Uri.encodeComponent(agentId)}',
      _client = client ?? http.Client();

  final String agentId;
  final String? appId;
  final String _base;
  final http.Client _client;

  Future<VeycallAgent> agent() async => VeycallAgent.fromJson(await _request('GET', ''));

  /// Opens a call and gives the address to connect to.
  Future<Uri> createSession() async {
    final data = await _request('POST', '/sessions', {'source': 'app'});
    return Uri.parse(data['realtime_url'] as String);
  }

  Future<void> sendMessage(String visitorId, String messageId, String text, [VeycallContact? contact]) =>
      _request('POST', '/chat', {
        'visitor_id': visitorId,
        'message_id': messageId,
        'text': text,
        'name': ?contact?.name,
        'email': ?contact?.email,
        'phone': ?contact?.phone,
      });

  Future<List<VeycallMessage>> messages(String visitorId) async {
    final data = await _request('GET', '/chat?visitor_id=$visitorId');
    return [for (final m in data['messages'] as List) VeycallMessage.fromJson(m as Map<String, dynamic>)];
  }

  void close() => _client.close();

  Future<Map<String, dynamic>> _request(String method, String path, [Map<String, Object>? body]) async {
    final req = http.Request(method, Uri.parse('$_base$path'));
    if (appId != null) req.headers['origin'] = 'https://$appId';
    if (body != null) {
      req.headers['content-type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _client.send(req)).timeout(const Duration(seconds: 60));
    } catch (_) {
      throw const VeycallException('NETWORK', "Can't reach VeyCall. Check the connection.");
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(res.bodyBytes));
    } on FormatException {
      json = null;
    }
    if (json case {'data': final Map<String, dynamic> data} when res.statusCode < 300) return data;
    final error = json is Map && json['error'] is Map ? json['error'] as Map : const {};
    throw VeycallException(
      error['code'] as String? ?? 'HTTP_ERROR',
      error['message'] as String? ?? 'HTTP ${res.statusCode}',
      res.statusCode,
    );
  }
}

/// 32 hex characters: who the conversation belongs to.
String newVisitorId() {
  final random = Random.secure();
  return [for (var i = 0; i < 32; i++) random.nextInt(16).toRadixString(16)].join();
}
