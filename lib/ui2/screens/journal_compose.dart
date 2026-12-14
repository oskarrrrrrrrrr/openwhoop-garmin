// Journal — the one place a day's self-report is written.
//
// Mood, water, caffeine and alcohol are NOT new concepts here: they are
// existing `journal_metric` fields (`lib/data/journal_fields.dart`), and this
// screen is their editor. A parallel "wellness log" model would have split the
// correlation engine's inputs in half for no gain.
//
// Ratings are 1–5 and doses are stepped, both straight off the field spec —
// the ceiling exists so one mis-tap cannot enter forty coffees and dominate
// every correlation that field appears in for months.

import '../../l10n/display_text.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoTextField;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../ai/briefing.dart' show BriefingStore;
import '../../ai/journal_ai.dart';
import '../../coach/coach_config.dart';
import '../../data/weight_history.dart';
export '../../data/weight_history.dart' show weightByDay, kWeightTrendDays;
import '../../data/day_label.dart';
import '../../data/journal_fields.dart';
import '../../data/local_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/date_text.dart';
import '../../state/app_state.dart';
import '../../state/units_controller.dart';
import '../ui2.dart';
import 'coach.dart' show coachReady;
import 'home_screen.dart' show go, unitsOf;
import 'custom_journal_field_sheet.dart';
import 'metric_detail.dart' show detailScaffold, detailLinkRow;
import 'wellness_screen.dart' show JournalFindings;

class JournalCompose extends StatefulWidget {
  const JournalCompose({
    super.key,
    this.date,
    this.initialField,
    this.behavioursOnly = false,
  });

  /// Quick entry from Habits. Only patch tags, leaving the full journal open
  /// for later, including its reminder and any concurrent edits.
  final bool behavioursOnly;

  /// The day being written. Defaults to today's LOCAL label — never a UTC one.
  final String? date;

  /// Bring this field into view when opening from a selected night factor.
  final String? initialField;

  @override
  State<JournalCompose> createState() => _JournalComposeState();
}

class _JournalComposeState extends State<JournalCompose> {
  late final String _date = widget.date ?? todayLabel();
  final _note = TextEditingController();

  final _fieldAnchor = GlobalKey();
  late String? _visibleField = widget.initialField;
  bool _tagsExpanded = false;
  String _loadedNote = '';

  void _revealField() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _fieldAnchor.currentContext;
      if (row != null) Scrollable.ensureVisible(row, alignment: 0.1);
    });
  }

  List<JournalFieldSpec> _specs = const [];
  Map<String, JournalMetricValue> _values = {};
  Set<String> _tags = {};
  // What [_load] read, so [_save] writes only what the user changed here.
  Map<String, JournalMetricValue> _loadedValues = const {};
  Set<String> _loadedTags = const {};
  bool _loading = true;
  bool _loadFailed = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final repo = context.read<AppState>().repo;
    if (repo == null) {
      setState(() => (_loading = false, _loadFailed = widget.behavioursOnly));
      return;
    }
    final List<JournalFieldSpec> specs;
    final Map<String, JournalMetricValue> values;
    final Map<String, dynamic>? today;
    try {
      specs = widget.behavioursOnly ? const [] : await repo.getJournalFields();
      values = widget.behavioursOnly ? const {} : await repo.getJournalMetrics(_date);
      today = await repo.getJournalEntry(_date);
    } catch (_) {
      // A locked or swapped-out database used to leave the form on its
      // spinner for good. Say so and offer a retry instead.
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _specs = specs;
      _values = {...values};
      _loadedValues = {...values};
      _tags = {...?(today?['tags'] as List?)?.map((t) => t.toString())};
      _loadedTags = {..._tags};
      _loadedNote = (today?['note'] as String?) ?? '';
      _note.text = _loadedNote;
      _loading = false;
      _loadFailed = false;
    });
    if (_visibleField != null) _revealField();
  }

  void _set(String key, double? v) {
    setState(() {
      if (v == null) {
        _values.remove(key);
      } else {
        _values[key] = JournalMetricValue(
          v,
          atMinuteOfDay: v > 0 ? _values[key]?.atMinuteOfDay : null,
        );
      }
    });
  }

  bool _addingField = false;

  /// #273 — define + persist a user-invented field, then pick it up.
  Future<void> _addField() async {
    if (_addingField) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final spec = await showCustomJournalFieldSheet(
      context,
      existingKeys: _specs.map((f) => f.key).toSet(),
    );
    if (spec == null || !mounted) return;
    final repo = context.read<AppState>().repo;
    // No repo means the sheet should never have been reachable; say so rather
    // than eating the tap.
    if (repo == null) {
      final l = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(l?.journalComposeNotReady ??
                'Not ready yet — open the app first.')),
      );
      return;
    }
    setState(() => _addingField = true);
    try {
      try {
        await repo.postCustomJournalField(spec);
      } catch (_) {
        if (!mounted) return;
        // A failed persist must not read as success — the field would vanish
        // from the list while the user believes it saved.
        final l = AppLocalizations.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(l?.journalComposeSaveFailed ??
                  'Could not save it — check storage and retry.')),
        );
        return;
      }
      if (!mounted) return;
      // Refresh the field list only. A full _load() replaced the unsaved
      // ratings, tags and note with what was on disk.
      List<JournalFieldSpec> specs;
      try {
        specs = await repo.getJournalFields();
      } catch (_) {
        specs = [..._specs, spec];
      }
      if (!mounted) return;
      setState(() {
        _specs = specs;
        _visibleField = spec.key;
        _tagsExpanded = false;
      });
      _revealField();
    } finally {
      // Every exit, or one failed save disables the button for the session.
      if (mounted) setState(() => _addingField = false);
    }
  }

  /// MT-06 — when the LAST one landed.
  ///
  /// `at_min` has been in the schema, the CSV and the round trip for ages with
  /// nothing anywhere in the UI that could set it, so it was null for every
  /// user and the analysis that wants it had nothing to read. The control only
  /// appears once a dose is logged: a time with no dose is not a fact about
  /// anything.
  Future<void> _setTime(String key) async {
    final cur = _values[key];
    if (cur == null) return;
    final l = AppLocalizations.of(context);
    final at = await pickTime(
      context: context,
      initialTime: cur.atMinuteOfDay == null
          ? TimeOfDay.now()
          : TimeOfDay(
              hour: cur.atMinuteOfDay! ~/ 60,
              minute: cur.atMinuteOfDay! % 60,
            ),
      helpText: l?.journalComposeWhenWasLastOne ?? 'When was the last one?',
    );
    if (at == null || !mounted) return;
    setState(() {
      _values[key] = JournalMetricValue(
        cur.value,
        atMinuteOfDay: at.hour * 60 + at.minute,
      );
    });
  }

  /// Opens the AI chat and, on accept, merges its proposal into whatever the
  /// day already holds — the merge is [mergeJournalEntry], never a plain
  /// overwrite of `_tags`/`_note`.
  Future<void> _openAiChat() async {
    final cfg = context.read<CoachConfig>();
    final result = await showHealthSheet<({List<String> tags, String note})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _JournalAiSheet(config: cfg),
    );
    if (result == null || !mounted) return;
    final merged = mergeJournalEntry(
      existingTags: _tags.toList(),
      existingNote: _note.text,
      newTags: result.tags,
      newNote: result.note,
    );
    setState(() {
      _tags = merged.tags.toSet();
      _note.text = merged.note;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final behavioursOnly = widget.behavioursOnly;
    final app = context.read<AppState>();
    final repo = app.repo;
    if (repo == null) return;
    setState(() => _saving = true);
    try {
      await _write(repo);
    } catch (_) {
      // Any throw here used to escape unhandled and leave Save spinning with
      // no message. The form keeps the user's edits so a retry writes them;
      // the retry re-reads the day, so metrics a failed run already wrote are
      // not doubled.
      if (!mounted) return;
      setState(() => _saving = false);
      final l = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(l?.journalComposeEntrySaveFailed ??
                'Not saved — your entry is still here. Try again.')),
      );
      return;
    }
    // Today's "How was today?" is already armed; a rated day moves it to
    // tomorrow, and only a re-arm does that. Before the mounted check: leaving
    // the screen mid-save must not leave the stale nudge armed.
    if (!behavioursOnly) unawaited(app.refreshAiReminders());
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _write(LocalRepository repo) async {
    final behavioursOnly = widget.behavioursOnly;
    // A blank journal row would count as untagged. Never create it just
    // because someone opened the catalogue or entered a numeric value.
    final add = _tags.difference(_loadedTags);
    final remove = _loadedTags.difference(_tags);
    final note = behavioursOnly || _note.text.trim() == _loadedNote.trim()
        ? null : _note.text.trim();
    if (!behavioursOnly) {
      // Both writes REPLACE the day, and the strap's double-tap (a glass of
      // water, a moment tag) writes the same day while this screen is open.
      // Re-read and lay only this screen's own edits over it, or Save puts the
      // snapshot from when the screen opened back and the tap is lost.
      await repo.editJournalMetrics(_date, (metrics) {
        for (final k in {..._loadedValues.keys, ..._values.keys}) {
          final v = _values[k];
          if (v == _loadedValues[k]) continue;
          if (v == null) {
            metrics.remove(k);
          } else {
            metrics[k] = v;
          }
        }
      });
    }
    if (add.isNotEmpty || remove.isNotEmpty || note != null) {
      await repo.patchJournalEntry(_date, add: add, remove: remove, note: note);
    }
    if (!behavioursOnly) BriefingStore.markJournalDone(_date);
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    return Scaffold(
      backgroundColor: p.bg,
      body: StudioFade.safe(
        child: Column(
          children: [
            NavBar(
              widget.behavioursOnly
                  ? (l?.localeName.startsWith('de') == true ? 'Verhalten' : 'Behaviours')
                  : l?.journalComposeTitle ?? 'Journal',
              sub: displayDay(_date, l),
              allowTitleWrap: true,
              onBack: () => Navigator.of(c).pop(),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator.adaptive())
                  : _loadFailed
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(S.x6),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              l?.journalComposeLoadFailed ??
                                  "Could not open this day's journal.",
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: S.x4),
                            BigButton(
                              l?.journalComposeTryAgain ?? 'Try again',
                              icon: LucideIcons.refreshCw,
                              color: C.domMind,
                              onTap: () {
                                setState(() {
                                  _loading = true;
                                  _loadFailed = false;
                                });
                                _load();
                              },
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView(
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x8),
                      children: [
                        if (!widget.behavioursOnly) ...[
                          MoodPicker(
                            value: _values['mood']?.value.round(),
                            onChanged: (v) => _set('mood', v?.toDouble()),
                          ),
                          const SizedBox(height: S.x3),
                          Surface(
                            pad: const EdgeInsets.symmetric(horizontal: S.x4),
                            child: Column(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: S.x2),
                                  child: OutlinedButton.icon(
                                    onPressed: _addingField ? null : _addField,
                                    icon: const Icon(LucideIcons.plus, size: 18),
                                    label: Text(l?.journalComposeTrackSomethingElse ?? 'Add field'),
                                  ),
                                ),
                                for (final s in _specs.where(
                                  (s) => s.key != 'mood',
                                ))
                                  // MT-03 — weight is TYPED, not stepped. On a
                                  // 0.1 kg step a stepper is 700 taps from
                                  // blank, and the field it writes is the one
                                  // surface in this app that must never nag: a
                                  // control nobody can reach is a field nobody
                                  // fills, which is its own kind of dishonest.
                                  if (s.key == 'weight_kg')
                                    _WeightRow(
                                      kg: _values[s.key]?.value,
                                      onChanged: (v) => _set(s.key, v),
                                    )
                                  else
                                    FieldStepper(
                                      key: s.key == _visibleField ? _fieldAnchor : ValueKey(s.key),
                                      spec: s,
                                      value: _values[s.key]?.value,
                                      atMin: _values[s.key]?.atMinuteOfDay,
                                      onChanged: (v) => _set(s.key, v),
                                      onTime: s.hasTime
                                          ? () => _setTime(s.key)
                                          : null,
                                    ),
                              ],
                            ),
                          ),
                          const SizedBox(height: S.x3),
                          Semantics(
                            expanded: _tagsExpanded,
                            child: OutlinedButton.icon(
                              onPressed: () => setState(() => _tagsExpanded = !_tagsExpanded),
                              icon: HealthIcon(_tagsExpanded ? LucideIcons.chevronUp : LucideIcons.chevronDown),
                              label: Text([
                                l?.dayTimelineWhatHappenedSection ?? 'What happened',
                                if (_tags.isNotEmpty) '(${_tags.length})',
                              ].join(' ')),
                            ),
                          ),
                        ],
                        if (widget.behavioursOnly || _tagsExpanded)
                          _BehaviourCatalogue(
                            tags: {...kJournalPresetTags, ..._loadedTags, ..._tags},
                            selected: _tags,
                            onToggle: _saving ? null : (tag) => setState(() =>
                                _tags.contains(tag) ? _tags.remove(tag) : _tags.add(tag)),
                          ),
                        if (!widget.behavioursOnly) ...[
                          const SizedBox(height: S.x5),
                          if (coachReady(c))
                            Padding(
                              padding: const EdgeInsets.only(bottom: S.x2),
                              child: Pressable(
                                onTap: () => unawaited(_openAiChat()),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    HealthIcon(LucideIcons.sparkles,
                                        size: 16, color: p.on(C.domMind)),
                                    const SizedBox(width: S.x1),
                                    Flexible(child: Text(
                                      l?.journalComposeTalkItThroughWithAi ??
                                          'Talk it through with AI',
                                      style: F.over
                                          .copyWith(color: p.on(C.domMind)),
                                    )),
                                  ],
                                ),
                              ),
                            ),
                          OsTextField(
                            controller: _note,
                            label: l?.journalComposeAnythingElseLabel ?? 'Anything else',
                            hint: l?.journalComposeAnythingElseHint ??
                                'A line about the day.',
                            lines: 4,
                          ),
                        ],
                        const SizedBox(height: S.x6),
                        BigButton(
                          _saving
                              ? (l?.journalComposeSavingLabel ?? 'Saving')
                              : (l?.actionSave ?? 'Save'),
                          icon: LucideIcons.check,
                          color: C.domMind,
                          onTap: _saving ? null : _save,
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BehaviourCatalogue extends StatefulWidget {
  const _BehaviourCatalogue({
    required this.tags,
    required this.selected,
    required this.onToggle,
  });

  final Set<String> tags, selected;
  final ValueChanged<String>? onToggle;

  @override
  State<_BehaviourCatalogue> createState() => _BehaviourCatalogueState();
}

class _BehaviourCatalogueState extends State<_BehaviourCatalogue>
    with AutomaticKeepAliveClientMixin {
  final _search = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final de = Localizations.localeOf(context).languageCode == 'de';
    final p = P.of(context);
    final count = widget.selected.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: S.x3),
        Text(
          de ? 'Freiwillig · $count ausgewählt' : 'Optional · $count selected',
          style: F.head.copyWith(color: p.ink),
        ),
        const SizedBox(height: S.x2),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _search,
          builder: (context, value, _) {
            final query = value.text.trim().toLowerCase();
            final groups = <String, List<String>>{};
            // Group the actual preset keys and keep unknown, previously
            // saved tags selectable. Search never changes the draft.
            for (final tag in widget.tags) {
              final group = switch (tag) {
                'caffeine' || 'alcohol' || 'late meal' =>
                  de ? 'Essen und Trinken' : 'Food and drink',
                'workout' || 'rest day' || 'sauna' || 'cold plunge' =>
                  de ? 'Training und Erholung' : 'Training and recovery',
                'poor sleep' ||
                'screens late' ||
                'stress' ||
                'sick' ||
                'meds' ||
                'vaccination' =>
                  de ? 'Schlaf und Gesundheit' : 'Sleep and health',
                'travel' || 'social' => de ? 'Alltag' : 'Daily life',
                _ => de ? 'Weitere Einträge' : 'Other entries',
              };
              final label = journalTagText(context, tag);
              if ('$label $tag $group'.toLowerCase().contains(query)) {
                (groups[group] ??= []).add(tag);
              }
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OsTextField(
                  controller: _search,
                  label: de ? 'Verhalten suchen' : 'Search behaviours',
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => FocusScope.of(context).unfocus(),
                ),
                if (value.text.isNotEmpty)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: _search.clear,
                      child: Text(de ? 'Suche löschen' : 'Clear search'),
                    ),
                  ),
                if (groups.isEmpty)
                  Text(de ? 'Keine Treffer' : 'No matches',
                      style: F.body.copyWith(color: p.ink2)),
                for (final group in groups.entries) ...[
                  const SizedBox(height: S.x3),
                  Semantics(
                    header: true,
                    child: Text(group.key, style: F.cap.copyWith(color: p.ink2)),
                  ),
                  Wrap(
                    spacing: S.x2,
                    runSpacing: S.x1,
                    children: [
                      for (final tag in group.value)
                        JournalTagChoice(
                          tag: tag,
                          selected: widget.selected.contains(tag),
                          onTap: widget.onToggle == null ? null : () => widget.onToggle!(tag),
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: S.x4),
        detailLinkRow(
          context,
          LucideIcons.scatterChart,
          de ? 'Verhalten und Erholung' : 'Behaviours and recovery',
          de ? 'Gespeicherte Einträge der letzten 90 Tage' : 'Saved entries from the last 90 days',
          () => go(context, const JournalFindings()),
        ),
      ],
    );
  }
}

/// The same selectable, localized journal tag in both entry points.
class JournalTagChoice extends StatelessWidget {
  const JournalTagChoice({
    super.key,
    required this.tag,
    required this.selected,
    required this.onTap,
  });

  final String tag;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final ink = selected ? p.inkOnFill : p.on(C.domMind);
    return Semantics(
      selected: selected,
      child: Pressable(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x1),
          decoration: BoxDecoration(
            color: selected ? p.fill(C.domMind) : p.card,
            borderRadius: R.rPill,
            border: Border.all(color: p.on(C.domMind)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              HealthIcon(
                selected ? LucideIcons.check : LucideIcons.plus,
                size: 16,
                color: ink,
              ),
              const SizedBox(width: S.x1),
              Flexible(
                child: Text(
                  journalTagText(context, tag),
                  style: F.cap.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The 1–5 self-report. Five faces, not ten: a ten-point self-report is not
/// ten distinguishable states, and the extra resolution is noise a rank
/// correlation then has to see through.
class MoodPicker extends StatelessWidget {
  const MoodPicker({super.key, this.value, required this.onChanged});

  final int? value;

  /// Null means "clear it". A mis-tap used to be permanent: every face wrote a
  /// mood and none of them could write absence back, so the only way out of a
  /// mood you never meant to log was to pick a different wrong one. Tapping
  /// the selected face again takes it back to not-answered — the same rule the
  /// [FieldStepper] uses when it steps down off zero.
  final ValueChanged<int?> onChanged;

  static const _faces = [
    LucideIcons.frown,
    LucideIcons.annoyed,
    LucideIcons.meh,
    LucideIcons.smile,
    LucideIcons.laugh,
  ];

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l?.journalComposeHowAreYouFeeling ?? 'How are you feeling?',
            style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: S.x4),
          Row(
            children: [
              for (var i = 0; i < 5; i++) ...[
                Expanded(
                  child: Pressable(
                    semanticLabel: value == i + 1
                        ? (l?.journalComposeMoodOfFiveSelected(i + 1) ??
                            'Mood ${i + 1} of 5, selected. Activate to clear.')
                        : (l?.journalComposeMoodOfFiveLabel(i + 1) ??
                            'Mood ${i + 1} of 5'),
                    onTap: () => onChanged(value == i + 1 ? null : i + 1),
                    child: AnimatedContainer(
                      duration: motion(c, Motion.base),
                      constraints: const BoxConstraints(minHeight: S.tap),
                      padding: const EdgeInsets.symmetric(vertical: S.x1),
                      // A Container with a child and no alignment sizes itself
                      // to that child, and the constraints coming down here are
                      // LOOSE — so these rendered as narrow pills with even
                      // gaps, the icon's width instead of the fifth of the row
                      // the Expanded above had already paid for. A non-null
                      // alignment makes a Container take the largest size its
                      // constraints allow, which is the fix and also what
                      // centres the face.
                      alignment: Alignment.center,
                      decoration: selectionDecoration(p, value == i + 1, radius: R.rMd),
                      child: ExcludeSemantics(child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          HealthIcon(_faces[i], size: 22,
                              color: value == i + 1 ? p.on(C.blue) : p.ink2),
                          Text(MaterialLocalizations.of(c).formatDecimal(i + 1),
                              style: F.cap.copyWith(
                                color: p.ink,
                                fontWeight: FontWeight.w600,
                              )),
                        ],
                      )),
                    ),
                  ),
                ),
                if (i < 4) const SizedBox(width: S.x2),
              ],
            ],
          ),
          const SizedBox(height: S.x1),
          if (value == null)
            Text(l?.journalComposeNotAnsweredYet ?? 'Not answered yet',
                style: F.cap.copyWith(color: p.ink3))
          else
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: S.x2,
              children: [
                Text(l?.journalComposeMoodOfFiveLabel(value!) ?? 'Mood $value of 5',
                    style: F.cap.copyWith(color: p.ink2)),
                TextButton(
                  onPressed: () => onChanged(null),
                  child: Text(l?.journalComposeClear ?? 'Clear'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// A habit needs an explicit zero for a comparison. Leaving it unanswered
/// (or tapping the selected answer again) removes the entry.
class JournalHabitAnswer extends StatelessWidget {
  const JournalHabitAnswer({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final double? value;
  final ValueChanged<double?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    return Wrap(
      spacing: S.x2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (answer, text) in [
          (1.0, de ? 'Ja' : 'Yes'),
          (0.0, de ? 'Nein' : 'No'),
        ])
          ChoiceChip(
            selected: value == answer,
            label: Text(text, semanticsLabel: '$label, $text'),
            onSelected: onChanged == null
                ? null
                : (select) => onChanged!(select ? answer : null),
          ),
        if (value == null)
          Text(AppLocalizations.of(context)?.journalComposeNotLogged ?? 'Not logged',
              style: F.cap.copyWith(color: P.of(context).ink2)),
      ],
    );
  }
}

/// One journal field as a stepper. Handles ratings and doses from the same
/// spec — the difference is only the step size and the ceiling.
class FieldStepper extends StatelessWidget {
  const FieldStepper({
    super.key,
    required this.spec,
    required this.value,
    required this.onChanged,
    this.atMin,
    this.onTime,
  });

  final JournalFieldSpec spec;

  /// Null means the field was left blank, which is NOT zero: "no caffeine
  /// today" is a logged zero, "did not say" is an absence.
  final double? value;
  final ValueChanged<double?> onChanged;

  /// The LAST occurrence, in local minutes past midnight. Null = not said.
  final int? atMin;

  /// Non-null on a field whose spec says timing matters. The row only offers
  /// it once a dose exists — an hour on its own is not a measurement.
  final VoidCallback? onTime;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final v = value;
    final label = spec.custom ? spec.label : uiText(c, spec.label);
    if (spec.custom && spec.isRating && spec.max == 1) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: S.x2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: F.body.copyWith(color: p.ink)),
            JournalHabitAnswer(label: label, value: v, onChanged: onChanged),
          ],
        ),
      );
    }
    String amount(double value) {
      if (!spec.custom && spec.key == 'alcohol_units') {
        return l?.journalAlcoholUnits(value) ??
            '${spec.format(value)} ${value == 1 ? 'unit' : 'units'}';
      }
      return spec.formatWithUnit(value);
    }

    final step = amount(spec.step);
    final more = ((v ?? 0) + spec.step).clamp(0, spec.max).toDouble();
    // A logged zero can be cleared back to "not logged".
    final less = v == null || v == 0 || (spec.isRating && v <= 1)
        ? null
        : (v - spec.step).clamp(0, double.infinity).toDouble();
    final decrease = l?.journalComposeDecrease ?? 'Decrease';
    final increase = l?.journalComposeIncrease ?? 'Increase';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: F.body.copyWith(color: p.ink)),
          Text(
            v == null ? l?.journalComposeNotLogged ?? 'Not logged' : amount(v),
            style: F.cap.copyWith(color: p.ink2),
          ),
          const SizedBox(height: S.x1),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: S.x2,
              children: [
                Text(
                  spec.isRating ? '1–${spec.format(spec.max)}' : '±$step',
                  style: F.cap.copyWith(color: p.ink2),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _Step(
                      icon: LucideIcons.minus,
                      label: v == null
                          ? '$label, $decrease'
                          : less == null
                          ? '$label, ${l?.journalComposeClear ?? 'Clear'}'
                          : '$label, $decrease, ${amount(less)}',
                      onTap: v == null ? null : () => onChanged(less),
                    ),
                    const SizedBox(width: S.x2),
                    _Step(
                      icon: LucideIcons.plus,
                      label: '$label, $increase, ${amount(more)}',
                      onTap: v == null || v < spec.max
                          ? () => onChanged(more)
                          : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (v != null && v > 0 && onTime != null)
            Pressable(
              semanticLabel:
                  l?.journalComposeWhenWasLastField(label) ??
                  'When was the last ${spec.label}',
              onTap: onTime,
              child: Text(
                atMin == null
                    ? (l?.journalComposeAddTimeOfLastOne ??
                          'Add the time of the last one')
                    : (l?.journalComposeLastAt(formatMinuteOfDay(atMin!)) ??
                          'Last at ${formatMinuteOfDay(atMin!)}'),
                style: F.over.copyWith(color: p.on(C.blue)),
              ),
            ),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return IconButton(
      onPressed: onTap,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(S.tap),
        backgroundColor: p.card2,
        disabledBackgroundColor: Colors.transparent,
        foregroundColor: p.ink,
        disabledForegroundColor: p.ink3,
        shape: RoundedRectangleBorder(borderRadius: R.rSm),
        side: onTap == null ? BorderSide(color: p.line) : BorderSide.none,
      ),
      icon: Semantics(label: label, child: HealthIcon(
        onTap == null ? LucideIcons.lockKeyhole : icon, size: 20,
      )),
    );
  }
}

/// The app's one text input. Lives here rather than in `grammar.dart` because
/// exactly two screens type into anything — a journal note and a medication
/// name.
class OsTextField extends StatelessWidget {
  const OsTextField({
    super.key,
    required this.controller,
    required this.label,
    this.hint = '',
    this.lines = 1,
    this.keyboard,
    this.inlineLabelWidth,
    this.focusNode,
    this.autofocus = false,
    this.textInputAction,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final String hint;
  final int lines;
  final TextInputType? keyboard;
  final double? inlineLabelWidth;
  final FocusNode? focusNode;
  final bool autofocus;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    if (Theme.of(c).platform == TargetPlatform.iOS) {
      final caption = ExcludeSemantics(child: Text(label, style: F.cap.copyWith(color: p.ink2)));
      final field = MergeSemantics(child: Semantics(label: label, child: CupertinoTextField(
          controller: controller, focusNode: focusNode, autofocus: autofocus,
          textInputAction: textInputAction, onSubmitted: onSubmitted,
          minLines: 1, maxLines: lines, keyboardType: keyboard,
          placeholder: hint.isEmpty ? null : hint, style: F.body.copyWith(color: p.ink),
          placeholderStyle: F.body.copyWith(color: p.ink3), cursorColor: p.on(C.blue),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(color: p.card2, borderRadius: R.rMd),
          onTapOutside: (_) => FocusScope.of(c).unfocus(),
        )));
      final content = inlineLabelWidth != null
          ? Row(children: [
              SizedBox(width: inlineLabelWidth, child: caption),
              const SizedBox(width: S.x2),
              Expanded(child: field),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              caption,
              const SizedBox(height: S.x2),
              field,
            ]);
      return TextFieldTapRegion(child: content);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label.toUpperCase(), style: F.over.copyWith(color: p.ink3)),
        const SizedBox(height: S.x2),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
          decoration: BoxDecoration(
            color: p.card,
            borderRadius: R.rMd,
            border: Border.all(color: p.line),
          ),
          // The label is drawn as a sibling `Text`, which a screen reader reads
          // on the way past and then forgets. Focused, the field itself
          // announced only its HINT — and the hint disappears the moment the
          // user types, leaving "text field" with no way to ask what it is for.
          child: Semantics(
            label: label,
            textField: true,
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              autofocus: autofocus,
              textInputAction: textInputAction,
              onSubmitted: onSubmitted,
              maxLines: lines,
              minLines: 1,
              keyboardType: keyboard,
              // iOS number pads have no return key: tapping anywhere else is
              // the only way to put the keyboard away.
              onTapOutside: (_) => FocusScope.of(c).unfocus(),
              style: F.body.copyWith(color: p.ink),
              cursorColor: p.on(C.domMind),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: hint,
                hintStyle: F.body.copyWith(color: p.ink3),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ══════════════════════════ MT-03 · WEIGHT ══════════════════════════
//
// The most eating-disorder-adjacent surface in the app, and it is built to
// EMIT NOTHING. Read the ceiling before adding anything here:
//
//   · ENTERED, never measured, and labelled that way everywhere it appears.
//   · The seven-day EWMA trend is what gets drawn — never the raw readings.
//     Day-to-day scale noise is water and glycogen at ±1-2 kg, and a raw line
//     makes that read as change that happened to a body.
//   · Gaps stay gaps. Nothing is interpolated across a fortnight nobody
//     weighed.
//   · NO goal weight. NO daily prompt. NO red/green. NO arrow, no delta, no
//     "you gained" anything, no notification, ever. No body fat, no lean mass,
//     no metabolic age.
//   · It lives here, where it is entered, and nowhere else. It is on no
//     dashboard and in no summary, because a number that greets you is a
//     number that asks you for something.
//
// BMR still reads the onboarding scalar. Changing the BMR input recomputes
// every historical calorie number in the app, so it lands on its own commit
// where a regression is attributable.

/// One journal row, typed rather than stepped, plus the way into the trend.
class _WeightRow extends StatelessWidget {
  const _WeightRow({required this.kg, required this.onChanged});

  /// Today's entry in kilograms, or null when nothing was entered. Null is not
  /// zero and it is not a missed target — it is a day she did not weigh.
  final double? kg;
  final ValueChanged<double?> onChanged;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final u = unitsOf(c);
    final v = kg;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l?.journalComposeWeightLabel ?? 'Weight',
                        style: F.body.copyWith(color: p.ink)),
                    Text(
                      v == null
                          ? (l?.journalComposeNotEntered ?? 'Not entered')
                          : (l?.journalComposeEnteredNotMeasured(
                                  u == null ? '${v.toStringAsFixed(1)} kg' : u.weight(v)) ??
                              '${u == null ? '${v.toStringAsFixed(1)} kg' : u.weight(v)} · entered, not measured'),
                      style: F.over.copyWith(color: p.ink3),
                    ),
                  ],
                ),
              ),
              Pressable(
                semanticLabel: l?.journalComposeEnterWeight ?? 'Enter weight',
                onTap: () async {
                  final next = await _askWeight(c, u, v);
                  if (next != null) onChanged(next.value);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: S.x3,
                    vertical: S.x2,
                  ),
                  decoration: BoxDecoration(color: p.card2, borderRadius: R.rSm),
                  child: Text(
                    v == null
                        ? (l?.journalComposeEnter ?? 'Enter')
                        : (l?.journalComposeChange ?? 'Change'),
                    style: F.cap.copyWith(color: p.ink2),
                  ),
                ),
              ),
            ],
          ),
          Pressable(
            semanticLabel: l?.journalComposeSeeWeightTrend ?? 'See the weight trend',
            onTap: () => Navigator.of(c).push(
              MaterialPageRoute<void>(builder: (_) => const _WeightTrend()),
            ),
            child: Text(
              l?.journalComposeSeeTheTrend ?? 'See the trend',
              style: F.over.copyWith(color: p.on(C.blue)),
            ),
          ),
        ],
      ),
    );
  }

  /// The typed entry. Returns a box holding the new value (null inside it means
  /// "clear today's entry"), or null when she backed out — the two are
  /// different answers and collapsing them would make clearing impossible.
  static Future<({double? value})?> _askWeight(
    BuildContext c,
    UnitsController? u,
    double? kg,
  ) {
    final imperial = u?.isImperial ?? false;
    final ctrl = TextEditingController(text: u?.weightField(kg) ?? '');
    final l = AppLocalizations.of(c);
    return showHealthDialog<({double? value})>(
      context: c,
      builder: (dc) => healthAlert(
        backgroundColor: P.of(dc).card,
        title: Text(
          l?.journalComposeWeightToday ?? 'Weight today',
          style: F.head.copyWith(color: P.of(dc).ink),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OsTextField(
              controller: ctrl,
              label: u == null
                  ? (l?.journalComposeWeightKgLabel ?? 'Weight (kg)')
                  : uiText(dc, u.weightLabel),
              hint: imperial ? '154' : '70.0',
              keyboard: const TextInputType.numberWithOptions(decimal: true),
            ),
            const SizedBox(height: S.x3),
            Text(
              l?.journalComposeWeightScaleNote ??
                  'What you or your scale read. The band does not measure this.',
              style: F.over.copyWith(color: P.of(dc).ink3, height: 1.4),
            ),
          ],
        ),
        actions: [
          if (kg != null)
            TextButton(
              onPressed: () => Navigator.of(dc).pop((value: null)),
              child: Text(
                l?.journalComposeClear ?? 'Clear',
                style: F.body.copyWith(color: P.of(dc).ink2),
              ),
            ),
          TextButton(
            onPressed: () => Navigator.of(dc).pop(),
            child: Text(
              l?.actionCancel ?? 'Cancel',
              style: F.body.copyWith(color: P.of(dc).ink2),
            ),
          ),
          TextButton(
            onPressed: () {
              // A typo is not a blank. Nothing is saved from an unreadable
              // field, and the form says which one rather than storing a hole.
              if (Typed.of(ctrl.text).bad) {
                sayUnreadable(dc, [
                  u == null
                      ? (l?.journalComposeWeightLabel ?? 'Weight')
                      : uiText(dc, u.weightLabel),
                ]);
                return;
              }
              final kgIn = u == null
                  ? Typed.of(ctrl.text).value
                  : u.weightToKg(ctrl.text);
              Navigator.of(dc).pop((value: kgIn));
            },
            child: Text(
              l?.actionSave ?? 'Save',
              style: F.body.copyWith(color: P.of(dc).on(C.blue)),
            ),
          ),
        ],
      ),
    ).whenComplete(ctrl.dispose);
  }
}

/// The trend, and only the trend.
///
/// One line, no headline number, no delta, no arrow, no target and no colour
/// that means good or bad. If a future change wants to add any of those, the
/// answer is in the ceiling at the top of this section.
class _WeightTrend extends StatefulWidget {
  const _WeightTrend();

  @override
  State<_WeightTrend> createState() => _WeightTrendState();
}

class _WeightTrendState extends State<_WeightTrend> {
  Map<String, double> _byDay = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final days = await readWeightHistory();
      if (!mounted) return;
      setState(() {
        _byDay = days;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    final l = AppLocalizations.of(c);
    final title = l?.journalComposeWeightLabel ?? 'Weight';
    if (_loading) {
      return detailScaffold(c, title, const [
        SizedBox(height: S.x8),
        Center(child: CircularProgressIndicator.adaptive()),
      ]);
    }
    final p = P.of(c);
    final u = unitsOf(c);
    final trend = weightTrendEwma(_byDay);
    if (trend.length < 2) {
      return detailScaffold(c, title, [
        const SizedBox(height: S.x2),
        StatusCard(
          l?.journalComposeNotEnoughEntriesTitle ?? 'Not enough entries for a trend',
          l?.journalComposeNotEnoughEntriesBody ??
              'The line is a seven-day average through what you entered, so it '
                  'needs at least two days. Nothing is filled in between them.',
          icon: LucideIcons.scale,
        ),
      ]);
    }

    // Indexed by CALENDAR DAY, never compacted: a fortnight nobody weighed is a
    // hole in the line, and compacting would draw a straight, confident segment
    // across it.
    final days = trend.keys.toList()..sort();
    final first = DateTime.parse(days.first);
    final span = calendarDaysBetween(first, DateTime.parse(days.last));
    // The controller owns every conversion; this only asks it for the number
    // rather than the sentence, because an axis cannot print "72.4 kg".
    double show(double kg) =>
        u == null ? kg : (double.tryParse(u.weightField(kg)) ?? kg);
    // NOT null-aware: a null here is a day she did not weigh, and dropping it
    // would compact the series and draw a confident straight segment across
    // the gap. The holes are the point.
    final vals = <double?>[
      for (var i = 0; i <= span; i++) _at(trend, first, i, show),
    ];
    final present = <double>[for (final v in vals) ?v];
    final axis = AxisSpec.of(present, format: axisFixed);

    return detailScaffold(c, title, [
      const SizedBox(height: S.x2),
      Surface(
        child: ChartFrame(
          title: l?.journalComposeSevenDayTrend ?? 'Seven-day trend',
          unit: u?.isImperial == true ? 'lb' : 'kg',
          height: 140,
          yAxis: axis,
          xLabels: [days.first, days.last],
          footnote: l?.journalComposeTrendFootnote ??
              'Entered by you or your scale. Days with no entry are left empty.',
          series: vals,
          empty: axis == null ? const NoData() : null,
          child: axis == null
              ? const SizedBox.shrink()
              // No fill: a filled area under an axis that starts at 68 kg is a
              // truncated axis with the truncation hidden.
              : CustomPaint(
                  size: Size.infinite,
                  painter: LineChart(
                    vals,
                    p.on(C.blue),
                    fill: false,
                    t: animate(c, 1),
                    axis: axis,
                  ),
                ),
        ),
      ),
      const SizedBox(height: S.x4),
      Text(
        l?.journalComposeWeightTrendExplainer(trend.length) ??
            'From you or your scale; the band doesn’t measure weight. The line '
            'is a 7-day average, because water and food alone move a scale '
            '1–2 kg. ${trend.length} '
            '${trend.length == 1 ? 'day' : 'days'} entered.',
        style: F.over.copyWith(color: p.ink3, height: 1.5),
      ),
    ]);
  }

  /// The trend value on one calendar day, or null. Nulls are what draw the gaps
  /// — there is no nearest-neighbour lookup here on purpose.
  double? _at(
    Map<String, double> trend,
    DateTime first,
    int offset,
    double Function(double) show,
  ) {
    // Calendar arithmetic, not a 24 h duration: a DST day is 23 or 25 hours
    // long and adding days as hours slides the whole series by one across one.
    final day = DateTime(first.year, first.month, first.day + offset);
    final v = trend[dayLabelOf(day)];
    return v == null ? null : show(v);
  }
}

// ══════════════════════════ AI JOURNAL CHAT ══════════════════════════
//
// The pre-sleep "tell me about your day" chat over [JournalAiEngine]. The
// model never writes anything: it proposes tags + a note, this sheet shows
// exactly that proposal, and only a tap on "Add to journal" hands it back to
// [_JournalComposeState._openAiChat], which merges it with whatever the day
// already holds via [mergeJournalEntry] — never a plain overwrite.
class _JournalAiSheet extends StatefulWidget {
  const _JournalAiSheet({required this.config});

  final CoachConfig config;

  @override
  State<_JournalAiSheet> createState() => _JournalAiSheetState();
}

class _JournalAiSheetState extends State<_JournalAiSheet> {
  late final JournalAiEngine _engine = JournalAiEngine(config: widget.config);
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _turns = <({bool fromUser, String text})>[];
  JournalAiTurn? _last;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() {
      _turns.add((fromUser: true, text: text));
      _input.clear();
      _busy = true;
      _error = null;
    });
    try {
      final turn = await _engine.send(text);
      if (!mounted) return;
      setState(() {
        if (turn.reply.isEmpty) {
          _error = 'the assistant sent no reply';
        } else {
          _turns.add((fromUser: false, text: turn.reply));
        }
        _last = turn;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      // Not fabricated: a failed turn shows the real error, not a canned
      // reply pretending the model answered.
      setState(() {
        _error = e.toString();
        _busy = false;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients && mounted) {
        unawaited(_scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: motion(context, Motion.base),
          curve: Curves.easeOut,
        ));
      }
    });
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final last = _last;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: Container(
          height: MediaQuery.of(c).size.height * 0.75,
          decoration: BoxDecoration(
            color: p.bg,
            borderRadius: BorderRadius.vertical(top: Radius.circular(R.lg)),
          ),
          child: Column(
            children: [
              const SizedBox(height: S.x2),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(color: p.line, borderRadius: R.rSm),
              ),
              const SizedBox(height: S.x3),
              Text(
                uiText(c, 'Talk it through'),
                style: F.head.copyWith(color: p.ink),
              ),
              const SizedBox(height: S.x2),
              Expanded(
                child: _turns.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(S.x4),
                          child: Text(
                            uiText(
                              c,
                              'Tell it about your day — it proposes tags and a note, you decide what to keep.',
                            ),
                            textAlign: TextAlign.center,
                            style: F.body.copyWith(color: p.ink3),
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.symmetric(
                            horizontal: S.x4, vertical: S.x2),
                        itemCount: _turns.length,
                        itemBuilder: (_, i) {
                          final t = _turns[i];
                          return Align(
                            alignment: t.fromUser
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Container(
                              margin: const EdgeInsets.symmetric(vertical: S.x1),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: S.x3, vertical: S.x2),
                              constraints: BoxConstraints(
                                  maxWidth: MediaQuery.of(c).size.width * 0.75),
                              decoration: BoxDecoration(
                                color: t.fromUser ? p.wash(C.blue) : p.card2,
                                borderRadius: R.rMd,
                              ),
                              child: Text(
                                t.text,
                                style: F.body.copyWith(
                                  color: p.ink,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
              if (last != null && last.tags.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x2),
                  child: Wrap(
                    spacing: S.x2,
                    runSpacing: S.x2,
                    children: [
                      for (final t in last.tags)
                        Pill(journalTagText(c, t), C.domMind),
                    ],
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x2),
                  child: Text(_error!, style: F.over.copyWith(color: C.red)),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x2),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        enabled: !_busy,
                        onSubmitted: (_) => unawaited(_send()),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: uiText(c, 'Tell it about your day…'),
                          border: OutlineInputBorder(borderRadius: R.rMd),
                        ),
                      ),
                    ),
                    const SizedBox(width: S.x2),
                    Pressable(
                      onTap: _busy ? null : () => unawaited(_send()),
                      semanticLabel:
                          AppLocalizations.of(c)?.coachSendLabel ?? 'Send',
                      child: Container(
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: p.ink,
                          borderRadius: R.rMd,
                        ),
                        child: _busy
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator.adaptive(
                                    strokeWidth: 2, valueColor: AlwaysStoppedAnimation(p.onInk)),
                              )
                            : HealthIcon(LucideIcons.arrowUp, color: p.onInk),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x4),
                child: BigButton(
                  AppLocalizations.of(c)?.journalComposeAddToJournal ??
                      'Add to journal',
                  icon: LucideIcons.check,
                  color: C.domMind,
                  onTap: last == null
                      ? null
                      : () => Navigator.of(c)
                          .pop((tags: last.tags, note: last.note)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
