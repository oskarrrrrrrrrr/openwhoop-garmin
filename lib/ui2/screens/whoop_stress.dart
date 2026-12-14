import 'package:flutter/material.dart';
import '../skeleton/guide_plot.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/band_reading.dart';
import '../../data/day_label.dart';
import '../../data/db.dart';
import '../../l10n/date_text.dart';
import '../ui2.dart';
import 'journal_compose.dart' show OsTextField;
import 'metric_detail.dart' show detailLinkRow;
import 'whoop_stress_log.dart';
import 'whoop_screenshot.dart';
import 'band_stress_page.dart';

Widget whoopStressLink(BuildContext context, {bool sleep = false}) {
  final de = Localizations.localeOf(context).languageCode == 'de';
  return Column(
    children: [
      bandStressLink(context, sleep: sleep),
      detailLinkRow(
        context,
        LucideIcons.chartLine,
        sleep
            ? (de
                  ? 'Schlafleistung und Schlafstress'
                  : 'Sleep performance and stress')
            : (de ? 'WHOOP-Stress · 0–3' : 'WHOOP stress · 0–3'),
        sleep
            ? (de
                  ? 'WHOOP-Import und eigene Einträge'
                  : 'WHOOP export and manual entries')
            : (de
                  ? 'Tagesverlauf aus eigenen Einträgen'
                  : 'Daily chart from manual entries'),
        () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => WhoopStressScreen(sleepFirst: sleep),
          ),
        ),
      ),
    ],
  );
}

// Only exported fields. Legacy metric_series may also contain an efficiency
// calculated by the importer when the actual efficiency column was absent.
Future<Map<String, double>> _sleepValues(String day) async {
  final db = await LocalDb.instance;
  final rows = await db.query(
    'whoop_context',
    columns: ['field', 'value'],
    where:
        "date = ? AND field IN ('performance','consistency','effPct','sleepNeed','asleepMin','sleepDebt')",
    whereArgs: [day],
  );
  return {
    for (final row in rows)
      if (row['value'] case final num value)
        row['field'] as String: value.toDouble(),
  };
}

String _number(num value, bool de) {
  final s = value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return de ? s.replaceFirst('.', ',') : s;
}

String _context(StressContext? item, bool de) => switch (item) {
  StressContext.rest =>
    de ? 'Außerhalb von Schlaf und Aktivität' : 'Outside sleep and activity',
  StressContext.activity => de ? 'Aktivität' : 'Activity',
  StressContext.sleep => de ? 'Schlaf' : 'Sleep',
  null => de ? 'Ohne Zuordnung' : 'Unspecified',
};

String _band(StressBand? item, bool de) => switch (item) {
  StressBand.low => de ? 'Niedrig' : 'Low',
  StressBand.medium => de ? 'Mittel' : 'Medium',
  StressBand.high => de ? 'Hoch' : 'High',
  null => de ? 'Ohne Stufe' : 'No level',
};

class WhoopStressScreen extends StatefulWidget {
  const WhoopStressScreen({super.key, this.sleepFirst = false});
  final bool sleepFirst;
  @override
  State<WhoopStressScreen> createState() => _WhoopStressScreenState();
}

class _WhoopStressScreenState extends State<WhoopStressScreen> {
  String day = todayLabel();
  WhoopStressLog? log;
  StressDay? data;
  late Future<Map<String, double>> sleep;
  late StressContext? filter = widget.sleepFirst ? StressContext.sleep : null;
  int pick = 0, span = 1440;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    pick = 0;
    // The sleep card can start below the fold. Attach an error handler
    // immediately, before the lazy list builds its FutureBuilder.
    sleep = _sleepValues(day);
    sleep.ignore();
    try {
      log = WhoopStressLog.load();
      data = log!.read(day);
    } catch (_) {
      data = null;
    }
  }

  Future<void> _choose() async {
    final date = await pickDate(
      context: context,
      initialDate: DateTime.parse(day),
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (!mounted || date == null) return;
    _showDay(dayLabelOf(date));
  }

  void _showDay(String label) {
    setState(() {
      day = label;
      _load();
    });
  }

  Future<void> _edit() async {
    await showHealthSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      enableDrag: false,
      isDismissible: false,
      builder: (_) => _Editor(log!, data!),
    );
    // Closing a stale editor also reloads the newer values.
    if (mounted) setState(_load);
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final de = locale == 'de';
    final current = data;
    final date = DateTime.parse(day);
    final dateLabel = localizedDate(date, locale, weekday: true);
    final shortDate = MaterialLocalizations.of(context).formatShortDate(date);
    final night = Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            de ? 'Nacht bis $shortDate' : 'Night ending $shortDate',
            style: F.head.copyWith(color: p.ink),
          ),
          if (current != null) ...[
            const SizedBox(height: S.x2),
            Text(
              de
                  ? 'Hoher Schlafstress · selbst übertragen'
                  : 'High sleep stress · manually copied',
              style: F.cap.copyWith(color: p.ink2),
            ),
            Text(
              current.highSleepPercent == null
                  ? '—'
                  : '${_number(current.highSleepPercent!, de)} %',
              style: F.t2.copyWith(color: p.ink),
            ),
          ],
          const SizedBox(height: S.x3),
          Text(
            de ? 'WHOOP-Import · $shortDate' : 'WHOOP export · $shortDate',
            style: F.subhead.copyWith(color: p.ink2),
          ),
          FutureBuilder<Map<String, double>>(
            future: sleep,
            builder: (_, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(
                  child: CircularProgressIndicator.adaptive(),
                );
              }
              if (snapshot.hasError) {
                return TextButton(
                  onPressed: () => setState(() {
                    sleep = _sleepValues(day);
                    sleep.ignore();
                  }),
                  child: Text(
                    de ? 'Import erneut lesen' : 'Retry reading export',
                  ),
                );
              }
              final values = snapshot.requireData;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (key, name, unit) in [
                    (
                      'performance',
                      de ? 'Schlafleistung' : 'Sleep performance',
                      '%',
                    ),
                    ('consistency', de ? 'Regelmäßigkeit' : 'Consistency', '%'),
                    ('effPct', de ? 'Effizienz' : 'Efficiency', '%'),
                    ('asleepMin', de ? 'Geschlafen' : 'Asleep', 'min'),
                    ('sleepNeed', de ? 'Bedarf' : 'Sleep need', 'min'),
                    ('sleepDebt', de ? 'Defizit' : 'Sleep debt', 'min'),
                  ])
                    if (bandReading(key, null, values) case final r?)
                      Text(
                        '$name · ${_number(r.value, de)} $unit',
                        style: F.body.copyWith(color: p.ink),
                      )
                    else
                      Text('$name · —', style: F.body.copyWith(color: p.ink2)),
                ],
              );
            },
          ),
        ],
      ),
    );
    return appleSubPage(
      context,
      widget.sleepFirst
          ? (de ? 'Schlafstress' : 'Sleep stress')
          : (de ? 'WHOOP-Stress' : 'WHOOP stress'),
      [
        Row(
          children: [
            IconButton(
              key: const ValueKey('stress-previous-day'),
              tooltip: de ? 'Vorheriger Tag' : 'Previous day',
              onPressed: day.compareTo('2000-01-01') > 0
                  ? () => _showDay(dayLabelBefore(day, 1)!)
                  : null,
              icon: const Icon(LucideIcons.chevronLeft),
            ),
            Expanded(
              child: TextButton(
                onPressed: _choose,
                child: Text(
                  dateLabel,
                  textAlign: TextAlign.center,
                  style: F.head.copyWith(color: p.ink),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('stress-next-day'),
              tooltip: de ? 'Nächster Tag' : 'Next day',
              onPressed: day.compareTo(todayLabel()) < 0
                  ? () => _showDay(dayLabelBefore(day, -1)!)
                  : null,
              icon: const Icon(LucideIcons.chevronRight),
            ),
          ],
        ),
        Text(
          de
              ? 'Lokal aus WHOOP übertragen · keine Live-Messung oder Umrechnung des Nachtwerts.'
              : 'Manually copied from WHOOP and stored locally. No live reading or conversion of the nightly score.',
          style: F.cap.copyWith(color: p.ink2),
        ),
        if (current == null)
          TextButton(
            onPressed: () => setState(_load),
            child: Text(
              de
                  ? 'Einträge nicht lesbar · erneut versuchen'
                  : 'Could not read entries · retry',
            ),
          )
        else
          TextButton.icon(
            onPressed: _edit,
            icon: const Icon(LucideIcons.pencil),
            label: Text(
              de
                  ? 'WHOOP-Werte eintragen oder ändern'
                  : 'Add or edit WHOOP values',
            ),
          ),
        if (widget.sleepFirst) ...[night, const SizedBox(height: S.x4)],
        if (current != null) _dayCard(current, de, p),
        if (!widget.sleepFirst) ...[const SizedBox(height: S.x4), night],
      ],
      allowTitleWrap: true,
    );
  }

  Widget _dayCard(StressDay current, bool de, P p) {
    final rows = current.filtered(filter);
    final selected = rows.elementAtOrNull(pick);
    final total = stressMinutes(rows);
    final dayMinutes = localDayLengthSec(day)! ~/ 60;
    final covered = total == null ? '—' : '$total min';
    final start = ((selected?.minute ?? 0) - span ~/ 2).clamp(0, 1440 - span);
    final small = F.cap.copyWith(color: p.ink2);
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            de ? 'Tagesverlauf · 0–3' : 'Daily stress · 0–3',
            style: F.head.copyWith(color: p.ink),
          ),
          const SizedBox(height: S.x2),
          Wrap(
            spacing: S.x2,
            children: [
              for (final f in [null, ...StressContext.values])
                ChoiceChip(
                  label: Text(
                    f == null
                        ? (de ? 'Ganzer Tag' : 'All day')
                        : _context(f, de),
                  ),
                  showCheckmark: false,
                  selected: filter == f,
                  onSelected: (_) => setState(() {
                    filter = f;
                    pick = 0;
                  }),
                ),
            ],
          ),
          const SizedBox(height: S.x3),
          if (selected == null)
            Text(
              de
                  ? 'Keine Einträge für diese Auswahl.'
                  : 'No entries for this selection.',
              style: small,
            )
          else ...[
            Wrap(
              spacing: S.x2,
              children: [
                for (final n in [1440, 360, 60])
                  ChoiceChip(
                    label: Text(
                      n == 1440 ? (de ? 'Tag' : 'Day') : '${n ~/ 60} h',
                    ),
                    selected: span == n,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => span = n),
                  ),
              ],
            ),
            const SizedBox(height: S.x2),
            Row(
              children: [
                Column(
                  children: [
                    Text('3', style: small),
                    const SizedBox(height: 84),
                    Text('0', style: small),
                  ],
                ),
                const SizedBox(width: S.x2),
                Expanded(
                  child: Scrubber(
                    label: de ? 'Tagesstress' : 'Daily stress',
                    value: rows.length == 1 ? 0 : pick / (rows.length - 1),
                    step: rows.length == 1 ? 1 : 1 / (rows.length - 1),
                    describe: (position) {
                      final e = rows[(position * (rows.length - 1)).round()];
                      return '${stressClock(e.minute)} · ${_number(e.value, de)}';
                    },
                    positionAt: (fraction) {
                      if (rows.length == 1) return 0;
                      final target = start + fraction.dx * span;
                      double distance(StressEntry e) {
                        final end = e.minute + (e.minutes ?? 0);
                        if (target >= e.minute && target < end) return 0;
                        return (e.minute - target).abs();
                      }

                      final nearest = rows
                          .where(
                            (e) =>
                                e.minute <= start + span &&
                                e.minute + (e.minutes ?? 0) >= start,
                          )
                          .reduce((a, b) => distance(a) <= distance(b) ? a : b);
                      return rows.indexOf(nearest) / (rows.length - 1);
                    },
                    onChanged: (position) => setState(
                      () => pick = (position * (rows.length - 1)).round(),
                    ),
                    child: CustomPaint(
                      size: const Size(double.infinity, 120),
                      painter: _StressPlot(rows, selected, start, span, p),
                    ),
                  ),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(stressClock(start), style: small),
                Text(stressClock(start + span), style: small),
              ],
            ),
            Row(
              children: [
                IconButton(
                  tooltip: de ? 'Vorheriger Wert' : 'Previous entry',
                  icon: const Icon(LucideIcons.chevronLeft),
                  onPressed: pick == 0 ? null : () => setState(() => pick--),
                ),
                Expanded(
                  child: Text(
                    '${stressClock(selected.minute)} · ${_number(selected.value, de)}',
                    textAlign: TextAlign.center,
                    style: F.head.copyWith(color: p.ink),
                  ),
                ),
                IconButton(
                  tooltip: de ? 'Nächster Wert' : 'Next entry',
                  icon: const Icon(LucideIcons.chevronRight),
                  onPressed: pick + 1 == rows.length
                      ? null
                      : () => setState(() => pick++),
                ),
              ],
            ),
            Text(
              [
                _context(selected.context, de),
                _band(selected.band, de),
                if (selected.minutes case final n?) '$n min',
              ].join(' · '),
              style: small,
            ),
            const SizedBox(height: S.x2),
            Text(_comparison(selected, de), style: small),
            Divider(color: p.line, height: S.x6),
            Text(
              de
                  ? 'Auswahl · ${rows.length} ${rows.length == 1 ? "Wert" : "Werte"}'
                  : 'Selection · ${rows.length} ${rows.length == 1 ? "reading" : "readings"}',
              style: F.head.copyWith(color: p.ink),
            ),
            Text(
              de
                  ? 'Abgedeckt · $covered / $dayMinutes min des Tages'
                  : 'Coverage · $covered / $dayMinutes min of the day',
              style: small,
            ),
            for (final band in [...StressBand.values, null])
              if (band != null || rows.any((e) => e.band == null))
                _durationRow(
                  p,
                  de,
                  band,
                  stressMinutes(rows.where((e) => e.band == band)),
                  total,
                ),
            Text(
              de
                  ? 'Nur angegebene Zeiträume zählen. Punkte und Lücken tragen keine Dauer bei.'
                  : 'Only explicit intervals count. Points and gaps add no duration.',
              style: small,
            ),
          ],
        ],
      ),
    );
  }

  Widget _durationRow(
    P p,
    bool de,
    StressBand? band,
    int? minutes,
    int? total,
  ) {
    // All bars share the same denominator, including unclassified time.
    // Unknown durations have no bar and no implied zero.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${_band(band, de)} · ${minutes ?? "—"} min',
            style: F.subhead.copyWith(color: p.ink),
          ),
          if (minutes != null && total != null && total > 0) ...[
            const SizedBox(height: S.x1),
            ExcludeSemantics(
              child: ClipRRect(
                borderRadius: R.rPill,
                child: ColoredBox(
                  color: p.track,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FractionallySizedBox(
                      key: ValueKey('stress-duration-${band?.name}'),
                      widthFactor: minutes / total,
                      child: SizedBox(
                        height: 6,
                        child: ColoredBox(color: _stressColor(p, band)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _comparison(StressEntry selected, bool de) {
    final weekday = localizedDate(
      DateTime.parse(day),
      de ? 'de' : 'en',
      pattern: 'EEEE',
    );
    try {
      final values = log!.references(day, selected);
      final n = values.length;
      final range = n < 3
          ? '—'
          : '${_number(values.first, de)}–${_number(values.last, de)}';
      return de
          ? '$weekday zur selben Uhrzeit · Spanne $range\n$n von 8 Vorwochen mit gleicher Zuordnung · ab 3 Werten'
          : '$weekday at this time · range $range\n$n of 8 previous weeks with matching context · minimum 3';
    } catch (_) {
      return de ? 'Vergleich nicht lesbar' : 'Could not read comparison';
    }
  }
}

Color _stressColor(P p, StressBand? band) => p.on(switch (band) {
  StressBand.low => C.green,
  StressBand.medium => C.orange,
  StressBand.high => C.purple,
  null => C.blue,
});

/// Explicit spans only. No line between isolated observations.
class _StressPlot extends CustomPainter implements GuidePlot {
  _StressPlot(this.rows, this.selected, this.start, this.span, this.p);

  @override
  Color get guideLineColor => p.ink3;
  final List<StressEntry> rows;
  final StressEntry selected;
  final int start, span;
  final P p;

  @override
  void paint(Canvas canvas, Size size) {
    double x(int minute) => (minute - start) * size.width / span;
    double y(double value) => 8 + (3 - value) * (size.height - 16) / 3;
    final paint = Paint()..color = p.line;
    for (var i = 0; i <= 3; i++) {
      canvas.drawLine(
        Offset(0, y(i.toDouble())),
        Offset(size.width, y(i.toDouble())),
        paint,
      );
    }
    for (final e in rows) {
      final end = e.minute + (e.minutes ?? 0);
      if (e.minute > start + span || end < start) continue;
      final dy = y(e.value);
      paint.color = _stressColor(p, e.band);
      paint.strokeWidth = 3;
      if (e.minutes != null) {
        canvas.drawLine(
          Offset(x(e.minute).clamp(0, size.width), dy),
          Offset(x(end).clamp(0, size.width), dy),
          paint,
        );
      }
      if (e.minute >= start) {
        final center = Offset(x(e.minute), dy);
        if (e == selected) {
          canvas.drawCircle(center, 7, Paint()..color = p.ink);
          canvas.drawCircle(center, 5, Paint()..color = p.card);
        }
        canvas.drawCircle(center, 3, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_StressPlot old) =>
      rows != old.rows ||
      selected != old.selected ||
      start != old.start ||
      span != old.span ||
      p != old.p;
}

class _Editor extends StatefulWidget {
  const _Editor(this.log, this.day);
  final WhoopStressLog log;
  final StressDay day;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final csv = TextEditingController(text: widget.day.csv);
  late final high = TextEditingController(
    text: widget.day.highSleepPercent?.toString() ?? '',
  );
  String? error;
  bool saving = false;

  @override
  void dispose() {
    csv.dispose();
    high.dispose();
    super.dispose();
  }

  Future<void> _save(bool de) async {
    if (saving) return;
    final StressDay draft;
    try {
      draft = StressDay.parse(
        widget.day.day,
        csv.text,
        high.text,
        now: DateTime.now(),
      );
    } on FormatException catch (e) {
      setState(
        () => error = e.message == 'sleep'
            ? (de
                  ? 'Schlafstress von 0 bis 100 % angeben oder leer lassen.'
                  : 'Enter sleep stress from 0 to 100% or leave blank.')
            : (de
                  ? 'Zeile ${e.offset} prüfen. Format, Uhrzeit und Reihenfolge beachten. Keine Überschneidungen, Zeitwechsel oder zukünftigen Werte.'
                  : 'Check row ${e.offset}. Check format, time and order. No overlaps, clock changes or future values.'),
      );
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    final ok = await widget.log.save(draft);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        saving = false;
        error = de
            ? 'Speichern fehlgeschlagen. Prüfe, ob die Daten inzwischen geändert wurden.'
            : 'Could not save. Check whether the entries have changed.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    final p = P.of(context);
    final small = F.cap.copyWith(color: p.ink2);
    return PopScope(
      canPop: !saving,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            S.x4,
            S.x4,
            S.x4,
            S.x4 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'WHOOP · ${widget.day.day}',
                style: F.t2.copyWith(color: p.ink),
              ),
              const SizedBox(height: S.x3),
              Text(
                de
                    ? 'Nur den in WHOOP ausgewiesenen Anteil der Nacht bis zu diesem Aufwachdatum übernehmen.'
                    : 'Copy only the percentage WHOOP reports for the night ending on this date.',
                style: small,
              ),
              const SizedBox(height: S.x2),
              WhoopScreenshotButton(
                ScreenshotKind.sleep,
                widget.day.day,
                saving
                    ? null
                    : (values) {
                        setState(() {
                          high.text = values['high']!;
                          error = null;
                        });
                      },
              ),
              OsTextField(
                controller: high,
                label: de ? 'Hoher Schlafstress (%)' : 'High sleep stress (%)',
                keyboard: const TextInputType.numberWithOptions(decimal: true),
              ),
              const SizedBox(height: S.x4),
              Text(
                de
                    ? 'Tageswerte in zeitlicher Reihenfolge eintragen oder einfügen. Eine Zeile je Wert, Ortszeit, ohne Kopfzeile.'
                    : 'Type or paste daily readings in time order. One row per value, local time, no header.',
                style: small,
              ),
              const SizedBox(height: S.x2),
              Text(
                de
                    ? 'HH:mm;Wert;Kontext;Minuten;Stufe'
                    : 'HH:mm;value;context;minutes;level',
                style: F.subhead.copyWith(color: p.ink),
              ),
              const SizedBox(height: S.x2),
              Text(
                de
                    ? 'Uhrzeit und Wert (0–3) reichen. Optionale Felder leer lassen, wenn WHOOP sie nicht ausweist. Dauer nur für bestätigte Intervalle bis Mitternacht.'
                    : 'Time and value (0–3) are enough. Leave optional fields blank unless reported. Only use duration for confirmed intervals ending by midnight.',
                style: small,
              ),
              Text(
                de
                    ? 'sleep = Schlaf · activity = Aktivität · rest = außerhalb beider\nlow = niedrig · medium = mittel · high = hoch'
                    : 'Context · sleep, activity or rest (outside both)\nLevel · low, medium or high',
                style: small,
              ),
              const SizedBox(height: S.x3),
              OsTextField(
                controller: csv,
                label: de ? 'Stresswerte · CSV' : 'Stress readings · CSV',
                lines: 7,
                keyboard: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
              ),
              const SizedBox(height: S.x2),
              Text(
                de
                    ? 'Entfernte Zeilen und geleerte Felder werden beim Speichern gelöscht.'
                    : 'Saving deletes removed rows and cleared fields.',
                style: small,
              ),
              if (error != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error!,
                    style: F.body.copyWith(color: p.on(C.orange)),
                  ),
                ),
              const SizedBox(height: S.x3),
              FilledButton(
                onPressed: saving ? null : () => _save(de),
                child: Text(de ? 'Speichern' : 'Save'),
              ),
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: Text(de ? 'Abbrechen' : 'Cancel'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
