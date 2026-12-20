import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';

/// A written chat with the agent. Messages the business writes by hand arrive here too.
///
/// Keep [visitorId] (for example with shared_preferences) and give it back next time to find the
/// same conversation again.
class VeycallChat extends ChangeNotifier {
  VeycallChat({required this.api, String? visitorId, this.contact, Duration poll = const Duration(seconds: 5)})
    : visitorId = visitorId ?? newVisitorId() {
    unawaited(refresh());
    _timer = Timer.periodic(poll, (_) => unawaited(refresh()));
  }

  final VeycallApi api;
  final String visitorId;
  final VeycallContact? contact;
  late final Timer _timer;

  List<VeycallMessage> _messages = const [];
  int _sending = 0;
  VeycallException? _error;
  bool _disposed = false;

  List<VeycallMessage> get messages => _messages;
  bool get sending => _sending > 0;
  VeycallException? get error => _error;

  /// Reads the new messages. A missed read is caught by the next one.
  Future<void> refresh() async {
    try {
      final lines = await api.messages(visitorId);
      _messages = mergeMessages(_messages, lines);
      _changed();
    } on VeycallException {
      // the next poll tries again
    }
  }

  /// Sends a message and waits for the agent's answer. False when it failed (see [error]).
  Future<bool> send(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return false;
    final id = newVisitorId();
    _messages = [
      ..._messages,
      VeycallMessage(id: id, from: VeycallSender.visitor, text: clean, at: DateTime.now(), sending: true),
    ];
    _sending++;
    _error = null;
    _changed();
    try {
      await api.sendMessage(visitorId, id, clean, contact);
    } on VeycallException catch (e) {
      _messages = [
        for (final m in _messages)
          if (m.id != id) m,
      ];
      _error = e;
      return false;
    } finally {
      _sending--;
      _changed();
    }
    await refresh();
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer.cancel();
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }
}

/// The server's messages, then the ones still being sent. A sent message leaves once the server shows
/// one more of the same text (so writing "ok" twice shows it twice).
@visibleForTesting
List<VeycallMessage> mergeMessages(List<VeycallMessage> now, List<VeycallMessage> lines) {
  int count(List<VeycallMessage> all, String text) =>
      all.where((m) => m.from == VeycallSender.visitor && !m.sending && m.text == text).length;
  return [...lines, ...now.where((m) => m.sending && count(lines, m.text) <= count(now, m.text))];
}
