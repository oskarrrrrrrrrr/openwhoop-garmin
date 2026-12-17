import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/compute/derivation_engine.dart';
import 'package:openstrap_edge/compute/derive_prepare.dart';
import 'package:openstrap_edge/compute/substrate.dart';

void main() {
  const day = '2026-06-27';
  final start = DateTime(2026, 6, 27).millisecondsSinceEpoch ~/ 1000;
  final seconds = List.generate(12 * 3600, (i) => start + i);
  final onset = start + 5 * 3600 + 30 * 60;
  final wake = start + 9 * 3600 + 30 * 60;
  final guess = SleepSessionCandidate(
    dayId: day,
    confidence: 0.4,
    flags: const [],
    sleepJson: const {'tst_sec': 5 * 3600},
    hypnoStages: const [],
    sleepOnsetSec: start + 3600,
    sleepOffsetSec: start + 7 * 3600,
    sleepSource: 'auto_fallback',
  );

  test(
    'a short late night supersedes a longer provisional pulse dip only with intact history',
    () {
      bool sleeping(int t) => t >= onset && t < wake;
      final zeros = List<int>.filled(seconds.length, 0);
      final sub = Substrate(
        tsSec: seconds,
        hr: [for (final t in seconds) sleeping(t) ? 53 : 83],
        rrTsMs: const [],
        rrMs: const [],
        ax: [
          for (final t in seconds) sleeping(t) ? 0.01 : (t.isEven ? 0.4 : -0.4),
        ],
        ay: List.filled(seconds.length, 0.0),
        az: List.filled(seconds.length, 1.0),
        spo2Red: zeros,
        spo2Ir: zeros,
        skinTemp: zeros,
        skinContact: zeros,
      );
      final night = prepareSleepSessionCandidate(sub, targetDay: day);
      expect(night.sleepSource, 'auto');
      expect(night.sleepOnsetSec, closeTo(onset, 300));
      expect(night.sleepOffsetSec, closeTo(wake, 300));
      expect(night.sleepJson['tst_sec'], lessThan(5 * 3600));
      bool keep(List<int> ts) =>
          DerivationEngine.keepsBankedNight(guess, night, searchSeconds: ts);
      expect(keep(seconds), isFalse);
      expect(keep(seconds.sublist(3 * 3600)), isTrue);
      expect(keep([...seconds]..removeRange(4000, 5000)), isTrue);
      expect(
        DerivationEngine.keepsBankedNight(night, guess, searchSeconds: seconds),
        isTrue,
      );
      for (final change in [
        {'sleep_source': 'auto_fallback'},
        {'device_night': true},
        {'sleep_onset_sec': guess.sleepOffsetSec},
        {'sleep_json': <String, dynamic>{}},
      ]) {
        final other = SleepSessionCandidate.fromJson({
          ...night.toJson(),
          ...change,
        });
        expect(
          DerivationEngine.keepsBankedNight(
            guess,
            other,
            searchSeconds: seconds,
          ),
          isTrue,
        );
      }
    },
  );
}
