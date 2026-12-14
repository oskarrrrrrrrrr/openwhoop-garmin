import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../compute/profile.dart' show plausibleWeightKg;
import '../../l10n/date_text.dart';
import '../../l10n/app_localizations.dart';
import '../screens/weekly_schedule.dart';
import '../../data/day_label.dart';
import '../../state/app_state.dart';
import '../grammar.dart';
import '../profile/settings.dart' show EditProfile;
import '../screens/home_screen.dart' show unitsOf;
import '../theme.dart';
import 'catalogue.dart';
import 'growth_cycle.dart';
import 'growth_plan.dart';
import 'gym_preference_labels.dart';
import 'muscle_soreness.dart';
import 'summary.dart' show LoggedSet, formatStrengthWeight;

String goalLabel(GymGoal goal, bool de) => switch (goal) {
  GymGoal.build => de ? 'Aufbau' : 'Build muscle',
  GymGoal.maintain => de ? 'Erhalt' : 'Maintain',
  GymGoal.recompose => de ? 'Rekomposition' : 'Recomposition',
  GymGoal.lose => de ? 'Abnahme' : 'Weight loss',
};

String splitLabel(GymSplit split, bool de) => switch (split) {
  GymSplit.fullBody => de ? 'Ganzkörper' : 'Full body',
  GymSplit.upperLower => de ? 'Oberkörper / Unterkörper' : 'Upper / lower',
  GymSplit.pushPull => 'Push / Pull',
};

String phaseLabel(int week, bool de) {
  final phase = switch (week) {
    1 => de ? 'Einstieg' : 'Intro',
    6 => de ? 'Entlastung' : 'Deload',
    _ => de ? 'Reguläres Training' : 'Regular training',
  };
  return '${de ? "Woche" : "Week"} $week / 6 · $phase';
}

String _schedule(BuildContext c, String? start, bool de) {
  if (start == null) return de ? 'Ohne feste Phasen' : 'No scheduled phases';
  final dates = MaterialLocalizations.of(c);
  String date(int offset) =>
      dates.formatMediumDate(DateTime.parse(dayLabelBefore(start, -offset)!));
  return '${de ? "Einstieg" : "Intro"} · ${date(0)} – ${date(6)}\n'
      '${de ? "Entlastung" : "Deload"} · ${date(35)} – ${date(41)}';
}

class GrowthCyclePage extends StatefulWidget {
  const GrowthCyclePage({
    super.key,
    required this.days,
    required this.focus,
    required this.history,
    this.weightKg,
    this.session,
    this.hasSessionEdits = false,
    this.load,
  });
  final int days;
  final GymFocus focus;
  final Map<String, List<LoggedSet>> history;
  final double? weightKg;
  final GymSession Function(GymProgram)? session;
  final bool hasSessionEdits;

  GymSession project(GymProgram program) =>
      session?.call(program) ?? GymSession(
        program, focus, days, nextGymPlan(history, program: program),
      );
  final Future<GrowthCycle> Function(DateTime now)? load;

  @override
  State<GrowthCyclePage> createState() => _GrowthCyclePageState();
}

class _GrowthCyclePageState extends State<GrowthCyclePage> {
  final store = GymProgramStore.read();
  final skipped = <String>{};
  late Future<GrowthCycle> review = _load();
  Future<GrowthCycle> _load() =>
      (widget.load ?? GrowthCycle.load)(DateTime.now());

  late GymGoal goal = store.current.goal;
  late String? cycleStart = store.current.cycleStart;
  late GymSplit split = store.current.split;
  late final swaps = {...store.current.swaps};
  late final reduced = {...store.current.reduced};
  late final savedPreferences = store.current.preferences;
  late WorkPosture posture = savedPreferences.posture;
  late DailyActivity activity = savedPreferences.activity;
  late CoachRule rule = savedPreferences.rule;
  late final unavailable = {...savedPreferences.unavailable};
  late final avoid = {...savedPreferences.avoid};
  late final excluded = {...savedPreferences.excluded};
  late final wish = TextEditingController(text: savedPreferences.wish);
  bool get missingRule => wish.text.trim().isNotEmpty && rule == CoachRule.none;
  late final estimate = TextEditingController(
    text: store.current.bodyFatEstimate?.toString() ?? '',
  );
  bool get de => Localizations.localeOf(context).languageCode == 'de';
  String name(String key) =>
      exerciseByKey(key)?.labelFor(de ? 'de' : 'en') ?? key;
  double? get fat => double.tryParse(estimate.text.trim().replaceAll(',', '.'));
  bool get invalid =>
      estimate.text.trim().isNotEmpty &&
      (fat == null || !fat!.isFinite || fat! <= 0 || fat! >= 100);
  GymProgram get draft => GymProgram(
    goal: goal,
    preferences: GymPreferences(
      posture: posture,
      activity: activity,
      unavailable: {...unavailable},
      avoid: {...avoid},
      excluded: {...excluded},
      rule: rule,
      wish: wish.text.trim(),
    ),
    cycleStart: cycleStart,
    split: split,
    swaps: {...swaps},
    reduced: {...reduced},
    bodyFatEstimate: fat,
  );

  @override
  void dispose() {
    estimate.dispose();
    wish.dispose();
    super.dispose();
  }

  Future<void> _preview(GymProgram next, {
    bool undo = false, Map<String, String> reasons = const {},
  }) async {
    FocusScope.of(context).unfocus();
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => _Preview(store, next, widget, undo, reasons)),
    );
    if (mounted && saved == true) Navigator.pop(context, true);
  }

  Widget _group(String title, List<Widget> children) {
    final p = P.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: S.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: F.head.copyWith(color: p.ink)),
          ),
          const SizedBox(height: S.x2),
          Surface(
            elevation: 0,
            pad: const EdgeInsets.symmetric(horizontal: S.x4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, child) in children.indexed) ...[
                  if (i > 0) Divider(color: p.line, height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: S.x2),
                    child: child,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(
    String title,
    String detail, {
    VoidCallback? onTap,
    bool? checked,
  }) {
    final p = P.of(context);
    return Semantics(
      selected: checked,
      child: Pressable(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(title, style: F.body.copyWith(color: p.ink)),
                    if (detail.isNotEmpty)
                      Text(detail, style: F.subhead.copyWith(color: p.ink2)),
                  ],
                ),
              ),
              if (onTap != null && checked != false)
                Icon(
                  checked == true
                      ? CupertinoIcons.check_mark
                      : CupertinoIcons.chevron_right,
                  color: p.ink,
                  size: 20,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _section(String id, String title, String detail, List<Widget> children) =>
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(title, key: ValueKey('gym-$id')),
        subtitle: Text(detail),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );

  Widget _choices<T>(
    String id,
    String title,
    String subtitle,
    Iterable<T> options,
    String Function(T) label,
    bool Function(T) checked,
    void Function(T) change, {
    String? hint,
  }) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text(title, key: ValueKey('gym-$id')),
    subtitle: Text(subtitle),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (hint != null) Text(hint),
      for (final option in options)
        Padding(
          key: ValueKey('gym-$id-$option'),
          padding: const EdgeInsets.symmetric(vertical: S.x1),
          child: _row(
            label(option),
            '',
            checked: checked(option),
            onTap: () => setState(() => change(option)),
          ),
        ),
    ],
  );

  Widget _personal(GymPreferenceLabels labels) {
    void toggle<T>(Set<T> values, T value) {
      if (!values.remove(value)) values.add(value);
    }

    final place = switch (WeeklySchedule.load()?.strength?.place) {
      WeekPlace.gym => de ? 'Studio' : 'Gym',
      WeekPlace.home => de ? 'Zu Hause' : 'Home',
      WeekPlace.outdoors => de ? 'Draußen' : 'Outdoors',
      null => labels.unspecified,
    };
    return _group(de ? 'Alltag und Trainingsort' : 'Daily life and training location', [
      _choices(
        'posture',
        labels.posture,
        labels.work(posture),
        WorkPosture.values,
        labels.work,
        (v) => posture == v,
        (v) => posture = v,
        hint: de
            ? 'Nach viel Sitzen beginnen gemischte Einheiten mit den Beinen, nach viel Stehen mit dem Oberkörper.'
            : 'Mixed sessions start with lower body after sitting or upper body after standing.',
      ),
      _choices(
        'activity',
        labels.activity,
        labels.daily(activity),
        DailyActivity.values,
        labels.daily,
        (v) => activity == v,
        (v) => activity = v,
        hint: de
            ? 'Nur bei körperlich anstrengendem Alltag entfällt je Übung ein Satz. Mindestens einer bleibt.'
            : 'Only physically demanding days reduce each exercise by one set, with a minimum of one.',
      ),
      Text('${de ? 'Ort im Wochenplan' : 'Location in weekly plan'} · $place'),
      _choices(
        'gear',
        labels.equipment,
        labels.selected(unavailable, labels.gear),
        GymGear.values,
        labels.gear,
        unavailable.contains,
        (v) => toggle(unavailable, v),
        hint: de
            ? 'Markiere, was dir fehlt. Die Übung wird ersetzt oder entfällt an allen Krafttagen. Wir planen Hip Thrusts mit Langhantel und Flachbank, Trizepsstrecken mit Kurzhantel.'
            : 'Select what is missing. The plan swaps or omits lifts on all strength days. Hip thrusts use a barbell and flat bench, overhead extensions a dumbbell.',
      ),
      _choices(
        'area',
        labels.areas,
        labels.selected(avoid, labels.area),
        MuscleArea.values,
        labels.area,
        avoid.contains,
        (v) => toggle(avoid, v),
        hint: de
            ? 'Übungen mit diesen Haupt- oder Hilfsmuskeln entfallen, bis du die Auswahl änderst. Grundlage sind die Angaben im Übungskatalog.'
            : 'Omit lifts using these primary or secondary muscles until you change your selection. Based on the exercise catalogue.',
      ),
      _choices(
        'exclude',
        labels.exclusions,
        labels.selected(excluded, name),
        [...gymA, ...gymB, ...gymAlternatives.values],
        name,
        excluded.contains,
        (v) => toggle(excluded, v),
      ),
      _section('coach', labels.coach, missingRule
          ? (de ? 'Umsetzung fehlt' : 'Choose a rule') : labels.effect(rule), [
      Text(
        de
            ? 'Schreib deinen Wunsch auf und wähle, wie der Plan ihn umsetzt. Der Text wird mit dem Plan gespeichert und nicht automatisch ausgewertet.'
            : 'Write your request and choose how to apply it. The text is saved with the plan and is not interpreted automatically.',
      ),
      TextField(
        key: const ValueKey('gym-wish'),
        controller: wish,
        minLines: 1,
        maxLines: 4,
        maxLength: GymPreferences.maxWish,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: de
              ? 'Zum Beispiel „Wenig Zeit vor der Arbeit“'
              : 'For example, “Short on time before work”',
          hintMaxLines: 4,
          errorMaxLines: 4,
          errorText: missingRule
              ? (de
                    ? 'Wähle die Umsetzung unten.'
                    : 'Choose how to apply it below.')
              : null,
        ),
      ),
        for (final option in CoachRule.values)
          _row(
            labels.effect(option),
            '',
            checked: rule == option,
            onTap: () => setState(() => rule = option),
          ),
      ]),
    ]);
  }

  String _reason(GrowthCycle cycle, String key, GymChange change) {
    final counts = cycle.recentSets[key] ?? const <int>[];
    return switch (change) {
      GymChange.plateau => de
          ? 'An vier Tagen gleiche Leistung und Satzzahl. Probiere eine Alternative.'
          : 'Same performance and set count on four days. Try a different exercise.',
      GymChange.decline => de
          ? 'Die letzten zwei ersten Arbeitssätze waren schwächer als die beiden davor.'
          : 'Your first work set was down on the last two days compared with the two before.',
      GymChange.shorter => de
          ? 'Zuletzt ${counts[0]} und ${counts[1]} Sätze erfasst. Passe den Umfang an deine Einträge an.'
          : 'You logged ${counts[0]} and ${counts[1]} sets on the last two days you did this lift.',
      GymChange.familiar => de
          ? 'Die Alternative hast du an ${cycle.recentSets[gymAlternatives[key]]!.length} Tagen in vier Wochen trainiert.'
          : 'You logged the alternative on ${cycle.recentSets[gymAlternatives[key]]!.length} days in four weeks.',
    };
  }

  Widget _history(GrowthCycle cycle, GymProgram plan,
      Map<String, GymChange> changes) {
    final proposed = cycle.suggest(plan, widget.focus, widget.days);
    final session = widget.project(plan);
    final next = session.template.map(plan.slotFor).toSet();
    final total = cycle.weeks.fold<int>(0, (n, w) => n + w.sets);
    final logged = cycle.weeks.fold<int>(0, (n, w) => n + w.loggedDays);
    final comparable = session.template.fold<int>(0, (best, key) {
      final count = cycle.lifts[key]?.visits.length ?? 0;
      return count > best ? count : best;
    });
    String changeTitle(String slot) {
      final key = plan.lift(slot), replacement = proposed.lift(slot);
      final group = plan.slots(true).contains(slot) ? 'A' : 'B';
      final from = plan.regularTarget(key, widget.focus, widget.days);
      final to = proposed.regularTarget(replacement, widget.focus, widget.days);
      final effect = key == replacement
          ? '$from → $to ${de ? 'Sätze' : 'sets'}'
          : '→ ${name(replacement)}';
      return '$group · ${name(key)} $effect';
    }
    String date(String label) => localizedDate(
      DateTime.parse(label),
      de ? 'de' : 'en',
      pattern: de ? 'd. MMM' : 'MMM d',
    );
    String summary(CycleWeek week) {
      final minutes = week.meanMinutes;
      final sleep = minutes == null
          ? '—'
          : '${minutes ~/ 60} h ${minutes % 60} min';
      final local = week.nights - week.whoopNights;
      final log = de
          ? 'Krafttage erfasst · ${week.loggedDays}   Sätze · ${week.sets == 0 ? '—' : week.sets}'
          : 'Days logged · ${week.loggedDays}   Sets · ${week.sets == 0 ? '—' : week.sets}';
      return '$log\nØ ${de ? 'Schlaf' : 'Sleep'} · $sleep\n${week.nights}/7 ${de ? 'Nächte' : 'nights'}'
          '${local > 0 ? ' · $local Edge' : ''}${week.whoopNights > 0 ? ' · ${week.whoopNights} WHOOP' : ''}';
    }

    return _group(de ? 'Dein Vorschlag' : 'Your suggestion', [
      if (changes.isEmpty) ...[
        Text(total == 0
            ? (de ? 'Noch keine Arbeitssätze in den letzten sechs Wochen. Wähle unten, was zu dir passt.'
                  : 'No work sets logged in six weeks. Choose what fits below.')
            : (de ? 'Aktuell keine Änderung aus deinen Einträgen. Für die nächste Einheit liegen je Übung höchstens $comparable von 4 vergleichbaren Tagen vor.'
                  : 'No change suggested by your log. Each lift in the next session has at most $comparable of 4 comparable days.')),
      ] else ...[
        for (final upcoming in [true, false])
          if (changes.keys.any((slot) => next.contains(slot) == upcoming)) ...[
            Text(upcoming
                ? (de ? 'Nächste Einheit' : 'Next session')
                : (de ? 'Andere Einheit' : 'Other session'), style: F.head),
            for (final slot in changes.keys.where((s) => next.contains(s) == upcoming))
              KeyedSubtree(
                key: ValueKey('cycle-pick-$slot'),
                child: _row(
                  changeTitle(slot),
                  _reason(cycle, plan.lift(slot), changes[slot]!),
                  checked: !skipped.contains(slot),
                  onTap: () => setState(() {
                    if (!skipped.remove(slot)) skipped.add(slot);
                  }),
                ),
              ),
          ],
      ],
      _section('history', de ? 'Die letzten sechs Wochen' : 'Last six weeks',
          de ? '$logged Krafttage · $total erfasste Sätze'
             : '$logged strength days · $total logged sets', [
        Text(de
            ? 'Für einen Leistungstrend vergleichen wir den ersten Satz mit Gewicht und RPE 7–10 an vier Tagen über mindestens zwei Wochen. Für die Satzzahl reichen zwei kürzere Einträge. Schlaf allein ändert den Plan nicht.'
            : 'Trends compare the first weighted set at RPE 7–10 on four days spanning at least two weeks. Two shorter logs can inform set counts. Sleep alone never changes the plan.'),
        for (final week in cycle.weeks.reversed)
          _row('${date(week.from)} – ${date(week.through)}', summary(week)),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<GrowthCycle>(
    future: review,
    builder: _editor,
  );

  Widget _editor(BuildContext context, AsyncSnapshot<GrowthCycle> snapshot) {
    final app = context.watch<AppState?>();
    final kg = app == null ? widget.weightKg : app.user?['weight_kg'];
    final units = unitsOf(context);
    final weight = kg is num && kg.isFinite && plausibleWeightKg(kg)
        ? '${formatStrengthWeight(kg.toDouble(), units)} ${units?.weightUnit ?? 'kg'}'
        : '—';
    final days = widget.days;
    final labels = GymPreferenceLabels(de, AppLocalizations.of(context));
    final plan = draft;
    final empty = plan.template(true).isEmpty && plan.template(false).isEmpty;
    final cycle = snapshot.data;
    final changes = cycle?.changes(plan, widget.focus, days) ?? <String, GymChange>{};
    final reasons = <String, String>{
      if (cycle != null)
        for (final e in changes.entries)
          if (!skipped.contains(e.key))
            e.key: _reason(cycle, plan.lift(e.key), e.value),
    };
    final next = cycle?.suggest(plan, widget.focus, days, skip: skipped) ?? plan;
    return appleSubPage(context, de ? 'Plan optimieren' : 'Optimize plan', [
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (snapshot.hasError)
            _group(de ? 'Rückblick' : 'Review', [
              _row(
                de ? 'Rückblick nicht verfügbar' : 'Could not load review',
                de ? 'Erneut versuchen' : 'Try again',
                onTap: () {
                  final next = _load();
                  setState(() {
                    review = next;
                  });
                },
              ),
            ])
          else if (cycle == null)
            const Center(child: CircularProgressIndicator.adaptive())
          else
            _history(cycle, plan, changes),
          _group(de ? 'Dein Training' : 'Your training', [
            _choices(
              'rule', de ? 'Umfang und Reihenfolge' : 'Volume and order',
              labels.effect(rule), CoachRule.values, labels.effect,
              (v) => rule == v, (v) => rule = v,
            ),
          _section('goal', de ? 'Trainingsziel' : 'Training goal', goalLabel(goal, de), [
            for (final option in GymGoal.values)
              _row(
                goalLabel(option, de),
                de
                    ? 'Basissätze je Übung · ${GymProgram(goal: option).base(days)}'
                    : 'Base sets per exercise · ${GymProgram(goal: option).base(days)}',
                checked: goal == option,
                onTap: () => setState(() => goal = option),
              ),
            Text(
              de
                  ? 'Das Ziel steuert die Satzzahl. Deine Ernährungsziele bleiben gleich.'
                  : 'This sets training volume. Nutrition targets stay unchanged.',
            ),
          ]),
          _section('phases', de ? 'Trainingsphasen' : 'Training phases',
              cycleStart == null ? (de ? 'Flexibel' : 'Flexible')
                  : plan.cycleWeek() == null ? (de ? 'Zeitraum beendet' : 'Block ended')
                  : phaseLabel(plan.cycleWeek()!, de), [
            _row(
              de ? 'Ohne feste Phasen' : 'No scheduled phases',
              '',
              checked: cycleStart == null,
              onTap: () => setState(() => cycleStart = null),
            ),
            _row(
              de ? 'Sechs Wochen ab heute' : 'Six weeks from today',
              _schedule(context, todayLabel(), de),
              checked: cycleStart == todayLabel(),
              onTap: () => setState(() => cycleStart = todayLabel()),
            ),
            if (store.current.cycleStart != null &&
                store.current.cycleStart != todayLabel())
              _row(
                de ? 'Bisheriger Zeitraum' : 'Original dates',
                _schedule(context, store.current.cycleStart, de),
                checked: cycleStart == store.current.cycleStart,
                onTap: () =>
                    setState(() => cycleStart = store.current.cycleStart),
              ),
            Text(
              de
                  ? 'In Woche 1 und 6 entfällt je Übung ein Satz. Mindestens ein Satz bleibt. Gewichte und Wiederholungen werden in diesen Wochen nicht automatisch erhöht. Danach endet der Zyklus.'
                  : 'Weeks 1 and 6 have one fewer set per exercise, with a minimum of one. Automatic increases in load and reps pause during those weeks. The cycle then ends.',
            ),
          ]),
          _section('split', de ? 'Aufteilung' : 'Split', splitLabel(split, de), [
            for (final option in GymSplit.values)
              _row(
                splitLabel(option, de),
                '',
                checked: split == option,
                onTap: () => setState(() => split = option),
              ),
          ]),
          _section('lifts', de ? 'Übungen und Sätze' : 'Exercises and sets',
              'A · ${plan.template(true).length}    B · ${plan.template(false).length}', [
            for (final slot in [...gymA, ...gymB])
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(name(plan.lift(slot))),
                subtitle: Text(
                  [
                    ?labels.reason(plan, slot),
                    if (plan.preferences.allows(plan.lift(slot)))
                      '${de ? 'Sätze' : 'Sets'} · ${plan.target(plan.lift(slot), widget.focus, days)}'
                    else
                      de ? 'Entfällt' : 'Omitted',
                  ].join(' · '),
                ),
                children: [
                  if (gymAlternatives[slot] case final alternative?)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        de ? 'Statt ${name(slot)}' : 'Instead of ${name(slot)}',
                      ),
                      subtitle: Text(name(alternative)),
                      value: swaps.contains(slot),
                      onChanged: (v) => setState(() {
                        if (v) {
                          swaps.add(slot);
                        } else {
                          swaps.remove(slot);
                        }
                      }),
                    ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(de ? 'Ein Satz weniger' : 'One fewer set'),
                    subtitle: Text(
                      de ? 'Mindestens ein Satz' : 'Minimum one set',
                    ),
                    value: reduced.contains(slot),
                    onChanged:
                        !reduced.contains(slot) &&
                            plan.regularTarget(
                                  plan.lift(slot),
                                  widget.focus,
                                  days,
                                ) <=
                                1
                        ? null
                        : (v) => setState(() {
                            if (v) {
                              reduced.add(slot);
                            } else {
                              reduced.remove(slot);
                            }
                          }),
                  ),
                ],
              ),
          ]),
          _section('profile', de ? 'Körperdaten' : 'Body details',
              invalid ? (de ? 'Schätzung prüfen' : 'Check estimate') : weight, [
            _row(
              de ? 'Profilgewicht' : 'Profile weight',
              weight,
              onTap: app == null || units == null
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const EditProfile(),
                      ),
                    ),
            ),
            TextField(
              controller: estimate,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                label: Text(de ? 'Körperfett (%)' : 'Body fat (%)'),
                helperMaxLines: 5,
                errorMaxLines: 4,
                helperText: de
                    ? 'Eigene Schätzung, optional. Nur für diesen Plan.'
                    : 'Optional personal estimate for this plan only.',
                errorText: invalid
                    ? (de
                          ? 'Wert zwischen 0 und 100 eingeben.'
                          : 'Enter a value between 0 and 100.')
                    : null,
              ),
            ),
          ]),
          ]),
          _personal(labels),
          if (store.previous case final previous?)
            _group(de ? 'Letzte Änderung' : 'Last change', [
              _row(
                de ? 'Änderung zurücknehmen' : 'Undo change',
                de ? 'Vorherigen Plan prüfen' : 'Review previous plan',
                onTap: () => _preview(previous, undo: true),
              ),
            ]),
          if (empty)
            Text(
              de
                  ? 'Es bleibt keine Übung übrig. Prüfe Geräte, Körperbereiche und Ausschlüsse.'
                  : 'No exercises remain. Review equipment, areas and exclusions.',
            ),
        ],
      ),
    ], accent: C.domMove, allowTitleWrap: true,
      bottomBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.all(S.x4),
        child: BigButton(
          de ? 'Vorschau' : 'Preview',
          key: const ValueKey('cycle-suggest'),
          monochrome: true,
          onTap: invalid || missingRule || empty
              ? null
              : () => _preview(next, reasons: reasons),
        ),
      ),
    );
  }
}

class _Preview extends StatefulWidget {
  const _Preview(this.store, this.next, this.page, this.undo, this.reasons);
  final Map<String, String> reasons;
  final GymProgramStore store;
  final GymProgram next;
  final GrowthCyclePage page;
  final bool undo;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  bool busy = false, failed = false;

  Future<void> _save() async {
    if (busy) return;
    setState(() {
      busy = true;
      failed = false;
    });
    final ok = widget.undo
        ? await widget.store.undo()
        : await widget.store.apply(widget.next);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        failed = true;
        busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final de = Localizations.localeOf(context).languageCode == 'de';
    final old = widget.store.current, next = widget.next, page = widget.page;
    final labels = GymPreferenceLabels(de, AppLocalizations.of(context));
    String describe(GymProgram plan) {
      final first = plan
          .template(true)
          .contains(nextGymPlan(page.history, program: plan).firstOrNull);
      return '${goalLabel(plan.goal, de)} · ${splitLabel(plan.split, de)}\n'
          '${de ? 'Als Nächstes' : 'Next'} · ${first ? 'A' : 'B'}';
    }

    String line(GymProgram plan, String slot) {
      final key = plan.lift(slot);
      final name = exerciseByKey(key)!.labelFor(de ? 'de' : 'en');
      final group = plan.slots(true).contains(slot) ? 'A' : 'B';
      final reason = labels.reason(plan, slot);
      if (!plan.preferences.allows(key)) {
        return '$group · $name · ${de ? 'Entfällt' : 'Omitted'}\n$reason';
      }
      final count = plan.target(key, page.focus, page.days);
      final base = plan.regularTarget(key, page.focus, page.days);
      final regular = count == base
          ? ''
          : (de ? ' (regulär $base)' : ' (regular $base)');
      return '$group · $name · ${de ? 'Sätze' : 'Sets'} $count$regular'
          '${reason == null ? '' : '\n${labels.name(plan.requested(slot))} · $reason'}';
    }

    String estimate(double? value) {
      final label = de ? 'Körperfett geschätzt' : 'Estimated body fat';
      final percent = value?.toString().replaceAll('.', de ? ',' : '.');
      return '$label · ${percent == null ? '—' : '$percent %'}';
    }

    String sequence(GymProgram plan) => [
      for (final first in [true, false])
        if (plan.template(first).isNotEmpty)
          "${first ? 'A' : 'B'} · ${plan.template(first).map(labels.name).join(' → ')}"
        else
          "${first ? 'A' : 'B'} · ${de ? 'Entfällt. Die andere Einheit wiederholt sich.' : 'Omitted. The other session repeats.'}",
    ].join('\n');
    final preferenceChanges = labels.changes(old.preferences, next.preferences);
    final sameSession =
        sequence(old) == sequence(next) &&
        [...gymA, ...gymB].every(
          (slot) =>
              old.target(old.lift(slot), page.focus, page.days) ==
              next.target(next.lift(slot), page.focus, page.days),
        );
    final differences = <(String, String)>[
      ...preferenceChanges,
      if (sequence(old) != sequence(next)) (sequence(old), sequence(next)),
      if (old.cycleStart != next.cycleStart)
        (
          _schedule(context, old.cycleStart, de),
          _schedule(context, next.cycleStart, de),
        ),
      if (describe(old) != describe(next)) (describe(old), describe(next)),
      if (old.bodyFatEstimate != next.bodyFatEstimate)
        (estimate(old.bodyFatEstimate), estimate(next.bodyFatEstimate)),
      for (final slot in [...gymA, ...gymB])
        if (line(old, slot) != line(next, slot))
          (line(old, slot), line(next, slot)),
    ];
    return PopScope(
      canPop: !busy,
      child: appleSubPage(context, de ? 'Vorschau' : 'Preview', [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              de
                  ? 'Ab der nächsten geplanten Einheit. Wochenlimit und Tagesform können die Sätze noch reduzieren. Laufende und abgeschlossene Einheiten bleiben unverändert.'
                  : 'Starting with the next planned session. Weekly limits and daily adjustments can still reduce sets. Active and past sessions stay unchanged.',
              style: F.body.copyWith(color: p.ink2),
            ),
            const SizedBox(height: S.x4),
            if (differences.isEmpty)
              Text(de ? 'Keine Änderungen' : 'No changes'),
            if (preferenceChanges.isNotEmpty && sameSession)
              Padding(
                padding: const EdgeInsets.only(bottom: S.x3),
                child: Text(
                  de
                      ? 'Bei dieser Auswahl bleiben Übungen, Reihenfolge und aktuelle Satzziele gleich.'
                      : 'With these choices, exercises, order and current set targets stay the same.',
                ),
              ),
            for (final (before, after) in differences) ...[
              Surface(
                elevation: 0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      de ? 'Bisher' : 'Current',
                      style: F.cap.copyWith(color: p.ink2),
                    ),
                    Text(before, style: F.body.copyWith(color: p.ink)),
                    Divider(color: p.line, height: S.x4),
                    Text(
                      de ? 'Danach' : 'Proposed',
                      style: F.cap.copyWith(color: p.ink2),
                    ),
                    Text(after, style: F.head.copyWith(color: p.ink)),
                  ],
                ),
              ),
              const SizedBox(height: S.x3),
            ],
            if (failed)
              Semantics(
                liveRegion: true,
                child: Text(
                  de
                      ? 'Speichern fehlgeschlagen. Prüfe den Plan erneut.'
                      : 'Could not save. Review the plan again.',
                ),
              ),
            if (differences.isNotEmpty)
              BigButton(
                widget.undo
                    ? (de ? 'Rücknahme bestätigen' : 'Confirm undo')
                    : (de ? 'Änderungen übernehmen' : 'Apply changes'),
                key: const ValueKey('cycle-confirm'),
                monochrome: true,
                busy: busy,
                onTap: busy ? null : _save,
              ),
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context, false),
              child: Text(de ? 'Plan beibehalten' : 'Keep current plan'),
            ),
          ],
        ),
      ], accent: C.domMove, allowTitleWrap: true),
    );
  }
}
