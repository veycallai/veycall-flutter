import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:record/record.dart';

import 'api.dart';
import 'call.dart';

/// The phone's microphone and speaker, with the system's own echo cancellation (the same as in phone
/// calls), so the agent doesn't hear itself on loudspeaker.
class PhoneAudio implements CallAudio {
  PhoneAudio({this.speaker = true});

  /// Loudspeaker, or earpiece when false.
  final bool speaker;

  static const _micRate = 16000;
  static const _lead = Duration(milliseconds: 120); // covers network jitter between chunks

  final _clock = Stopwatch()..start();
  final _recorder = AudioRecorder();
  final _subscriptions = <StreamSubscription<Object?>>[];
  AudioSession? _session;
  AudioSource? _source;
  int _rate = 0;
  Duration _until = Duration.zero;
  Timer? _drain;
  bool _ownsPlayer = false;
  bool _stopped = false;
  bool _released = false;
  void Function()? _onDrained;

  @override
  bool muted = false;

  @override
  bool get playing => _drain != null;

  @override
  Future<void> start({
    required void Function(Uint8List pcm) onFrame,
    required void Function() onDrained,
    required void Function() onInterrupted,
  }) async {
    if (!await _recorder.hasPermission()) {
      throw const VeycallException('MIC_DENIED', "The microphone isn't allowed for this app");
    }
    if (_stopped) return _release();
    _onDrained = onDrained;
    try {
      final session = _session = await AudioSession.instance;
      await session.configure(
        AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playAndRecord,
          avAudioSessionCategoryOptions: speaker
              ? AVAudioSessionCategoryOptions.allowBluetooth | AVAudioSessionCategoryOptions.defaultToSpeaker
              : AVAudioSessionCategoryOptions.allowBluetooth,
          avAudioSessionMode: AVAudioSessionMode.voiceChat,
          avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
          androidAudioAttributes: const AndroidAudioAttributes(
            contentType: AndroidAudioContentType.speech,
            usage: AndroidAudioUsage.voiceCommunication,
          ),
          androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransientExclusive,
        ),
      );
      await session.setActive(true);
      // Another app or a phone call takes the audio: the call ends instead of staying silent.
      _subscriptions.add(
        session.interruptionEventStream.listen((e) {
          if (e.begin && e.type != AudioInterruptionType.duck) onInterrupted();
        }),
      );
      await _recorder.ios?.manageAudioSession(false);
      final mic = await _recorder.startStream(
        RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: _micRate,
          numChannels: 1,
          echoCancel: true,
          noiseSuppress: true,
          autoGain: true,
          audioInterruption: AudioInterruptionMode.none,
          audioRouteChange: AudioRouteChangeMode.follow,
          streamBufferSize: 640, // 20 ms
          androidConfig: AndroidRecordConfig(
            audioSource: AndroidAudioSource.voiceCommunication,
            audioManagerMode: AudioManagerMode.modeInCommunication,
            speakerphone: speaker,
          ),
        ),
      );
      _subscriptions.add(
        mic.listen((pcm) {
          if (!muted && !_stopped) onFrame(pcm);
        }, onError: (Object _) => onInterrupted()),
      );
      // After the microphone, so that it opens on the audio route of a call.
      if (!SoLoud.instance.isInitialized) {
        _ownsPlayer = true;
        await SoLoud.instance.init(
          sampleRate: 24000,
          channels: Channels.mono,
          bufferSize: 512,
          androidAAudioAttributes: AndroidAAudioAttributes.voiceCommunication,
        );
      }
    } catch (e) {
      throw VeycallException('AUDIO_FAILED', '$e');
    } finally {
      if (_stopped) await _release();
    }
  }

  @override
  void play(Uint8List pcm, int rate) {
    if (_stopped || pcm.length < 2) return;
    final player = SoLoud.instance;
    if (_source == null || rate != _rate) {
      if (_source != null) _endPhrase();
      _rate = rate;
      final source = _source = player.setBufferStream(
        sampleRate: rate,
        bufferingType: BufferingType.released,
        bufferingTimeNeeds: _lead.inMilliseconds / 1000,
        autoDispose: true,
      );
      player.addAudioDataStream(source, pcm);
      player.play(source);
    } else {
      player.addAudioDataStream(_source!, pcm);
    }
    final now = _clock.elapsed;
    if (_until < now) _until = now + _lead;
    _until += Duration(microseconds: pcm.length ~/ 2 * 1000000 ~/ rate);
    _drain?.cancel();
    _drain = Timer(_until - now, () {
      _drain = null;
      // Also plays a last bit shorter than the buffer.
      _endPhrase();
      _onDrained?.call();
    });
  }

  void _endPhrase() {
    final source = _source;
    _source = null;
    if (source == null) return;
    try {
      SoLoud.instance.setDataIsEnded(source);
    } on SoLoudException {
      // already over
    }
  }

  @override
  void flush() {
    _drain?.cancel();
    _drain = null;
    _until = Duration.zero;
    final source = _source;
    _source = null;
    if (source != null) unawaited(SoLoud.instance.disposeSource(source).catchError((Object _) {}));
  }

  @override
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    flush();
    await _release();
  }

  Future<void> _release() async {
    // Each one is released even when another fails. Called again by start() when stopped meanwhile.
    Future<void> quietly(Future<void>? Function() f) async {
      try {
        await f();
      } catch (_) {
        // nothing left to release
      }
    }

    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    _subscriptions.clear();
    await quietly(() async => _recorder.stop());
    if (!_released) {
      _released = true;
      await quietly(_recorder.dispose);
    }
    if (_ownsPlayer) await quietly(SoLoud.instance.deinitAsync);
    await quietly(() async => _session?.setActive(false));
  }
}
