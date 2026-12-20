import 'package:material_ui/material_ui.dart';
import 'package:veycall_flutter/veycall_flutter.dart';

void main() => runApp(const MaterialApp(title: 'VeyCall demo', home: Home()));

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final _id = TextEditingController(
    text: const String.fromEnvironment('AGENT_ID'),
  );

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  void _open(Widget Function(String id) screen) {
    final id = _id.text.trim();
    if (id.isNotEmpty) {
      Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => screen(id)),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('VeyCall demo')),
    body: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          TextField(
            controller: _id,
            decoration: const InputDecoration(
              labelText: 'Agent id',
              border: OutlineInputBorder(),
            ),
          ),
          FilledButton(
            onPressed: () => _open((id) => CallScreen(agentId: id)),
            child: const Text('Talk'),
          ),
          OutlinedButton(
            onPressed: () => _open((id) => ChatScreen(agentId: id)),
            child: const Text('Write'),
          ),
        ],
      ),
    ),
  );
}

class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.agentId});

  final String agentId;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  late final _call = VeycallCall(
    api: VeycallApi(agentId: widget.agentId),
    audio: PhoneAudio(),
  )..start();

  @override
  void dispose() {
    _call.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _call,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: Text(_call.state.name)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (_call.error case final e?)
            Text(
              '${e.code}: ${e.message}',
              style: const TextStyle(color: Colors.red),
            ),
          for (final line in _call.transcript)
            Text('${line.fromAgent ? 'Agent' : 'You'}: ${line.text}'),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            TextButton(
              onPressed: _call.inCall ? () => _call.muted = !_call.muted : null,
              child: Text(_call.muted ? 'Unmute' : 'Mute'),
            ),
            FilledButton(
              onPressed: () =>
                  _call.inCall ? _call.end() : Navigator.pop(context),
              child: Text(_call.inCall ? 'Hang up' : 'Close'),
            ),
          ],
        ),
      ),
    ),
  );
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.agentId});

  final String agentId;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final _chat = VeycallChat(api: VeycallApi(agentId: widget.agentId));
  final _text = TextEditingController();

  @override
  void dispose() {
    _chat.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _text.text;
    _text.clear();
    // Give the text back when it could not be sent.
    if (!await _chat.send(text) && mounted && _text.text.isEmpty) {
      _text.text = text;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Chat')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: _chat,
        builder: (context, _) => Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  for (final m in _chat.messages)
                    Text('${m.from.name}: ${m.text}'),
                  if (_chat.sending) const Text('...'),
                  if (_chat.error case final e?)
                    Text(e.message, style: const TextStyle(color: Colors.red)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _text,
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  TextButton(onPressed: _send, child: const Text('Send')),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
