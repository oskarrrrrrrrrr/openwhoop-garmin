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
// model is offline / rate-limited / slow, the rule text is shown instead,
// and a later sync may still replace it with a model briefing.

import 'dart:async';
import 'dart:convert';

import 'dart:ui' show Locale;
import 'package:openstrap_analytics/garmin.dart';

import '../data/day_label.dart';
import '../l10n/app_localizations.dart';
import '../state/prefs.dart';
import '../sync/reset_gate.dart';

/// Compact, token-cheap facts for one morning. Every field nullable: absent
/// input is absent here (never 0).
/// [MorningFacts.bodyCheckFlag] values: the Körper-Check light of the night.
const String kBodyCheckYellow = 'yellow';
const String kBodyCheckRed = 'red';

/// The briefing sentence for a [MorningFacts.bodyCheckFlag] in the app's
/// language. Calm wording, no diagnosis. A value from an older cache that
/// is not a marker is shown as it was stored.
String? bodyCheckText(String? flag, AppLocalizations l) => switch (flag) {
      null => null,
      kBodyCheckRed => l.morningBriefingBodyCheckRed,
      kBodyCheckYellow => l.morningBriefingBodyCheckYellow,
      _ => flag,
    };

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

  /// The night's stored Körper-Check light when it stands out:
  /// [kBodyCheckYellow] or [kBodyCheckRed], else null (green, learning, no
  /// data, or no verdict). A language-neutral marker: the rule text turns it
  /// into the app's language ([bodyCheckText]), the model reads it from the
  /// system prompt. This file never invents one.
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

  /// Only today's facts with a measured night may claim the day: a sync at
  /// 00:10, or after a night the watch was not worn, must not lock in a
  /// briefing built on stale or half-finished data.
  bool usableFor(String day) => date == day && sleepMin != null;

  bool get somethingStandsOut => bodyCheckFlag != null;

  /// [bodyCheckFlag] for a Körper-Check light name (`KoerperLight.name`):
  /// only yellow and red stand out.
  static String? bodyCheckFlagFor(String? lightName) => switch (lightName) {
        'yellow' => kBodyCheckYellow,
        'red' => kBodyCheckRed,
        _ => null,
      };

  /// Build from a Garmin coach export: only the latest dated rows + baselines.
  /// [bodyCheckFlag] comes from the Körper-Check of the same night.
  factory MorningFacts.fromCoachExport(GarminCoachExport export,
      {String? date, String? bodyCheckFlag}) {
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

    // Yesterday means the calendar day before, not "the last earlier date
    // with any row": a gap would hand last week's strain over as yesterday's.
    final prev = day.isEmpty ? null : dayLabelBefore(day, 1);
    return MorningFacts(
      date: day,
      sleepMin: m('tst_min'),
      sleepNeedMin: m('garmin_sleep_need_min'),
      sleepScore: m('garmin_sleep_score'),
      // OpenStrap's own readiness only. Garmin Training Readiness is a
      // different score on a different scale; serving it as "recovery" while
      // the ring shows "—" is a substituted metric (AGENTS.md §3.3, §4.10).
      readiness: m('readiness'),
      rhr: m('rhr'),
      rhrBaseline: base('rhr'),
      rmssd: m('rmssd'),
      rmssdBaseline: base('rmssd'),
      strainYesterday: prev == null ? null : m('strain', prev),
      tsb: m('tsb'),
      bodyBatteryMax: m('body_battery_max'),
      bodyCheckFlag: bodyCheckFlag,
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

  /// When the model was last tried for this day (epoch ms). Drives the retry
  /// cooldown after a rule fallback.
  final int attemptedAtMs;

  const MorningBriefing({
    required this.day,
    required this.text,
    required this.source,
    required this.facts,
    required this.lang,
    this.attemptedAtMs = 0,
  });

  bool get isFinal => source == MorningBriefingSource.model;

  Map<String, Object?> toJson() => {
        'day': day,
        'text': text,
        'source': source.name,
        'facts': facts.toJson(),
        'lang': lang,
        'attempted_at_ms': attemptedAtMs,
      };

  static MorningBriefing? fromJson(Object? j) {
    if (j is! Map<String, dynamic>) return null;
    final day = j['day'], text = j['text'], facts = j['facts'];
    if (day is! String || text is! String || facts is! Map<String, dynamic>) {
      return null;
    }
    final at = j['attempted_at_ms'];
    return MorningBriefing(
      day: day,
      text: text,
      source: j['source'] == 'model'
          ? MorningBriefingSource.model
          : MorningBriefingSource.rules,
      facts: MorningFacts.fromJson(facts),
      lang: j['lang'] as String? ?? 'en',
      attemptedAtMs: at is int ? at : 0,
    );
  }

  /// The question the coach opens with when a chip is tapped. Carries the
  /// compact facts so the coach starts with the same context, no full history.
  String coachPrompt(String question) =>
      '$question\n\nBriefing: $text\nData: ${facts.toPromptJson()}';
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

/// The 8 app languages; anything else is briefed in English.
String briefingLang(String code) =>
    AppLocalizations.supportedLocales.any((l) => l.languageCode == code)
        ? code
        : 'en';

class MorningBriefingService {
  /// Not backed up (`kPrefsNotBackedUp`): a cache for one day.
  static const String kKey = 'ai.morning_briefing';
  static const Duration kModelTimeout = Duration(seconds: 20);

  /// After a rule fallback, the model is tried again at most this often.
  static const Duration kRetryCooldown = Duration(hours: 1);

  final BriefingKv kv;
  final BriefingCompleter? complete;

  /// Whether health values may go to the model right now (the user's AI
  /// morning-briefing switch and a configured coach). False → rules only.
  final Future<bool> Function()? modelAllowed;

  MorningBriefingService({
    this.kv = const PrefsBriefingKv(),
    this.complete,
    this.modelAllowed,
  });

  /// The cached briefing for [day] (default today, local) in [lang], or
  /// null. A briefing in another language counts as stale.
  MorningBriefing? cached({String? day, String? lang}) {
    final raw = kv.get(kKey);
    if (raw == null) return null;
    try {
      // Same stored text → the SAME object. Home selects the briefing off
      // AppState on every notify; a fresh decode each time is a new object
      // with no `==`, so every notify rebuilt Today (review P2-18).
      final b = raw == _decodedRaw
          ? _decoded
          : MorningBriefing.fromJson(jsonDecode(raw));
      _decodedRaw = raw;
      _decoded = b;
      if (b == null || b.day != (day ?? todayLabel())) return null;
      if (lang != null && b.lang != briefingLang(lang)) return null;
      return b;
    } catch (_) {
      return null;
    }
  }

  String? _decodedRaw;
  MorningBriefing? _decoded;

  /// Forget the cached briefing (data reset).
  void clear() => kv.set(kKey, '');

  Future<MorningBriefing?>? _inFlight;

  /// Called after every successful Garmin sync. At most one MODEL briefing
  /// per local day: once one is cached, later syncs return it unchanged. A
  /// rule fallback is shown but not final: a later sync with new data tries
  /// the model again, at most once per [kRetryCooldown].
  Future<MorningBriefing?> onGarminSync({
    required bool newData,
    required MorningFacts? facts,
    required String lang,
    DateTime? now,
  }) async {
    final t = now ?? DateTime.now();
    final day = todayLabel(t);
    final code = briefingLang(lang);
    final existing = cached(day: day, lang: code);
    if (existing != null && existing.isFinal) return existing;
    if (!newData || facts == null || !facts.usableFor(day)) return existing;
    if (existing != null) {
      final since = t.millisecondsSinceEpoch - existing.attemptedAtMs;
      if (since < kRetryCooldown.inMilliseconds) return existing;
      if (!await _modelAllowed()) return existing;
    }
    // Two overlapping syncs must not both generate.
    final running = _inFlight;
    if (running != null) return running;
    final f = _generate(day, facts, code, t);
    _inFlight = f;
    try {
      return await f;
    } finally {
      _inFlight = null;
    }
  }

  Future<bool> _modelAllowed() async {
    if (complete == null) return false;
    final gate = modelAllowed;
    if (gate == null) return true;
    try {
      return await gate();
    } catch (_) {
      return false;
    }
  }

  Future<MorningBriefing?> _generate(
      String day, MorningFacts facts, String lang, DateTime now) async {
    // The model call can take [kModelTimeout]. A "delete all data" landing
    // meanwhile must not get the deleted account's briefing written back.
    final generation = ResetGate.generation;
    var text = '';
    var source = MorningBriefingSource.rules;
    final c = complete;
    if (c != null && await _modelAllowed()) {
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
    if (text.isEmpty) {
      text = ruleBriefing(facts, lookupAppLocalizations(Locale(lang)));
    }
    final b = MorningBriefing(
      day: day,
      text: text,
      source: source,
      facts: facts,
      lang: lang,
      attemptedAtMs: now.millisecondsSinceEpoch,
    );
    if (ResetGate.changedSince(generation)) return null;
    // Never overwrite a final briefing stored meanwhile.
    final cur = cached(day: day, lang: lang);
    if (cur != null && cur.isFinal) return cur;
    kv.set(kKey, jsonEncode(b.toJson()));
    return b;
  }
}

/// What "Heute" shows: the in-memory copy from this session's sync, or the
/// cached one, but only for today and the current language. Owned by
/// AppState; split out so the day rollover and the reset are testable.
class MorningBriefingSlot {
  final MorningBriefingService service;
  MorningBriefingSlot(this.service);

  MorningBriefing? _mem;

  MorningBriefing? current({required String lang, DateTime? now}) {
    final day = todayLabel(now ?? DateTime.now());
    final code = briefingLang(lang);
    final b = _mem;
    if (b != null && b.day == day && b.lang == code) return b;
    return service.cached(day: day, lang: code);
  }

  /// Keep [b] for display. True when what is shown changed.
  bool accept(MorningBriefing? b) {
    if (b == null) return false;
    final prev = _mem;
    _mem = b;
    return prev == null ||
        prev.day != b.day ||
        prev.text != b.text ||
        prev.source != b.source;
  }

  /// Data reset: nothing left in memory or in the cache.
  void reset() {
    _mem = null;
    service.clear();
  }
}

/// Language names for the prompt; the model answers in the app's language.
const _langNames = {
  'de': 'German',
  'en': 'English',
  'es': 'Spanish',
  'fr': 'French',
  'hi': 'Hindi',
  'ru': 'Russian',
  'th': 'Thai',
  'zh': 'Simplified Chinese',
};

String morningSystemPrompt(String lang) {
  final name = _langNames[lang] ?? 'English';
  return 'You are a health coach. Write a morning briefing in 3-4 short '
      'sentences in $name: 1) how the user slept, 2) recovery, 3) only if '
      'body_check_flag is given, a short calm note about it (yellow: the '
      'body is under some strain, keep an eye on it; red: several overnight '
      'values are well outside the usual range, take it easy), 4) one concrete '
      'recommendation for today (strain target, train or not, bedtime). Use '
      'only the given values, invent nothing, no diagnoses, no markdown.';
}

/// Deterministic fallback from local data only, in the app's language. 3-4
/// sentences; every number comes from [f], and an absent value is simply not
/// mentioned.
String ruleBriefing(MorningFacts f, AppLocalizations l) {
  final out = <String>[];

  String hm(double min) {
    final total = min.round();
    return l.morningBriefingDuration(total ~/ 60, total % 60);
  }

  final sleep = f.sleepMin;
  final need = f.sleepNeedMin;
  final short = sleep != null && need != null && sleep < need - 30;
  if (sleep != null) {
    out.add(short
        ? l.morningBriefingSleptShort(hm(sleep), hm(need))
        : l.morningBriefingSlept(hm(sleep)));
  }

  final r = f.readiness;
  final band = r == null ? null : (r >= 67 ? 2 : (r >= 34 ? 1 : 0));
  if (r != null) {
    final v = r.round();
    out.add(switch (band) {
      2 => l.morningBriefingRecoveryGood(v),
      1 => l.morningBriefingRecoveryModerate(v),
      _ => l.morningBriefingRecoveryLow(v),
    });
  }

  final flag = bodyCheckText(f.bodyCheckFlag, l);
  if (flag != null) out.add(flag);

  // Recommendation. Without readiness we still give a bedtime, but no
  // strain target we can't justify.
  final bed = short ? '22:30' : '23:00';
  if (band == null) {
    out.add(l.morningBriefingPlanByFeel(bed));
  } else if (band == 0 || flag != null) {
    out.add(l.morningBriefingPlanRest(bed));
  } else if (band == 1) {
    out.add(l.morningBriefingPlanModerate(bed));
  } else {
    out.add(l.morningBriefingPlanHard(bed));
  }
  return out.take(4).join(' ');
}
