import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_analytics/garmin.dart';
import 'package:openstrap_edge/ai/morning_briefing.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/sync/reset_gate.dart';
import 'package:openstrap_edge/ui2/screens/morning_briefing_card.dart';

class _MemKv implements BriefingKv {
  final Map<String, String> m = {};
  @override
  String? get(String key) => (m[key]?.isEmpty ?? true) ? null : m[key];
  @override
  void set(String key, String value) => m[key] = value;
}

/// Fake coach: counts calls, answers, fails or hangs on demand.
class _FakeCoach {
  int calls = 0;
  Object? error;
  bool hang = false;
  String answer = 'Model text.';
  Future<String> call({required String system, required String user}) async {
    calls++;
    if (hang) return Completer<String>().future;
    if (error != null) throw error!;
    return answer;
  }
}

const _facts = MorningFacts(
  date: '2026-12-14',
  sleepMin: 380,
  sleepNeedMin: 480,
  readiness: 72,
  rhr: 52,
  rhrBaseline: 51,
  rmssd: 60,
  rmssdBaseline: 58,
);

AppLocalizations _l(String code) => lookupAppLocalizations(Locale(code));

GarminCoachExport _export(List<(String, String, double)> rows) =>
    GarminCoachExport(
      metrics: [
        for (final (date, key, value) in rows)
          CoachMetricRow(date: date, key: key, value: value),
      ],
      series: const [],
      hypnogram: const [],
      sessions: const [],
      baselines: const [],
    );

void main() {
  final morning = DateTime(2026, 12, 14, 7, 30);

  test('a reset during the model call does not write the old briefing back (review P2-17)',
      () async {
    final gate = Completer<String>();
    final kv = _MemKv();
    final s = MorningBriefingService(
        kv: kv, complete: ({required system, required user}) => gate.future);
    final pending =
        s.onGarminSync(newData: true, facts: _facts, lang: 'de', now: morning);
    await Future<void>.delayed(Duration.zero);
    ResetGate.enter();
    s.clear();
    ResetGate.leave();
    gate.complete('Text of the deleted account.');
    expect(await pending, isNull);
    expect(s.cached(day: '2026-12-14', lang: 'de'), isNull);
    expect(kv.m[MorningBriefingService.kKey], isEmpty);
  });

  test('the slot serves the same cached object while the cache is unchanged (review P2-18)',
      () async {
    final kv = _MemKv();
    final writer = MorningBriefingService(
        kv: kv, complete: ({required system, required user}) async => 'Text.');
    await writer.onGarminSync(
        newData: true, facts: _facts, lang: 'de', now: morning);
    // A fresh slot (new session): nothing in memory, only the cache.
    final slot = MorningBriefingSlot(MorningBriefingService(kv: kv));
    final a = slot.current(lang: 'de', now: morning);
    final b = slot.current(lang: 'de', now: morning);
    expect(a, isNotNull);
    expect(identical(a, b), isTrue);
    kv.set(MorningBriefingService.kKey, '');
    expect(slot.current(lang: 'de', now: morning), isNull);
  });

  group('fromCoachExport never substitutes a metric (review P1-2, P2-19)', () {
    test('Garmin Training Readiness is not served as OpenStrap readiness', () {
      final f = MorningFacts.fromCoachExport(_export([
        ('2026-12-14', 'garmin_training_readiness', 78),
        ('2026-12-14', 'tst_min', 420),
      ]));
      expect(f.readiness, isNull);
      expect(jsonDecode(f.toPromptJson()), isNot(contains('readiness')));
    });

    test('own readiness still comes through', () {
      final f = MorningFacts.fromCoachExport(_export([
        ('2026-12-14', 'readiness', 64),
        ('2026-12-14', 'garmin_training_readiness', 78),
      ]));
      expect(f.readiness, 64);
    });

    test('strain_yesterday is the calendar day before, never an older day', () {
      final gap = MorningFacts.fromCoachExport(_export([
        ('2026-12-10', 'strain', 15.2),
        ('2026-12-14', 'tst_min', 420),
      ]));
      expect(gap.strainYesterday, isNull);
      final yesterday = MorningFacts.fromCoachExport(_export([
        ('2026-12-10', 'strain', 15.2),
        ('2026-12-13', 'strain', 9.4),
        ('2026-12-14', 'tst_min', 420),
      ]));
      expect(yesterday.strainYesterday, 9.4);
    });
  });

  MorningBriefingService svc(_FakeCoach coach,
          {_MemKv? kv, Future<bool> Function()? allowed}) =>
      MorningBriefingService(
          kv: kv ?? _MemKv(), complete: coach.call, modelAllowed: allowed);

  group('once per day', () {
    test('second sync the same day returns the cached model briefing',
        () async {
      final coach = _FakeCoach();
      final s = svc(coach);
      final a = await s.onGarminSync(
          newData: true, facts: _facts, lang: 'de', now: morning);
      coach.answer = 'Different text.';
      final b = await s.onGarminSync(
          newData: true,
          facts: _facts,
          lang: 'de',
          now: morning.add(const Duration(hours: 3)));
      expect(coach.calls, 1);
      expect(a!.text, 'Model text.');
      expect(b!.text, 'Model text.');
      expect(b.source, MorningBriefingSource.model);
    });

    test('overlapping syncs generate only once', () async {
      final coach = _FakeCoach();
      final s = svc(coach);
      await Future.wait([
        s.onGarminSync(newData: true, facts: _facts, lang: 'en', now: morning),
        s.onGarminSync(newData: true, facts: _facts, lang: 'en', now: morning),
      ]);
      expect(coach.calls, 1);
    });

    test('a new day generates a new briefing', () async {
      final coach = _FakeCoach();
      final s = svc(coach);
      await s.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      final next = await s.onGarminSync(
          newData: true,
          facts: const MorningFacts(date: '2026-12-15', sleepMin: 400),
          lang: 'en',
          now: morning.add(const Duration(days: 1)));
      expect(coach.calls, 2);
      expect(next!.day, '2026-12-15');
    });

    test('no new sync data → no briefing', () async {
      final coach = _FakeCoach();
      final b = await svc(coach).onGarminSync(
          newData: false, facts: _facts, lang: 'en', now: morning);
      expect(b, isNull);
      expect(coach.calls, 0);
    });

    test('yesterday\'s facts (sync at 00:10) do not claim the day', () async {
      final coach = _FakeCoach();
      final kv = _MemKv();
      final s = svc(coach, kv: kv);
      final b = await s.onGarminSync(
          newData: true,
          facts: _facts, // dated 2026-12-14
          lang: 'en',
          now: DateTime(2026, 12, 15, 0, 10));
      expect(b, isNull);
      expect(coach.calls, 0);
      expect(kv.m, isEmpty);
    });

    test('no sleep (watch not worn) does not claim the day', () async {
      final coach = _FakeCoach();
      final b = await svc(coach).onGarminSync(
          newData: true,
          facts: const MorningFacts(date: '2026-12-14', readiness: 70),
          lang: 'en',
          now: morning);
      expect(b, isNull);
      expect(coach.calls, 0);
    });

    test('cache survives a new service instance (persisted)', () async {
      final kv = _MemKv();
      await svc(_FakeCoach(), kv: kv)
          .onGarminSync(newData: true, facts: _facts, lang: 'en', now: morning);
      final again = MorningBriefingService(kv: kv);
      expect(again.cached(day: '2026-12-14', lang: 'en')?.text, 'Model text.');
      expect(again.cached(day: '2026-12-15', lang: 'en'), isNull);
    });

    test('a cached briefing in another language is stale', () async {
      final kv = _MemKv();
      await svc(_FakeCoach(), kv: kv)
          .onGarminSync(newData: true, facts: _facts, lang: 'de', now: morning);
      final s = MorningBriefingService(kv: kv);
      expect(s.cached(day: '2026-12-14', lang: 'de'), isNotNull);
      expect(s.cached(day: '2026-12-14', lang: 'fr'), isNull);
    });
  });

  group('fallback and retry', () {
    test('model at its limit → rule text, no throw', () async {
      final coach = _FakeCoach()..error = Exception('429 rate limit');
      final b = await svc(coach).onGarminSync(
          newData: true, facts: _facts, lang: 'de', now: morning);
      expect(b!.source, MorningBriefingSource.rules);
      expect(b.text, contains('6 Std. 20 Min.'));
      expect(b.text, contains('Erholung ist gut (72)'));
      expect(b.text, contains('Schlafenszeit 22:30'));
    });

    test('model hangs past the 20 s timeout → rule text', () {
      fakeAsync((fa) {
        final coach = _FakeCoach()..hang = true;
        MorningBriefing? out;
        svc(coach)
            .onGarminSync(
                newData: true, facts: _facts, lang: 'en', now: morning)
            .then((b) => out = b);
        fa.elapse(const Duration(seconds: 19));
        expect(out, isNull);
        fa.elapse(const Duration(seconds: 2));
        expect(out!.source, MorningBriefingSource.rules);
        expect(coach.calls, 1);
      });
    });

    test('rule result, then a model result later the same day', () async {
      final coach = _FakeCoach()..error = Exception('offline');
      final s = svc(coach);
      final first = await s.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      expect(first!.source, MorningBriefingSource.rules);

      // Within the cooldown: no retry, the rule text stays.
      coach.error = null;
      final soon = await s.onGarminSync(
          newData: true,
          facts: _facts,
          lang: 'en',
          now: morning.add(const Duration(minutes: 30)));
      expect(soon!.source, MorningBriefingSource.rules);
      expect(coach.calls, 1);

      // After the cooldown: one retry, now final.
      final later = await s.onGarminSync(
          newData: true,
          facts: _facts,
          lang: 'en',
          now: morning.add(const Duration(hours: 2)));
      expect(later!.source, MorningBriefingSource.model);
      expect(later.text, 'Model text.');
      expect(coach.calls, 2);

      // Final: no further calls.
      await s.onGarminSync(
          newData: true,
          facts: _facts,
          lang: 'en',
          now: morning.add(const Duration(hours: 5)));
      expect(coach.calls, 2);
    });

    test('AI morning briefing switched off → no model call, rules only',
        () async {
      final coach = _FakeCoach();
      final s = svc(coach, allowed: () async => false);
      final b = await s.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      expect(coach.calls, 0);
      expect(b!.source, MorningBriefingSource.rules);
      // A later sync past the cooldown still does not call the model.
      await s.onGarminSync(
          newData: true,
          facts: _facts,
          lang: 'en',
          now: morning.add(const Duration(hours: 3)));
      expect(coach.calls, 0);
    });

    test('model returns empty → rule text', () async {
      final coach = _FakeCoach()..answer = '  ';
      final b = await svc(coach).onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      expect(b!.source, MorningBriefingSource.rules);
    });

    test('no coach configured → rule text', () async {
      final b = await MorningBriefingService(kv: _MemKv()).onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      expect(b!.source, MorningBriefingSource.rules);
      expect(b.text, startsWith('You slept 6 h 20 min'));
    });

    test('rule text uses the app language', () async {
      final b = await MorningBriefingService(kv: _MemKv()).onGarminSync(
          newData: true, facts: _facts, lang: 'fr', now: morning);
      expect(b!.lang, 'fr');
      expect(b.text, startsWith('Vous avez dormi'));
      expect(morningSystemPrompt('fr'), contains('French'));
    });

    test('rule text never mentions absent values', () {
      final t = ruleBriefing(
          const MorningFacts(date: '2026-12-14', sleepMin: 450), _l('en'));
      expect(t, isNot(contains('recovery')));
      expect(t, isNot(contains('strain')));
      expect(t, contains('7 h 30 min'));
    });

    test('duration never prints 60 minutes', () {
      final t = ruleBriefing(
          const MorningFacts(date: '2026-12-14', sleepMin: 479.6), _l('de'));
      expect(t, contains('8 Std. 0 Min.'));
      expect(t, isNot(contains('60 Min.')));
    });

    test('only the Körper-Check flag adds a hint, and it forces a rest day',
        () {
      final none = ruleBriefing(
          const MorningFacts(
              date: '2026-12-14', readiness: 80, rmssd: 40, rmssdBaseline: 60),
          _l('en'));
      expect(none, contains('train hard'));
      final flagged = ruleBriefing(
          const MorningFacts(
              date: '2026-12-14',
              readiness: 80,
              bodyCheckFlag: 'Body check: something is off.'),
          _l('en'));
      expect(flagged, contains('Body check: something is off.'));
      expect(flagged, contains('Rest or move easy'));
    });

    test('the stored Körper-Check light becomes a calm, localized sentence',
        () {
      expect(MorningFacts.bodyCheckFlagFor('red'), kBodyCheckRed);
      expect(MorningFacts.bodyCheckFlagFor('yellow'), kBodyCheckYellow);
      for (final light in ['green', 'learning', 'noData', null]) {
        expect(MorningFacts.bodyCheckFlagFor(light), isNull, reason: '$light');
      }
      for (final lang in ['en', 'de']) {
        final l = _l(lang);
        final red = ruleBriefing(
            const MorningFacts(
                date: '2026-12-14', readiness: 80, bodyCheckFlag: kBodyCheckRed),
            l);
        expect(red, contains(l.morningBriefingBodyCheckRed));
        expect(red, contains(l.morningBriefingPlanRest('23:00')));
        expect(red, isNot(contains(kBodyCheckRed)),
            reason: 'the marker itself is never shown');
        final yellow = ruleBriefing(
            const MorningFacts(
                date: '2026-12-14',
                readiness: 80,
                bodyCheckFlag: kBodyCheckYellow),
            l);
        expect(yellow, contains(l.morningBriefingBodyCheckYellow));
      }
    });

    test('no HRV/RHR shortcut: only the Körper-Check flags a morning', () {
      // HRV 33 % under and resting HR 10 bpm over baseline, but no stored
      // Körper-Check light: nothing stands out, no forced rest day.
      const f = MorningFacts(
          date: '2026-12-14',
          readiness: 80,
          rmssd: 40,
          rmssdBaseline: 60,
          rhr: 62,
          rhrBaseline: 52);
      expect(f.somethingStandsOut, isFalse);
      expect(ruleBriefing(f, _l('en')), contains('train hard'));
    });

    test('prompt payload is compact and drops nulls', () {
      final j = jsonDecode(_facts.toPromptJson()) as Map;
      expect(j.containsKey('tsb'), isFalse);
      expect(_facts.toPromptJson().length, lessThan(300));
    });
  });

  group('slot (what Heute shows)', () {
    test('after midnight the old briefing is not shown', () async {
      final kv = _MemKv();
      final slot = MorningBriefingSlot(svc(_FakeCoach(), kv: kv));
      final b = await slot.service.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      expect(slot.accept(b), isTrue);
      expect(slot.current(lang: 'en', now: morning)?.text, 'Model text.');
      expect(slot.current(lang: 'en', now: DateTime(2026, 12, 15, 0, 5)),
          isNull);
    });

    test('a language switch hides the briefing in the old language',
        () async {
      final slot = MorningBriefingSlot(svc(_FakeCoach()));
      slot.accept(await slot.service.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning));
      expect(slot.current(lang: 'de', now: morning), isNull);
    });

    test('reset clears the card and the cache', () async {
      final kv = _MemKv();
      final slot = MorningBriefingSlot(svc(_FakeCoach(), kv: kv));
      slot.accept(await slot.service.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning));
      expect(slot.current(lang: 'en', now: morning), isNotNull);
      slot.reset();
      expect(slot.current(lang: 'en', now: morning), isNull);
      expect(MorningBriefingService(kv: kv).cached(day: '2026-12-14'), isNull);
    });
  });

  group('card', () {
    MorningBriefing brief(MorningBriefingSource s) => MorningBriefing(
        day: '2026-12-14',
        text: 'Du hast gut geschlafen.',
        source: s,
        facts: _facts,
        lang: 'de');

    Widget host(Widget child,
            {Locale locale = const Locale('de'),
            Brightness b = Brightness.light,
            double scale = 1}) =>
        MaterialApp(
          locale: locale,
          theme: ThemeData(brightness: b),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(body: SingleChildScrollView(child: child)),
          ),
        );

    testWidgets('shows text, title and three chips; tap passes context',
        (t) async {
      String? asked;
      await t.pumpWidget(host(MorningBriefingCard(
          briefing: brief(MorningBriefingSource.model),
          onAsk: (p) => asked = p)));
      await t.pumpAndSettle();
      expect(find.text('Morgen-Briefing'), findsOneWidget);
      expect(find.text('Du hast gut geschlafen.'), findsOneWidget);
      expect(find.text('Warum?'), findsOneWidget);
      expect(find.text('Plan für heute'), findsOneWidget);
      expect(find.byKey(const ValueKey('morningBriefingRulesBadge')),
          findsNothing);
      await t.tap(find.text('Warum?'));
      expect(asked, startsWith('Warum sagt mein Morgen-Briefing das?'));
      expect(asked, contains('"readiness":72.0'));
    });

    testWidgets('rule fallback shows the data badge', (t) async {
      await t.pumpWidget(host(MorningBriefingCard(
          briefing: brief(MorningBriefingSource.rules), onAsk: (_) {})));
      await t.pumpAndSettle();
      expect(find.text('Aus deinen Daten'), findsOneWidget);
    });

    testWidgets('English, dark mode and 2x text render without overflow',
        (t) async {
      await t.pumpWidget(host(
          MorningBriefingCard(
              briefing: brief(MorningBriefingSource.rules), onAsk: (_) {}),
          locale: const Locale('en'),
          b: Brightness.dark,
          scale: 2));
      await t.pumpAndSettle();
      expect(find.text('Why?'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });
}
