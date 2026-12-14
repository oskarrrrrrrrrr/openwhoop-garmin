import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/ai/morning_briefing.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/screens/morning_briefing_card.dart';

class _MemKv implements BriefingKv {
  final Map<String, String> m = {};
  @override
  String? get(String key) => m[key];
  @override
  void set(String key, String value) => m[key] = value;
}

/// Fake coach: counts calls, answers or fails on demand.
class _FakeCoach {
  int calls = 0;
  Object? error;
  String answer = 'Model text.';
  Future<String> call({required String system, required String user}) async {
    calls++;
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

void main() {
  final morning = DateTime(2026, 12, 14, 7, 30);

  group('once per day', () {
    test('second sync the same day returns the cached briefing, no model call',
        () async {
      final coach = _FakeCoach();
      final svc = MorningBriefingService(kv: _MemKv(), complete: coach.call);
      final a = await svc.onGarminSync(
          newData: true, facts: _facts, lang: 'de', now: morning);
      coach.answer = 'Different text.';
      final b = await svc.onGarminSync(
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
      final svc = MorningBriefingService(kv: _MemKv(), complete: coach.call);
      await Future.wait([
        svc.onGarminSync(newData: true, facts: _facts, lang: 'en', now: morning),
        svc.onGarminSync(newData: true, facts: _facts, lang: 'en', now: morning),
      ]);
      expect(coach.calls, 1);
    });

    test('a new day generates a new briefing', () async {
      final coach = _FakeCoach();
      final svc = MorningBriefingService(kv: _MemKv(), complete: coach.call);
      await svc.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      final next = await svc.onGarminSync(
          newData: true,
          facts: _facts,
          lang: 'en',
          now: morning.add(const Duration(days: 1)));
      expect(coach.calls, 2);
      expect(next!.day, '2026-12-15');
    });

    test('no new sync data → no briefing', () async {
      final coach = _FakeCoach();
      final svc = MorningBriefingService(kv: _MemKv(), complete: coach.call);
      final b = await svc.onGarminSync(
          newData: false, facts: _facts, lang: 'en', now: morning);
      expect(b, isNull);
      expect(coach.calls, 0);
    });

    test('empty facts → no briefing', () async {
      final svc = MorningBriefingService(kv: _MemKv(), complete: _FakeCoach().call);
      final b = await svc.onGarminSync(
          newData: true,
          facts: const MorningFacts(date: '2026-12-14'),
          lang: 'en',
          now: morning);
      expect(b, isNull);
    });

    test('cache survives a new service instance (persisted)', () async {
      final kv = _MemKv();
      await MorningBriefingService(kv: kv, complete: _FakeCoach().call)
          .onGarminSync(newData: true, facts: _facts, lang: 'en', now: morning);
      final again = MorningBriefingService(kv: kv);
      expect(again.cached(day: '2026-12-14')?.text, 'Model text.');
      expect(again.cached(day: '2026-12-15'), isNull);
    });
  });

  group('fallback', () {
    test('model at its limit → rule text, no throw', () async {
      final coach = _FakeCoach()..error = Exception('429 rate limit');
      final svc = MorningBriefingService(kv: _MemKv(), complete: coach.call);
      final b = await svc.onGarminSync(
          newData: true, facts: _facts, lang: 'de', now: morning);
      expect(b!.source, MorningBriefingSource.rules);
      expect(b.text, contains('6 h 20 min'));
      expect(b.text, contains('Erholung ist gut (72)'));
      expect(b.text, contains('Schlafenszeit 22:30'));
    });

    test('model returns empty → rule text', () async {
      final coach = _FakeCoach()..answer = '  ';
      final svc = MorningBriefingService(kv: _MemKv(), complete: coach.call);
      final b = await svc.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      expect(b!.source, MorningBriefingSource.rules);
    });

    test('no coach configured → rule text', () async {
      final svc = MorningBriefingService(kv: _MemKv());
      final b = await svc.onGarminSync(
          newData: true, facts: _facts, lang: 'en', now: morning);
      expect(b!.source, MorningBriefingSource.rules);
      expect(b.text, startsWith('You slept 6h 20m'));
    });

    test('rule text never mentions absent values', () {
      final t = ruleBriefing(
          const MorningFacts(date: '2026-12-14', sleepMin: 450), 'en');
      expect(t, isNot(contains('recovery')));
      expect(t, isNot(contains('strain')));
      expect(t, contains('7h 30m'));
    });

    test('low HRV vs baseline adds the body-check hint and a rest day', () {
      final t = ruleBriefing(
          const MorningFacts(
              date: '2026-12-14',
              readiness: 80,
              rmssd: 40,
              rmssdBaseline: 60),
          'en');
      expect(t, contains('off your baseline'));
      expect(t, contains('Rest or move easy'));
    });

    test('prompt payload is compact and drops nulls', () {
      final j = jsonDecode(_facts.toPromptJson()) as Map;
      expect(j.containsKey('tsb'), isFalse);
      expect(_facts.toPromptJson().length, lessThan(300));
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
