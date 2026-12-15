// Review P1-5: the coach's mic button streams audio to Apple's speech
// recognition (not forced on-device). AGENTS.md §1: every network call has
// its own PRIVACY.md paragraph. The old food-camera line claimed the app
// "has no access to the audio" without scoping it to keyboard dictation.
//
// Review P2-21: Android removes RECORD_AUDIO from the manifest, so the coach
// offers dictation on iOS only.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/coach/coach_voice.dart';

void main() {
  final privacy = File('PRIVACY.md').readAsStringSync();

  test('PRIVACY.md has its own coach dictation paragraph', () {
    expect(privacy, contains('**Coach dictation on iOS**'));
    final start = privacy.indexOf('**Coach dictation on iOS**');
    final para = privacy.substring(start, privacy.indexOf('\n**', start + 4));
    expect(para, contains("Apple's speech recognition"));
    expect(para, contains('not limited to the device'));
    expect(para, contains('does not record or store the audio'));
  });

  test('the "no access to the audio" claim is scoped to keyboard dictation', () {
    expect(privacy, isNot(contains(
        'Keyboard dictation follows your keyboard and iOS settings. The app '
        'receives the entered text and has no access to the audio.')));
  });

  test('dictation is offered on iOS only', () {
    expect(coachVoiceSupported(TargetPlatform.iOS), isTrue);
    expect(coachVoiceSupported(TargetPlatform.android), isFalse);
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    // If Android ever declares the mic, revisit coachVoiceSupported and
    // the PRIVACY.md paragraph together.
    expect(manifest,
        contains('android.permission.RECORD_AUDIO" tools:node="remove"'));
  });
}
