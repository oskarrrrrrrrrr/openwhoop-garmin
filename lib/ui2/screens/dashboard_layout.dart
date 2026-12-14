import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Divider;
import '../../state/prefs.dart';
import '../ui2.dart';
import 'health_comparison.dart';

sealed class TodayItem {
  String get id;
  String title(bool de);
  String get stored;
}

enum TodayBlock implements TodayItem {
  rings('Ringe', 'Rings'),
  // Garmin cards (Body Battery, stress, HRV status). The Körper-Check block
  // goes directly above this one.
  garmin('Garmin-Karten', 'Garmin cards'),
  workout('Training und Woche', 'Training and week'),
  habits('Gewohnheiten', 'Habits'),
  band('Bandübersicht', 'Wearable overview'),
  food('Ernährung', 'Nutrition'),
  shortcuts('Schnellzugriffe', 'Shortcuts'),
  readings('Wichtige Werte', 'Key values'),
  comparison('Werte vergleichen', 'Compare metrics'),
  year('Jahresrückblick', 'Year in review');

  const TodayBlock(this.de, this.en);
  final String de, en;

  @override
  String get id => name;
  @override
  String get stored => name;
  @override
  String title(bool german) => german ? de : en;
}

final class TodayChart implements TodayItem {
  static const periods = [7, 30, 90];
  final CompareMeasure measure;
  final int days;
  const TodayChart(this.measure, [this.days = 7]);

  @override
  String get id => 'chart-${measure.key}';
  @override
  String get stored => '$id:$days';
  @override
  String title(bool de) => measure.title(de);
}

// Keep order and periods in one acknowledged write. Older layouts contain
// only section names and keep their exact selection on upgrade.
const _key = 'home.sections.v1';
final _blocks = {for (final item in TodayBlock.values) item.id: item};
final _measures = {for (final m in CompareMeasure.values) TodayChart(m).id: m};

List<TodayItem> todayLayout() {
  try {
    final names = Prefs.getString(_key, '').split(',');
    final items = <String, TodayItem>{};
    for (final name in names) {
      if (_blocks[name] case final block?) {
        items[block.id] = block;
      } else if (name.split(':') case [final id, final period]) {
        final days = int.tryParse(period);
        final measure = _measures[id];
        if (measure != null &&
            days != null &&
            TodayChart.periods.contains(days)) {
          items.putIfAbsent(id, () => TodayChart(measure, days));
        }
      }
    }
    if (items.isNotEmpty) return _withNewBlocks(items.values.toList());
  } on TypeError {
    // An incompatible backup must never leave the screen blank.
  }
  return TodayBlock.values;
}

// The blocks a saved layout has already been offered. A block added to the
// app later is put into a saved layout ONCE, next to its neighbour in the
// default order; after that the user's choice (keep, move, remove) stands.
const _seenKey = 'home.sections.seen.v1';
// Every block that existed before the seen list did: a layout saved then knew
// these and no others.
const _seenBeforeList = {
  'rings', 'workout', 'habits', 'band', 'food', 'shortcuts', 'readings',
  'comparison', 'year',
};

String _allBlockIds() => TodayBlock.values.map((b) => b.id).join(',');

List<TodayItem> _withNewBlocks(List<TodayItem> items) {
  final raw = Prefs.getString(_seenKey, '');
  final seen = raw.isEmpty ? _seenBeforeList : raw.split(',').toSet();
  final fresh = [
    for (final b in TodayBlock.values)
      if (!seen.contains(b.id) && !items.contains(b)) b,
  ];
  if (fresh.isEmpty) {
    if (raw.isEmpty) Prefs.setString(_seenKey, _allBlockIds());
    return items;
  }
  final out = [...items];
  for (final b in fresh) {
    final i = TodayBlock.values.indexOf(b);
    final before = i > 0 ? out.indexOf(TodayBlock.values[i - 1]) : -1;
    if (before < 0) {
      out.add(b);
    } else {
      out.insert(before + 1, b);
    }
  }
  Prefs.setString(_key, _encode(out));
  Prefs.setString(_seenKey, _allBlockIds());
  return out;
}

String _encode(List<TodayItem> layout) => layout.map((b) => b.stored).join(',');

Future<void> editTodayLayout(BuildContext context) async {
  final de = Localizations.localeOf(context).languageCode == 'de';
  final saved = todayLayout();
  final draft = <TodayItem>[...saved];
  var busy = false, failed = false;
  await showHealthSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheet) => StatefulBuilder(
      builder: (c, redraw) {
        final p = P.of(c);
        final hidden = TodayBlock.values.where((b) => !draft.contains(b));
        Future<void> selectCharts() async {
          final charts = {
            for (final entry in draft.whereType<TodayChart>())
              entry.measure: entry,
          };
          final selected = await chooseMeasures(
            c,
            charts.keys.toList(),
            // The picker confirms the draft. Only the outer Apply persists it.
            apply: (_) async => true,
          );
          if (!c.mounted || selected == null) return;
          redraw(() {
            // Keep each retained slot between its neighbouring sections.
            draft.removeWhere(
              (b) => b is TodayChart && !selected.contains(b.measure),
            );
            var next = 0;
            for (var i = 0; i < draft.length; i++) {
              if (draft[i] is TodayChart) {
                final m = selected[next++];
                draft[i] = charts[m] ?? TodayChart(m);
              }
            }
            for (final m in selected.skip(next)) {
              draft.add(charts[m] ?? TodayChart(m));
            }
          });
        }

        Widget item(TodayItem block) {
          final title = block.title(de);
          final index = draft.indexOf(block);
          Widget move(int delta) {
            final target = index + delta;
            final enabled = target >= 0 && target < draft.length;
            final action = delta < 0
                ? (de ? 'nach oben' : 'move up')
                : (de ? 'nach unten' : 'move down');
            return CupertinoButton(
              key: ValueKey('move-${block.id}-$delta'),
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(S.tap),
              onPressed: busy || !enabled
                  ? null
                  : () => redraw(() {
                      draft.removeAt(index);
                      draft.insert(target, block);
                    }),
              child: Icon(
                delta < 0
                    ? CupertinoIcons.chevron_up
                    : CupertinoIcons.chevron_down,
                semanticLabel: '$title, $action',
                size: 19,
                color: enabled ? p.on(C.blue) : p.chevron,
              ),
            );
          }

          final button = CupertinoButton(
            padding: EdgeInsets.zero,
            key: ValueKey('toggle-${block.id}'),
            minimumSize: const Size.square(S.tap),
            onPressed: busy || (index >= 0 && draft.length == 1)
                ? null
                : () => redraw(() {
                    if (!draft.remove(block)) draft.add(block);
                  }),
            child: Icon(
              index >= 0
                  ? CupertinoIcons.minus_circle_fill
                  : CupertinoIcons.plus_circle_fill,
              semanticLabel: index >= 0
                  ? (de ? '$title ausblenden' : 'Hide $title')
                  : (de ? '$title einblenden' : 'Show $title'),
              color: index >= 0 ? p.on(C.red) : p.on(C.blue),
            ),
          );
          final stacked = bigText(c) && index >= 0;
          final label = Text(title, style: F.body.copyWith(color: p.ink));
          return Padding(
            key: ValueKey('edit-${block.id}'),
            padding: const EdgeInsets.symmetric(vertical: S.x1),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (stacked) label,
                Row(
                  children: [
                    button,
                    const SizedBox(width: S.x1),
                    if (stacked) const Spacer() else Expanded(child: label),
                    if (index >= 0) ...[move(-1), move(1)],
                  ],
                ),
                if (block is TodayChart)
                  Padding(
                    padding: const EdgeInsets.only(bottom: S.x2),
                    child: Semantics(
                      container: true,
                      label: de ? 'Zeitraum für $title' : 'Period for $title',
                      child: IgnorePointer(
                        ignoring: busy,
                        child: SubTabs(
                          [
                            for (final n in TodayChart.periods)
                              de ? '$n Tage' : '$n days',
                          ],
                          TodayChart.periods.indexOf(block.days),
                          (i) => redraw(() {
                            draft[index] = TodayChart(
                              block.measure,
                              TodayChart.periods[i],
                            );
                          }),
                          key: ValueKey('period-${block.id}'),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(S.x4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  de ? 'Heute anpassen' : 'Customize Today',
                  style: F.t2.copyWith(color: p.ink),
                ),
                const SizedBox(height: S.x2),
                Text(
                  de
                      ? 'Mit den Pfeilen änderst du die Reihenfolge. Ausgeblendete Bereiche behalten ihre Daten.'
                      : 'Use the arrows to reorder sections. Hiding a section keeps all its data.',
                  style: F.body.copyWith(color: p.ink2),
                ),
                const SizedBox(height: S.x3),
                for (final block in draft) ...[
                  item(block),
                  Divider(color: p.line, height: 1, indent: S.tap),
                ],
                CupertinoButton(
                  key: const ValueKey('select-today-charts'),
                  onPressed: busy ? null : selectCharts,
                  child: Text(
                    draft.any((b) => b is TodayChart)
                        ? (de ? 'Diagramme auswählen' : 'Choose charts')
                        : (de ? 'Diagramme hinzufügen' : 'Add charts'),
                    textAlign: TextAlign.center,
                  ),
                ),
                if (hidden.isNotEmpty) ...[
                  const SizedBox(height: S.x4),
                  Text(
                    de ? 'Ausgeblendet' : 'Hidden',
                    style: F.head.copyWith(color: p.ink),
                  ),
                  for (final block in hidden) item(block),
                ],
                CupertinoButton(
                  onPressed: busy
                      ? null
                      : () => redraw(() {
                          draft
                            ..clear()
                            ..addAll(TodayBlock.values);
                        }),
                  child: Text(
                    de ? 'Standard wiederherstellen' : 'Restore defaults',
                  ),
                ),
                if (failed)
                  Text(
                    de
                        ? 'Änderung konnte nicht gespeichert werden.'
                        : 'Could not save your changes.',
                    style: F.body.copyWith(color: p.on(C.red)),
                  ),
                BigButton(
                  de ? 'Übernehmen' : 'Apply',
                  key: const ValueKey('apply-today'),
                  color: C.blue,
                  busy: busy,
                  onTap: busy
                      ? null
                      : () async {
                          redraw(() {
                            busy = true;
                          });
                          final ok = await Prefs.setStringAcked(
                            _key,
                            _encode(draft),
                          );
                          if (!ok) {
                            await Prefs.setStringAcked(_key, _encode(saved));
                          }
                          Prefs.setString(_seenKey, _allBlockIds());
                          if (!c.mounted) return;
                          if (ok) {
                            Navigator.pop(c);
                          } else {
                            redraw(() {
                              busy = false;
                              failed = true;
                            });
                          }
                        },
                ),
                CupertinoButton(
                  onPressed: busy ? null : () => Navigator.pop(c),
                  child: Text(de ? 'Abbrechen' : 'Cancel'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
