// The component gallery, and the one set of fixtures behind it.
//
// Two things live here, and the second is the reason for the first.
//
//   · [galleryCases] — every reusable component in lib/ui2, built once, with
//     a name. `test/ui2_component_sweep_test.dart` sweeps the same map, so
//     the screen on the phone and the sweep cannot describe two different
//     design systems.
//   · [GalleryScreen] — that map on a real device, at a real text scale, in
//     both themes. Every layout bug this project has shipped lived in one of
//     those two dimensions, and neither is visible on a laptop at 1.0×.
//
// The fixtures are deliberately the LONGEST realistic value for every slot,
// never the tidiest. Three shipped bugs — cards overflowing at 2.0×, a status
// row that fitted only the word "Connected", a greeting baked in the evening
// so the morning branch never rendered — were all invisible because the
// example was two characters long and the happy branch.
//
// Nothing here reads the database, the band or the repository: a gallery that
// needs data is a gallery nobody opens on a fresh install.

import 'dart:convert';
import '../screens/nutrition_overview.dart';
import '../screens/morning_briefing_card.dart';
import '../../ai/morning_briefing.dart';
import '../screens/fitness_age_card.dart';
import '../screens/sleep_regularity.dart';
import 'dart:math';

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';

import '../../coach/coach_engine.dart' show CoachSessionMeta;
import '../../data/day_label.dart';
import '../../ecg/ecg_controller.dart';
import '../../ecg/ecg_models.dart';
import '../../ecg/ecg_waveform_buffer.dart';
import '../../data/journal_fields.dart';
import '../../data/med_store.dart';
import '../../data/nutrition_store.dart';
import '../../ai/nightly_sweep.dart' show SweepFinding;
import '../../compute/findings.dart';
import '../../models/metric.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/decimal_text.dart';
import '../../l10n/date_text.dart';
import '../../l10n/display_text.dart';
import '../../models/activity_suggestion.dart';
import '../../state/units_controller.dart';
import '../screens/detected_activities.dart';
import '../guides/help_entry.dart';
import '../screens/start_card.dart';
import '../screens/calendar_week_chart.dart';
import '../screens/night_signal_charts.dart';
import '../screens/slot_scrub.dart';
import '../screens/whoop_band_card.dart';
import '../screens/coach_interactive_view.dart' show CoachInteractive;
import '../screens/whoop_screenshot.dart';
import '../screens/phenotypic_age_screen.dart';
import '../activity/growth_review.dart';
import '../activity/growth_plan.dart' show GymFocus;
import '../activity/growth_week.dart';
import '../activity/growth_review_card.dart';
import '../activity/growth_week_card.dart';
import '../activity/strength_agenda.dart';
import '../activity/catalogue.dart';
import '../activity/live.dart';
import '../activity/live_set_table.dart';
import '../activity/exercise_history.dart';
import '../activity/picker.dart' show ActivityPicker, ActivityRow;
import '../activity/poster.dart'
    show PosterCard, PosterFormat, PosterStatRow, kPosterMapH, kPosterMapW;
import '../activity/setup.dart' show ActivitySetup;
import '../activity/tiles.dart';
import '../pairing/whoop_firmware_warning.dart';
import '../activity/share.dart' show ShareSheet, shareOrigin;
import '../activity/summary.dart' hide clock;
import '../onboarding/welcome.dart' show ImportOutcome, ImportReport;
// Screens are deliberately not re-exported from the ui2 barrel (see the
// barrel test), so their components are imported by path.
import '../screens/garmin_today_cards.dart';
import '../screens/screens.dart';
import '../ui2.dart';
import '../koerper_check/koerper_check_card.dart';
import '../koerper_check/koerper_check_detail.dart';
import '../koerper_check/koerper_check_view_data.dart';
import 'devices.dart';
import 'profile.dart';
import 'wearable_numbers.dart';

/// A deterministic series — a gallery cannot depend on random data.
final _series =
    List<double>.generate(24, (i) => 52 + (i * 37 % 23) - (i % 5) * 2.0);

final _hrvPreview = <double>[..._series, 64];
const _bandedRhr = <double>[55, 53, 56, 55, 54, 57, 55, 58, 61];

/// The four answers [trendOf] can give: a move clear of its own noise in
/// either direction, a move inside it, and a series too short to compare at
/// all. [_falling] is [_rising] backwards — without it no fixture in this
/// gallery ever produced `Trend.falling`, so the down arrow was the one glyph
/// in the trailing slot nobody could look at.
const _rising = <double?>[50, 51, 50, 52, 51, 53, 58, 59, 60];
const _falling = <double?>[60, 59, 58, 53, 51, 52, 50, 51, 50];
const _koerperRhr = KoerperSignalView(
  signal: KoerperSignalKind.restingHr,
  state: KoerperSignalStateView.evaluated,
  value: 61,
  baseline: 52,
  rangeLow: 48,
  rangeHigh: 56,
  deviation: 3.9,
  outside: true,
  series: [52, 51, 53, 52, null, 50, 52, 53, 51, 52, 54, 52, 58, 61],
);
const _koerperSignals = [
  KoerperSignalView(
    signal: KoerperSignalKind.respRate,
    state: KoerperSignalStateView.evaluated,
    value: 16.9,
    baseline: 14.3,
    rangeLow: 13.6,
    rangeHigh: 15.1,
    deviation: 4.1,
    outside: true,
    series: [14.2, 14.4, 14.1, 14.3, 14.5, 14.2, null, 14.3, 14.4, 14.1, 14.6, 14.3, 16.2, 16.9],
  ),
  _koerperRhr,
  KoerperSignalView(
    signal: KoerperSignalKind.skinTemp,
    state: KoerperSignalStateView.evaluated,
    value: .4,
    baseline: 0,
    rangeLow: -.3,
    rangeHigh: .3,
    deviation: 2.2,
    series: [0, .1, -.1, 0, .2, 0, -.1, .1, 0, -.2, .1, 0, .3, .4],
  ),
  KoerperSignalView(
    signal: KoerperSignalKind.hrv,
    state: KoerperSignalStateView.evaluated,
    value: 44,
    baseline: 55,
    rangeLow: 42,
    rangeHigh: 68,
    deviation: 1.6,
    series: [56, 54, 58, 55, 53, 57, 55, 54, 56, 52, 55, 57, 47, 44],
  ),
  KoerperSignalView(signal: KoerperSignalKind.spo2, state: KoerperSignalStateView.missing),
];
const _koerperReasons = [
  KoerperReasonView(
      signal: KoerperSignalKind.respRate, kind: KoerperReasonKindView.outside, delta: 2.6, nights: 2),
  KoerperReasonView(
      signal: KoerperSignalKind.restingHr, kind: KoerperReasonKindView.outside, delta: 9, nights: 2),
];
const _koerperRed = KoerperCheckViewData(
  date: '2026-12-14',
  light: KoerperLightView.red,
  signals: _koerperSignals,
  reasons: _koerperReasons,
  confidence: KoerperConfidenceView.high,
  learningNights: 28,
);
const _koerperDamped = KoerperCheckViewData(
  date: '2026-12-14',
  light: KoerperLightView.yellow,
  signals: _koerperSignals,
  reasons: _koerperReasons,
  likelyCause: KoerperCauseView.timeZoneChange,
  confounders: [KoerperCauseView.timeZoneChange],
  damped: true,
  confidence: KoerperConfidenceView.medium,
  learningNights: 28,
);
const _koerperGreen = KoerperCheckViewData(
  date: '2026-12-14',
  light: KoerperLightView.green,
  signals: [
    KoerperSignalView(
        signal: KoerperSignalKind.respRate, state: KoerperSignalStateView.evaluated,
        value: 14.2, baseline: 14.3, rangeLow: 13.6, rangeHigh: 15.1, deviation: -.2),
    KoerperSignalView(
        signal: KoerperSignalKind.restingHr, state: KoerperSignalStateView.evaluated,
        value: 51, baseline: 52, rangeLow: 48, rangeHigh: 56, deviation: -.4),
    KoerperSignalView(
        signal: KoerperSignalKind.skinTemp, state: KoerperSignalStateView.evaluated,
        value: .1, baseline: 0, rangeLow: -.3, rangeHigh: .3, deviation: .5),
    KoerperSignalView(
        signal: KoerperSignalKind.hrv, state: KoerperSignalStateView.evaluated,
        value: 57, baseline: 55, rangeLow: 42, rangeHigh: 68, deviation: -.3),
    KoerperSignalView(signal: KoerperSignalKind.spo2, state: KoerperSignalStateView.missing),
  ],
  confidence: KoerperConfidenceView.high,
  learningNights: 28,
);
const _koerperLearning = KoerperCheckViewData(
  date: '2026-12-14',
  light: KoerperLightView.learning,
  signals: _koerperSignals,
  learningNights: 9,
);
const _flat = <double?>[50, 51, 50, 51, 50, 51, 50, 51, 50];
const _tooShort = <double?>[50, 51, 50];

// ── the three rings, in the four states a ring has ──
//
// Fed as HomeData through the SAME mapping the screen uses, so a state the
// gallery shows is a state the screen can actually produce. Hand-built ring
// objects would drift from it the first time the mapping changed.

/// All three measured. Sleep has a computed need behind it, so its ring has a
/// denominator that is the user's own rather than the hardcoded 480.
const _ringsMeasured = HomeData(
  dayId: '2026-08-16',
  readiness: Metric(value: 72, confidence: .8, tier: MetricTier.high),
  strain: Metric(value: 14.2, confidence: .6, tier: MetricTier.estimate),
  sleepMin: Metric(
      value: 465, unit: 'min', confidence: .8, tier: MetricTier.estimate),
  sleepNeedMin: Metric(
      value: 462, unit: 'min', confidence: .7, tier: MetricTier.estimate),
);

/// Recovery three nights into a fourteen-night baseline, and a real night with
/// nothing to measure it against.
const _ringsCalibrating = HomeData(
  dayId: '2026-08-16',
  readiness: Metric(note: 'need_baseline:have=3,need=14'),
  strain: Metric(value: 9.8, confidence: .6, tier: MetricTier.estimate),
  sleepMin: Metric(
      value: 401, unit: 'min', confidence: .8, tier: MetricTier.estimate),
);

/// Nothing measured, three different reasons: one the pipeline named, one it
/// named differently, and one nothing said anything about at all.
const _ringsAbsent = HomeData(
  dayId: '2026-08-16',
  readiness: Metric(note: 'need_input:name=nn_beats,have=0,need=1'),
  strain: Metric(note: 'need_input:name=today_activity'),
  sleepMin: Metric(),
);

/// Newest first, the shape `availableDays()` returns. Today leads it so the
/// stepper's "Today" state can be photographed; the rest are FIXED dates,
/// because a case whose label is `DateTime.now()` changes tomorrow morning.
final _navDays = [
  todayLabel(),
  '2026-05-20',
  '2026-05-19',
  '2026-05-18',
  '2026-05-17',
];

const _night = <SleepStage>[
  ...[SleepStage.awake, SleepStage.light, SleepStage.light, SleepStage.deep],
  ...[SleepStage.deep, SleepStage.light, SleepStage.rem, SleepStage.light],
  ...[SleepStage.deep, SleepStage.light, SleepStage.rem, SleepStage.awake],
  ...[SleepStage.light, SleepStage.rem, SleepStage.light, SleepStage.awake],
];

const _growthReview = GrowthReview(
  lifts: {}, energy: NutrientMean(2300, 5, 0), protein: NutrientMean(120, 5, 0),
);

AppLocalizations _galleryStrings(BuildContext c) =>
    AppLocalizations.of(c) ?? lookupAppLocalizations(const Locale('en'));

String _galleryTempDelta(double value, UnitsController? units, String locale) =>
    displayFixed(units?.tempDeltaValue(value) ?? value, 1, locale: locale);

Widget _galleryWeightGoal(double current, double target, double weeklyRate) =>
    Builder(builder: (c) {
      final l = _galleryStrings(c);
      final u = unitsOf(c);
      String weight(double kg, {bool rate = false}) {
        final pattern = NumberFormat(rate ? '0.##' : '0.#', l.localeName);
        final amount = pattern.format(u?.weightValue(kg) ?? kg);
        return "$amount ${uiText(c, u?.weightUnit ?? 'kg')}";
      }
      final magnitude = weight(weeklyRate.abs(), rate: true);
      final change = weeklyRate == 0 ? magnitude : signed(weeklyRate, magnitude);
      return GoalTrajectory(l.healthTypeWeight, weight(current), weight(target),
          l.galleryWeeklyRate(change), null, C.teal,
          rateDown: weeklyRate == 0 ? null : weeklyRate < 0);
    });

String _galleryDay(BuildContext c, int month, int day) =>
    MaterialLocalizations.of(c).formatShortMonthDay(DateTime(2026, month, day));

Widget _syntheticExample(BuildContext c, Widget child) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_galleryStrings(c).gallerySyntheticExample,
            style: F.cap.copyWith(color: P.of(c).ink2)),
        const SizedBox(height: S.x2),
        child,
      ],
    );

Widget _sleepRecordCount(int have, int total) => Builder(
      builder: (context) => Consistency(
        have,
        total,
        AppLocalizations.of(context)?.consistencySleepRecord ?? 'Complete sleep record',
        C.domHealth,
        unit: ConsistencyUnit.nights,
      ),
    );

/// Everything, in the order the gallery lists it.
Map<String, Widget> galleryCases() => {...componentCases(), ...extraCases()};

/// The components. Listed separately from [extraCases], the primitives and
/// painters, so the gallery screen can show them as their own scroll.
Map<String, Widget> componentCases() => {
      // The one number the whole app is judged by, and the picture the app
      // leaves someone else's phone. Both are photographed rather than merely
      // swept: they are the two components a regression would be noticed in
      // last and cost the most.
      'health_icon': const HealthIcon(LucideIcons.heartPulse, size: 32, color: C.domHealth),
      // Körper-Check: the compact row for a red night (two strong signals,
      // two nights), a green night, a damped yellow (time-zone change) and the
      // learning state; the red night expanded; and the detail route at a
      // fixed height because it is a Scaffold.
      'koerper_check_card': const KoerperCheckCard(data: _koerperRed, initiallyExpanded: false),
      'koerper_check_card_green': const KoerperCheckCard(data: _koerperGreen, initiallyExpanded: false),
      'koerper_check_card_damped': const KoerperCheckCard(data: _koerperDamped, initiallyExpanded: false),
      'koerper_check_card_learning': const KoerperCheckCard(data: _koerperLearning, initiallyExpanded: false),
      'koerper_check_card_expanded': const KoerperCheckCard(data: _koerperRed, initiallyExpanded: true),
      'koerper_traffic_light': const Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        KoerperTrafficLight(light: KoerperLightView.learning),
        KoerperTrafficLight(light: KoerperLightView.green),
        KoerperTrafficLight(light: KoerperLightView.yellow, damped: true),
        KoerperTrafficLight(light: KoerperLightView.red),
      ]),
      'koerper_signal_row': const Column(children: [
        KoerperSignalRow(kind: KoerperSignalKind.restingHr, signal: _koerperRhr),
        KoerperSignalRow(kind: KoerperSignalKind.spo2),
      ]),
      'koerper_check_detail': const SizedBox(
          height: 1400, child: KoerperCheckDetail(data: _koerperRed)),
      'choice': Builder(builder: (c) {
        final l = _galleryStrings(c);
        var easy = false;
        return StatefulBuilder(builder: (c, update) => Wrap(spacing: S.x2, children: [
          for (final (isEasy, label) in [(false, l.galleryRegularSession), (true, l.growthEasy)])
            HealthChoice(label: Text(label), selected: easy == isEasy,
                onSelected: (_) => update(() => easy = isEasy)),
        ]));
      }),
      'system_control': Builder(builder: (c) => SizedBox(height: S.tap + 4, child:
          SystemControls.enabled(c) ? SystemControl.segments(titles: const ['Day', 'Week'],
              index: 0, onActivate: (_) {}) : SubTabs(const ['Day', 'Week'], 0, (_) {}))),
      'system_symbol': const SystemSymbol('heart.fill', LucideIcons.heart, color: C.domHealth),
      'start_workout': StartCard(label: 'Start a workout', count: 71,
          noun: 'activities', accent: C.domMove, icon: LucideIcons.dumbbell, onTap: () {}),
      'growth_week': const GrowthWeekCard(history: GrowthWeek(2, 4, 0, {}),
          plan: WeekPrescription(2, {}, {}), review: _growthReview),
      'growth_review': Builder(builder: (c) {
        DayFeeling? feeling;
        var applied = false;
        return StatefulBuilder(builder: (c, update) => GrowthReviewCard(
          review: _growthReview,
          advice: _growthReview.advice(const [], GymFocus.balanced, 3, feeling),
          plan: const [], feeling: feeling, applied: applied, failed: false,
          onRetry: () {}, onNutrition: () {},
          onFeeling: (next) => update(() => feeling = next),
          onApply: (next) => update(() => applied = next),
        ));
      }),
      'strength_agenda': const StrengthAgenda(targets: {'bench_press': 3},
          adjusted: {}, history: {}, loading: false),
      'band_day_details': BandDayDetails(day: '2026-08-16',
          values: const {'rmssd': 42}, previous: null, onDay: (_) {}),
      'rings': const RingTrio(d: _ringsMeasured),
      // The two states that decide whether the trio is honest, in one picture:
      // recovery still filling its baseline (progress, not a bad score), and a
      // real duration with no computed need to draw it against.
      'rings_calibrating': const RingTrio(d: _ringsCalibrating),
      // All three empty. Each one says the absence in words where the number
      // goes and carries the PIPELINE'S reason on the row that opens the
      // screen which can say more — including the one absence nothing
      // explained, which says exactly that.
      'rings_absent': const RingTrio(d: _ringsAbsent),
      // The ONE card, both faces: the map as the background, and a photograph
      // as the background with the route dissolved into its corner.
      'share_card': _shareCard(photo: false),
      'share_card_photo': _shareCard(photo: true),
      // The other destination. Same hero, same stats, a different shape —
      // shot because a 9:16 card is where the column's arithmetic has the
      // most room to go wrong, not because it is a different design.
      'share_card_story': _shareCard(photo: false, format: PosterFormat.story),
      // WHOOP MG ECG: the touch illustration frozen at one phase, the live
      // preview over a synthetic trace, the capture body mid-measurement, and
      // one history row. The synthetic trace is a gallery fixture, labelled
      // nowhere as a reading.
      'ecg_illustration': const EcgTouchIllustration(
          wrist: EcgWrist.right,
          t: .3,
          contact: true,
          semanticLabel: 'Illustration: the band on your wrist, and the thumb '
              'and index finger of your other hand touching its two metal sides.'),
      'ecg_preview': Builder(builder: (c) => EcgLivePreview(
          buffer: _ecgDemoBuffer(),
          scheduler: EcgPreviewScheduler(),
          label: AppLocalizations.of(c)?.ecgLivePreview ?? 'Live signal preview',
          unit: uiText(c, 'µV'))),
      'ecg_capture_body': EcgCaptureBody(
          state: const EcgCaptureState(
              phase: EcgCapturePhase.active, progress: 42, liveHr: 71),
          wrist: EcgWrist.right,
          phase: .3,
          live: _ecgDemoBuffer(),
          scheduler: EcgPreviewScheduler(),
          onRetry: () {},
          onTakeAnother: () {},
          onDone: () {},
          onView: () {},
      ),
      'ecg_reading_row': Surface(
          pad: EdgeInsets.zero,
          child: EcgReadingRow(reading: _ecgDemoReading, onTap: () {})),
      'whoop_firmware_warning': const WhoopFirmwareWarning(),
      'help_entry': const HelpEntry(topic: GuideTopic.today),
      'signal': const SignalCard(
          LucideIcons.heartPulse, C.blue, 'Resting heart rate', '52',
          unit: 'bpm', sub: '4 BELOW YOUR BASELINE'),
      // A REALISTIC value, not two characters. Every card below used to be
      // shot with '52' / '38 min' / '+6', and the 2.0x tier passed because of
      // it: with a duration or a thousands separator in the same slot, six
      // components overflowed at that scale.
      'progress': const ProgressCard(
          'Time asleep', '6h 38m', 'of 8h 00m', 398 / 480, C.domSleep,
          icon: LucideIcons.bedDouble),
      'trend': Builder(builder: (c) {
        final l = _galleryStrings(c);
        const previous = <double>[410, 425, 438, 413, 435, 429, 419,
            431, 417, 414, 434, 420, 428, 423];
        const latest = 462.0;
        final mean = previous.reduce((a, b) => a + b) / previous.length;
        final difference = latest - mean;
        return TrendCard('${l.healthTimeAsleep} · ${l.healthSubLastNight}',
            hm(latest, l), '', '+${l.supplementMinutesValue(difference.round().toString())}',
            '${l.galleryMean14Nights} · ${hm(mean, l)}', [...previous, latest], C.green,
            up: true, latest: latest, format: (v) => hm(v, l),
            dayOf: (i) => MaterialLocalizations.of(c).formatShortMonthDay(DateTime(2026, 8, 2 + i)));
      }),
      'insight': const InsightCard(
        'Your sleep debt cleared overnight',
        'Seven hours forty, the longest this week, and your heart rate '
            'settled forty minutes earlier than usual.',
        action: 'See the night',
      ),
      'action': const ActionCard('Charge the strap', '18% remaining',
          'Remind me', LucideIcons.batteryLow, C.orange),
      'status': const StatusCard(
        'No respiratory rate last night',
        'The strap was off your wrist between 01:10 and 06:40, so there was '
            'nothing to measure.',
        fix: 'How wear position affects this',
      ),
      'deep_dive': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final length = _hrvPreview.length;
        final lowest = _hrvPreview.indexOf(_hrvPreview.reduce(min)) + 1;
        return DeepDiveCard('${l.healthHeartRateVariability} · ${l.galleryNightLastReading}',
            _hrvPreview.last.round().toString(), 'ms', l.journalComposeSeeTheTrend, C.purple,
            preview: ChartFrame(
              title: l.gallerySyntheticExample, unit: 'ms',
              series: _hrvPreview, xLabels: ['1', '$length'],
              footnote: l.galleryLowestReading(lowest, length),
              height: 48,
              child: CustomPaint(size: Size.infinite, painter: LineChart(_hrvPreview, C.purple)),
            ));
      }),
      'metric_row': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final units = unitsOf(c);
        return Column(children: [
          MetricRow(LucideIcons.activity, C.green, l.healthRowHrv, '64',
              unit: 'ms', series: _rising, rising: Rising.good),
          MetricRow(LucideIcons.heart, C.red, l.healthRowRestingHr, '58',
              unit: 'bpm', series: _rising, rising: Rising.bad),
          MetricRow(LucideIcons.moon, C.indigo, l.wearableRowEfficiency, '84',
              unit: '%', series: _falling, rising: Rising.good),
          MetricRow(LucideIcons.thermometer, C.orange, l.healthRowSkinTemp,
              '+${_galleryTempDelta(.3, units, l.localeName)}',
              sub: l.healthVsOwnNights, unit: units?.tempUnit ?? '°C', series: _rising),
          MetricRow(LucideIcons.brain, C.purple, l.healthRowStress, '31',
              unit: '/100', series: _flat, rising: Rising.bad),
          MetricRow(LucideIcons.wind, C.teal, l.healthRowRespRate,
              displayFixed(14.2, 1, locale: l.localeName),
              unit: 'br/min', series: _tooShort),
          MetricRow(LucideIcons.flame, C.orange, l.homeActiveEnergy,
              grouped(2310, l.localeName), unit: 'kcal', status: l.nutritionOnTarget),
        ]);
      }),
      'inline_metrics': const InlineMetrics([
        ('ASLEEP', '7h 40m', C.blue),
        ('EFFICIENCY', '91%', C.green),
        ('AWAKE', '22m', C.orange),
      ]),
      'recommendation': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return Recommendation(l.galleryEasyDay, keepUnitsTogether(l.galleryEasyDayReason), '');
      }),
      'goal_trajectory': _galleryWeightGoal(78.4, 75, -.3),
      'observation': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final u = unitsOf(c);
        final delta = "${_galleryTempDelta(.4, u, l.localeName)} ${u?.tempUnit ?? '°C'}";
        return Observation(l.galleryRestingHrHeadline, l.galleryRestingHrDetail(delta),
            advice: l.galleryRestingHrAdvice);
      }),
      'consistency': _sleepRecordCount(18, 24),
      'pill_row': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final p = P.of(c);
        final ms = uiText(c, 'ms');
        return Surface(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: S.x2, runSpacing: S.x1, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(l.healthRowHrv, style: F.body.copyWith(color: p.ink)),
            Pill(l.homeCaloriesEstimated, C.yellow, icon: LucideIcons.circleDashed, wrap: true),
          ]),
          const SizedBox(height: S.x2),
          Text(l.driverAboveUsual(keepUnitsTogether('6 $ms')),
              style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600)),
          const SizedBox(height: S.x1),
          Text(l.galleryReference30Days(keepUnitsTogether('54 $ms')), style: F.cap.copyWith(color: p.ink2)),
        ]));
      }),
      'big_button': Builder(builder: (c) {
        final l = AppLocalizations.of(c);
        var dismissed = false;
        return StatefulBuilder(builder: (c, setState) => dismissed
            ? const SizedBox.shrink()
            : Column(children: [
                Text(l?.weekEmpty ?? 'No working sets scheduled for these exercises today.',
                    style: F.body.copyWith(color: P.of(c).ink2)),
                const SizedBox(height: S.x2),
                BigButton(l?.strengthStart ?? 'Start workout',
                    icon: LucideIcons.play, color: C.domMove),
                const SizedBox(height: S.x3),
                BigButton(l?.activitySummaryNotNow ?? 'Not now', color: C.domMove,
                    soft: true, onTap: () => setState(() => dismissed = true)),
              ]));
      }),
      'apple_segmented': StatefulBuilder(builder: (c, setState) => AppleSegmented(
          items: const ['Today', 'Week', 'Goals'], index: 0, onTap: (_) {})),
      'link_row': const LinkRow('Help and guides', icon: LucideIcons.circleHelp, onTap: _noop),
      // The coach's tappable answers: a row of chips and a stack of cards, the
      // longest labels the parser lets through, so the 3.1x sweep sees them.
      // The coach's morning briefing on Today: a model text and the rule
      // fallback with its badge, the longest copy the card carries.
      'morning_briefing': Column(children: [
        MorningBriefingCard(
          briefing: const MorningBriefing(
            day: '2026-03-14',
            text: 'You slept 6h 20m, short of your 8h need. Your recovery is '
                'good (72). A moderate session is fine (strain 8–12), '
                'bedtime 22:30.',
            source: MorningBriefingSource.model,
            facts: MorningFacts(date: '2026-03-14', sleepMin: 380, readiness: 72),
            lang: 'en',
          ),
          onAsk: (_) {},
        ),
        const SizedBox(height: S.x3),
        MorningBriefingCard(
          briefing: const MorningBriefing(
            day: '2026-03-14',
            text: 'You slept 7h 30m. Go by feel today and aim for bed around 23:00.',
            source: MorningBriefingSource.rules,
            facts: MorningFacts(date: '2026-03-14', sleepMin: 450),
            lang: 'en',
          ),
          onAsk: (_) {},
        ),
      ]),
      'coach_error': Column(children: [
        CoachErrorCard('Usage limit reached. Review your plan or this app’s limit in ChatGPT settings.', onModel: () {}, onSettings: () {}),
        CoachErrorCard('ChatGPT plan usage is unavailable right now. Try again later.', onSettings: () {}),
      ]),
      'coach_interactive': Column(children: [
        CoachInteractive(spec: const {
          'type': 'choices',
          'title': 'What should we look at?',
          'options': [
            {'label': 'Sleep this week', 'icon': 'moon'},
            {'label': 'Why is my recovery low today?', 'icon': 'heart'},
            'Plan tomorrow',
          ],
        }, onPick: (_) {}),
        CoachInteractive(spec: const {
          'type': 'cards',
          'cards': [
            {'title': 'Resting heart rate', 'value': '52 bpm', 'tone': 'good',
              'body': 'Two beats under your 30-day average.', 'icon': 'heart'},
            {'title': 'Sleep debt', 'value': '1 h 40 min', 'tone': 'warn',
              'body': 'Three short nights in a row.', 'icon': 'moon'},
          ],
        }, onPick: null),
      ]),
      // Past five destinations the row scrolls, with its edge hint.
      'sub_tabs_scrolling': SubTabs(
          const ['Day', 'Week', 'Month', 'Quarter', 'Year', 'All'], 0, (_) {},
          color: C.domHealth),
      'sub_tabs': SubTabs(
          const ['Today', 'Sleep', 'Recovery', 'Strain'], 1, (_) {},
          color: C.domHealth),
      // The three states a metric screen's per-device filter draws: a
      // selectable pill with real coverage, a selectable pill with no data in
      // the visible range, and an unavailable device beside its physical reason —
      // exercises the 3.1x/tap-floor sweep on the disabled path (M6 §7.2).
      'device_filter': Builder(builder: (c) {
        String? selected;
        return StatefulBuilder(builder: (c, setState) => DeviceFilter(
        options: [
          (deviceId: '', label: 'WHOOP 4.0', selectable: true, reason: null),
          (
            deviceId: 'ring-A1B2',
            label: 'Colmi R02',
            selectable: true,
            reason: AppLocalizations.of(c)?.deviceFilterNoDataInRange ?? 'no data in this range',
          ),
          (
            deviceId: 'ble_hrs-0a1b2c',
            label: AppLocalizations.of(c)?.galleryChestStrap ?? 'Chest strap',
            selectable: false,
            reason: AppLocalizations.of(c)?.missingSignalAccel1Hz ?? 'no accelerometer',
          ),
        ],
        selected: selected,
        onSelect: (device) => setState(() => selected = device),
        ));
      }),
      'nav_bar': const NavBar('Last night', sub: 'MON 14 AUG'),
      // The way into Profile from every tab's header. No AppState here, so
      // it draws the plain glyph rather than an initial.
      'profile_avatar': const ProfileAvatar(),
      'habit_answer': JournalHabitAnswer(label: 'Walked outdoors', value: 1, onChanged: (_) {}),
      'energy_review': const EnergyReviewCard((from: '2026-03-08', through: '2026-03-14',
        suggested: 2250, foodDays: 6, eaten: 2170, beforeDays: 4, beforeKg: 77.5,
        afterDays: 3, afterKg: 77.6)),
      'pheno_age_link': const PhenoAgeLink(),
      'whoop_screenshot': const WhoopScreenshotButton(ScreenshotKind.sleep, '2026-03-09', null),
      'studio_links': StudioDestinations(onSleep: () {}, onHealth: () {}),
      'studio_link': StudioLink('Weekly plan', LucideIcons.calendar, () {}),
      'studio_art': const StudioIllustration(StudioArt.calendar),
      'studio_tabs': StudioTabs(const ['Training','Nutrition','Cardio'], 0, (_) {}, accent:C.domMove),
      // The stepper every single-day screen wears. Shot mid-history, where
      // both arrows are live and the middle opens the calendar — the state a
      // user spends all their time in once there is more than a week on disk.
      'day_nav': DayNav(
          day: _navDays[2], days: _navDays, onDay: (_) {}),
      // The newest day: forward is dead, and the label reads Today rather than
      // a date. Both halves of that are the honesty — there is no day after
      // this one, and saying so beats a live arrow that does nothing.
      'day_nav_today': DayNav(
          day: _navDays.first, days: _navDays, onDay: (_) {}),
      'section': const Section('Recovery', StatusCard('Nothing yet today',
          'The first sync of the day has not landed.'),
          action: 'History'),
      ..._chartCases(),
      ..._coachFigureCases(),
      ..._nutritionAndWellnessCases(),
    };

/// The AI coach's figures. The model authors these specs, so the cases that
/// matter are the loose ones: a series with a hole in it, a table wider than the
/// screen, and a figure type the app does not draw. All three are things a model
/// will send, and all three used to be a grey JSON block in the transcript.
Map<String, Widget> _coachFigureCases() => {
  'coach_fig_line': Builder(builder: (c) {
    final l = _galleryStrings(c);
    return CoachFigure(spec: {
      'type': 'line',
      'title': '${l.healthRowHrv} · ${l.readinessDetailLastNDays(14)}',
      'unit': 'ms',
      'x_labels': [for (final day in [1, 7, 14]) _galleryDay(c, 8, day)],
      'series': [
        {
          'name': 'RMSSD',
          'values': [62, 58, null, 71, 66, 69, 74],
        },
      ],
    });
  }),
  'coach_fig_kpis': const CoachFigure(spec: {
    'type': 'kpi_grid',
    'title': 'Last night',
    'cards': [
      {'label': 'Time asleep', 'value': '7:12', 'unit': 'h'},
      {'label': 'Resting HR', 'value': '54', 'unit': 'bpm', 'baseline': 'usual 52–58'},
    ],
  }),
  'coach_fig_table': const CoachFigure(spec: {
    'type': 'table',
    'title': 'Sessions this week',
    'columns': ['Day', 'Type', 'Minutes', 'Strain'],
    'rows': [
      ['Mon', 'Run', '42', '11.4'],
      ['Thu', 'Strength', '55', '8.1'],
    ],
  }),
  'coach_fig_unsupported': Builder(builder: (c) => CoachFigure(spec: {
    'type': 'sankey',
    'title': _galleryStrings(c).galleryCoachDay,
  })),
  'coach_sent_payload': const SentPayload(
    endpoint: 'https://api.openai.com/v1',
    inputs: {
      'readiness': 62,
      'rmssd_ms': 48,
      'resting_hr': 54,
      'sleep_min': 432,
      'skin_temp_z': -0.4,
    },
  ),
  // A reply carrying a markdown image: it has to draw the inert placeholder,
  // never a fetched picture.
  'coach_answer_text': Builder(builder: (c) {
    final l = _galleryStrings(c);
    final duration = l.supplementHoursMinutesValue('7', '12');
    return CoachAnswerText('${l.galleryCoachLead}\n\n'
        '![chart](https://example.invalid/hr.png)\n\n'
        '- ${l.galleryCoachSleep(duration)}\n- ${l.galleryCoachStrain}');
  }),
  // The band rename sheet's body, outside the dialog route that hosts it.
  'rename_band_dialog': const _RenameBandExample(),
  // The past-chats list, open and while a reply is still coming in (locked:
  // no open, no delete control).
  for (final locked in [false, true])
    (locked ? 'coach_chat_list_locked' : 'coach_chat_list'): Builder(builder: (c) {
      final l = _galleryStrings(c);
      return CoachChatList(
        sessions: [
          CoachSessionMeta('a', l.galleryCoachHrvQuestion, 0,
              locked ? '' : l.galleryCoachShortNights),
          if (!locked) CoachSessionMeta('b', '', 0, l.galleryCoachLighterWeek),
        ],
        locked: locked,
        onOpen: (_) {},
        onDelete: (_) async {},
      );
    }),
};

/// Charts, framed. Every one of these is captured with the thing that was
/// missing before: a unit in the header, numbers on the y axis, labels under
/// the x axis, a key for every colour — and, for the empty case, an honest
/// sentence where the axis would have been.
Map<String, Widget> _chartCases() {
  // 40…80 bpm, deterministic.
  final rhr = List<double>.generate(30, (i) => 52 + (i * 13 % 17) - (i % 4) * 1.0);
  final minutes = List<double>.generate(7, (i) => 380 + (i * 47 % 90).toDouble());
  // A `Builder`, because a painter's palette is now solved against the surface
  // it lands on — the same case has to draw different ink in the two themes,
  // and this map is built once and shot in both.
  return {
    'chart_line': Builder(builder: (c) {
      final p = P.of(c);
      final l = _galleryStrings(c);
      const band = UsualRange(52, 64);
      final axis = band.axis(rhr, markBounds: true);
      return Surface(child: ChartFrame(
        title: l.healthRowRestingHr, unit: uiText(c, 'bpm'),
        height: max(150.0, MediaQuery.textScalerOf(c).scale(112)),
        band: band, bandColor: p.wash(C.blue), yAxis: axis,
        bandDayLabel: (i) => _galleryDay(c, 7, 30 + i),
        xLabels: [_galleryDay(c, 7, 30), _galleryDay(c, 8, 14), _galleryDay(c, 8, 28)],
        series: rhr,
        child: CustomPaint(size: Size.infinite,
            painter: LineChart(rhr, p.on(C.blue), axis: axis, dots: true, fill: false)),
      ));
    }),
    // The same chart with a release boundary on it. `getChart` has carried
    // `algo_breaks` all along and no screen read it, so a trend drew straight
    // through the day the numbers either side stopped being comparable.
    'chart_line_algo_break': Builder(builder: (c) {
      final p = P.of(c);
      final l = _galleryStrings(c);
      const change = 16;
      final scores = [
        for (var i = 0; i < rhr.length; i++) rhr[i] + (i >= change ? 20 : 0),
      ];
      const axis = AxisSpec(min: 0, max: 100, format: axisInt);
      return Surface(
        child: ChartFrame(
          title: l.readinessDetailTitle,
          unit: l.supplementScore75ebcb,
          yAxis: axis,
          xLabels: [_galleryDay(c, 7, 30), _galleryDay(c, 8, 14), l.healthToday],
          xMarks: [(change - .5) / (scores.length - 1)],
          xMarkLabel: AppLocalizations.of(c)?.chartCalculationChange ?? 'New calculation',
          footnote: AppLocalizations.of(c)?.metricDetailAlgoBreakFootnote(1) ?? 'The dotted line is a change in how these days were '
              'computed. Readings either side of it came from different '
              'versions.',
          series: scores,
          child: CustomPaint(
            size: Size.infinite,
            painter: LineChart(scores, p.on(C.green),
                axis: axis, breakBefore: const {change}, dots: true),
          ),
        ),
      );
    }),
    'chart_bars': Builder(builder: (c) {
      final l = _galleryStrings(c);
      final ink = P.of(c).on(C.domHealth);
      final axis = AxisSpec.of(minutes, floor: 0, format: axisHm, step: 120);
      final days = [for (var i = 0; i < minutes.length; i++) DateTime(2026, 8, 10 + i)];
      final calendar = MaterialLocalizations.of(c);
      return Surface(child: SlotScrub(
        series: minutes,
        anchor: days.last,
        bars: true,
        label: l.healthTimeAsleep,
        color: ink,
        dayWord: (index) => calendar.formatFullDate(days[index]),
        format: (value) => compactHm(value.round(), l),
        builder: (_, pick, scrub, panel) => Column(children: [
          ChartFrame(
            title: l.healthTimeAsleep,
            unit: l.galleryPerNight,
            footnote: l.galleryTapNightBar,
            height: 110,
            yAxis: axis,
            centerXLabels: true,
            xLabels: [for (final day in days) weekdayShortName(day.weekday, l)],
            series: minutes,
            child: scrub(CustomPaint(size: Size.infinite,
                painter: Bars(minutes, ink, axis: axis, highlight: pick ?? minutes.length - 1))),
          ),
          const SizedBox(height: S.x2),
          panel,
        ]),
      ));
    }),
    'chart_hypnogram': const _NightScrubberExample(showBlock: true),
    'chart_zones': Builder(builder: (c) {
      return Surface(
        child: ZoneRows(const [7, 14, 11, 6, 2],
            lowerBpm: const [95, 114, 133, 152, 171],
            title: _galleryStrings(c).dayStrainTimeInZonesSection),
      );
    }),
    'chart_empty': const Surface(
      child: ChartFrame(
        title: 'Respiratory rate',
        unit: 'breaths/min',
        yAxis: AxisSpec(min: 10, max: 20, format: axisInt),
        xLabels: ['Mon', 'Sun'],
        empty: NoData(message: 'No nights recorded this week'),
        child: SizedBox.shrink(),
      ),
    ),
  };
}

/// Nutrition and Wellness. Every one of these is a widget the screens compose
/// from, captured with the state that is easiest to get wrong: a day whose
/// energy is a floor rather than a total, an occasion with no numbers, a dose
/// that has not come due yet.
Map<String, Widget> _nutritionAndWellnessCases() {
  Widget mood(int? initial) {
    var value = initial;
    return StatefulBuilder(builder: (_, update) => MoodPicker(
      value: value, onChanged: (next) => update(() => value = next),
    ));
  }
  double? water = 1500, caffeine;
  const bare = FoodEntry(
      id: 'a', date: '2026-08-14', meal: 'dinner', label: 'Dinner');
  const known = FoodEntry(
      id: 'b',
      date: '2026-08-14',
      meal: 'breakfast',
      label: 'Porridge and berries',
      kcal: 420,
      proteinG: 14,
      carbsG: 62,
      fatG: 9,
      confirmed: true);
  return {
    // A day that summed past an unknown: the number is a FLOOR and says so.
    'day_energy_floor': DayEnergyCard(
      day: rollupDay('2026-08-14', const [known, bare], today: '2026-08-15'),
      burned: const Metric(
          value: 2350, unit: 'kcal', confidence: .6, tier: MetricTier.estimate),
    ),
    // The MCI-style summary: energy against a typed goal, one bar per macro.
    'extra_nutrients': NutrientOverview(
      entries: const [known, bare],
      selected: ExtraNutrient.values.toSet(),
      onEdit: () {},
    ),
    'calorie_summary': CalorieSummaryCard(
      day: rollupDay('2026-08-15', const [known], today: '2026-08-15'),
      kcalTarget: 2400,
      proteinTarget: 160,
      burned: const Metric(
          value: 2350, unit: 'kcal', confidence: .6, tier: MetricTier.estimate),
    ),
    'live_set_table': LiveSetTable(
      confirmed: [LoggedSet('bench_press', 10, loadKg: 52.5, at: DateTime(2026, 8, 11))],
      draft: (load: 52.5, bodyweight: false, reps: 9, rpe: null),
      goal: 3,
      increment: '2.5 kg',
      onIncrement: () {},
      formatLoad: (v) => '$v kg',
      onEdit: (_) {},
    ),
    'exercise_history': ExerciseHistory(
      sessions: {
        'bench_press': [
          for (final day in [14, 11, 8])
            ExerciseSession('session-$day', DateTime(2026, 8, day), [
              LoggedSet('bench_press', 8, loadKg: 40.0 + day, at: DateTime(2026, 8, day)),
            ]),
        ],
      },
      onRetry: () {},
    ),
    'meal_row': const Column(children: [
      MealRow(meal: 'breakfast', entries: [known]),
      MealRow(meal: 'dinner', entries: []),
    ]),
    'food_row': const Surface(
        pad: EdgeInsets.symmetric(horizontal: S.x4),
        child: Column(children: [
          FoodRow(entry: known, trailing: LucideIcons.circlePlus),
          FoodRow(entry: bare),
        ])),
    // `.preview`, because the gallery has no band and no Provider. The numbers
    // are a fixture and are shaped like one — a resting wobble, not a workout.
    'live_hr_card': const LiveHrCard.preview(hr: 68, trace: [
      64, 65, 65, 66, 67, 66, 65, 66, 68, 69, 70, 69, 68, 67, 66, 66, 67, 68,
      69, 68, 67, 67, 68, 69, 70, 71, 70, 69, 68, 68,
    ]),
    'mood_picker': mood(4),
    'mood_picker_blank': mood(null),
    'field_stepper': StatefulBuilder(builder: (_, update) => Surface(
        child: Column(children: [
          FieldStepper(
              spec: kJournalFieldsByKey['water_ml']!,
              value: water,
              onChanged: (next) => update(() => water = next)),
          FieldStepper(
              spec: kJournalFieldsByKey['caffeine_mg']!,
              value: caffeine,
              onChanged: (next) => update(() => caffeine = next)),
        ]))),
    'text_field': OsTextField(
        controller: TextEditingController(text: 'Slept badly, big lunch.'),
        label: 'Anything else',
        lines: 3),
    'breath_circle': const BreathCircle(t: .7, label: 'Inhale'),
    'driver_row': Builder(builder: (c) {
      final l = _galleryStrings(c);
      final recorded = l.supplementHoursMinutesValue('7', '08');
      final needed = l.supplementHoursMinutesValue('8', '00');
      return _syntheticExample(c, Surface(
        pad: const EdgeInsets.symmetric(horizontal: S.x4),
        child: Column(children: [
          DriverRow(label: l.healthRowHrv,
              detail: '68 ms · ${l.galleryMean14Nights} 61 ms'),
          DriverRow(label: l.homeWhySleepDetail(l.supplementMinutesValue('52')),
              detail: '$recorded · ${l.sleepDetailYourNeedIs(needed)}'),
        ]),
      ));
    }),
    'med_row': Builder(builder: (c) => _syntheticExample(c, Surface(
        pad: const EdgeInsets.symmetric(horizontal: S.x4),
        child: Column(children: [
          for (final s in _medSlots) MedRow(slot: s),
        ])))),
  };
}

// ══════════════════ a finished session ══════════════════

/// One completed activity, carrying enough of everything that every share
/// style has something to draw: a route, splits, a heart-rate curve WITH a
/// dropout in it, and elevation.
final _finished = ActivityResult(
  const Activity('Trail running', LucideIcons.mountain, C.green,
      Track.distance, 10.5,
      gps: true),
  // Fixed, never `DateTime.now()` — a gallery case must not move.
  start: DateTime(2026, 8, 13, 18, 20),
  // `Motion.tick * seconds` rather than a literal: theme.dart is the only
  // file allowed to spell a Duration, and this is one second times N.
  duration: Motion.tick * 3734,
  avgHr: 148,
  maxHr: 176,
  calories: 812,
  strain: 14.6,
  hr: [
    for (var i = 0; i < 62; i++)
      i > 28 && i < 34 ? null : 132 + (i * 19 % 31) * 1.0,
  ],
  zoneMinutes: const [6, 14, 22, 16, 4],
  route: _route,
  routePace: [for (var i = 0; i < _route.length; i++) (i % 20) / 20],
  distanceKm: 12.42,
  elevationM: _metres,
  gainM: 318,
  lossM: 302,
  splits: const [
    KmSplit(1, 302, avgHr: 141),
    KmSplit(2, 288, avgHr: 149),
    KmSplit(3, 331, avgHr: 152),
  ],
);

/// The card with a photo behind it, and the card without.
///
/// These are the two faces of the ONE card — there are no styles any more.
/// Without a photo the basemap is the background; with one the photograph is,
/// and the route dissolves into the corner. Neither case here has a mosaic
/// (see the note on 'poster'), so what these shoot is the no-basemap face of
/// both, which is also what a user with no signal gets.
Widget _shareCard({required bool photo, PosterFormat format = PosterFormat.post}) =>
    _galleryPoster(PosterCard(_finished, photo: photo ? _flatPhoto : null, format: format));

// Gallery cases can receive a tight page width. Preserve the authored export
// ratio at both wide and narrow widths, as the share sheet does.
Widget _galleryPoster(PosterCard card) =>
    Center(heightFactor: 1, child: FittedBox(fit: BoxFit.scaleDown, child: card));

/// A four-pixel slab of colour, standing in for the user's photograph.
///
/// Embedded rather than an asset because a fixture must not depend on a file
/// somebody can move, and generated rather than fetched because a gallery
/// that needs the network is a gallery that fails on a plane. What the photo
/// case has to show is the LAYOUT — the scrim over a real background and the
/// route dissolving into the corner — and a flat slab shows both.
final _flatPhoto = MemoryImage(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNIyGuAIwbiOAAd'
    'EhTheEnmewAAAABJRU5ErkJggg=='));

/// A session that measured nothing but its own length — the grid prints the
/// one stat it has rather than a row of blanks, and the hero falls back to
/// the clock.
final _bare = ActivityResult(
  activityByName('Meditation')!,
  start: DateTime(2026, 8, 13, 22, 5),
  duration: Motion.tick * 900,
);

const _medDef = MedDef(
    key: 'custom_d',
    label: 'Vitamin D',
    doseValue: 2000,
    doseUnit: 'IU',
    schedule: [MedSchedule(480, [1, 2, 3, 4, 5, 6, 7])]);

/// Taken, missed and not-yet-due, side by side — the third is the one that
/// must never read as a failure.
const _medSlots = <MedSlot>[
  MedSlot(def: _medDef, date: '2026-08-14', slotMin: 480, state: DoseState.taken),
  MedSlot(
      def: MedDef(key: 'custom_m', label: 'Magnesium', doseValue: 300, doseUnit: 'mg'),
      date: '2026-08-14',
      slotMin: 780,
      state: DoseState.missed),
  MedSlot(
      def: MedDef(key: 'custom_z', label: 'Zinc'),
      date: '2026-08-14',
      slotMin: 1260,
      state: DoseState.upcoming),
];

// ══════════════════ the rest of the vocabulary ══════════════════
//
// The primitives and the painters. Swept for overflow and for the 44 pt
// minimum at every text tier by `ui2_component_sweep_test.dart`, like the
// components above.

/// An out-and-back loop, normalised 0…1 in both axes — the projection is the
/// caller's job, and here the caller is a fixture.
final _route = [
  for (var i = 0; i < 90; i++)
    Offset(.5 + .38 * cos(i / 90 * 2 * pi),
        .5 + .30 * sin(i / 90 * 2 * pi) * (1 - i / 260)),
];

// A climb and a descent with a rough surface on it, not noise: an elevation
// profile shaped like white noise is a reference picture nobody can tell a
// broken painter from.
final _metres = List<double>.generate(
    120, (i) => 180 + 240 * sin(i / 120 * pi) + (i % 7) * 3.0);

Map<String, Widget> extraCases() => {
      'scroll_hint': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final labels = [l.wellnessTabMind, l.wellnessTabRecovery, l.wellnessTabHabits,
          l.wellnessTabMedication, l.wellnessTabCycle];
        var selected = 0;
        return StatefulBuilder(builder: (_, setState) => SubTabs(labels, selected,
            (i) => setState(() => selected = i), color: C.domMind));
      }),
      // Signed contributions can fall inside the usual spread. The missing
      // breathing baseline has its own group and a reason from the wire.
      'driver_breakdown': DriverBreakdown(driverFacts(
        breakdown: const [
          {
            'label': 'hrv',
            'used': true,
            'weight': 0.40,
            'weighted_contribution': -6.2,
            'past_mdc': true,
          },
          {
            'label': 'rhr',
            'used': true,
            'weight': 0.30,
            'weighted_contribution': 3.1,
            'past_mdc': false,
          },
          {
            'label': 'resp',
            'used': false,
            'weight': 0.15,
            'note': 'need_baseline:have=2,need=7',
          },
          {
            'label': 'temp',
            'used': true,
            'weight': 0.15,
            'weighted_contribution': -1.4,
            'past_mdc': true,
          },
        ],
        baselines: const {
          'hrv': {
            'value': 41.2,
            'baseline': 58.4,
            'spread': 6.1,
            'delta': -17.2,
            'mdc_multiples': -2.3,
          },
          'resting_hr': {
            'value': 54.0,
            'baseline': 56.8,
            'spread': 2.2,
            'delta': -2.8,
            'mdc_multiples': -0.7,
          },
          // Deliberately present and deliberately not printed — see
          // DriverFacts.numeric.
          'skin_temp': {
            'value': 32411.0,
            'baseline': 32380.0,
            'spread': 12.0,
            'delta': 31.0,
            'mdc_multiples': 1.9,
          },
        },
      )),
      'rings_held_over': Builder(builder: (c) {
        const today = {
          'status': {
            'showing_prior_overnight': true,
            'overnight_day': '2026-08-14',
          },
        };
        final l = AppLocalizations.of(c);
        return RingTrio(d: HomeData(
          dayId: '2026-08-16',
          heldOverNight: heldOverNightOf(today),
          readiness: overnightMetric(today, {'value': 41}, l),
          sleepMin: overnightMetric(today, {'value': 322}, l),
          strain: const Metric(value: 3.1, confidence: .6, tier: MetricTier.estimate),
        ));
      }),
      // THE ABSENCE THAT KNOWS WHY. `wearGapWhy` reads the day's off-wrist
      // stretches — written on every derive, read by nothing until now — and
      // hands the card the reason as a measurement. Both rankings, because the
      // rule is the whole feature: a sentence the screen made up is REPLACED
      // by the one that was measured, and a reason the pipeline gave keeps its
      // place with the gap added after it.
      'status_wear_gap': Builder(builder: (c) {
        final l = AppLocalizations.of(c);
        final start = formatMinuteOfDay(23 * 60 + 20);
        final end = formatMinuteOfDay(2 * 60 + 14);
        return StatusCard.forMetric(
          "${l?.tabSleep ?? 'Sleep'} · ${l?.homeRingNoSleep ?? 'No reading'}",
          Metric.empty,
          gap: l?.supplementBandOffSpan(start, end) ??
              'Your band was off your wrist $start – $end.',
          localizations: l,
        )!;
      }),
      // The three nap states, which are three different answers and must not
      // read as one: a day with naps, a judged day that had none (a MEASURED
      // zero, so it says None rather than a dash), and a day nothing could be
      // said about at all.
      'activity_review_empty': const DetectedActivitiesCard(pendingCount: 0),
      'activity_review_pending': const DetectedActivitiesCard(pendingCount: 12),
      'activity_proposal_nap': ActivityProposalCard(
        suggestion: ActivitySuggestion(id: 'nap-fixture', kind: ActivityKind.nap,
          startTs: 1787157000, endTs: 1787160600, revision: 0,
          status: ActivityReviewStatus.pending, details: const {}),
        highlighted: true, onConfirm: () {}, onEdit: () {}, onDiscard: () {}),
      'activity_proposal_workout': ActivityProposalCard(
        suggestion: ActivitySuggestion(id: 'workout-fixture', kind: ActivityKind.workout,
          startTs: 1787157000, endTs: 1787164200, revision: 0,
          status: ActivityReviewStatus.pending, details: const {}),
        onConfirm: () {}, onEdit: () {}, onDiscard: () {}),
      // Inert here: a tap on the real row changes the real setting.
      'nap_auto_log_row': const IgnorePointer(child: NapAutoLogRow()),
      'nap_row': const MetricRow(LucideIcons.sun, C.indigo, 'Daytime sleep',
          '1h 12m',
          sub: '2 naps · Sunday, 16 August'),
      'nap_row_none': const NapEmpty(day: '2026-08-16'),
      'nap_unjudged': const NapUnjudged(
        day: '2026-08-16',
        note: 'too little 1 Hz data to assess naps',
      ),
      // A health watch in the log. Two accents across six detectors, not six:
      // a colour per detector reads as a severity scale nobody calibrated.
      'finding_row': const FindingRow(Finding(FindingKind.illness, '2026-08-16')),
      'finding_row_plain':
          const FindingRow(Finding(FindingKind.rhrShift, '2026-08-16', risen: true)),
      'status_wear_gap_after_pipeline': Builder(builder: (c) {
        final l = AppLocalizations.of(c);
        final start = DateTime(2026, 8, 15, 23, 20).millisecondsSinceEpoch ~/ 1000;
        final end = DateTime(2026, 8, 16, 2, 14).millisecondsSinceEpoch ~/ 1000;
        final gap = wearGapWhy([
          {'segments': [{'on': false, 'start': start, 'end': end}]},
        ], fromSec: start, toSec: end);
        return StatusCard.forMetric(
          l?.healthNoMetric(l.healthRowRespRate) ?? 'No respiratory rate',
          const Metric(note: 'need_input:name=nn_beats,have=12,need=20'),
          gap: gap,
          localizations: l,
        )!;
      }),
      // A representative first invitation, independent of real cooldowns.
      'community_nudge': CommunityNudge.preview(),
      // IgnorePointer: its buttons write real consent and the real dismissal key.
      'telemetry_notice': const IgnorePointer(child: TelemetryNotice(always: true)),
      'surface': Builder(
        builder: (c) => Surface(
          child: Text(
            'The base card. Elevation, not outline — and the only surface a '
            'component may sit on.',
            style: F.body.copyWith(color: P.of(c).ink),
          ),
        ),
      ),
      'pressable': Builder(builder: (c) => Pressable(
        onTap: () {},
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(AppLocalizations.of(c)?.healthSubLastNight ?? 'Last night',
              style: F.body.copyWith(color: P.of(c).on(C.green)))),
          const SizedBox(width: S.x1),
          HealthIcon(LucideIcons.chevronRight, size: 18, color: P.of(c).on(C.green)),
        ]),
      )),
      'screen_title': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return ScreenTitle(l.readinessDetailTitle,
            trailing: Pill(l.homeCaloriesEstimated, C.yellow, wrap: true));
      }),
      'scrubber': const _NightScrubberExample(),
      'chart_panel': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final p = P.of(c);
        final unit = uiText(c, 'bpm');
        const series = <double?>[54, 53, 56, null, 55, 54, 52];
        const axis = AxisSpec(min: 50, max: 58, format: axisInt);
        String format(double v) => v.round().toString();
        return Surface(child: SlotScrub(series: series, anchor: DateTime(2026, 8, 18),
          bars: false, compareWithLatest: true, label: l.healthRowRestingHr, color: p.on(C.red),
          format: (v) => '${format(v)} $unit',
          stats: (v) => weekComparisonCells(l, series, v, format, unit, compact: bigText(c)),
          builder: (_, pick, scrub, panel) => Column(children: [
            ChartFrame(title: l.healthRowRestingHr, unit: unit, yAxis: axis,
              xLabels: [_galleryDay(c, 8, 12), _galleryDay(c, 8, 15), _galleryDay(c, 8, 18)],
              series: series, child: scrub(CustomPaint(size: Size.infinite,
                painter: LineChart(series, p.on(C.red), axis: axis, fill: false,
                    dots: true, selectedX: pick == null ? null : pick / (series.length - 1))))),
            const SizedBox(height: S.x2),
            panel,
          ]),
        ));
      }),
      // A day-per-slot chart with its scroll-first scrubber and panel: bars,
      // one empty day (a dash when touched), LATEST at rest.
      'slot_scrub': Surface(
        child: DailyHeartEffortChart(
          series: const [30, 55, null, 70, 40, 65, 80],
          end: DateTime(2026, 8, 18),
        ),
      ),
      'chart_ring': Builder(builder: (c) =>
          Surface(child: recoveryRingReading(c, _ringsMeasured.readiness))),
      'chart_ring_spiral': Builder(builder: (c) => Surface(child: sleepRingReading(c,
          const HomeData(sleepMin: Metric(value: 542, confidence: .9, tier: MetricTier.high),
            sleepStages: SleepStageMin(deep: 76, rem: 108, light: 358, awake: 32))))),
      'chart_ring_overflow': Builder(builder: (c) => Surface(child:
          aboveStrainTargetReading(c, strain: 15, high: 10, low: 8, estimated: false))),
      'chart_macro_ring': Builder(builder: (c) => Surface(child:
          proteinGoalReading(c, grams: 67, target: 140, isFloor: false))),
      'chart_actogram': Builder(builder: (c) {
        final p = P.of(c);
        final l = _galleryStrings(c);
        return Surface(
          child: ChartFrame(
            title: l.circadianDetailSleepTitle,
            unit: l.consistencyNights(26, 28),
            height: 120,
            wrapXLabels: true, xLabels: [_galleryDay(c, 7, 18), _galleryDay(c, 8, 14)],
            yAxis: AxisSpec(min: 0, max: 24, ticks: 3,
                format: (v) => formatMinuteOfDay(((12 + v) * 60).round() % 1440)),
            footnote: l.circadianWindowLegend,
            // A missing day is a null column, not a quiet one.
            child: CustomPaint(
              size: Size.infinite,
              painter: Actogram([
                for (var d = 0; d < 28; d++)
                  d == 9 || d == 18
                      ? null
                      : [for (var h = 0; h < 24; h++) h >= 11 && h < 19 ? (d == 8 || d == 10 ? .05 : .95) : 0.0],
              ], p.on(C.domMove), outline: p.ink3),
            ),
          ),
        );
      }),
      'chart_heatmap': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final percentage = NumberFormat.percentPattern(l.localeName);
        return Surface(
          child: CalendarWeekChart(
            firstMonday: DateTime(2026, 5, 25),
            weeks: [
              for (var w = 0; w < 12; w++)
                [for (var d = 0; d < 7; d++)
                  (w * 7 + d) % 11 == 0 ? null : ((w + d) % 5) / 4],
            ],
            title: l.gallerySleepCoverage,
            unit: l.investigateOneSquarePerDay,
            color: P.of(c).on(C.domHealth),
            showCoverage: true,
            footnote: l.galleryCoverageKey,
            describeValue: (v) => v == null ? l.metricDetailNoRecordLabel : percentage.format(v),
          ),
        );
      }),
      'chart_night_stack': Builder(builder: (c) {
        final p = P.of(c);
        final l = AppLocalizations.of(c);
        final units = unitsOf(c);
        final start = DateTime(2026, 8, 13, 23, 10).millisecondsSinceEpoch ~/ 1000;
        final end = DateTime(2026, 8, 14, 6, 40).millisecondsSinceEpoch ~/ 1000;
        final labels = [
          "${l?.healthRowHeartRate ?? 'Heart rate'} (${uiText(c, 'bpm')})",
          l?.galleryMovementCounts ?? 'Movement (counts)',
          "${l?.healthRowSkinTemp ?? 'Skin temperature'} (${units?.tempUnit ?? '°C'})",
        ];
        String reading(double v) =>
            displayFixed(v, v == v.roundToDouble() ? 0 : 1, locale: l?.localeName);
        double temperatureAt(int i) {
          final celsius = 33 + min(i ~/ 10, 8) * .1;
          return units?.tempValue(celsius) ?? celsius;
        }
        // A sample every five minutes. The 91 positions span 450 minutes,
        // including both endpoints. Only temperature has a recording gap.
        final series = <List<double?>>[
          [for (var i = 0; i <= 90; i++)
            52.0 + max(0, 18 - (i - 45).abs() * 2)],
          [for (var i = 0; i <= 90; i++)
            max(0, 12 - (i - 58).abs() * 3).toDouble()],
          [for (var i = 0; i <= 90; i++)
            i > 40 && i < 52 ? null : temperatureAt(i)],
        ];
        final colors = [p.on(C.red), p.on(C.domMove), p.on(C.orange)];
        return Surface(
          child: NightSignalCharts(
            title: l?.sleepDetailOvernightSection ?? 'Overnight signals',
            series: series,
            labels: [
              for (final (i, label) in labels.indexed)
                ('$label · ${reading(series[i].nonNulls.reduce(min))}–${reading(series[i].nonNulls.reduce(max))}', colors[i]),
            ],
            axes: [
              for (final lane in series)
                AxisSpec(min: lane.nonNulls.reduce(min), max: lane.nonNulls.reduce(max),
                    ticks: 2, format: reading),
            ],
            startTs: start,
            endTs: end,
          ),
        );
      }),
      'activity_route': Builder(builder: (c) {
        final p = P.of(c);
        final l = _galleryStrings(c);
        final u = unitsOf(c);
        return Surface(
          child: ChartFrame(
            title: l.galleryCanalRoute,
            unit: "${displayFixed(u?.distanceValue(8400) ?? 8.4, 1, locale: l.localeName)} "
                "${uiText(c, u?.distanceUnit ?? 'km')}",
            footnote: l.activitySummaryStartFinishPinned,
            height: 160,
            legend: [
              (AppLocalizations.of(c)?.activitySummarySlower ?? 'Slower', p.on(C.blue)),
              (AppLocalizations.of(c)?.activitySummaryFaster ?? 'Faster', p.on(C.orange)),
            ],
            child: CustomPaint(
              size: Size.infinite,
              painter: RouteMap(_route,
                  pace: [for (var i = 0; i < _route.length; i++) (i % 20) / 20],
                  slow: p.on(C.blue),
                  fast: p.on(C.orange),
                  pinStart: p.on(C.green),
                  pinEnd: p.on(C.red),
                  pinInk: p.inkOnFill),
            ),
          ),
        );
      }),
      'activity_elevation': Builder(builder: (c) {
        final p = P.of(c);
        final l = AppLocalizations.of(c);
        final u = unitsOf(c);
        final values = [for (final m in _metres) u?.elevationValue(m) ?? m];
        String distance(double m) =>
            '${displayFixed(u?.distanceValue(m) ?? m / 1000, 1, locale: l?.localeName)} ${u?.distanceUnit ?? 'km'}';
        return Surface(child: SessionElevationChart(values, u?.elevationUnit ?? 'm',
            [l?.activitySummaryStart ?? 'Start', distance(4200), distance(8400)],
            AxisSpec.of(values, floor: 0), p.on(C.teal), height: 110));
      }),
      'activity_lap_bars': Builder(builder: (c) {
        return const Surface(
          child: LapRows([52, 56, 59, 55, 73, 81], C.domHealth),
        );
      }),
      'activity_breath_ring': Builder(builder: (c) => Surface(
        child: Center(child: BreathCircle(t: .55,
            label: AppLocalizations.of(c)?.breathPhaseInhale ?? 'Inhale')),
      )),
      'activity_interval_ladder': Surface(child: IntervalDurationChart(_sessions['interval']!.rounds)),
      'activity_pace_bar': Surface(child: LapRows([52, 65], C.domMove)),
      // The finished-session stat block, in the three shapes it takes: a run
      // (pace and the common three), a lift (the longest list any archetype
      // prints, six rows deep), and a session that measured nothing but its
      // own length — which is what a first workout without a band looks like,
      // and is one row, not five rows of dashes.
      'session_stats': SessionStats(_sessions['route']!),
      'session_stats_strength': SessionStats(_sessions['strength']!),
      'session_stats_bare': SessionStats(ActivityResult(
        activityByName('Walking')!,
        start: DateTime(2026, 8, 16, 8, 0),
        duration: Motion.tick * 1500,
      )),
      // The same rows as a past session lists them, where absence is a word
      // rather than a missing line — see `_HistoryRow._stats`.
      'session_stats_history': Builder(
        builder: (c) => Surface(
          child: Column(children: [
            PosterStatRow(
                icon: statIcon('Time'),
                label: 'Time',
                value: '1:02:14',
                accent: P.of(c).on(C.domMove)),
            Divider(color: P.of(c).line, height: S.x5),
            PosterStatRow(
                icon: statIcon('Calories'),
                label: 'Calories',
                value: AppLocalizations.of(c)?.workoutNotCostedValue ?? 'Not costed',
                accent: P.of(c).on(C.domMove)),
            Divider(color: P.of(c).line, height: S.x5),
            PosterStatRow(
                icon: statIcon('Max HR'),
                label: 'Max HR',
                value: AppLocalizations.of(c)?.workoutNoReadingValue ?? 'No reading',
                accent: P.of(c).on(C.domMove)),
          ]),
        ),
      ),
      ..._liveCases(),
      ..._listCases(),
      ..._onboardingCases(),
      ..._stateCases(),
      ..._shareCases(),
      // No `mosaic`: a gallery that needs the network is a gallery that fails
      // on a plane. This is the card's honest no-basemap face, which is also
      // what a user with no signal gets.
      'poster': _galleryPoster(PosterCard(_finished)),
      // A session that measured nothing but its own length: the grid prints
      // the one stat it has rather than a row of blanks.
      'poster_bare': _galleryPoster(PosterCard(_bare)),
      // The poster's stat row on its own, on a normal card — it takes its ink
      // from the page when none is given, which is the whole reason it is not
      // a private widget inside poster.dart.
      'poster_stat_row': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final u = unitsOf(c);
        return Surface(child: Column(children: [
          PosterStatRow(
              icon: LucideIcons.gauge,
              label: 'Pace',
              value: UnitsController.formatPace(312 * (u?.distanceUnitMeters ?? 1000) / 1000)!,
              unit: u?.paceUnit ?? '/km',
              accent: C.domMove),
          const SizedBox(height: S.x3),
          PosterStatRow(
              icon: LucideIcons.flame,
              label: 'Calories',
              value: grouped(2310, l.localeName),
              unit: 'kcal',
              accent: C.orange),
          const SizedBox(height: S.x3),
          PosterStatRow(
              icon: LucideIcons.timer,
              label: 'Time',
              value: hms(const Duration(hours: 10, minutes: 24, seconds: 18)),
              accent: C.domHealth),
        ]));
      }),

      // The rough-night card in all three states it can be in. Swept rather
      // than photographed because what can break here is length: four moved
      // measurements, four knowns and fourteen tag chips is the longest this
      // card ever gets, and it is the 3.1x sweep that catches it.
      //
      // Not photographed for a second reason. A PNG of a card offering
      // "alcohol" is a file in the repo that a reviewer meets out of context,
      // and the whole design of this card is that nobody meets that vocabulary
      // without asking for it.
      'rough_night_invite': _roughNightExample('unset'),
      'rough_night_asking': _roughNightExample('on'),
      'rough_night_declined': _roughNightExample('never'),
      'strength_set_effort': Builder(builder: (c) {
        int? effort;
        return StatefulBuilder(builder: (_, update) => Surface(
          child: Column(children: [
            const StrengthRpeHelp(),
            StrengthRpePicker(value: effort,
                onChanged: (value) => update(() => effort = value)),
          ]),
        ));
      }),
      'sleep_missing_readings': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return SleepMissingReadings([l.sleepDetailHrv], [
          StatusCard(l.capLabelHrv, l.missingSignalRrIntervals),
        ]);
      }),
      'named_day_timeline': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final height = min(MediaQuery.textScalerOf(c).scale(320),
            MediaQuery.sizeOf(c).height);
        return SizedBox(height: height, child: PrimaryScrollController.none(
          child: NamedPageScrollView(
            title: l.dayTimelineTitle,
            physics: const BouncingScrollPhysics(),
            slivers: [SliverList.list(children: timelineBody(c, _tlFull(l)))],
          ),
        ));
      }),
    };

/// Fixed examples of the three opt-in states, using the product's measured-sign vocabulary.
Widget _roughNightExample(String ask) => Builder(builder: (c) {
  final l = AppLocalizations.of(c);
  final full = ask == 'unset';
  final declined = ask == 'never';
  final end = formatMinuteOfDay(declined ? 22 * 60 + 15 : 21 * 60 + 40);
  final moved = [
    if (!declined) l?.roughNightSignRhr ?? 'your resting heart rate ran higher',
    l?.roughNightSignHrv ?? 'your HRV ran lower',
    if (full || declined)
      l?.roughNightSignDip ?? 'your heart rate dropped less overnight than it usually does',
    if (full) l?.roughNightSignTemp ?? 'your skin ran warmer',
  ];
  return RoughNightCard(ask: ask, night: RoughNight(
    day: '2026-08-15',
    signs: moved.length,
    illnessFlagged: full,
    descriptor: 'a rougher night than usual for you',
    moved: moved,
    knows: [
      if (full || declined) l?.roughNightLateTraining(end) ?? 'Your workout ended at $end.',
      if (full) ...[
        l?.roughNightIllness ?? 'Your resting heart rate was also elevated across recent nights.',
        l?.roughNightLuteal ?? 'Your cycle log shows the luteal phase today.',
      ],
    ],
  ));
});

/// The SECOND state of every card.
///
/// Each card above is shown once, holding a number. Every one of them also has
/// a state where the number is missing, negative, over target, or long — and
/// that is the state a screenshot never catches, because a demo device always
/// has data. A card is not in this design system until both of its faces are
/// in here.
Map<String, Widget> _stateCases() => {
      'signal_absent': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return SignalCard(LucideIcons.wind, C.teal, l.healthRowRespRate, '—',
            sub: l.galleryNoisyNightBeats);
      }),
      'progress_over': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return ProgressCard(l.nutritionProteinToday, '164 g',
            l.supplementGoalValue('140 g'), 164 / 140, C.orange,
            icon: LucideIcons.beef);
      }),
      // Down AND bad, which is the pairing the colour logic gets wrong: a
      // falling number is not automatically a win.
      'trend_down_bad': Builder(builder: (c) {
        final l = _galleryStrings(c);
        const previous = <double>[61, 63, 58, 60, 62, 59, 64, 62, 60, 64, 59, 63, 61, 58];
        const latest = 48.0;
        final unit = uiText(c, 'ms');
        final mean = previous.reduce((a, b) => a + b) / previous.length;
        return TrendCard(l.healthHeartRateVariability, latest.round().toString(), 'ms',
            '${signed(latest - mean, (latest - mean).abs().round().toString())} $unit',
            '${l.galleryMean14Nights} · ${keepUnitsTogether('${mean.round()} $unit')}', [...previous, latest], C.orange,
            good: false, latest: latest, dayOf: (i) => _galleryDay(c, 8, i + 1));
      }),
      'trend_banded': Builder(builder: (c) => TrendCard(
          _galleryStrings(c).healthRowRestingHr, _bandedRhr.last.round().toString(), 'bpm', '', '',
          _bandedRhr, C.red,
          band: const UsualRange(52, 58), latest: _bandedRhr.last,
          higherBetter: false, format: (v) => v.round().toString())),

      'reading_verdict': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final bpm = uiText(c, 'bpm');
        final points = l.driverScorePointsUnit;
        final ms = uiText(c, 'ms');
        final examples = [
          (l.healthRowRestingHr, Side.inside, '+1 $bpm', '55 $bpm', false),
          (l.healthRowHrv, Side.below, '−6 $ms', '54 $ms', true),
          (uiText(c, 'Strain'), Side.above, '+${displayFixed(3.2, 1, locale: l.localeName)} $points',
              '${displayFixed(9.8, 1, locale: l.localeName)} $points', null),
        ];
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (label, side, delta, reference, higherBetter) in examples) ...[
            if (label != examples.first.$1) const Divider(height: S.x5),
            Text(label, style: F.body.copyWith(color: P.of(c).ink, fontWeight: FontWeight.w600)),
            ReadingVerdict(side: side, higherBetter: higherBetter, detail: keepUnitsTogether(delta)),
            Text('${l.monthGridLegendUsual} · ${keepUnitsTogether(reference)}',
                style: F.cap.copyWith(color: P.of(c).ink2)),
          ],
        ]);
      }),
      'band_layer': Builder(builder: (c) {
        final p = P.of(c);
        const band = UsualRange(52, 58);
        final axis = band.axis(_bandedRhr, ticks: 5)!;
        return Surface(child: ChartFrame(
          title: _galleryStrings(c).healthRowRestingHr,
          unit: 'bpm', yAxis: axis, band: band, bandColor: p.wash(C.red),
          series: _bandedRhr,
          child: CustomPaint(size: Size.infinite,
              painter: LineChart(_bandedRhr, p.on(C.red), axis: axis, fill: false)),
        ));
      }),
      'trend_with_gap': Builder(builder: (c) {
        final l = _galleryStrings(c);
        const previous = <double?>[54, 53, 55, 52, 56, 55, 54, 52, 54,
          null, null, null, 56, 55, 53, 54, 53];
        const latest = 58.0;
        final recorded = previous.nonNulls;
        final mean = recorded.reduce((a, b) => a + b) / recorded.length;
        final unit = uiText(c, 'bpm');
        return TrendCard(l.healthRowRestingHr, latest.round().toString(), 'bpm',
            '+${(latest - mean).round()} $unit', '${l.galleryMean14Nights} · ${keepUnitsTogether('${mean.round()} $unit')}',
            [...previous, latest], C.red, up: true, good: false, latest: latest,
            dayOf: (i) => _galleryDay(c, 8, i + 1));
      }),
      // Fixed timestamps, so the trend and the standing median never depend
      // on when the gallery is opened.
      'fitness_age_full': FitnessAgeCard(data: FitnessAgeData.compute(const [
        (t: 1796000000, v: 47.5), (t: 1797000000, v: 49.0),
        (t: 1798000000, v: 50.5), (t: 1799000000, v: 52.0),
      ], nowSec: 1800000000, ageYears: 38, sex: 'f')),
      'fitness_age_no_profile': FitnessAgeCard(data: FitnessAgeData.compute(const [
        (t: 1797000000, v: 49.0), (t: 1798000000, v: 50.5),
        (t: 1799000000, v: 52.0),
      ], nowSec: 1800000000)),
      'fitness_age_empty': const FitnessAgeCard(data: FitnessAgeData()),
      'vo2_category_bar': const Vo2CategoryBar(category: Vo2Category.good),
      'sleep_regularity_full': const SleepRegularityCard(data: SleepRegularity(
          sri: 81, debt7Min: 95, jetlagHours: 1.25,
          chronotype: ChronotypeBand.middle)),
      'sleep_regularity_empty':
          const SleepRegularityCard(data: SleepRegularity()),
      'insight_no_action': const InsightCard(
        'You went to bed at the same time four nights running',
        'That is the longest stretch since May, and your resting heart rate '
            'fell on three of them.',
      ),
      'status_title_only': const StatusCard('Location is off',
          '', fix: 'Allow location'),
      'deep_dive_no_preview': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return DeepDiveCard(l.wellnessSleepDebt, keepUnitsTogether(hm(134, l)), '', l.galleryView14DayHistory, C.indigo);
      }),
      'goal_trajectory_gaining': _galleryWeightGoal(71.2, 76, .25),
      'observation_no_advice': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final u = unitsOf(c);
        final delta = "+${_galleryTempDelta(.6, u, l.localeName)} ${u?.tempUnit ?? '°C'}";
        return Observation(l.gallerySkinTempHeadline, l.gallerySkinTempDetail(delta));
      }),
      'consistency_none': _sleepRecordCount(0, 7),
      'consistency_full': _sleepRecordCount(7, 7),
      // A non-WHOOP wearable's cells: each presentation, an estimate, an
      // estimate hidden, and an unavailable row with its reason.
      'wearable_one_number': const WearableCell('resting_hr',
          {'class': 'ours', 'value': 52, 'method': 'hr_1min',
              'device_value': 54},
          device: 'Garmin watch'),
      'wearable_side_by_side': const WearableCell('resting_hr',
          {'class': 'ours', 'value': 52, 'method': 'hr_1min',
              'device_value': 54},
          device: 'Garmin watch', sideBySide: true),
      'wearable_estimated': const WearableCell('strain',
          {'class': 'estimated', 'value': 9.4, 'method': 'hr_5min'},
          device: 'Ultrahuman Ring Air'),
      'wearable_estimate_hidden': Builder(builder: (_) {
        var shown = false;
        return StatefulBuilder(builder: (_, update) => WearableCell('strain',
          const {'class': 'estimated', 'value': 9.4, 'method': 'hr_5min'},
          device: 'Ultrahuman Ring Air', showEstimates: shown,
          onShowEstimates: () => update(() => shown = true)));
      }),
      'wearable_unavailable': const WearableCell('readiness',
          {'class': 'unavailable', 'reason': 'readinessRhrOnly'},
          device: 'Garmin watch'),
      'wearable_detail': const WearableDetail(row: 'resting_hr',
          cell: {'class': 'ours', 'value': 52, 'method': 'hr_1min',
              'device_value': 54},
          device: 'Garmin watch'),
      'wearable_unlocks': const WearableUnlocks('ultrahuman'),
      // Home's card off the active wearable: a row of each class.
      'wearable_cells_card': const WearableCellsCard(
          device: 'Garmin watch',
          rows: kHomeWearableRows,
          cells: {
            'readiness': {'class': 'estimated', 'value': 61,
                'method': 'rhr_only_partial'},
            'resting_hr': {'class': 'ours', 'value': 52, 'method': 'hr_1min',
                'device_value': 54},
            'steps': {'class': 'device', 'value': 8412, 'method': 'device'},
            'strain': {'class': 'unavailable', 'reason': 'noWakeHr'},
          }),
      // The Garmin cards on Today: full, and each one with only part of its
      // data, so the degraded layouts are pictures too.
      'garmin_body_battery': const BodyBatteryCard(
          data: BodyBatteryView(max: 88, min: 21, charged: 54, drained: 47,
              curve: [(0, 30), (900, 60), (1800, 72)])),
      // PS-17: Garmin's intraday curve on 15-min buckets, with a gap where
      // the watch was off, and the faint stress lane underneath.
      'garmin_body_battery_intraday': BodyBatteryCard(
          data: _galleryIntradayBodyBattery(),
          now: DateTime.fromMillisecondsSinceEpoch(
              _galleryIntradayStartSec * 1000 + 40 * 900 * 1000)),
      'garmin_body_battery_peak_only': const BodyBatteryCard(
          data: BodyBatteryView(max: 80, min: 15)),
      'garmin_stress': const StressCard(
          data: StressView(avg: 31, restSec: 3600, lowSec: 1800,
              mediumSec: 900, highSec: 300)),
      'garmin_hrv_status': const HrvStatusCard(
          data: HrvStatusView(lastNight: 52, weeklyAvg: 55, balancedLow: 48,
              balancedUpper: 62, status: HrvStatus.balanced)),
      'garmin_today_section': const GarminTodaySection(
          loaded: true,
          garminSignedIn: false,
          data: GarminTodayData(
            garminDay: true,
            bodyBattery: BodyBatteryView(max: 76, min: 30),
            stress: StressView(avg: 28),
            hrv: HrvStatusView(lastNight: 47, status: HrvStatus.unbalanced),
          )),
      // Every accent, so a palette change is one picture rather than a hunt.
      'pill_every_colour': Builder(builder: (c) {
        final l = _galleryStrings(c);
        Widget group(List<Pill> statuses) => Wrap(spacing: S.x2, runSpacing: S.x2, children: statuses);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          group([Pill(l.readinessDetailMeasured, C.green, wrap: true),
            Pill(l.wearableEstimated, C.yellow, icon: LucideIcons.circleDashed, wrap: true),
            Pill(l.galleryRelative, C.purple, wrap: true)]),
          const SizedBox(height: S.x2),
          group([Pill(l.galleryNeedsAttention, C.orange, wrap: true),
            Pill(l.homeReadinessNotScored, C.red, wrap: true)]),
          const SizedBox(height: S.x2),
          group([Pill(l.activitySummaryPrivate, C.n500, icon: LucideIcons.lock, wrap: true),
            Pill(l.deviceUseBeta, C.blue, wrap: true)]),
        ]);
      }),
      'big_button_no_icon': const RoughNightSaveButton(hasSelection: false),
      'sub_tabs_five': Builder(builder: (c) {
        final l = _galleryStrings(c);
        var selected = 0;
        return StatefulBuilder(builder: (_, setState) => SubTabs([
          l.metricDetailToday, l.metricDetailRange7Days, l.metricDetailRange30Days,
          l.metricDetailRange6Months, l.metricDetailRangeYear,
        ], selected, (i) => setState(() => selected = i), color: C.domHealth));
      }),
      'nav_bar_no_sub': const NavBar('Component gallery'),
      // The oldest day on disk — back is dead, forward is live.
      'day_nav_oldest': Builder(builder: (_) {
        var day = _navDays.last;
        return StatefulBuilder(builder: (_, update) => DayNav(day: day, days: _navDays,
          onDay: (picked) => update(() => day = picked)));
      }),
      'section_no_action': Builder(builder: (c) {
        final l = AppLocalizations.of(c);
        return Section(l?.homeRingRecovery ?? 'Recovery', StatusCard(
            l?.homeNothingTodayTitle ?? 'Nothing recorded for today',
            l?.pairingPairedBody ?? 'Setting up the first sync.'));
      }),
      'inline_metrics_two': Builder(builder: (c) {
        final l = _galleryStrings(c);
        final units = unitsOf(c);
        final weight = MaterialLocalizations.of(c).formatDecimal(
            (units?.weightValue(1578) ?? 1578).round());
        return _syntheticExample(c, InlineMetrics([
          (l.activitySummaryTotalVolume, '$weight ${uiText(c, units?.weightUnit ?? 'kg')}', C.purple),
          (l.activityLiveSetsUnit, '4', C.n500),
        ]));
      }),
      'metric_row_absent': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return _syntheticExample(c, MetricRow(LucideIcons.wind, C.teal,
            l.healthRowRespRate, '—', sub: l.supplementNeedNights(4)));
      }),
    };

/// The share card in every archetype it can be.
///
/// Eight archetypes on the one card. The picture no longer changes with the
/// sport — that was the textured card, and it is gone — but the STATS do, and
/// the grid has to hold all of them: a hike prints six, a lift prints five,
/// and the old four-row ceiling silently dropped whatever came after.
Map<String, Widget> _shareCases() => {
      for (final s in _sessions.entries) 'share_${s.key}': _galleryPoster(PosterCard(s.value)),
    };

/// The fixture sessions, for a test that has to build one screen per
/// archetype. Public for the same reason [galleryCases] is: a test asserting
/// over its own copy of these would assert about a session the gallery does
/// not show.
List<ActivityResult> get gallerySessions => _sessions.values.toList();

/// Every activity the flow tab offers, flattened out of the catalogue groups.
List<Activity> get flowActivities =>
    [for (final g in activityLibrary) ...g.items];

/// One finished session per archetype, so the eight share cards and the eight
/// summaries have something real to draw. Deterministic throughout.
final _sessions = <String, ActivityResult>{
  'journey': _finished,
  'route': ActivityResult(
    activityByName('Running')!,
    start: DateTime(2026, 8, 12, 7, 5),
    duration: Motion.tick * 2712,
    avgHr: 156,
    maxHr: 181,
    // The drop in the minute after. Stored on every scored session and read by
    // nothing until now.
    hrr60: 27,
    vo2max: 47.2,
    calories: 604,
    hr: [for (var i = 0; i < 45; i++) 140 + (i * 23 % 37) * 1.0],
    zoneMinutes: const [2, 8, 19, 13, 3],
    route: _route,
    routePace: [for (var i = 0; i < _route.length; i++) (i % 20) / 20],
    distanceKm: 8.02,
  ),
  'strength': ActivityResult(
    activityByName('Weight training')!,
    start: DateTime(2026, 8, 11, 18, 40),
    duration: Motion.tick * 3320,
    avgHr: 112,
    calories: 388,
    strength: StrengthLog([
      for (var i = 0; i < 4; i++)
        LoggedSet('bench_press', 8 - i,
            loadKg: 70 + i * 5, at: DateTime(2026, 8, 11, 18, 45 + i * 4)),
      for (var i = 0; i < 3; i++)
        LoggedSet('barbell_row', 10,
            loadKg: 60, at: DateTime(2026, 8, 11, 19, 5 + i * 4)),
    ]),
  ),
  'laps': ActivityResult(
    activityByName('Swimming')!,
    start: DateTime(2026, 8, 10, 12, 15),
    duration: Motion.tick * 1980,
    avgHr: 134,
    calories: 421,
    distanceKm: 1.5,
    poolLengthM: 25,
    stroke: 'Freestyle',
    lapSecs: const [52, 54, 55, 53, 58, 61, 59, 57],
  ),
  'interval': ActivityResult(
    activityByName('Jump rope')!,
    start: DateTime(2026, 8, 9, 6, 30),
    duration: Motion.tick * 1140,
    avgHr: 158,
    maxHr: 186,
    calories: 302,
    rounds: const [
      IntervalRound(40, 20, avgHr: 148),
      IntervalRound(40, 20, avgHr: 159),
      IntervalRound(40, 25, avgHr: 166),
      IntervalRound(40, 30, avgHr: 171),
      IntervalRound(40, 35, avgHr: 174),
    ],
  ),
  'flow': ActivityResult(
    activityByName('Yoga') ?? activityByName('Stretching')!,
    start: DateTime(2026, 8, 8, 21, 10),
    duration: Motion.tick * 2400,
    avgHr: 72,
    calories: 118,
    breathsPerMin: 6.2,
    poses: const ['Down dog', 'Warrior II', 'Pigeon', 'Savasana'],
  ),
  'match': ActivityResult(
    activityByName('Tennis')!,
    start: DateTime(2026, 8, 7, 17, 0),
    duration: Motion.tick * 4560,
    avgHr: 141,
    maxHr: 179,
    calories: 712,
    hr: [for (var i = 0; i < 76; i++) 120 + (i * 31 % 51) * 1.0],
    zoneMinutes: const [8, 17, 24, 22, 5],
    gameScore: const [(6, 4), (3, 6), (7, 5)],
  ),
  'basic': ActivityResult(
    activityByName('Treadmill')!,
    start: DateTime(2026, 8, 6, 19, 30),
    duration: Motion.tick * 1800,
    avgHr: 147,
    maxHr: 168,
    calories: 356,
    hr: [for (var i = 0; i < 30; i++) 130 + (i * 17 % 33) * 1.0],
    zoneMinutes: const [1, 6, 14, 8, 1],
  ),
};

/// The live-session vocabulary. These are the pieces every `Live*` screen is
/// assembled from; the screens themselves are `Scaffold`s and belong on a
/// device, not in a scroll.
Map<String, Widget> _liveCases() => {
      'live_heart': const LiveHeart(LiveFeed(
          hr: 148,
          zone: 4,
          zoneMinutes: [6, 14, 22, 16, 4],
          bandConnected: true)),
      // The two absences say different things, and one card used to cover
      // both — it told a user whose band had dropped to adjust the fit of a
      // band that was not on their wrist.
      'live_heart_waiting':
          const LiveHeart(LiveFeed(bandConnected: true)),
      'live_heart_dropped': const LiveHeart(LiveFeed()),
      'live_big_num': Builder(
        builder: (c) => Surface(
          child: Column(children: [
            bigNum(P.of(c), '1:02:14', '', label: AppLocalizations.of(c)?.ecgDuration ?? 'Duration'),
            const SizedBox(height: S.x4),
            bigNum(P.of(c), displayFixed(unitsOf(c)?.distanceValue(12420) ?? 12.42, 2,
                locale: AppLocalizations.of(c)?.localeName), unitsOf(c)?.distanceUnit ?? 'km',
                label: AppLocalizations.of(c)?.workoutDistanceStatLabel ?? 'Distance'),
          ]),
        ),
      ),
      'live_stat_row': Builder(builder: (c) {
        final l = _galleryStrings(c);
        return _syntheticExample(c, Surface(child: statRow(P.of(c), [
          if (_finished.avgHr case final hr?)
            ('$hr ${l.activityLiveBpmUnit}', l.ecgAvgHr),
          if (_finished.calories case final energy?)
            ('$energy ${l.wearableUnitKcal}', l.wearableRowCalories),
          if (_finished.strain case final strain?)
            ('${displayFixed(strain, 1, locale: l.localeName)} / 21', l.wearableRowStrain),
        ])));
      }),
      'live_counter_buttons': const _RepCounterExample(),
    };

/// Rows. Everything that lives in a list — settings, sources, activities,
/// workbench tables. Each is captured with the LONGEST value its slot can
/// hold: `SourceRow` shipped an overflow because every fixture said
/// "Connected", and nothing said "Syncing · 4 minutes ago".
Map<String, Widget> _listCases() => {
      'set_row': Builder(
        builder: (c) {
          final l = _galleryStrings(c);
          final backup = DateTime(2026, 8, 16, 4, 12);
          return settingsGroup(c, l.settingsNavTitle, [
            SetRow(LucideIcons.bell, C.blue, l.settingsManageNotificationsRowTitle,
                onTap: () {}),
            SetRow(LucideIcons.ruler, C.blue, l.settingsUnitsRowTitle,
                value: l.settingsUnitsMetric, onTap: () {}),
            SetRow(LucideIcons.clock, C.n500, l.dataLastBackup,
                value: displayCompactTimestamp(c, backup),
                chevron: false),
            SetRow(LucideIcons.trash2, C.red, l.settingsResetDeleteEverything,
                danger: true, onTap: () {}),
          ]);
        },
      ),
      'source_row': Column(children: [
        SourceRow(
          HealthSource(
            name: 'WHOOP · Alex',
            kind: 'WHOOP 4 · wrist optical',
            tier: SourceTier.wristOptical,
            icon: LucideIcons.watch,
            connected: true,
            syncing: true,
            batteryPct: 18,
            lastData: DateTime(2026, 8, 16, 4, 12),
            isBand: true,
          ),
          onTap: () {},
        ),
        const SizedBox(height: S.x3),
        const SourceRow(HealthSource(
          name: 'iPhone',
          kind: 'Motion coprocessor',
          tier: SourceTier.phone,
          icon: LucideIcons.smartphone,
        )),
      ]),
      'tier_row': const Column(children: [
        TierRow(SourceTier.beatToBeat),
        SizedBox(height: S.x3),
        TierRow(SourceTier.wristOptical, filled: true),
      ]),
      'workout_quick_tile': workoutQuickRow(quickStart.sublist(0, 3), (_) {}),
      'activity_row': Builder(builder: (c) => Surface(
        pad: const EdgeInsets.symmetric(horizontal: S.x4),
        child: Column(children: [
          for (final (activity, weight) in [
            (activityByName('Trail running')!, 78.4),
            (activityByName('Weight training')!, null),
          ]) ActivityRow(activity, weightKg: weight, onTap: () => Navigator.of(c).push(
                MaterialPageRoute<void>(builder: (_) => ActivitySetup(activity, weightKg: weight)))),
        ]),
      )),
      'legend': const Surface(child: Legend.sleepStages()),
      'mono_table': Builder(builder: (c) {
        final l = AppLocalizations.of(c);
        String decimal(num value) => displayFixed(value, 1, locale: l?.localeName);
        return MonoTable(l?.readinessDetailWhatWentIntoIt ?? 'What went into it', [
          (l?.investigateRmssd ?? 'RMSSD', '${decimal(61.4)} ms'),
          (l?.investigateBaselineRmssd ?? 'Your baseline RMSSD', '${decimal(67.2)} ms'),
          (l?.diagnosticBaselineNights ?? 'Nights used for comparison', '14'),
          (l?.diagnosticRejectedIntervals ?? 'Rejected beat intervals', '${decimal(2.1)} %'),
        ], explanation: l?.rmssdDefinition);
      }),
      'investigate_row': Builder(builder: (c) => investigateRow(c, () {})),
      'no_data': const Surface(
          child: NoData(message: 'No nights recorded this week')),
      'moment_row': Builder(
        builder: (c) => Surface(
          child: Column(children: momentRows(c, _tlFull(AppLocalizations.of(c)).moments.where(
              (m) => m.at == _tlDay - 3600 || m.at == _tlAt(4, 12) || m.at == _tlAt(20, 2)).toList())),

        ),
      ),
      'sweep_finding_row': Surface(
        child: Column(
            children: [for (final f in _wcFindings) SweepFindingRow(f)]),
      ),
      ..._dayTimelineCases(),
      ..._monthGridCases(),
      ..._whatChangedCases(),
    };

// ── the day, in order ─────────────────────────────────────────────────────
//
// Built through the real `dayMoments` join rather than from hand-made rows:
// the ordering, the off-wrist floor and the "this has no clock, so it is not
// on the clock" split are the parts worth having a case for, and a list of
// pre-sorted fixtures would exercise none of them.

/// Local midnight of a fixed day, so the fixture reads the same every run.
final int _tlDay =
    DateTime(2026, 8, 14).millisecondsSinceEpoch ~/ 1000;
int _tlAt(int h, [int m = 0]) => _tlDay + h * 3600 + m * 60;

Map<String, dynamic> get _tlJoin => {
      'day_start': _tlDay,
      'sleep': [
        {'onset_ts': _tlDay - 3600, 'wake_ts': _tlAt(6, 42)},
      ],
      'naps': [
        {'start': _tlAt(14, 10), 'end': _tlAt(14, 48), 'duration_min': 38},
      ],
      'sessions': [
        {
          'start_ts': _tlAt(18, 5),
          'end_ts': _tlAt(19, 20),
          'type': 'football',
          'duration_min': 75,
          'avg_hr': 141,
        },
      ],
      'events': [
        // Delivered twice, which the strap really does — the row must appear
        // once.
        {'event_id': 7, 'ts': _tlAt(20, 5)},
        {'event_id': 7, 'ts': _tlAt(20, 5)},
        {'event_id': 8, 'ts': _tlAt(20, 55)},
      ],
      'highs': {
        'peak_hr': {'v': 176, 't': _tlAt(18, 51)},
        'low_hr': {'v': 44, 't': _tlAt(4, 12)},
      },
    };

TimelineData _tlFull(AppLocalizations? l) => TimelineData(
      day: '2026-08-14',
      days: const ['2026-08-15', '2026-08-14', '2026-08-13'],
      moments: dayMoments(
        l: l,
        timeline: _tlJoin,
        wear: {
          'segments': [
            {'on': false, 'start': _tlAt(20, 2), 'end': _tlAt(20, 58), 'len_min': 56},
            // Under the floor: a three-minute dropout is not an event in a day.
            {'on': false, 'start': _tlAt(11, 0), 'end': _tlAt(11, 3), 'len_min': 3},
          ],
        },
        meals: [
          FoodEntry(
            id: 'm1',
            date: '2026-08-14',
            meal: 'breakfast',
            label: l?.galleryPorridge ?? 'Porridge with blueberries and honey',
            atTs: _tlAt(8, 20),
            kcal: 412,
          ),
          // No time on it: it belongs under the axis, not on it.
          const FoodEntry(
              id: 'm2', date: '2026-08-14', meal: 'snack', label: 'Flapjack'),
        ],
        doses: [(label: l?.galleryVitaminDose ?? 'Vitamin D 1000 IU', at: _tlAt(8, 32))],
        journal: const {
          'caffeine_mg': JournalMetricValue(175, atMinuteOfDay: 16 * 60 + 40),
          'alcohol_units': JournalMetricValue(2),
        },
        fields: kJournalFields,
      ),
      notes: dayNotes(
        l: l,
        meals: [
          const FoodEntry(
              id: 'm2', date: '2026-08-14', meal: 'snack', label: 'Flapjack'),
        ],
        journal: const {'alcohol_units': JournalMetricValue(2)},
        fields: kJournalFields,
        journalRows: const [
          {
            'date': '2026-08-14',
            'tags_json': '["late meal","travel"]',
            'note': 'Long drive back, ate at the services around eleven.',
          },
        ],
      ),
    );

Map<String, Widget> _dayTimelineCases() => {
      'timeline_day': Builder(
          builder: (c) =>
              Column(children: timelineBody(c, _tlFull(AppLocalizations.of(c))))),
      // A day without timeline entries carries no evidence of wear.
      'timeline_empty': Builder(
          builder: (c) =>
              Column(children: timelineBody(c, const TimelineData(day: '2026-08-14')))),
      // Logged, but nothing carrying a time. The axis is empty and the block
      // underneath is not — which is the distinction the whole file is built on.
      'timeline_untimed_only': Builder(
        builder: (c) => Column(
          children: timelineBody(
            c,
            TimelineData(
              day: '2026-08-14',
              notes: dayNotes(
                l: AppLocalizations.of(c),
                journal: const {'alcohol': JournalMetricValue(2)},
                fields: kJournalFields,
                journalRows: const [
                  {'date': '2026-08-14', 'tags_json': '["travel"]', 'note': ''},
                ],
              ),
            ),
          ),
        ),
      ),
    };

// ── the month, as three strips ────────────────────────────────────────────

final DateTime _now = DateTime.now();

/// A month of a metric: enough history to shade against, and four days
/// missing, so both cell states are in every picture.
List<ChartPoint> _gridPoints(double base, double spread, {int days = 60}) => [
      for (var i = days - 1; i >= 0; i--)
        if (i % 9 != 3)
          (
            // `DateTime(y, m, d - i)` rather than a `Duration`: durations in
            // lib/ui2 are motion, and the token test enforces it.
            t: DateTime(_now.year, _now.month, _now.day - i)
                    .millisecondsSinceEpoch ~/
                1000,
            v: base + (i * 37 % 23) / 23 * spread,
          ),
    ];

Map<String, Widget> _monthGridCases() => {
      'month_grid': MonthGrid([
        gridRow('sleep', _gridPoints(360, 140)),
        gridRow('readiness', _gridPoints(38, 55)),
        gridRow('strain', _gridPoints(4, 12)),
      ]),
      // A fortnight in. One metric has a range to place a day inside and two
      // do not, and the two that do not say so in words rather than in a
      // paler version of the same claim.
      'month_grid_calibrating': MonthGrid([
        gridRow('sleep', _gridPoints(360, 140, days: 20)),
        gridRow('readiness', _gridPoints(38, 55, days: 6)),
        gridRow('strain', _gridPoints(4, 12, days: 2)),
      ]),
    };

// ── what changed ──────────────────────────────────────────────────────────

const _wcFindings = [
  SweepFinding(
      key: 'rhr',
      text: 'resting heart rate 68 bpm — the highest in 45 days '
          '(usually 53–55 bpm)',
      z: 3.4,
      high: true),
  SweepFinding(
      key: 'rmssd',
      text: 'HRV 32 ms — below your usual range (usually 41–58 ms)',
      z: -2.7,
      high: false),
];

Map<String, Widget> _whatChangedCases() => {
      'what_changed': Builder(
        builder: (c) => Column(
          children: whatChangedBody(
            c,
            WhatChangedData(
              day: dayLabelOf(_now),
              findings: _wcFindings,
              longestHistory: 45,
              hadToday: true,
              grid: [gridRow('readiness', _gridPoints(38, 55))],
            ),
          ),
        ),
      ),
      // The normal night, and the one the screen is most likely to get wrong
      // by padding it out with numbers to look like more.
      'what_changed_quiet': Builder(
        builder: (c) => Column(
          children: whatChangedBody(
            c,
            const WhatChangedData(
                day: '2026-08-14',
                longestHistory: 45,
                hadToday: true,
                metricsWithHistory: ['resting heart rate', 'HRV']),
          ),
        ),
      ),
      'what_changed_calibrating': Builder(
        builder: (c) => Column(
          children: whatChangedBody(
            c,
            const WhatChangedData(
                day: '2026-08-14', longestHistory: 6, hadToday: true),
          ),
        ),
      ),
    };

/// Onboarding and import — the two flows a user sees exactly once, which is
/// why they are the two nobody re-checks after a change.
Map<String, Widget> _onboardingCases() => {
      'import_report': Builder(builder: (c) => ImportReport(ImportOutcome(
          source: _galleryStrings(c).importSourceRawSensor,
          days: 412, lateRows: 38, strandedDays: 2))),
      'import_report_failed': const ImportReport(ImportOutcome(
          source: 'physiological_cycles.csv', unrecognisedColumns: 'timestamp, value')),
    };

/// A REAL run, on a real park loop, so the poster can be seen doing the one
/// thing the offline case cannot show: sitting on actual streets.
///
/// Deliberately not in [galleryCases]. Every case in that map is swept for
/// overflow at five text scales, and a case that reaches
/// the network would make that a function of the wifi. This is
/// screen-only, opt-in, and fetches nothing until it is on screen.
final _demoRun = ActivityResult(
  activityByName('Running')!,
  start: DateTime(2026, 8, 16, 6, 40),
  duration: Motion.tick * 920,
  avgHr: 152,
  maxHr: 171,
  calories: 214,
  strain: 8.4,
  distanceKm: 3.07,
  hr: [for (var i = 0; i < 15; i++) 138 + (i * 23 % 29) * 1.0],
  zoneMinutes: const [1, 3, 6, 4, 1],
  geo: _demoLoop,
  route: _normalisedDemoLoop,
  routePace: [for (var i = 0; i < _demoLoop.length; i++) (i * 7 % 20) / 20],
);

/// A lap of Cubbon Park, Bengaluru — about 3.07 km. Real coordinates, because
/// the whole point is that the tiles underneath are a real place.
const _demoLoop = <(double, double)>[
  (12.9763, 77.597333),
  (12.977093, 77.597514),
  (12.977862, 77.597305),
  (12.978521, 77.596848),
  (12.979079, 77.596298),
  (12.979556, 77.595704),
  (12.979903, 77.595035),
  (12.980017, 77.594288),
  (12.979867, 77.593545),
  (12.97958, 77.5929),
  (12.979384, 77.592342),
  (12.979424, 77.591733),
  (12.979626, 77.59093),
  (12.979724, 77.589952),
  (12.979465, 77.589029),
  (12.978799, 77.588459),
  (12.9779, 77.588388),
  (12.977021, 77.588702),
  (12.9763, 77.589124),
  (12.975704, 77.589429),
  (12.975126, 77.58959),
  (12.974521, 77.589739),
  (12.973936, 77.590009),
  (12.973428, 77.590427),
  (12.972974, 77.59093),
  (12.972499, 77.59148),
  (12.971988, 77.59212),
  (12.97158, 77.5929),
  (12.971505, 77.593768),
  (12.971907, 77.594541),
  (12.972697, 77.595035),
  (12.973595, 77.595229),
  (12.974323, 77.595318),
  (12.974799, 77.595569),
  (12.975164, 77.596102),
  (12.975632, 77.596787),
  (12.9763, 77.597333),
];

/// The same loop in the 0…1 box, so the no-map fallback draws the same shape.
final _normalisedDemoLoop = () {
  var loLat = _demoLoop.first.$1, hiLat = loLat;
  var loLng = _demoLoop.first.$2, hiLng = loLng;
  for (final (lat, lng) in _demoLoop) {
    loLat = min(loLat, lat);
    hiLat = max(hiLat, lat);
    loLng = min(loLng, lng);
    hiLng = max(hiLng, lng);
  }
  final k = cos((loLat + hiLat) / 2 * pi / 180).abs();
  final w = (hiLng - loLng) * k, h = hiLat - loLat;
  final span = max(w, h);
  final dx = (1 - w / span) / 2, dy = (1 - h / span) / 2;
  return [
    for (final (lat, lng) in _demoLoop)
      Offset(dx + (lng - loLng) * k / span, dy + (hiLat - lat) / span),
  ];
}();

/// The poster with a live basemap, and a photo slot.
///
/// Everything else in the gallery is a pure function of its fixtures. This one
/// is not — it fetches tiles and it reads a file the user picks — which is
/// exactly why it lives at the bottom of the screen, behind its own button,
/// and not in the map the sweeps run.
class _PosterPreview extends StatefulWidget {
  const _PosterPreview();

  @override
  State<_PosterPreview> createState() => _PosterPreviewState();
}

class _PosterPreviewState extends State<_PosterPreview> {
  RouteMosaic? _mosaic;
  File? _photo;
  bool _loading = false;
  bool _tried = false;

  /// The card, as pixels. This is the only place in the app a share can be
  /// exercised without a recorded session, so it captures the SAME way the
  /// share sheet does — boundary, 3×, `shareXFiles` with an anchor.
  final _card = GlobalKey();
  bool _sharing = false;

  @override
  void dispose() {
    _mosaic?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _tried = true;
    });
    // The card's own map styling, not the reader's palette — the same two
    // tokens the real share sheet passes, so this preview cannot show a map
    // the shipped card would never draw.
    final m = await buildRouteMosaic(
      _demoLoop,
      width: kPosterMapW.round() * 3,
      height: kPosterMapH(PosterFormat.post).round() * 3,
      bg: C.mapFloor,
      ink: C.mapCeil,
    );
    if (!mounted) {
      m?.dispose();
      return;
    }
    setState(() {
      _mosaic?.dispose();
      _mosaic = m;
      _loading = false;
    });
  }

  Future<void> _pick() async {
    try {
      final picked = await FilePicker.platform
          .pickFiles(type: FileType.image, allowMultiple: false);
      final path = picked?.files.single.path;
      if (path != null && mounted) setState(() => _photo = File(path));
    } catch (_) {/* cancelled, or no picker — neither is an error */}
  }

  /// Share the card that is on screen, rather than re-drawing a second,
  /// slightly different one. The anchor is `shareOrigin` from share.dart and
  /// not a rect invented here: `UIActivityViewController` is a popover on iPad
  /// and `share_plus` throws rather than guessing without one.
  Future<void> _share() async {
    if (_sharing) return;
    _sharing = true;
    final origin = shareOrigin(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final boundary =
          _card.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) return;
      await Share.shareXFiles(
        [
          XFile.fromData(png.buffer.asUint8List(),
              mimeType: 'image/png', name: 'poster.png'),
        ],
        sharePositionOrigin: origin,
      );
    } catch (e) {
      messenger.showSnackBar(
          const SnackBar(content: Text('Could not open the share sheet.')));
      debugPrint('gallery share failed: $e');
    } finally {
      _sharing = false;
    }
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('poster · live', style: F.over.copyWith(color: p.ink3)),
      const SizedBox(height: S.x2),
      Center(
        child: RepaintBoundary(
          key: _card,
          child: PosterCard(
            _demoRun,
            photo: _photo == null ? null : FileImage(_photo!),
            mosaic: _mosaic,
          ),
        ),
      ),
      const SizedBox(height: S.x3),
      Surface(
        pad: const EdgeInsets.symmetric(horizontal: S.x4),
        child: Column(children: [
          SetRow(LucideIcons.map, C.green,
              _mosaic == null ? 'Load the map' : 'Reload the map',
              sub: 'A real lap of Cubbon Park — fetches OpenStreetMap tiles',
              value: _loading ? 'Loading' : '',
              onTap: _loading ? null : _load),
          Divider(color: p.line, height: 1),
          SetRow(LucideIcons.imagePlus, C.purple,
              _photo == null ? 'Add a photo' : 'Change photo',
              sub: 'From this phone. Nothing is uploaded', onTap: _pick),
          if (_photo != null) ...[
            Divider(color: p.line, height: 1),
            SetRow(LucideIcons.trash2, C.red, 'Remove the photo',
                chevron: false, onTap: () => setState(() => _photo = null)),
          ],
          Divider(color: p.line, height: 1),
          SetRow(LucideIcons.share2, C.blue, 'Share this card',
              sub: 'The real export — the boundary above, at 3×',
              chevron: false, onTap: _share),
        ]),
      ),
      if (_tried && !_loading && _mosaic == null) ...[
        const SizedBox(height: S.x3),
        const StatusCard(
          'No map came back',
          'The tiles could not be fetched, so the route is drawn on its own — '
              'which is exactly what the card does on a phone with no signal.',
          icon: LucideIcons.mapPinOff,
        ),
      ],
    ]);
  }
}

// ══════════════════ THE SCREEN ══════════════════

// ══════════════════ the activity flows ══════════════════
//
// Every activity in the catalogue, walkable end to end. A component scroll
// shows the pieces; it cannot show the ORDER — which screen follows which,
// what the hero says at each step, which tabs an archetype gets — and the
// order is what a person opening this is checking.
//
// The eight hand-written sessions above are richer than anything synthesised
// (a real loop, a heart-rate dropout, a named top set), so an activity that
// has one uses it. The other sixty-three are built from the catalogue entry
// itself — see [_placeholder].

/// A deterministic 0…1 from a name and a salt.
///
/// FNV-1a rather than `name.hashCode`: Dart's string hash is stable within a
/// run and NOT across them, which is the one property a fixture must not have
/// — a gallery that reshuffles between launches is a gallery you cannot
/// compare two screenshots of.
double _n(String name, int salt) {
  var h = 2166136261 ^ salt;
  for (final u in name.codeUnits) {
    h = ((h ^ u) * 16777619) & 0xFFFFFFFF;
  }
  return (h % 1000) / 1000;
}

/// The body weight the placeholder calories are costed at.
///
/// A real screen has no default weight — [Activity.kcal] returns null without
/// one, and that is the whole point of it. This is a FIXTURE constant, named
/// so that it cannot be mistaken for one: it exists so the calorie row has
/// something to draw, and it never leaves this file.
const _fixtureWeightKg = 72.0;

/// A finished session for [a], invented from its own catalogue entry.
///
/// Every number is derived from the activity's MET, track and name, so a
/// 1.3-MET meditation and a 23-MET sprint cannot end up sharing a heart-rate
/// curve — which is what a single shared fixture would have done, and is
/// exactly the class of bug the gallery exists to catch. The one activity
/// with NO MET falls back to a preview-only 5.0 for the shape, and keeps its
/// real null calories — see below.
///
/// This is a PREVIEW, not a measurement, and nothing outside the gallery may
/// read it. What it is faithful about is SHAPE: which fields an archetype
/// fills and which it leaves null, so the screen has to handle the same
/// absences here that it handles on a device.
ActivityResult _placeholder(Activity a) {
  final arch = archOf(a);
  final mins = 18 + (_n(a.name, 1) * 57).round();
  // The catch-all activity has no MET (it names no activity), and a fixture
  // still has to draw a heart rate and a zone spread. 5.0 is invented HERE,
  // in the preview, where inventing is the whole job — `calories` below stays
  // `a.kcal(...)` and so previews the absent figure the real screen shows.
  final met = a.met ?? 5.0;
  final avg = (58 + met * 7).clamp(50, 172).round();
  final peak = (avg + 9 + _n(a.name, 3) * 24).clamp(avg + 4, 198).round();

  // One slot per minute, and a dropout in roughly a quarter of them, because
  // a preview where the band never misses a beat is a preview that never
  // shows the hole the chart is supposed to draw.
  final drop = _n(a.name, 9) < .25;
  final hr = [
    for (var i = 0; i < mins; i++)
      drop && i > mins ~/ 3 && i < mins ~/ 3 + 4
          ? null
          : avg - 8 + (i * 13 % 21) * 1.0,
  ];

  // Mass moves up the zones with the MET. Meditation sits in Z1; a sprint
  // session spends its minutes at the top.
  final hard = (met / 23).clamp(0.0, 1.0);
  final w = [1.6 - hard, 1.4 - hard * .5, .9 + hard, .4 + hard * 1.4, .1 + hard];
  final sum = w.reduce((x, y) => x + y);
  final zones = [for (final x in w) (mins * x / sum)];

  // Fixed, never `DateTime.now()`. Spread over the preceding fortnight so a
  // list of them does not read as one impossible afternoon.
  final start = DateTime(2026, 8, 14, 6, 0)
      .subtract(Motion.tick * ((_n(a.name, 4) * 1209600).round()));

  // Speed from the MET, which is the only thing the catalogue knows about how
  // fast this activity moves. Good enough for a picture, and wrong enough
  // that nobody could mistake it for a recording.
  final km = double.parse((met * 1.02 * mins / 60).toStringAsFixed(2));
  final paceSec = (mins * 60 / km).round();
  final onRoute = arch == Arch.route || arch == Arch.journey;
  // Laps are TAPPED, never measured — so the lap times are the invention here
  // and the swim distance falls out of them, not the other way round.
  final laps = arch == Arch.laps ? 8 + (_n(a.name, 7) * 22).round() : 0;

  // One constructor, not a chain of `copyWith`: the record's own `copyWith`
  // deliberately carries the archetype fields through rather than taking
  // them, because on a device nothing may swap a session's laps for its
  // rounds. A fixture is not the reason to widen it.
  return ActivityResult(
    a,
    start: start,
    duration: Motion.tick * (mins * 60),
    private: a.private,
    avgHr: avg,
    maxHr: peak,
    calories: a.kcal(_fixtureWeightKg, mins),
    strain:
        double.parse((met * mins / 60 * 1.15).clamp(0, 21).toStringAsFixed(1)),
    hr: hr,
    zoneMinutes: zones,
    // Only a GPS activity gets a line. An indoor row or a treadmill leaves
    // this empty and the screen says so — which is the state worth previewing.
    route: onRoute && a.gps ? _route : const [],
    routePace: onRoute && a.gps
        ? [for (var i = 0; i < _route.length; i++) (i % 20) / 20]
        : null,
    distanceKm: switch (arch) {
      Arch.route || Arch.journey => a.gps ? km : null,
      Arch.laps => laps * 25 / 1000,
      _ => null,
    },
    splits: onRoute && a.gps
        ? [
            for (var i = 1; i <= km.floor(); i++)
              KmSplit(i.toDouble(), paceSec + (i * 7 % 19) - 9,
                  avgHr: avg + (i * 5 % 11) - 5),
          ]
        : const [],
    elevationM: arch == Arch.journey ? _metres : const [],
    gainM: arch == Arch.journey
        ? 120 + (_n(a.name, 5) * 620).roundToDouble()
        : null,
    lossM: arch == Arch.journey
        ? 110 + (_n(a.name, 6) * 600).roundToDouble()
        : null,
    // Two lifts, one loaded and one not: the unloaded-set caveat is a real
    // state of this screen, and a preview that never enters it is a preview
    // of half the screen.
    strength: arch == Arch.strength
        ? StrengthLog([
            for (var i = 0; i < 4; i++)
              LoggedSet(exerciseLibrary[0].key, 10 - i,
                  loadKg: 55 + i * 5 + (_n(a.name, 8) * 20).roundToDouble(),
                  at: start.add(Motion.tick * (240 * i))),
            for (var i = 0; i < 3; i++)
              LoggedSet(exerciseLibrary[8].key, 8,
                  at: start.add(Motion.tick * (1400 + 200 * i))),
          ])
        : StrengthLog.empty,
    lapSecs: [for (var i = 0; i < laps; i++) 48 + (i * 9 % 17)],
    poolLengthM: arch == Arch.laps ? 25 : null,
    stroke: arch == Arch.laps ? 'Freestyle' : null,
    rounds: arch == Arch.interval
        ? [
            for (var i = 0; i < 5 + (_n(a.name, 2) * 7).round(); i++)
              IntervalRound(30 + (i * 7 % 25), 15 + (i * 5 % 20),
                  avgHr: avg + i * 3),
          ]
        : const [],
    poses: arch == Arch.flow
        ? _poses.take(3 + (_n(a.name, 3) * 4).round()).toList()
        : const [],
    breathsPerMin: arch == Arch.flow
        ? double.parse((5 + _n(a.name, 4) * 6).toStringAsFixed(1))
        : null,
    gameScore: arch == Arch.match
        ? [
            for (var i = 0; i < 2 + (_n(a.name, 5) * 2).round(); i++)
              (6, 2 + (i * 3 % 5)),
          ]
        : const [],
  );
}

const _poses = [
  'Down dog', 'Warrior II', 'Pigeon', 'Child\'s pose', 'Bridge',
  'Triangle', 'Savasana',
];

/// The fixture behind an activity's flow: the hand-written session if it has
/// one, the synthesised one otherwise.
///
/// A GPS activity is then given REAL coordinates. This is not decoration: the
/// share sheet offers the Poster style only when `geo.length >= 2`, and the
/// Poster is what carries the OpenStreetMap basemap and the photo picker. A
/// flow built on the normalised 0…1 path alone silently hid both — the map,
/// the tile fetch, the attribution, the offline `StatusCard` and the whole
/// photo slot were unreachable from every one of these screens.
ActivityResult flowFixture(Activity a) {
  final base = _sessions.values
          .where((s) => s.activity.name == a.name)
          .firstOrNull ??
      _placeholder(a);
  if (!a.gps || base.geo.isNotEmpty) return base;
  return base.copyWith(
    geo: _demoLoop,
    // The SAME loop in both spaces, or the painters and the basemap draw two
    // different runs — the normalised path is what the no-map fallback uses.
    route: _normalisedDemoLoop,
    routePace: [
      for (var i = 0; i < _normalisedDemoLoop.length; i++) (i % 20) / 20,
    ],
  );
}

/// Every activity in the catalogue, grouped as the picker groups them. Tapping
/// one opens its flow.
class _Flows extends StatelessWidget {
  const _Flows();

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return ListView(
      padding: const EdgeInsets.fromLTRB(S.x4, S.x4, S.x4, S.x10),
      children: [
        for (final g in activityLibrary) ...[
          Text('${g.name.toUpperCase()} · ${g.items.length}',
              style: F.over.copyWith(color: p.ink3)),
          const SizedBox(height: S.x2),
          Surface(
            pad: const EdgeInsets.symmetric(horizontal: S.x4),
            child: Column(children: [
              for (final (i, a) in g.items.indexed) ...[
                SetRow(a.icon, a.color, a.name,
                    sub: archLabel(archOf(a)),
                    onTap: () => Navigator.of(c).push(MaterialPageRoute<void>(
                        builder: (_) => _FlowScreen(a)))),
                if (i < g.items.length - 1)
                  Divider(color: p.line, height: 1),
              ],
            ]),
          ),
          const SizedBox(height: S.x6),
        ],
      ],
    );
  }
}

/// One activity's flow, in the order the app walks it.
///
/// Every row pushes the REAL screen — the same `ActivityPicker`,
/// `ActivitySetup`, `liveFor`, `ActivitySummary` and `ShareSheet` the app
/// routes to — over [ActivityHost.none]. Nothing is persisted and nothing
/// reads the database, which is the only reason a gallery can push them.
class _FlowScreen extends StatelessWidget {
  final Activity a;
  const _FlowScreen(this.a);

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final r = flowFixture(a);
    final synthetic = !_sessions.values.any((s) => s.activity.name == a.name);
    // Live really runs: it starts its 1 Hz tick with no feed behind it, so the
    // clock moves and the heart rate does not. Finishing it pops to the app
    // root the same way the real one does — the Summary row below is the way
    // to see the end of a session without leaving.
    final stages = <(String, IconData, String, Widget)>[
      ('Pick', LucideIcons.listChecks, 'The catalogue, as the app opens it',
          const ActivityPicker()),
      ('Set up', LucideIcons.sliders, 'Goal, target and privacy',
          ActivitySetup(a)),
      ('Live', LucideIcons.circleDot, 'Runs for real, with no band behind it',
          liveFor(a)),
      ('Summary', LucideIcons.flag, 'What this session becomes',
          ActivitySummary(r, weightKg: _fixtureWeightKg)),
      ('Share', LucideIcons.share2, 'Styles, stat chips and the card',
          ShareSheet(r)),
    ];
    return Scaffold(
      backgroundColor: p.bg,
      body: StudioFade.safe(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: S.x4),
            child: NavBar(a.name,
                sub: a.met == null
                    ? archLabel(r.arch).toUpperCase()
                    : '${archLabel(r.arch).toUpperCase()} · '
                        '${a.met!.toStringAsFixed(1)} MET'),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x10),
              children: [
                Surface(
                  pad: const EdgeInsets.symmetric(horizontal: S.x4),
                  child: Column(children: [
                    for (final (i, s) in stages.indexed) ...[
                      SetRow(s.$2, a.color, s.$1,
                          sub: s.$3,
                          onTap: () => Navigator.of(c).push(
                              MaterialPageRoute<void>(builder: (_) => s.$4))),
                      if (i < stages.length - 1)
                        Divider(color: p.line, height: 1),
                    ],
                  ]),
                ),
                const SizedBox(height: S.x4),
                if (synthetic)
                  const StatusCard(
                    'These numbers are invented',
                    'Derived from this activity\'s MET and name so the '
                        'screens have something to draw — or from a '
                        'preview-only stand-in, where the activity has no '
                        'MET. The SHAPE is real: the fields this archetype '
                        'fills, and the ones it leaves empty.',
                    icon: LucideIcons.flaskConical,
                  )
                else
                  const StatusCard(
                    'A hand-written fixture',
                    'This one carries a real loop, a heart-rate dropout and a '
                        'named top set — the awkward cases.',
                    icon: LucideIcons.pin,
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

/// The whole design system on one scroll, at a scale and a theme you choose.
///
/// The two controls are the point. 2.0× and 3.1× are what iOS hands an app
/// whose owner turned on Larger Accessibility Sizes, and the dark palette is
/// solved separately from the light one — both are places a component can be
/// wrong while looking perfect on the machine it was written on.
class GalleryScreen extends StatefulWidget {
  const GalleryScreen({super.key});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  static const _scales = [1.0, 1.4, 2.0, 3.1];

  int _scale = 0;
  int _theme = 0;

  /// Flows first. The component scroll is what the sweeps cover; the flow is
  /// what a person opens the gallery to walk.
  int _mode = 0;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final cases = galleryCases();
    final flows = _mode == 0;
    // Named, NOT `Brightness.values[_theme - 1]`. Flutter declares the enum
    // as `{ dark, light }` — dark first — so indexing it against a
    // ['System', 'Light', 'Dark'] tab list handed 'Light' the dark theme and
    // 'Dark' the light one. Both tabs worked, both showed the wrong palette,
    // and the whole point of this screen is that dark is solved separately
    // from light: every review done through it was reviewing the other one.
    final brightness = switch (_theme) {
      1 => Brightness.light,
      2 => Brightness.dark,
      _ => Theme.of(c).brightness,
    };
    return Scaffold(
      backgroundColor: p.bg,
      body: StudioFade.safe(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: S.x4),
            // The title is the label on the Settings row that opens it. A
            // screen whose name changes with its tab is a screen nobody can
            // be told to go to.
            child: NavBar('Component gallery',
                sub: flows
                    ? '${flowActivities.length} ACTIVITY FLOWS'
                    : '${cases.length} COMPONENTS'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x3),
            child: Column(children: [
              SubTabs(const ['Flows', 'Components'], _mode,
                  (i) => setState(() => _mode = i),
                  color: C.domMove),
              const SizedBox(height: S.x2),
              SubTabs(const ['1.0×', '1.4×', '2.0×', '3.1×'], _scale,
                  (i) => setState(() => _scale = i),
                  color: C.domHealth),
              const SizedBox(height: S.x2),
              SubTabs(const ['System', 'Light', 'Dark'], _theme,
                  (i) => setState(() => _theme = i),
                  color: C.domHealth),
            ]),
          ),
          // The controls stay at the app's own scale and theme; only what is
          // under test is overridden, or a 3.1× stepper would push itself off
          // the screen it exists to control.
          Expanded(
            child: Theme(
              data: buildTheme(brightness),
              child: Builder(builder: (c) {
                final gp = P.of(c);
                return MediaQuery(
                  data: MediaQuery.of(c)
                      .copyWith(textScaler: TextScaler.linear(_scales[_scale])),
                  child: ColoredBox(
                    color: gp.bg,
                    child: flows
                        ? const _Flows()
                        : ListView(
                            padding: const EdgeInsets.fromLTRB(
                                S.x4, S.x4, S.x4, S.x10),
                            children: [
                              // FIRST, not last. It is the only case that
                              // touches the network or the filesystem, and it
                              // is also the one worth opening the gallery for
                              // — burying it under ninety other cases at 3.1x
                              // text would make it unreachable in practice.
                              const _PosterPreview(),
                              const SizedBox(height: S.x6),
                              for (final e in cases.entries) ...[
                                Text(e.key,
                                    style: F.over.copyWith(color: gp.ink3)),
                                const SizedBox(height: S.x2),
                                e.value,
                                const SizedBox(height: S.x6),
                              ],
                            ],
                          ),
                  ),
                );
              }),
            ),
          ),
        ]),
      ),
    );
  }
}

class _RenameBandExample extends StatefulWidget {
  const _RenameBandExample();

  @override
  State<_RenameBandExample> createState() => _RenameBandExampleState();
}

class _RenameBandExampleState extends State<_RenameBandExample> {
  String _name = 'WHOOP 4A1B2C';
  bool _editing = true;

  @override
  Widget build(BuildContext context) {
    final l = _galleryStrings(context);
    if (!_editing) {
      return SetRow(LucideIcons.tag, C.blue, l.devicesName,
          value: _name, onTap: () => setState(() => _editing = true));
    }
    // A gallery list is unbounded vertically. Give the adaptive dialog a
    // viewport so its actions stay visible when the rules expand.
    final media = MediaQuery.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: (media.size.height - media.viewPadding.vertical - S.x4 * 2)
            .clamp(0.0, double.infinity),
      ),
      child: RenameBandDialog(current: _name, onFinished: (name) => setState(() {
        if (name != null) _name = name;
        _editing = false;
      })),
    );
  }
}

class _RepCounterExample extends StatefulWidget {
  const _RepCounterExample();
  @override
  State<_RepCounterExample> createState() => _RepCounterExampleState();
}

class _RepCounterExampleState extends State<_RepCounterExample> {
  int reps = 8;

  @override
  Widget build(BuildContext c) => Surface(child: strengthStepper(
    c, P.of(c), AppLocalizations.of(c)?.activityLiveRepsLabel ?? 'Reps', '$reps', '',
    () => setState(() => reps = max(1, reps - 1)),
    () => setState(() => reps = min(kMaxStrengthReps, reps + 1)),
    null,
  ));
}

class _NightScrubberExample extends StatefulWidget {
  const _NightScrubberExample({this.showBlock = false});

  final bool showBlock;

  @override
  State<_NightScrubberExample> createState() => _NightScrubberExampleState();
}

class _NightScrubberExampleState extends State<_NightScrubberExample> {
  double? _position;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    String at(double x) {
      String timeAt(double fraction) =>
          formatMinuteOfDay((23 * 60 + 10 + (fraction * 450).floor()) % 1440);
      final slot = (x * _night.length).floor().clamp(0, _night.length - 1);
      final stage = _night[slot].label(l);
      var time = timeAt(x);
      if (widget.showBlock) {
        var first = slot, end = slot + 1;
        while (first > 0 && _night[first - 1] == _night[slot]) {
          first--;
        }
        while (end < _night.length && _night[end] == _night[slot]) {
          end++;
        }
        time = '${timeAt(first / _night.length)} – ${timeAt(end / _night.length)}';
      }
      return l?.sleepDetailScrubAt(time, stage) ?? '$time, $stage';
    }

    final lane = MediaQuery.textScalerOf(c).scale(24);
    return Surface(child: hypnogramFrame(c, _night, lane, const {}, Scrubber(
        value: _position,
        onChanged: (v) => setState(() => _position = v),
        step: 1 / _night.length,
        label: l?.sleepDetailHypnogramLabel ?? 'Hypnogram',
        describe: at,
        child: RepaintBoundary(child: CustomPaint(
          size: Size.infinite, painter: Hypnogram(_night, p, selectedX: _position),
        )),
      ),
      title: l?.healthSubLastNight ?? 'Last night',
      unit: l?.sleepDetailStagesSection ?? 'Sleep stages',
      times: [for (final minute in [1390, 175, 400]) formatMinuteOfDay(minute)],
      selectedReading: _position == null ? null : at(_position!),
      footnote: widget.showBlock
          ? (l?.sleepPhaseTimeHint ?? 'Tap or swipe to see when a stage starts and ends.')
          : (l?.sleepDetailTapDragNone ?? 'Tap or drag the chart for any moment of the night.'),
    ));
  }
}

// ── WHOOP MG ECG gallery fixtures ─────────────────────────────────────────

/// A synthetic, ECG-shaped trace for the preview case: a slow wave with a
/// sharp spike each second. A fixture for the eye, never presented as data.
EcgWaveformBuffer _ecgDemoBuffer() {
  final b = EcgWaveformBuffer(capacity: 600);
  b.push(Int16List.fromList(List.generate(600, (i) {
    final wave = (120 * sin(i / 100 * 2 * pi)).round();
    final spike = (i % 100) == 30 ? 650 : (i % 100) == 32 ? -220 : 0;
    return wave + spike;
  })));
  return b;
}

const EcgReading _ecgDemoReading = EcgReading(
  id: 'ecg_gallery',
  deviceId: '',
  wrist: EcgWrist.left,
  startTs: 1787823754,
  endTs: 1787823784,
  strapTerminalTs: 1787823784,
  strapTerminalSubsec: 0,
  resultCode: 1,
  category: EcgCategory.sinusRhythm,
  avgHr: 77,
  quality: 3,
  unreadableMask: 0,
  interruptions: 0,
  sampleCount: 3000,
  minUv: -531,
  maxUv: 731,
  rmsUv: 126.8,
  missingSegments: 0,
  status: EcgReadingStatus.completed,
  notes: null,
  createdAt: 1787823784000,
);

void _noop() {}


/// Synthetic intraday day for the gallery: a morning start, a two-hour gap,
/// an afternoon drain. Not anyone's data.
const _galleryIntradayStartSec = 1767250800; // a fixed synthetic morning

BodyBatteryView _galleryIntradayBodyBattery() {
  const b = BodyBatteryView.bucketSec;
  final bb = <(int, double)>[
    for (var i = 0; i < 16; i++)
      (_galleryIntradayStartSec + i * b, (78 - i * 1.5).roundToDouble()),
    for (var i = 24; i < 40; i++)
      (_galleryIntradayStartSec + i * b, (58 - (i - 24) * 1.2).roundToDouble()),
  ];
  final stress = <(int, double)>[
    for (var i = 0; i < 40; i++)
      if (i < 16 || i >= 24)
        (_galleryIntradayStartSec + i * b, (20 + (i * 7) % 45).toDouble()),
  ];
  return BodyBatteryView(max: 78, min: 39, charged: 12, drained: 51,
      curve: bb, stressCurve: stress);
}
