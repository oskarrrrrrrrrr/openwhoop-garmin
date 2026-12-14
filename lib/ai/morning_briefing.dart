// morning_briefing.dart — the coach's proactive morning briefing on "Heute".
//
// Flow:
//   Garmin sync succeeds with new days → [GarminIngest.ingestDays] builds a
//   COMPACT [MorningFacts] (latest day + baselines only) from
//   `exportGarminHistoryForCoach` inside its isolate → [AppState.syncGarmin]
//   hands it to [MorningBriefingService.onGarminSync] → exactly one briefing
//   per local day is generated (model first, rules as fallback) and cached.
//
// Honesty: a fact absent from the export stays null and is never mentioned.
// The rule fallback only states what it was given. No error screen: if the
// model is offline / rate-limited / slow, the rule text is shown instead.

import 'dart:async';
import 'dart:convert';

import 'package:openstrap_analytics/garmin.dart';

import '../data/day_label.dart';
import '../state/prefs.dart';

/// Compact, token-cheap facts for one morning. Every field nullable: absent
/// input is absent here (never 0).
class MorningFacts {
  final String date;
  final double? sleepMin;
  final double? sleepNeedMin;
  final double? sleepScore;
  final double? readiness;
  final double? rhr;
  final double? rhrBaseline;
  final double? rmssd;
  final double? rmssdBaseline;
  final double? strainYesterday;
  final double? tsb;
  final double? bodyBatteryMax;

  /// Hook for the Körper-Check lane: a short flag ("HRV deutlich unter
  /// Basis") when something stands out. Filled here from simple baseline
  /// deviations until the Körper-Check provides its own signal.
  final String? bodyCheckFlag;

  const MorningFacts({
    required this.date,
    this.sleepMin,
    this.sleepNeedMin,
    this.sleepScore,
    this.readiness,
    this.rhr,
    this.rhrBaseline,
    this.rmssd,
    this.rmssdBaseline,
    this.strainYesterday,
    this.tsb,
    this.bodyBatteryMax,
    this.bodyCheckFlag,
  });

  bool get isEmpty =>
      sleepMin == null && readiness == null && rhr == null && rmssd == null;

  /// RMSSD more than 15 % below baseline, or RHR more than 5 bpm above.
  bool get somethingStandsOut =>
      bodyCheckFlag != null ||
      (rmssd != null && rmssdBaseline != null && rmssd! < rmssdBaseline! * 0.85) ||
      (rhr != null && rhrBaseline != null && rhr! > rhrBaseline! + 5);

  /// Build from a Garmin coach export: only the latest dated rows + baselines.
  factory MorningFacts.fromCoachExport(GarminCoachExport export,
      {String? date}) {
    final dates = export.metrics.map((m) => m.date).toList()..sort();
    final day = date ?? (dates.isEmpty ? '' : dates.last);
    double? m(String key, [String? d]) {
      for (final r in export.metrics) {
        if (r.date == (d ?? day) && r.key == key) return r.value;
      }
      return null;
    }

    double? base(String key) {
      for (final b in export.baselines) {
        if (b.key == key && b.n > 0) return b.meanValue;
      }
      return null;
    }

    final prevDates = dates.where((d) => d.compareTo(day) < 0).toList();
    final prev = prevDates.isEmpty ? null : prevDates.last;
    return MorningFacts(
      date: day,
      sleepMin: m('tst_min'),
      sleepNeedMin: m('garmin_sleep_need_min'),
      sleepScore: m('garmin_sleep_score'),
      readiness: m('readiness') ?? m('garmin_training_readiness'),
      rhr: m('rhr'),
      rhrBaseline: base('rhr'),
      rmssd: m('rmssd'),
      rmssdBaseline: base('rmssd'),
      strainYesterday: prev == null ? null : m('strain', prev),
      tsb: m('tsb'),
      bodyBatteryMax: m('body_battery_max'),
    );
  }

  Map<String, Object?> toJson() => {
        'date': date,
        'sleep_min': sleepMin,
        'sleep_need_min': sleepNeedMin,
        'sleep_score': sleepScore,
        'readiness': readiness,
        'rhr': rhr,
        'rhr_baseline': rhrBaseline,
        'rmssd': rmssd,
        'rmssd_baseline': rmssdBaseline,
        'strain_yesterday': strainYesterday,
        'tsb': tsb,
        'body_battery_max': bodyBatteryMax,
        'body_check_flag': bodyCheckFlag,
      };

  static double? _d(Object? v) => v is num ? v.toDouble() : null;

  factory MorningFacts.fromJson(Map<String, dynamic> j) => MorningFacts(
        date: j['date'] as String? ?? '',
        sleepMin: _d(j['sleep_min']),
        sleepNeedMin: _d(j['sleep_need_min']),
        sleepScore: _d(j['sleep_score']),
        readiness: _d(j['readiness']),
        rhr: _d(j['rhr']),
        rhrBaseline: _d(j['rhr_baseline']),
        rmssd: _d(j['rmssd']),
        rmssdBaseline: _d(j['rmssd_baseline']),
        strainYesterday: _d(j['strain_yesterday']),
        tsb: _d(j['tsb']),
        bodyBatteryMax: _d(j['body_battery_max']),
        bodyCheckFlag: j['body_check_flag'] as String?,
      );

  /// Compact prompt payload: nulls dropped, values rounded.
  String toPromptJson() {
    final out = <String, Object>{};
    toJson().forEach((k, v) {
      if (v == null) return;
      out[k] = v is double ? double.parse(v.toStringAsFixed(1)) : v;
    });
    return jsonEncode(out);
  }
}

enum MorningBriefingSource { model, rules }

class MorningBriefing {
  final String day;
  final String text;
  final MorningBriefingSource source;
  final MorningFacts facts;
  final String lang;

  const MorningBriefing({
    required this.day,
    required this.text,
    required this.source,
    required this.facts,
    required this.lang,
  });

  Map<String, Object?> toJson() => {
        'day': day,
        'text': text,
        'source': source.name,
        'facts': facts.toJson(),
        'lang': lang,
      };

  static MorningBriefing? fromJson(Object? j) {
    if (j is! Map<String, dynamic>) return null;
    final day = j['day'], text = j['text'], facts = j['facts'];
    if (day is! String || text is! String || facts is! Map<String, dynamic>) {
      return null;
    }
    return MorningBriefing(
      day: day,
      text: text,
      source: j['source'] == 'model'
          ? MorningBriefingSource.model
          : MorningBriefingSource.rules,
      facts: MorningFacts.fromJson(facts),
      lang: j['lang'] as String? ?? 'en',
    );
  }

  /// The question the coach opens with when a chip is tapped. Carries the
  /// compact facts so the coach starts with the same context, no full history.
  String coachPrompt(String question) =>
      '$question\n\nBriefing: $text\nDaten: ${facts.toPromptJson()}';
}

/// One-shot completion: (system, user) → text. Throws when unavailable.
typedef BriefingCompleter = Future<String> Function(
    {required String system, required String user});

/// Minimal key-value seam so tests don't need SharedPreferences.
abstract class BriefingKv {
  String? get(String key);
  void set(String key, String value);
}

class PrefsBriefingKv implements BriefingKv {
  const PrefsBriefingKv();
  @override
  String? get(String key) {
    final v = Prefs.getString(key, '');
    return v.isEmpty ? null : v;
  }

  @override
  void set(String key, String value) => Prefs.setString(key, value);
}

class MorningBriefingService {
  static const String kKey = 'ai.morning_briefing';
  static const Duration kModelTimeout = Duration(seconds: 20);

  final BriefingKv kv;
  final BriefingCompleter? complete;

  MorningBriefingService({this.kv = const PrefsBriefingKv(), this.complete});

  /// The cached briefing for [day] (default today, local), or null.
  MorningBriefing? cached({String? day}) {
    final raw = kv.get(kKey);
    if (raw == null) return null;
    try {
      final b = MorningBriefing.fromJson(jsonDecode(raw));
      if (b == null || b.day != (day ?? todayLabel())) return null;
      return b;
    } catch (_) {
      return null;
    }
  }

  Future<MorningBriefing?>? _inFlight;

  /// Called after every successful Garmin sync. Generates at most ONE
  /// briefing per local day: a later sync returns the cached one unchanged.
  /// [newData] false (nothing new written) → no briefing.
  Future<MorningBriefing?> onGarminSync({
    required bool newData,
    required MorningFacts? facts,
    required String lang,
    DateTime? now,
  }) {
    final day = todayLabel(now ?? DateTime.now());
    final existing = cached(day: day);
    if (existing != null) return Future.value(existing);
    if (!newData || facts == null || facts.isEmpty) return Future.value(null);
    // Two overlapping syncs must not both generate.
    return _inFlight ??= _generate(day, facts, lang).whenComplete(() {
      _inFlight = null;
    });
  }

  Future<MorningBriefing?> _generate(
      String day, MorningFacts facts, String lang) async {
    var text = '';
    var source = MorningBriefingSource.rules;
    final c = complete;
    if (c != null) {
      try {
        final raw = await c(
          system: morningSystemPrompt(lang),
          user: facts.toPromptJson(),
        ).timeout(kModelTimeout);
        if (raw.trim().isNotEmpty) {
          text = raw.trim();
          source = MorningBriefingSource.model;
        }
      } catch (_) {
        // Offline, rate limit, missing key, timeout: fall back to rules.
      }
    }
    if (text.isEmpty) text = ruleBriefing(facts, lang);
    final b = MorningBriefing(
        day: day, text: text, source: source, facts: facts, lang: lang);
    // Re-check: never overwrite a briefing stored meanwhile.
    final cur = cached(day: day);
    if (cur != null) return cur;
    kv.set(kKey, jsonEncode(b.toJson()));
    return b;
  }
}

String morningSystemPrompt(String lang) {
  final de = lang == 'de';
  return de
      ? 'Du bist ein Gesundheits-Coach. Schreibe ein Morgen-Briefing in 3-4 '
          'kurzen Sätzen auf Deutsch: 1) wie der Schlaf war, 2) Erholung, '
          '3) falls body_check_flag gesetzt ist oder etwas auffällt, ein '
          'kurzer Hinweis, 4) eine konkrete Empfehlung für heute '
          '(Belastungsziel, Training ja/nein, Schlafenszeit). Nutze nur die '
          'gegebenen Werte, erfinde nichts, keine Diagnosen, kein Markdown.'
      : 'You are a health coach. Write a morning briefing in 3-4 short '
          'sentences in English: 1) how the user slept, 2) recovery, 3) if '
          'body_check_flag is set or something stands out, a short note, '
          '4) one concrete recommendation for today (strain target, train '
          'or not, bedtime). Use only the given values, invent nothing, no '
          'diagnoses, no markdown.';
}

/// Deterministic fallback from local data only. 3-4 sentences; every number
/// comes from [f], and an absent value is simply not mentioned.
String ruleBriefing(MorningFacts f, String lang) {
  final de = lang == 'de';
  final out = <String>[];

  String hm(double min) {
    final h = min ~/ 60, m = (min % 60).round();
    return de ? '$h h ${m.toString().padLeft(2, '0')} min' : '${h}h ${m}m';
  }

  final sleep = f.sleepMin;
  if (sleep != null) {
    final need = f.sleepNeedMin;
    if (need != null && sleep < need - 30) {
      out.add(de
          ? 'Du hast ${hm(sleep)} geschlafen, weniger als dein Bedarf von ${hm(need)}.'
          : 'You slept ${hm(sleep)}, short of your ${hm(need)} need.');
    } else {
      out.add(de
          ? 'Du hast ${hm(sleep)} geschlafen.'
          : 'You slept ${hm(sleep)}.');
    }
  }

  final r = f.readiness;
  final band = r == null ? null : (r >= 67 ? 2 : (r >= 34 ? 1 : 0));
  if (r != null) {
    final v = r.round();
    out.add(switch (band) {
      2 => de ? 'Deine Erholung ist gut ($v).' : 'Your recovery is good ($v).',
      1 => de ? 'Deine Erholung ist mittel ($v).' : 'Your recovery is moderate ($v).',
      _ => de ? 'Deine Erholung ist niedrig ($v).' : 'Your recovery is low ($v).',
    });
  }

  final stands = f.somethingStandsOut;
  if (stands) {
    out.add(f.bodyCheckFlag ??
        (de
            ? 'Puls oder HRV weichen deutlich von deiner Basis ab – achte auf deinen Körper.'
            : 'Heart rate or HRV is well off your baseline – listen to your body.'));
  }

  // Recommendation. Without readiness we still give a bedtime, but no
  // strain target we can't justify.
  final bed = (sleep != null && f.sleepNeedMin != null && sleep < f.sleepNeedMin! - 30)
      ? '22:30'
      : '23:00';
  if (band == null) {
    out.add(de
        ? 'Hör heute auf dein Gefühl und geh gegen $bed ins Bett.'
        : 'Go by feel today and aim for bed around $bed.');
  } else if (band == 0 || stands) {
    out.add(de
        ? 'Heute eher Pause oder locker bewegen (Belastung unter 8), Schlafenszeit $bed.'
        : 'Rest or move easy today (strain under 8), bedtime $bed.');
  } else if (band == 1) {
    out.add(de
        ? 'Moderates Training ist ok (Belastung 8–12), Schlafenszeit $bed.'
        : 'A moderate session is fine (strain 8–12), bedtime $bed.');
  } else {
    out.add(de
        ? 'Guter Tag für hartes Training (Belastung 12–16), Schlafenszeit $bed.'
        : 'Good day to train hard (strain 12–16), bedtime $bed.');
  }
  return out.take(4).join(' ');
}
