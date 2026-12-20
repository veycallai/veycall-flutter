# veycall_flutter

Talk and chat with your [VeyCall](https://veycall.com) AI agent inside your Flutter app (Android and iPhone). The microphone and the sound are handled natively, with the phone's own echo cancellation.

> **Beta.** Not published on pub.dev yet: we are still testing it on real phones.

## Install

```yaml
dependencies:
  veycall_flutter:
    git: https://github.com/veycallai/veycall-flutter.git
```

**iPhone**, in `ios/Runner/Info.plist`:

```xml
<key>NSMicrophoneUsageDescription</key>
<string>To talk with our assistant</string>
```

**Android** (7 or later, `minSdk` 24), in `android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.INTERNET" />
<uses-permission android:name="android.permission.RECORD_AUDIO" />
<uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
```

## Voice call

Publish your agent, then copy its id from its Install page.

```dart
final call = VeycallCall(
  api: VeycallApi(agentId: 'YOUR_AGENT_ID'),
  audio: PhoneAudio(), // PhoneAudio(speaker: false) for the earpiece
);

await call.start();
call.muted = true;
call.end();
```

`VeycallCall` is a `ChangeNotifier`: wrap your screen in a `ListenableBuilder` and read `call.state` (`idle`, `connecting`, `listening`, `thinking`, `speaking`, `ended`), `call.transcript` and `call.error`. One object makes one call. Call `dispose()` when the screen closes: it hangs up. The call also ends when a phone call comes in.

## Written chat

```dart
final chat = VeycallChat(
  api: VeycallApi(agentId: 'YOUR_AGENT_ID'),
  visitorId: savedId, // optional: save chat.visitorId to find the conversation again
  contact: const VeycallContact(name: 'Tom', email: 'tom@example.com'), // optional
);

await chat.send('Do you deliver?');
```

Read `chat.messages`. Each one has `from` (`visitor`, `agent`, or `team` when you answer yourself), `text` and `at`.

See [example](example/lib/main.dart) for a whole app.

## The agent's details

`await VeycallApi(agentId: id).agent()` gives its name, photo, greeting and colour, and `acceptingCalls` / `acceptingMessages`: hide the button when it is `false`. When `branding` is `true`, show "Powered by VeyCall".

## Allowed websites

If your agent only accepts some websites, add your app's id (like `com.example.shop`) to that list, and pass it: `VeycallApi(agentId: id, appId: 'com.example.shop')`.

## Errors

| Code | Meaning |
| --- | --- |
| `MIC_DENIED` | The person refused the microphone |
| `AGENT_NOT_FOUND` | Wrong id, or the agent isn't published |
| `ORIGIN_NOT_ALLOWED` | Add your app's id to the allowed websites |
| `NETWORK`, `CONNECTION_FAILED` | No connection |

## License

MIT
