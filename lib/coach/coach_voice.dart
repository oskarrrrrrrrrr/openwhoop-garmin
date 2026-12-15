// Native dictation for the coach composer: Apple's Speech framework, iOS only
// (see [coachVoiceSupported]). Recognition is not forced on-device, so Apple
// may process the audio on its servers — the permission texts in
// ios/Runner/*.lproj/InfoPlist.strings and PRIVACY.md ("Coach dictation on
// iOS") say so. This app records and stores nothing; partial transcripts
// stream into the field.
//
// Lives outside lib/ui2 because it is a service, not a widget: its timeouts
// are recognition limits, not animation durations.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Whether the coach offers dictation on [platform]. iOS only: the Android
/// manifest removes RECORD_AUDIO (`tools:node="remove"`, the F-Droid camera
/// plugin's unwanted permission), so the recognizer can never start there and
/// a mic button would only ever end in an error snackbar. PRIVACY.md's
/// "Coach dictation" paragraph describes the iOS behaviour.
bool coachVoiceSupported(TargetPlatform platform) =>
    platform == TargetPlatform.iOS;

class CoachVoice extends ChangeNotifier {
  CoachVoice({SpeechToText? speech}) : _speech = speech ?? SpeechToText();

  final SpeechToText _speech;
  bool _ready = false;
  bool _initTried = false;
  bool _listening = false;
  bool _disposed = false;
  double _level = 0;
  String? _error;

  bool get listening => _listening;

  /// 0…1, smoothed microphone level for the waveform.
  double get level => _level;

  /// Last failure in plain words (permission denied, not available), or null.
  String? get error => _error;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<bool> _init() async {
    if (_ready) return true;
    _initTried = true;
    try {
      _ready = await _speech.initialize(
        onStatus: (s) {
          if (s == SpeechToText.doneStatus || s == SpeechToText.notListeningStatus) {
            _listening = false;
            _level = 0;
            _notify();
          }
        },
        onError: (e) {
          _error = e.errorMsg;
          _listening = false;
          _level = 0;
          _notify();
        },
      );
    } catch (e) {
      _ready = false;
      _error = '$e';
    }
    return _ready;
  }

  /// Starts listening; [onText] receives the running transcript.
  /// Returns false when speech is unavailable or permission was refused.
  Future<bool> start({required String languageCode, required ValueChanged<String> onText}) async {
    _error = null;
    if (!await _init()) {
      _error ??= 'unavailable';
      _notify();
      return false;
    }
    final localeId = await _localeFor(languageCode);
    _listening = true;
    _notify();
    try {
      await _speech.listen(
        onResult: (SpeechRecognitionResult r) => onText(r.recognizedWords),
        onSoundLevelChange: (db) {
          // iOS reports roughly -50…+10 dB; map to 0…1 and smooth.
          final v = ((db + 50) / 60).clamp(0.0, 1.0);
          _level = _level * .6 + v * .4;
          _notify();
        },
        listenOptions: SpeechListenOptions(
          partialResults: true,
          listenMode: ListenMode.dictation,
          cancelOnError: true,
          autoPunctuation: true,
          localeId: localeId,
          pauseFor: const Duration(seconds: 4),
          listenFor: const Duration(minutes: 2),
          contextualPhrases: const ['HRV', 'Garmin', 'Body Battery', 'Erholung', 'Belastung'],
        ),
      );
    } catch (e) {
      _listening = false;
      _error = '$e';
      _notify();
      return false;
    }
    return true;
  }

  Future<String?> _localeFor(String languageCode) async {
    try {
      final locales = await _speech.locales();
      for (final l in locales) {
        if (l.localeId.toLowerCase().startsWith(languageCode.toLowerCase())) {
          // Prefer the country that matches the language (de_DE, en_US).
          if (l.localeId.toLowerCase() == '${languageCode}_${languageCode == 'en' ? 'us' : languageCode}') {
            return l.localeId;
          }
        }
      }
      for (final l in locales) {
        if (l.localeId.toLowerCase().startsWith(languageCode.toLowerCase())) return l.localeId;
      }
    } catch (_) {}
    return null;
  }

  Future<void> stop() async {
    if (!_listening) return;
    _listening = false;
    _level = 0;
    _notify();
    try {
      await _speech.stop();
    } catch (_) {}
  }

  bool get triedAndUnavailable => _initTried && !_ready;

  @override
  void dispose() {
    _disposed = true;
    if (_listening) unawaited(_speech.cancel());
    super.dispose();
  }
}
