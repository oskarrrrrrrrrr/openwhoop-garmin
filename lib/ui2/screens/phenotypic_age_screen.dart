import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show MaterialLocalizations;
import 'package:openstrap_analytics/edge.dart';

import '../../data/day_label.dart';
import '../../data/phenotypic_panel.dart';
import '../../l10n/decimal_text.dart';
import '../ui2.dart';

part 'phenotypic_age_entry.dart';

class PhenoAgeLink extends StatelessWidget {
  const PhenoAgeLink({super.key});

  @override
  Widget build(BuildContext context) => LinkRow(
    Localizations.localeOf(context).languageCode == 'de'
        ? 'PhenoAge aus Laborwerten'
        : 'PhenoAge from lab results',
    key: const ValueKey('healthspan-phenoage'),
    icon: CupertinoIcons.drop,
    onTap: () => Navigator.of(
      context,
    ).push(CupertinoPageRoute<void>(builder: (_) => const PhenoAgeScreen())),
  );
}

class PhenoAgeScreen extends StatefulWidget {
  const PhenoAgeScreen({super.key});

  @override
  State<PhenoAgeScreen> createState() => _PhenoAgeScreenState();
}

class _PhenoAgeScreenState extends State<PhenoAgeScreen> {
  late Future<List<PhenotypicPanel>> panels = PhenotypicPanel.load();
  bool get de => Localizations.localeOf(context).languageCode == 'de';
  String date(PhenotypicPanel panel) => MaterialLocalizations.of(
    context,
  ).formatShortDate(DateTime.parse(panel.date));
  String format(double v) => displayFixed(v, 1, locale: de ? 'de' : 'en');
  String get years => de ? 'Jahre' : 'years';

  Future<void> edit(PhenotypicPanel panel) async {
    if (panel.ambiguous) {
      await showCupertinoDialog<void>(
        context: context,
        builder: (c) => CupertinoAlertDialog(
          title: Text(date(panel)),
          content: Text(status(panel)),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(c),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    await Navigator.of(
      context,
    ).push(CupertinoPageRoute<void>(builder: (_) => _PanelEntry(panel)));
    if (!mounted) return;
    final next = PhenotypicPanel.load();
    setState(() {
      panels = next;
    });
  }

  Future<void> add(List<PhenotypicPanel> all) async {
    final now = DateTime.now();
    final day = await pickDate(
      context: context,
      initialDate: now,
      firstDate: DateTime(1900),
      lastDate: now,
      helpText: de ? 'Datum der Blutentnahme' : 'Blood draw date',
    );
    if (!mounted || day == null) return;
    final id = dayLabelOf(day);
    await edit(
      all.firstWhere(
        (p) => p.date == id,
        orElse: () => PhenotypicPanel.empty(id),
      ),
    );
  }

  String status(PhenotypicPanel panel) {
    if (panel.ambiguous) {
      return de
          ? 'CRP und hs-CRP am selben Tag. Prüfe beide Einträge im Bereich Labor.'
          : 'CRP and hs-CRP on this date. Check both records in Labs.';
    }
    if (!panel.complete) {
      return [
        if (panel.invalid.isNotEmpty)
          de ? 'Wert oder Einheit prüfen' : 'Check value or unit',
        if (panel.missing.isNotEmpty)
          panel.missing.length == 1
              ? (de
                    ? '${panel.missing.single.label(de)} fehlt'
                    : 'Missing ${panel.missing.single.label(de)}')
              : de
              ? '${panel.missing.length} Angaben fehlen'
              : '${panel.missing.length} inputs missing',
      ].join(' · ');
    }
    if (!panel.confirmed) {
      return de ? 'Blutentnahme bestätigen' : 'Confirm blood draw';
    }
    return de ? 'Außerhalb des Anzeigebereichs' : 'Outside display range';
  }

  Widget trend(List<PhenotypicPanel> valid) {
    final p = P.of(context);
    final latest = valid.first;
    final prior = valid[1];
    final change = latest.estimate! - prior.estimate!;
    // Keep comparisons within the most recent comparable series. Older
    // results remain accessible by date below the chart.
    final series = [latest];
    for (final panel in valid.skip(1)) {
      if (panel.hs != latest.hs ||
          !compatibleDrawAges(
            DateTime.parse(panel.date),
            panel.readings[PhenoInput.age]!.value,
            DateTime.parse(series.last.date),
            series.last.readings[PhenoInput.age]!.value,
          )) {
        break;
      }
      series.add(panel);
    }
    final values = [for (final panel in series.reversed) panel.estimate!];
    final axis = AxisSpec.of(values, format: format, step: 1)!;
    final start = DateTime.parse(series.last.date);
    int offset(PhenotypicPanel panel) =>
        calendarDaysBetween(start, DateTime.parse(panel.date));
    final days = offset(latest);
    final possible = series.length > 1;
    final delta = change.abs() < .05
        ? format(0)
        : '${change > 0 ? "+" : ""}${format(change)}';
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${date(latest)} · ${format(latest.estimate!)} $years',
            style: F.t2.copyWith(color: p.ink),
          ),
          Text(
            !possible && latest.hs == prior.hs
                ? (de
                      ? 'Altersangaben passen nicht zu den Daten. Bitte prüfen.'
                      : 'Check ages against the draw dates.')
                : latest.hs != prior.hs
                ? (de
                      ? 'CRP-Test gewechselt · Kein Vergleich'
                      : 'CRP assay changed · No comparison')
                : (de
                      ? '$delta Jahre seit ${date(prior)}'
                      : '$delta years since ${date(prior)}'),
            key: const ValueKey('pheno-change'),
            style: F.body.copyWith(color: p.ink2),
          ),
          const SizedBox(height: S.x3),
          if (possible)
            ChartFrame(
              title: de ? 'Verlauf' : 'Trend',
              unit: years,
              series: values,
              yAxis: axis,
              xLabels: [date(series.last), date(latest)],
              wrapXLabels: true,
              footnote: de
                  ? 'Jeder Punkt steht für eine Blutentnahme. Abstände zeigen die verstrichene Zeit.'
                  : 'Each dot represents one blood draw. Spacing shows elapsed time.',
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final panel in series)
                    Align(
                      alignment: Alignment(
                        2 * offset(panel) / days - 1,
                        1 - 2 * axis.t(panel.estimate!),
                      ),
                      child: FractionalTranslation(
                        translation: Offset(
                          offset(panel) / days - .5,
                          .5 - axis.t(panel.estimate!),
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: p.on(C.teal),
                            shape: BoxShape.circle,
                          ),
                          child: const SizedBox.square(dimension: S.x2),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final hint = F.subhead.copyWith(color: p.ink2);
    return FutureBuilder(
      future: panels,
      builder: (context, snapshot) {
        final all = snapshot.data ?? const <PhenotypicPanel>[];
        final valid = all.where((panel) => panel.estimate != null).toList();
        return appleSubPage(context, 'PhenoAge', [
          Text(
            de ? 'Phänotypisches Alter' : 'Phenotypic age',
            style: F.t2.copyWith(color: p.ink),
          ),
          Text(
            de
                ? 'Das Modell von Levine schätzt aus neun Laborwerten und deinem damaligen Alter einen Vergleichswert in Jahren. Er ist unabhängig von WHOOP Age und sagt nichts über dein Alterungstempo aus.'
                : 'Levine’s model uses nine lab results and your age at the draw to estimate a comparison age in years. It is independent of WHOOP Age and does not measure your pace of aging.',
            style: hint,
          ),
          const SizedBox(height: S.x3),
          if (snapshot.connectionState != ConnectionState.done)
            const CupertinoActivityIndicator()
          else if (snapshot.hasError)
            LinkRow(
              de ? 'Ladefehler · Erneut versuchen' : 'Load failed · Retry',
              onTap: () {
                final next = PhenotypicPanel.load();
                setState(() {
                  panels = next;
                });
              },
            )
          else ...[
            if (valid.length >= 2)
              trend(valid)
            else if (valid.isNotEmpty)
              Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(date(valid.first), style: hint),
                    Text(
                      '${format(valid.first.estimate!)} $years',
                      style: F.t1.copyWith(color: p.ink),
                    ),
                    Text(
                      de
                          ? 'Ein zweiter bestätigter Befund ermöglicht den Vergleich.'
                          : 'Confirm a second panel to see a change.',
                      style: hint,
                    ),
                  ],
                ),
              )
            else
              Text(
                de
                    ? 'Noch keine Schätzung. Du brauchst einen vollständigen Nüchternbefund aus einer Blutentnahme im Alter von 20–84 Jahren.'
                    : 'No estimate yet. Use a complete fasting panel from a single blood draw at age 20–84.',
                style: F.head.copyWith(color: p.ink),
              ),
            const SizedBox(height: S.x3),
            LinkRow(
              de ? 'Laborwerte eintragen' : 'Enter lab results',
              key: const ValueKey('pheno-add'),
              icon: CupertinoIcons.add,
              onTap: () => add(all),
            ),
            if (all.isNotEmpty) ...[
              const SizedBox(height: S.x4),
              Text(
                de ? 'Befunde prüfen und bearbeiten' : 'Review and edit panels',
                style: F.head.copyWith(color: p.ink),
              ),
              for (final panel in all)
                Padding(
                  padding: const EdgeInsets.only(top: S.x2),
                  child: LinkRow(
                    '${date(panel)} · ${panel.estimate == null ? status(panel) : "${format(panel.estimate!)} $years"}',
                    key: ValueKey('pheno-panel-${panel.date}'),
                    onTap: panel.ambiguous ? null : () => edit(panel),
                  ),
                ),
            ],
          ],
          const SizedBox(height: S.x4),
          Text(
            de ? 'Wie entsteht die Schätzung?' : 'How is it estimated?',
            style: F.head.copyWith(color: p.ink),
          ),
          Text(
            de
                ? 'Das Modell ordnet dein Laborprofil einem Alter mit vergleichbarem statistischem 10-Jahres-Sterberisiko in einer US-Studie zu. Das ist keine Diagnose oder persönliche Prognose. Auch akute Infekte können Werte verändern.'
                : 'The model matches your panel to an age with similar statistical 10-year mortality risk in a US study. This is not a diagnosis or personal prognosis. Acute illness can also affect results.',
            style: hint,
          ),
          const SizedBox(height: S.x2),
          Text(
            de
                ? 'Berechnung nur beim Öffnen, lokal auf diesem Gerät. CRP geht als natürlicher Logarithmus in mg/dL ein. Nur für 20–84 Jahre. Schätzungen bis 0 oder über 120 Jahre werden ausgeblendet.'
                : 'Calculated on demand on this device. CRP uses the natural log of its value in mg/dL. Ages 20–84 only. Estimates at or below 0 or above 120 years are hidden.',
            style: hint,
          ),
          const SizedBox(height: S.x2),
          Text(
            'Levine et al. (2018) · Supplement 1, S1\nDOI 10.18632/aging.101414\nLiu et al. (2018) · DOI 10.1371/journal.pmed.1002718',
            style: F.cap.copyWith(color: p.ink2),
          ),
        ], allowTitleWrap: true);
      },
    );
  }
}
