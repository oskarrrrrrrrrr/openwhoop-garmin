import 'package:flutter/material.dart';
import '../skeleton/guide_plot.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../data/band_stress.dart';
import '../../data/day_label.dart';
import '../../state/app_state.dart';
import '../ui2.dart';
import 'metric_detail.dart' show detailLinkRow;

Widget bandStressLink(BuildContext context, {required bool sleep}) {
  final de = Localizations.localeOf(context).languageCode == 'de';
  return detailLinkRow(
    context,
    sleep ? LucideIcons.moon : LucideIcons.activity,
    sleep
        ? (de ? 'Meine Schlafleistung' : 'My sleep performance')
        : (de ? 'Stressverlauf vom Band' : 'Band stress timeline'),
    de ? 'Edge · aus deinen Pulsschlägen' : 'Edge · from your beat intervals',
    () => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => BandStressPage(sleep: sleep)),
    ),
  );
}

class BandStressPage extends StatefulWidget {
  const BandStressPage({super.key, this.sleep = false, this.load});
  final bool sleep;
  final Future<BandDay> Function(String)? load;
  @override
  State<BandStressPage> createState() => _BandStressState();
}

class _BandStressState extends State<BandStressPage> with RevisionReload {
  String date = todayLabel();
  late bool night = widget.sleep;
  int? pick;
  int span = 0;
  int first = 0;
  late Future<BandDay> future;

  @override
  void initState() {
    super.initState();
    _request();
  }

  void _request() {
    pick = null;
    first = span = 0;
    future = widget.load?.call(date) ?? _load(date);
  }

  Future<BandDay> _load(String selected) async {
    final repo = context.read<AppState>().repo;
    if (repo == null) throw StateError('Band repository unavailable');
    return readBandDay(repo, selected);
  }

  @override
  void reload() => setState(_request);
  void _select(String day) {
    date = day;
    reload();
  }

  Future<void> _calendar() async {
    final result = await pickDate(
      context: context,
      initialDate: DateTime.parse(date),
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (mounted && result != null) _select(dayLabelOf(result));
  }

  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    final p = P.of(context);
    return appleSubPage(
      context,
      de ? 'Dein Band' : 'Your band',
      [
        Row(
          children: [
            IconButton(
              tooltip: de ? 'Vorheriger Tag' : 'Previous day',
              onPressed: date == '2000-01-01'
                  ? null
                  : () => _select(dayLabelBefore(date, 1)!),
              icon: const Icon(LucideIcons.chevronLeft),
            ),
            Expanded(
              child: TextButton(
                onPressed: _calendar,
                child: Text(
                  MaterialLocalizations.of(
                    context,
                  ).formatMediumDate(DateTime.parse(date)),
                  style: F.head.copyWith(color: p.ink),
                ),
              ),
            ),
            IconButton(
              tooltip: de ? 'Nächster Tag' : 'Next day',
              onPressed: date.compareTo(todayLabel()) >= 0
                  ? null
                  : () => _select(dayLabelBefore(date, -1)!),
              icon: const Icon(LucideIcons.chevronRight),
            ),
          ],
        ),
        StudioTabs(
          de
              ? ['Tagesstress', 'Schlafleistung']
              : ['Day stress', 'Sleep performance'],
          night ? 1 : 0,
          (i) => setState(() {
            night = i == 1;
            first = span = 0;
            pick = null;
          }),
          accent: night ? C.cardio : C.domMove,
        ),
        const SizedBox(height: S.x3),
        FutureBuilder<BandDay>(
          future: future,
          builder: (_, shot) {
            if (shot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator.adaptive());
            }
            if (shot.hasError) {
              return TextButton(
                onPressed: reload,
                child: Text(
                  de ? 'Banddaten erneut laden' : 'Retry loading band data',
                ),
              );
            }
            final data = shot.requireData;
            final sleep = data.sleep;
            final all = night ? data.night : data.day;
            final windows = span == 0
                ? all
                : all.skip(first).take(span).toList();
            final available = all.any((w) => w.value != null);
            final valid = windows.where((w) => w.value != null).length;
            final at = pick ?? windows.lastIndexWhere((w) => w.value != null);
            void zoom(int count, int anchor) {
              setState(() {
                span = count;
                first = count == 0
                    ? 0
                    : (anchor - count ~/ 2).clamp(0, all.length - count);
                pick = anchor - first;
              });
            }

            String time(int t) {
              final local = DateTime.fromMillisecondsSinceEpoch(t * 1000);
              return MaterialLocalizations.of(context).formatTimeOfDay(
                TimeOfDay.fromDateTime(local),
                alwaysUse24HourFormat: true,
              );
            }

            String read(int i) {
              final w = windows[i], v = w.value;
              final level = switch (v?.level) {
                'low' => de ? 'niedrig' : 'low',
                'normal' => 'normal',
                'elevated' => de ? 'erhöht' : 'elevated',
                'high' => de ? 'hoch' : 'high',
                _ => '—',
              };
              return '${time(w.start)} · ${v == null ? "—" : "${v.si.round()} SI · $level"}';
            }

            String pct(double? v) => v == null ? '—' : '${v.round()} %';
            final tint = p.on(night ? C.cardio : C.domMove);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (night) ...[
                  Surface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          de
                              ? 'Schlafleistung · Edge'
                              : 'Sleep performance · Edge',
                          style: F.head.copyWith(color: p.ink),
                        ),
                        Text(
                          pct(sleep.performance),
                          style: F.n48.copyWith(color: p.ink),
                        ),
                        for (final (label, value) in [
                          (
                            de ? 'Bedarf gedeckt' : 'Sleep need met',
                            sleep.need,
                          ),
                          (de ? 'Effizienz' : 'Efficiency', sleep.efficiency),
                          (
                            de
                                ? 'Rhythmus zur Vornacht'
                                : 'Previous night agreement',
                            sleep.agreement,
                          ),
                          (
                            de
                                ? 'Zeit ohne hohen Stress'
                                : 'Time below high stress',
                            sleep.calm,
                          ),
                        ]) ...[
                          const SizedBox(height: S.x2),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  label,
                                  style: F.subhead.copyWith(color: p.ink2),
                                ),
                              ),
                              Text(
                                pct(value),
                                style: F.subhead.copyWith(color: p.ink),
                              ),
                            ],
                          ),
                          const SizedBox(height: S.x1),
                          ClipRRect(
                            borderRadius: R.rLg,
                            child: ExcludeSemantics(
                              child: LinearProgressIndicator(
                                value: (value ?? 0) / 100,
                                color: value == null ? p.track : tint,
                                backgroundColor: p.track,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: S.x3),
                        Text(
                          de
                              ? 'Experimentelle Schätzung. Alle vier Anteile zählen gleich im geometrischen Mittel. Der Rhythmus vergleicht Schlaf- und Wachzeiten mit der Vornacht.'
                              : 'Experimental estimate. All four components have equal weight in the geometric mean. Rhythm compares sleep and wake times with the previous night.',
                          style: F.cap.copyWith(color: p.ink2),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: S.x3),
                ],
                Surface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        de ? 'Stress in Ruhe' : 'Resting stress',
                        style: F.head.copyWith(color: p.ink),
                      ),
                      if (available && all.length > 12)
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (final count in [
                              0,
                              if (all.length > 72) 72,
                              12,
                            ])
                              TextButton(
                                onPressed: () =>
                                    zoom(count, first + (at < 0 ? 0 : at)),
                                child: Text(
                                  count == 0
                                      ? (de ? 'Alles' : 'All')
                                      : '${count ~/ 12} h',
                                  style: F.subhead.copyWith(
                                    color: span == count ? tint : p.ink2,
                                  ),
                                ),
                              ),
                            if (span > 0) ...[
                              IconButton(
                                tooltip: de ? 'Früher' : 'Earlier',
                                onPressed: first == 0
                                    ? null
                                    : () => zoom(
                                        span,
                                        first - span ~/ 2 < 0
                                            ? 0
                                            : first - span ~/ 2,
                                      ),
                                icon: const Icon(LucideIcons.chevronLeft),
                              ),
                              IconButton(
                                tooltip: de ? 'Später' : 'Later',
                                onPressed: first + span >= all.length
                                    ? null
                                    : () => zoom(
                                        span,
                                        (first + span + span ~/ 2).clamp(
                                          0,
                                          all.length - 1,
                                        ),
                                      ),
                                icon: const Icon(LucideIcons.chevronRight),
                              ),
                            ],
                          ],
                        ),
                      if (valid > 0) ...[
                        Text(read(at), style: F.t2.copyWith(color: p.ink)),
                        const SizedBox(height: S.x2),
                        Scrubber(
                          label: de ? 'Stressindex' : 'Stress index',
                          value:
                              at /
                              (windows.length > 1 ? windows.length - 1 : 1),
                          step:
                              1 / (windows.length > 1 ? windows.length - 1 : 1),
                          describe: (f) =>
                              read((f * (windows.length - 1)).round()),
                          onChanged: (f) => setState(
                            () => pick = (f * (windows.length - 1)).round(),
                          ),
                          child: SizedBox(
                            height: 104,
                            child: CustomPaint(
                              painter: _Bars(windows, at, p, tint),
                            ),
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (final t in [
                              windows.first.start,
                              windows.last.start + 300,
                            ])
                              Text(
                                time(t),
                                style: F.cap.copyWith(color: p.ink2),
                              ),
                          ],
                        ),
                      ] else
                        Text(
                          de
                              ? 'Noch keine auswertbaren Ruhephasen.'
                              : 'No usable resting periods yet.',
                          style: F.body.copyWith(color: p.ink2),
                        ),
                      const SizedBox(height: S.x3),
                      Text(
                        '${valid * 5} / ${night && span == 0 ? (sleep.seconds / 60).round() : windows.length * 5} min · ${de ? "auswertbar" : "usable"}',
                        style: F.subhead.copyWith(color: p.ink),
                      ),
                      if (valid > 0)
                        Wrap(
                          spacing: S.x3,
                          runSpacing: S.x1,
                          children: [
                            for (final (id, title) in [
                              ('low', de ? 'Niedrig' : 'Low'),
                              ('normal', 'Normal'),
                              ('elevated', de ? 'Erhöht' : 'Elevated'),
                              ('high', de ? 'Hoch' : 'High'),
                            ])
                              Text(
                                '$title · ${windows.where((w) => w.value?.level == id).length * 5} min',
                                style: F.cap.copyWith(color: p.ink2),
                              ),
                          ],
                        ),
                      if (night)
                        Text(
                          '${de ? "Hoher Stress in der Nacht" : "Overnight high stress"} · ${pct(sleep.calm == null ? null : 100 - sleep.calm!)}',
                          style: F.subhead.copyWith(color: p.ink),
                        ),
                      const SizedBox(height: S.x2),
                      Text(
                        de
                            ? 'Baevsky-Index (SI) · je 5 Minuten. Die Balken zeigen die Stufen niedrig, normal, erhöht und hoch. Bewegung, Training und Messlücken bleiben frei.'
                            : 'Baevsky index (SI) · every 5 minutes. Bar heights indicate low, normal, elevated and high. Motion, workouts and gaps stay blank.',
                        style: F.cap.copyWith(color: p.ink2),
                      ),
                      if (night)
                        Text(
                          de
                              ? 'Der Anteil bezieht sich auf die auswertbare Zeit im Schlafzeitfenster. Er braucht mindestens 60 Minuten und 80 % Abdeckung.'
                              : 'The percentage is based on usable time within the sleep window. It needs at least 60 minutes and 80% coverage.',
                          style: F.cap.copyWith(color: p.ink2),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: S.x3),
                Text(
                  de
                      ? 'Edge schätzt körperliche Anspannung aus Pulsabständen nach dem Synchronisieren. Das erlaubt keine Aussage über psychischen Stress. Die WHOOP-Skala ist separat.'
                      : 'Edge estimates physical tension from pulse intervals after sync. It cannot identify psychological stress. The WHOOP scale is separate.',
                  style: F.cap.copyWith(color: p.ink2),
                ),
              ],
            );
          },
        ),
      ],
      trailing: IconButton(
        tooltip: de ? 'Aktualisieren' : 'Refresh',
        onPressed: reload,
        icon: const Icon(LucideIcons.refreshCw),
      ),
    );
  }
}

class _Bars extends CustomPainter implements GuidePlot {
  final List<BandWindow> points;
  final int selected;
  final P p;
  final Color tint;
  _Bars(this.points, this.selected, this.p, this.tint);
  @override
  Color get guideLineColor => tint;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = p.track
      ..strokeWidth = .5;
    for (var j = 1; j <= 4; j++) {
      final y = j * size.height / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
    final w = size.width / points.length;
    for (var i = 0; i < points.length; i++) {
      final h = switch (points[i].value?.level) {
        'low' => 1,
        'normal' => 2,
        'elevated' => 3,
        'high' => 4,
        _ => 0,
      };
      if (i == selected) {
        canvas.drawRect(
          Rect.fromLTWH(i * w, 0, w, size.height),
          paint..color = p.ink.withValues(alpha: .24),
        );
      }
      if (h == 0) continue;
      canvas.drawRect(
        Rect.fromLTWH(
          i * w,
          size.height * (1 - h / 4),
          w * .88,
          size.height * h / 4,
        ),
        paint
          ..color = i == selected
              ? p.ink
              : tint.withValues(alpha: .4 + .15 * h),
      );
    }
  }

  @override
  bool shouldRepaint(_Bars old) =>
      old.points != points ||
      old.selected != selected ||
      old.tint != tint ||
      old.p != p;
}
