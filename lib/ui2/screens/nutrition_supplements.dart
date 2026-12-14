import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoButton;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/day_label.dart';
import '../../data/db.dart';
import '../../data/journal_fields.dart' show formatMinuteOfDay;
import '../../data/med_store.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_state.dart';
import '../ui2.dart';
import 'journal_compose.dart' show OsTextField;

/// Shares dose history, schedule resolution and reminder preferences with Wellness.
class NutritionSupplements extends StatefulWidget {
  const NutritionSupplements({super.key});

  @override
  State<NutritionSupplements> createState() => _NutritionSupplementsState();
}

class _NutritionSupplementsState extends State<NutritionSupplements>
    with RevisionReload, WidgetsBindingObserver {
  final _name = TextEditingController();
  TimeOfDay? _time;
  List<MedDef>? _defs;
  List<MedSlot> _slots = const [];
  String? _date;
  bool _busy = false;
  bool _loadFailed = false;
  bool _saveFailed = false;
  Timer? _midnight;
  Future<void>? _refresh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnight?.cancel();
    _name.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) reload();
  }

  @override
  void reload() => _refresh = _load();

  Future<void> _load() async {
    final token = beginRead(#supplements);
    try {
      final db = await LocalDb.instance;
      final defs = (await MedDb.defs(db)).where((d) => d.kind == 'supplement').toList();
      final date = todayLabel();
      final doses = await MedDb.dosesForDay(db, date);
      if (!stillNewest(#supplements, token)) return;
      final now = DateTime.now();
      if (date != dayLabelOf(now)) return await _load();
      _midnight?.cancel();
      _midnight = Timer(DateTime(now.year, now.month, now.day + 1).difference(now), reload);
      setState(() {
        _date = date;
        _defs = defs;
        _slots = slotsForDay(defs, date, doses, now: now);
        _loadFailed = false;
      });
    } catch (_) {
      if (stillNewest(#supplements, token)) setState(() => _loadFailed = true);
    }
  }

  Future<void> _write(Future<void> Function() action) async {
    if (_busy) return;
    final app = context.read<AppState>();
    setState(() {
      _busy = true;
      _saveFailed = false;
    });
    try {
      await action();
      if (!mounted) return;
      // This also reloads this page through RevisionReload.
      app.bumpInsights();
      unawaited(app.refreshAiReminders());
      await _refresh;
    } catch (_) {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add() async {
    final label = _name.text.trim();
    if (label.isEmpty) return;
    final time = _time;
    await _write(() async {
      final db = await LocalDb.instance;
      final now = DateTime.now();
      final minute = (time?.hour ?? now.hour) * 60 + (time?.minute ?? now.minute);
      // A similarly named medication must never be replaced or linked.
      await MedDb.putDef(db, MedDef(
        key: 'supplement_${now.microsecondsSinceEpoch}',
        kind: 'supplement',
        label: label,
        createdAt: now.millisecondsSinceEpoch,
        schedule: [MedSchedule(minute, const [])],
      ));
      if (mounted) {
        _name.clear();
        _time = null;
      }
    });
  }

  Future<void> _record(MedSlot slot, DoseState? decision) async {
    await _write(() async {
      final db = await LocalDb.instance;
      if (slot.date != todayLabel()) {
        await _load();
        return;
      }
      await MedDb.mark(
        db,
        medKey: slot.def.key,
        date: slot.date,
        slotMin: slot.slotMin,
        taken: decision == DoseState.taken,
        skipped: decision == DoseState.skipped,
      );
    });
  }

  Future<void> _remove(MedDef def) async {
    final l = AppLocalizations.of(context);
    final de = Localizations.localeOf(context).languageCode == 'de';
    final ok = await showHealthDialog<bool>(
      context: context,
      builder: (dialog) => healthAlert(
        title: Text(l?.wellnessRemoveMedConfirmTitle(def.label) ?? 'Remove ${def.label}?'),
        content: Text(l?.wellnessRemoveMedBody ?? 'Scheduling stops. Recorded doses stay.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l?.actionCancel ?? 'Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(de ? 'Entfernen' : 'Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _write(() async {
      // Retain the name for past doses in the timeline and CSV export.
      await MedDb.putDef(await LocalDb.instance, MedDef(
        key: def.key,
        label: def.label,
        doseValue: def.doseValue,
        doseUnit: def.doseUnit,
        kind: def.kind,
        schedule: def.schedule,
        note: def.note,
        createdAt: def.createdAt,
        active: false,
      ));
    });
  }

  Widget _slot(MedSlot slot, bool de) {
    final taken = slot.state == DoseState.taken;
    final skipped = slot.state == DoseState.skipped;
    final state = taken
        ? (de ? 'Eingenommen' : 'Taken')
        : skipped
        ? (de ? 'Ausgelassen' : 'Skipped')
        : (de ? 'Kein Eintrag' : 'Not logged');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${slot.timeLabel} · $state', style: F.body.copyWith(color: P.of(context).ink)),
        Wrap(
          spacing: S.x3,
          children: [
            for (final (label, decision) in <(String, DoseState?)>[
              if (!taken) (de ? 'Als eingenommen markieren' : 'Mark taken', DoseState.taken),
              if (!skipped) (de ? 'Auslassen' : 'Skip', DoseState.skipped),
              if (taken || skipped) (de ? 'Eintrag zurücknehmen' : 'Undo entry', null),
            ])
              CupertinoButton(
                padding: const EdgeInsets.symmetric(vertical: S.x2),
                onPressed: _busy ? null : () => _record(slot, decision),
                child: Text(label),
              ),
          ],
        ),
      ],
    );
  }

  Widget _item(MedDef def, bool de) {
    final slots = _slots.where((s) => s.def.key == def.key);
    final p = P.of(context);
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(def.label, style: F.head.copyWith(color: p.ink)),
          if (def.doseValue != null || def.doseUnit.isNotEmpty)
            Text(def.doseLabel, style: F.body.copyWith(color: p.ink2)),
          if (slots.isEmpty)
            Text(
              de ? 'Heute kein Termin ab Planbeginn.' : 'No slot today since the schedule began.',
              style: F.body.copyWith(color: p.ink2),
            ),
          for (final slot in slots) _slot(slot, de),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(vertical: S.x2),
            onPressed: _busy ? null : () => _remove(def),
            child: Text(de ? 'Aus Liste entfernen' : 'Remove from list', style: F.body.copyWith(color: p.on(C.red))),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    final l = AppLocalizations.of(context);
    final p = P.of(context);
    final time = _time;
    final start = time == null
        ? (de ? 'Uhrzeit beim Speichern' : 'Time of saving')
        : formatMinuteOfDay(time.hour * 60 + time.minute);
    return appleSubPage(context, de ? 'Supplemente' : 'Supplements', [
      if (_loadFailed) ...[
        Text(l?.wellnessLoadFailedTitle ?? 'This could not be read'),
        CupertinoButton(onPressed: reload, child: Text(l?.homeTryAgain ?? 'Try again')),
      ] else if (_defs == null)
        const Center(child: CircularProgressIndicator.adaptive())
      else ...[
        Text(
          de ? 'Tagesprotokoll · $_date' : 'Daily log · $_date',
          style: F.head.copyWith(color: p.ink),
        ),
        if (_saveFailed)
          Text(l?.journalComposeSaveFailed ?? 'Could not save. Try again.', style: F.body.copyWith(color: p.on(C.red))),
        for (final def in _defs!) ...[
          const SizedBox(height: S.x3),
          _item(def, de),
        ],
        const SizedBox(height: S.x4),
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                de ? 'Täglich einplanen' : 'Schedule daily',
                style: F.head.copyWith(color: p.ink),
              ),
              Text(
                de
                    ? 'Der Plan erscheint auch unter Medikamente. Dort kannst du Tage und Uhrzeit ändern. Bereits vergangene Termine zählen erst ab morgen.'
                    : 'This schedule also appears in Medication. Change days and times there. Times already past start tomorrow.',
                style: F.cap.copyWith(color: p.ink2),
              ),
              const SizedBox(height: S.x3),
              AbsorbPointer(
                absorbing: _busy,
                child: OsTextField(controller: _name, label: de ? 'Name des Supplements' : 'Supplement name'),
              ),
              CupertinoButton(
                onPressed: _busy ? null : () async {
                  final picked = await pickTime(context: context, initialTime: time ?? TimeOfDay.now());
                  if (mounted && picked != null) setState(() => _time = picked);
                },
                child: Text(start),
              ),
              ValueListenableBuilder(
                valueListenable: _name,
                builder: (_, input, _) {
                  final name = input.text.trim().toLowerCase();
                  final duplicate = _defs!.any((d) => d.label.trim().toLowerCase() == name);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (duplicate)
                        Text(de ? 'Bereits in der Liste.' : 'Already in the list.', style: F.cap.copyWith(color: p.ink2)),
                      BigButton(
                        de ? 'Supplement hinzufügen' : 'Add supplement',
                        color: C.domFood,
                        onTap: _busy || duplicate || name.isEmpty ? null : _add,
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ],
    ], accent: C.domFood, allowTitleWrap: true);
  }
}
