import 'health_comparison.dart';
import 'studio_calendar.dart';
import 'dart:async';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../../data/whoop_coaching_history.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoButton, CupertinoIcons;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import '../../data/day_label.dart';
import '../../data/db.dart';
import '../../data/nutrition_store.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_state.dart';
import '../activity/growth_band.dart';
import '../activity/today_session_card.dart';
import '../grammar.dart';
import '../koerper_check/koerper_check_card.dart';
import '../koerper_check/koerper_check_loader.dart' show loadKoerperCheckForDay;
import '../koerper_check/koerper_check_view_data.dart';
import '../guides/help_entry.dart';
import 'dashboard_habits.dart';
import 'journal_compose.dart' show JournalCompose;
import '../revision.dart';
import '../theme.dart';
import '../studio.dart';
import 'night_dashboard.dart';
import 'weekly_overview.dart';
import 'year_review.dart';
import 'dashboard_layout.dart';
import 'today_chart.dart';
import 'today_shortcuts.dart';
import 'growth_food_data.dart';
import 'log_food.dart' show LogFoodSheet, FoodStart;
import 'metric_detail.dart';
import 'garmin_today_cards.dart';
import '../../models/metric.dart';
import '../../integrations/garmin_connect.dart';
import '../../state/wearable_preferences.dart';
import '../../ai/morning_briefing.dart' show MorningBriefing;
import 'coach.dart' show CoachScreen, CoachSetup, coachReady;
import 'morning_briefing_card.dart';
import '../../data/local_repository.dart';
import '../nudges.dart' show TelemetryNotice;
import 'detected_activities.dart' show DetectedActivitiesCard;
import 'day_timeline.dart' show DayTimelineScreen;
import 'ai_briefing.dart' show AiBriefingScreen;
import '../../l10n/display_text.dart' show uiText;
import '../../theme/theme_switcher.dart' show themedRoute;
import '../../ai/briefing.dart'
    show Briefing, BriefingPeriod, BriefingStore, currentBriefingPeriod, resolveBriefingToShow;
import 'home_screen.dart'
    show
        go,
        prettyDay,
        HomeData,
        syncedThroughLine,
        RingTrio,
        denseDays,
        openBandMetric,
        pointsOf;

/// Personal landing page. Quick actions stay reachable even when all of the
/// default sections have been replaced with user-selected charts.
class GrowthDashboard extends StatefulWidget {
  final VoidCallback onFood, onBand;
  final VoidCallback? onSleep, onActivity, onHealth;
  final bool active;

  /// Tonight's Körper-Check. Null hides the card (engine not wired yet).
  /// A past day picked in the week strip reads its own verdict through
  /// [koerperCheckForDay] instead.
  final KoerperCheckViewData? koerperCheck;

  /// Seam for tests; [loadKoerperCheckForDay] by default.
  final Future<KoerperCheckViewData?> Function(String day)? koerperCheckForDay;
  const GrowthDashboard({
    super.key,
    required this.active,
    this.koerperCheck,
    this.koerperCheckForDay,
    required this.onFood,
    required this.onBand,
    this.onSleep,
    this.onActivity,
    this.onHealth,
  });
  @override
  State<GrowthDashboard> createState() => _GrowthDashboardState();
}

class _GrowthDashboardState extends State<GrowthDashboard> with RevisionReload {
  GrowthBand? band;
  WhoopCoachingHistory? whoop;
  bool importing = false, importFailed = false;
  NutritionDay? food;
  int _sessionRefresh = 0;
  double? waterMl;
  double? proteinTarget, kcalTarget;
  Map<String, List<double?>> sparks = const {};
  HomeData? rings;
  Set<String> calendarDays = const {};
  DashboardHabits? habits;
  GarminTodayData? garmin;
  KoerperCheckViewData? pastKoerper;

  /// The day the whole page shows. [_picked] is null while that is today, so
  /// the page follows midnight on its own; a day picked in the week strip
  /// stays picked until "Today" is tapped.
  String day = todayLabel();
  String? _picked;

  /// Past days already read, so stepping back and forth (and the neighbours
  /// prefetched after each step) paints at once instead of through spinners.
  /// Cleared on every revision reload: a sync can change yesterday too.
  final _pastMemo = <String, _PastDay>{};
  final failed = <String>{};
  final loaded = <String>{};
  Timer? midnight;

  @override
  void initState() {
    super.initState();
    nightPinChanges.addListener(_pinsChanged);
    _scheduleDay();
    reload();
    _importDeliveredFile();
  }

  @override
  void didUpdateWidget(GrowthDashboard old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) reload();
  }

  // Files placed under this explicit import name are handed to the same
  // importer as the profile's file picker. An interrupted handoff is retryable.
  /// One handoff per process, not per dashboard: the shell can hold two
  /// dashboard states for a moment, and both used to find the same file —
  /// one imported it, the other found it renamed away and reported a failure.
  static bool _importInFlight = false;

  Future<void> _importDeliveredFile() async {
    if (importing || _importInFlight) return;
    final app = context.read<AppState>();
    final Directory docs;
    try {
      docs = await getApplicationDocumentsDirectory();
    } catch (_) {
      return;
    }
    final source = File('${docs.path}/WHOOP-Import.zip');
    if (_importInFlight || !await source.exists() || !mounted || importing) {
      return;
    }
    _importInFlight = true;
    setState(() {
      importing = true;
      importFailed = false;
    });
    try {
      await app.importWhoopCsvs([source.path]);
      await source.rename(
        '${docs.path}/WHOOP-${DateTime.now().microsecondsSinceEpoch}.zip',
      );
      if (mounted) await reload();
    } catch (_) {
      if (mounted) setState(() => importFailed = true);
    } finally {
      _importInFlight = false;
      if (mounted) setState(() => importing = false);
    }
  }

  void _scheduleDay() {
    final now = DateTime.now();
    midnight = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      () {
        reload();
        _scheduleDay();
      },
    );
  }

  void _pinsChanged() => setState(() {});

  @override
  void dispose() {
    nightPinChanges.removeListener(_pinsChanged);
    midnight?.cancel();
    super.dispose();
  }

  Future<void> _read<T>(
    String key,
    Future<T> Function() load,
    void Function(T) apply,
  ) async {
    final token = beginRead(key);
    try {
      final result = await load();
      if (stillNewest(key, token)) {
        setState(() {
          loaded.add(key);
          apply(result);
          failed.remove(key);
        });
      }
    } catch (_) {
      if (stillNewest(key, token)) setState(() => failed.add(key));
    }
  }

  Future<void> _refreshToday() async {
    final app = context.read<AppState>();
    final prefs = WearablePreferences.instance;
    await prefs.load();
    final client = GarminConnectClient.instance;
    if (prefs.source != WearableSourceMode.whoop) {
      await client.load();
      if (!mounted) return;
      if (client.signedIn && !client.authFailed && !app.isGarminSyncing) {
        try {
          await app.syncGarmin(days: 3);
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(GarminAuthException.userMessage(e))),
            );
          }
        }
      }
    }
    if (mounted) await reload();
  }

  /// Show [id] on the whole page. Today (or a day after it) goes back to
  /// following the clock.
  void _pick(String id) {
    final today = todayLabel();
    final next = id.compareTo(today) >= 0 ? null : id;
    if (next == _picked && (next ?? today) == day) return;
    _picked = next;
    _load();
  }

  @override
  Future<void> reload() {
    _pastMemo.clear();
    return _load();
  }

  /// The past-day reads that cost the most, for [_pastMemo].
  static Future<_PastDay> _readPast(LocalRepository? repo, String date,
      AppLocalizations? l,
      Future<KoerperCheckViewData?> Function(String) koerper) async {
    final rings = repo == null ? null : await HomeData.loadForDay(repo, date, l);
    final garmin = await GarminTodayData.load(date);
    KoerperCheckViewData? kc;
    try {
      kc = await koerper(date);
    } catch (_) {
      kc = null; // the card is optional; the rest of the day still stands
    }
    return _PastDay(rings, garmin, kc);
  }

  /// Read the neighbours of [date] in the background, so the next step in
  /// either direction is already in memory.
  void _prefetch(String date, LocalRepository? repo, AppLocalizations? l) {
    final d = DateTime.parse(date);
    final today = todayLabel();
    for (final by in const [-1, 1]) {
      final id = dayLabelOf(DateTime(d.year, d.month, d.day + by));
      if (id.compareTo(today) >= 0 || _pastMemo.containsKey(id)) continue;
      _readPast(repo, id, l, widget.koerperCheckForDay ?? loadKoerperCheckForDay)
          .then((v) => _pastMemo[id] = v, onError: (_) {});
    }
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    final now = DateTime.now();
    final today = dayLabelOf(now);
    if (_picked != null && _picked!.compareTo(today) >= 0) _picked = null;
    final date = _picked ?? today;
    final isToday = date == today;
    final memo = isToday ? null : _pastMemo[date];
    if (date != day) {
      setState(() {
        day = date;
        loaded.clear();
        failed.clear();
        food = null;
        band = null;
        whoop = null;
        waterMl = null;
        rings = memo?.rings;
        habits = null;
        garmin = memo?.garmin;
        pastKoerper = memo?.koerper;
        if (memo != null) loaded.addAll(const ['rings', 'garmin', 'koerper']);
      });
    }
    // Localizations may only be read once the first frame has the element in
    // the tree, and not across the awaits below.
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    final l = AppLocalizations.of(context);
    _sessionRefresh++;
    await Future.wait([
      _read('calendar', () async => (await app.repo?.availableDays() ?? <String>[]).toSet(),
          (v) => calendarDays = v),
      _read('habits', () => DashboardHabits.read(date), (v) => habits = v),
      if (isToday) ...[
        _read('garmin', () => GarminTodayData.load(date), (v) => garmin = v),
        // The three WHOOP-style rings: the band home's own loader, so the
        // dashboard and the band page can never disagree about a value.
        _read('rings', () async {
          final repo = app.repo;
          if (repo == null || !mounted) return null;
          return HomeData.load(repo, l);
        }, (v) => rings = v),
        _read('band', () async {
          final data = await app.repo?.getToday();
          return data == null ? null : GrowthBand.fromToday(data, date);
        }, (v) => band = v),
      ] else
        // A past day: the band page's own per-day loader for the rings, the
        // stored Garmin day, and that day's own Körper-Check verdict.
        _read('past', () async {
          final hit = _pastMemo[date];
          if (hit != null) return hit;
          final v = await _readPast(app.repo, date, l,
              widget.koerperCheckForDay ?? loadKoerperCheckForDay);
          _pastMemo[date] = v;
          return v;
        }, (v) {
          rings = v.rings;
          garmin = v.garmin;
          pastKoerper = v.koerper;
          loaded.addAll(const ['rings', 'garmin', 'koerper']);
        }),
      _read('sparks', () async {
        final repo = app.repo;
        if (repo == null) return const <String, List<double?>>{};
        final out = <String, List<double?>>{};
        for (final key in const ['recovery', 'sleep', 'strain', 'hrv']) {
          try {
            final raw = await repo.getChart(key);
            out[key] = denseDays(pointsOf(raw), 7);
          } catch (_) {}
        }
        return out;
      }, (v) => sparks = v),
      _read(
        'whoop',
        () async => WhoopCoachingHistory.load(await LocalDb.instance, now),
        (v) => whoop = v,
      ),
      _read(
        'water',
        () async {
          final journal = await LocalDb.journalMetricsByDay(sinceDaysEpoch: date);
          return journal[date]?['water_ml']?.value;
        },
        (v) => waterMl = v,
      ),
      _read(
        'food',
        () async {
          final profile = {...?app.user};
          final data = profile['growth_goals'] == true
              ? await loadGrowthFood(profile, now)
              : null;
          final shown = data?.week.days
                  .where((d) => d.date == date)
                  .firstOrNull ??
              rollupDay(
                date,
                await NutritionDb.entriesForDay(await LocalDb.instance, date),
                today: today,
              );
          return (
            shown,
            nutritionTarget(profile, data?.targets, 'protein_target'),
            nutritionTarget(profile, data?.targets, 'kcal_target'),
          );
        },
        (v) {
          food = v.$1;
          proteinTarget = v.$2;
          kcalTarget = v.$3;
        },
      ),
    ]);
    if (!mounted) return;
    // One failed past-day read is a failed read of each card it feeds: an
    // honest "could not load", never a spinner that never ends.
    if (failed.contains('past')) {
      setState(() => failed.addAll(const ['rings', 'garmin']));
    }
    _prefetch(date, app.repo, l);
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final l = AppLocalizations.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    final weight = context.read<AppState>().user?['weight_kg'];
    final isToday = day == todayLabel();
    final b = failed.contains('band') || !isToday ? null : band;
    final h = failed.contains('whoop') ? null : whoop;
    final imported = h?.days[day];

    // Honest real readings from today's local band payload (never fabricated).
    final todayRings = !failed.contains('rings') && rings?.dayId == day
        ? rings
        : null;
    final tiles = (todayRings?.night ?? const NightDashboard()).tiles(
      context,
      todayRings?.rhr ?? Metric.empty,
      imported ?? const {},
      fromExport: todayRings?.whoopDay ?? false,
    );
    final bySignal = {for (final tile in tiles) tile.signal: tile};
    final pinned = pinnedNightSignals();
    // getToday reports percentage points. Only the sleep detail endpoint
    // normalizes efficiency to a 0–1 fraction.
    final efficiency = b?.data.sleepEfficiency;
    final sleepEff =
        b?.night == true && efficiency != null && !efficiency.isEmpty
        ? efficiency.value?.toDouble()
        : null;
    // A past day has no live band payload: its stored day (the rings'
    // per-day read) carries the same two counts, absent stays absent.
    final stepsVal = isToday
        ? (b != null && b.activity && !b.data.steps.isEmpty
            ? b.data.steps.value?.round()
            : null)
        : (todayRings?.steps.isEmpty == false
            ? todayRings!.steps.value?.round()
            : null);
    final activeKcal = isToday
        ? (b != null && b.activity && !b.data.calories.isEmpty
            ? b.data.calories.value?.round()
            : null)
        : (todayRings?.calories.isEmpty == false
            ? todayRings!.calories.value?.round()
            : null);

    final todayFood = failed.contains('food') ? null : food;
    final proteinTarget = this.proteinTarget;
    final kcalTarget = this.kcalTarget;

    final isPaired = context.select<AppState, bool>((a) => a.isPaired);
    final isConnected = context.select<AppState, bool>((a) => a.isConnected);
    final batteryPct = context.select<AppState, int?>(
      (a) => a.device.batteryPct?.round(),
    );

    String amount(NutrientTotal? n, String unit) {
      final v = n?.value;
      return v == null ? '—' : '${n!.isFloor ? "≥ " : ""}${v.round()} $unit';
    }

    Widget summaryState(String key, String empty) {
      if (failed.contains(key)) {
        return Text(
          l?.homeLoadFailedTitle ?? 'Could not load today',
          style: F.cap.copyWith(color: p.ink2),
        );
      }
      if (!loaded.contains(key)) {
        return const Align(
          alignment: AlignmentDirectional.centerStart,
          child: SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator.adaptive(strokeWidth: 2),
          ),
        );
      }
      return Text(empty, style: F.cap.copyWith(color: p.ink2));
    }

    Widget progressMeter(double frac) {
      final clamped = frac.clamp(0.0, 1.0);
      return ClipRRect(
        borderRadius: R.rPill,
        child: Container(
          height: 6,
          width: double.infinity,
          color: p.track,
          alignment: AlignmentDirectional.centerStart,
          child: FractionallySizedBox(
            widthFactor: clamped,
            child: Container(
              decoration: BoxDecoration(
                color: p.ink,
                borderRadius: R.rPill,
              ),
            ),
          ),
        ),
      );
    }

    // The page's name is the day it shows: "Today", "Yesterday", else the
    // date. The food card's stamp says the same.
    final yesterday = () {
      final t = DateTime.now();
      return dayLabelOf(DateTime(t.year, t.month, t.day - 1));
    }();
    final todayStamp = isToday
        ? (l?.healthToday ?? 'Today')
        : day == yesterday
            ? (l?.dayYesterday ?? 'Yesterday')
            : prettyDay(day, l);
    final garminMode = WearablePreferences.instance.source == WearableSourceMode.garmin;

    final keyRows = <Widget>[
      for (final signal in [NightSignal.resting, ...pinned])
        if (bySignal[signal] case final tile?)
          if (tile.reading != '—' || signal != NightSignal.resting)
            MetricRow(
              tile.icon,
              tile.color,
              tile.name,
              tile.reading,
              sub: tile.note,
              series: signal == NightSignal.hrv && tile.detail != null
                  ? sparks['hrv'] ?? const []
                  : const [],
              rising: signal == NightSignal.hrv ? Rising.good : Rising.neither,
              onTap: tile.detail == null
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MetricDetail(tile.detail!),
                      ),
                    ),
            ),
      if (sleepEff != null &&
          sleepEff.isFinite &&
          sleepEff >= 0 &&
          sleepEff <= 100)
        MetricRow(
          LucideIcons.bedDouble,
          C.domSleep,
          l?.weekEfficiency ?? 'Sleep efficiency',
          '${sleepEff.round()}',
          unit: '%',
          onTap: widget.onSleep ?? widget.onBand,
        ),
      if (stepsVal != null)
        MetricRow(
          LucideIcons.footprints,
          C.orange,
          l?.homeSteps ?? 'Steps',
          '$stepsVal',
          onTap: widget.onActivity ?? widget.onBand,
        ),
      if (activeKcal != null)
        MetricRow(
          LucideIcons.flame,
          C.orange,
          l?.dashActiveEnergy ?? 'Active energy',
          '$activeKcal',
          unit: 'kcal',
          onTap: widget.onActivity ?? widget.onBand,
        ),
    ];

    final foodMetrics = <(String, String, double?, String?)>[
      if (todayFood?.protein.value != null)
        (
          l?.growthProtein ?? 'Protein',
          amount(todayFood?.protein, 'g'),
          proteinTarget != null && proteinTarget > 0
              ? todayFood!.protein.value! / proteinTarget
              : null,
          proteinTarget != null && proteinTarget > 0
              ? '/ ${proteinTarget.round()} g'
              : null,
        ),
      if (todayFood?.kcal.value != null)
        (
          l?.nutritionDailyEnergy ?? 'Energy',
          amount(todayFood?.kcal, 'kcal'),
          kcalTarget != null && kcalTarget > 0
              ? todayFood!.kcal.value! / kcalTarget
              : null,
          kcalTarget != null && kcalTarget > 0
              ? '/ ${kcalTarget.round()} kcal'
              : null,
        ),
    ];

    final bandStatusText = isPaired && WearablePreferences.instance.source != WearableSourceMode.garmin
        ? [
            if (isConnected) (l?.devicesConnected ?? 'Connected'),
            if (batteryPct != null) '$batteryPct %',
          ].join(' · ')
        : null;

    Future<void> week() async {
      await openWeeklyOverview(context);
      if (mounted) await reload();
    }
    final history = failed.contains('habits') ? null : habits;
    Future<void> openGarminMetric(String key) async {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MetricDetail(key),
      ));
      if (mounted) await reload();
    }
    final sections = <TodayBlock, List<Widget>>{
      TodayBlock.rings: [
        // Top of Today: the Körper-Check, then the coach's morning briefing
        // (the same AppState briefing and coach hand-off as the band home),
        // then the rings.
        if ((isToday ? widget.koerperCheck : pastKoerper) case final kc?) ...[
          const SizedBox(height: S.x3),
          KoerperCheckCard(key: ValueKey('koerper-check-$day'), data: kc),
        ],
        if (isToday)
          if (context.select<AppState, MorningBriefing?>(
                (s) => s.morningBriefing)
              case final MorningBriefing b) ...[
            const SizedBox(height: S.x3),
            MorningBriefingCard(
              key: const ValueKey('today-morning-briefing'),
              briefing: b,
              onAsk: (prompt) => go(
                  context,
                  coachReady(context)
                      ? CoachScreen(
                          initialMessage: prompt, startNewSession: true)
                      : const CoachSetup()),
            ),
          ],
        const SizedBox(height: S.x3),
        // Sleep, recovery and strain, each a door into its own screen.
        // The WHOOP import is laid over the band's own figures the same way
        // the band page does it (withBandReadings), so the two screens show
        // one recovery, one sleep, one strain.
        if (imported != null ? rings?.withBandReadings(imported) : rings
            case final d?)
          RingTrio(
            key: const ValueKey('today-rings'),
            dashboard: true,
            d: d,
            onOpen: (k) => openBandMetric(context, k, data: d, day: day,
                isToday: isToday, imported: imported ?? const {}),
          )
        else
          summaryState('rings', l?.homeRingNoSleep ?? 'No reading'),
      ],
      TodayBlock.garmin: [
        GarminTodaySection(
          data: garmin,
          loaded: loaded.contains('garmin'),
          failed: failed.contains('garmin'),
          garminSignedIn: GarminConnectClient.instance.signedIn,
          isToday: isToday,
          onOpen: openGarminMetric,
        ),
      ],
      // Garmin mode has no band page: the week strip above IS the day view
      // that page used to be, so a second door to it would only duplicate it.
      if (!garminMode) TodayBlock.band: [
        const SizedBox(height: S.x3),
        Surface(
          elevation: 0,
          pad: const EdgeInsets.symmetric(horizontal: S.x4, vertical: S.x3),
          onTap: widget.onBand,
          child: Row(
            children: [
              RowGlyph(SystemSymbol(
                'waveform.path.ecg',
                LucideIcons.activity,
                size: 18,
                color: p.ink,
              )),
              const SizedBox(width: S.x3),
              Expanded(
                child: Text(
                  l?.dashWearable ?? 'Wearable overview',
                  style: F.body.copyWith(color: p.ink),
                ),
              ),
              if (bandStatusText != null && bandStatusText.isNotEmpty) ...[
                Text(bandStatusText, style: F.cap.copyWith(color: p.ink2)),
                const SizedBox(width: S.x2),
              ],
              HealthIcon(
                CupertinoIcons.chevron_forward,
                size: 14,
                color: p.chevron,
              ),
            ],
          ),
        ),
      ],
      // Today's session plan is an instruction for today; a past day gets
      // its workouts through the day breakdown below instead.
      if (isToday) TodayBlock.workout: [
        const SizedBox(height: S.x3),
        TodaySessionCard(
          key: ValueKey(day),
          refresh: _sessionRefresh,
          weightKg: weight is num ? weight.toDouble() : null,
          onOverview: () async {
            await openWeeklyOverview(context);
            if (mounted) await reload();
          },
        ),
      ],
      TodayBlock.habits: [
        if (history != null) ...[
          const SizedBox(height: S.x4),
          dashboardHabits(context, history, onWeek: week, onWeight: () async {
            await Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => JournalCompose(date: day, initialField: 'weight_kg'),
            ));
            if (mounted) await reload();
          }),
        ]
      ],
      // Quick logging writes to today; offered on a past day it would file
      // an entry under a date other than the one on screen.
      if (isToday) TodayBlock.shortcuts: [
        const SizedBox(height: S.x3),
        TodayShortcuts(onReturn: reload),
      ],
      TodayBlock.food: [
        const SizedBox(height: S.x3),
        Surface(
          elevation: 0,
          pad: const EdgeInsets.all(S.x4),
          onTap: widget.onFood,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              summaryHeading(context,
                SystemSymbol('fork.knife', LucideIcons.utensils, size: 24, color: p.ink),
                l?.nutritionTitle ?? 'Nutrition',
                sub: Text(todayStamp, style: F.cap.copyWith(color: p.ink3)),
                trailing: HealthIcon(CupertinoIcons.chevron_forward, size: 16, color: p.chevron),
              ),
              const SizedBox(height: S.x2),
              if (foodMetrics.isEmpty)
                summaryState(
                  'food',
                  todayFood?.entries.isNotEmpty == true
                      ? l?.nutritionLoggedNoEnergy(todayFood!.entries.length) ??
                            'Energy not recorded'
                      : isToday
                          ? (l?.nutritionEmptyTodayTitle ?? 'Nothing logged today')
                          : (l?.calendarNoData ?? 'No data'),
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < foodMetrics.length; i++) ...[
                      if (i > 0) const SizedBox(height: S.x2),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: S.x2,
                        children: [
                          Text(foodMetrics[i].$1, style: F.subhead.copyWith(color: p.ink2)),
                          Wrap(spacing: S.x1, crossAxisAlignment: WrapCrossAlignment.center, children: [
                            Text(foodMetrics[i].$2, style: F.head.copyWith(color: p.ink)),
                            if (foodMetrics[i].$4 != null)
                              Text(foodMetrics[i].$4!, style: F.cap.copyWith(color: p.ink3)),
                          ]),
                        ],
                      ),
                      if (foodMetrics[i].$3 != null) ...[
                        const SizedBox(height: 6),
                        progressMeter(foodMetrics[i].$3!),
                      ],
                    ],
                  ],
                ),
              if (!failed.contains('water') && waterMl != null && waterMl! > 0) ...[
                const SizedBox(height: S.x2),
                Divider(height: 1, color: p.line),
                const SizedBox(height: S.x2),
                Row(
                  children: [
                    SystemSymbol(
                      'drop.fill',
                      LucideIcons.droplets,
                      size: 15,
                      color: p.on(C.blue),
                    ),
                    const SizedBox(width: S.x2),
                    Expanded(
                      child: Text(
                        l?.nutritionWaterLabel ?? 'Water',
                        style: F.cap.copyWith(color: p.ink2),
                      ),
                    ),
                    Text(
                      '${waterMl!.round()} ml',
                      style: F.subhead.copyWith(color: p.ink),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
      TodayBlock.readings: [
        const SizedBox(height: S.x3),
        Section(
          l?.dashKeyValues ?? 'Key values',
          keyRows.isEmpty
              ? const SizedBox.shrink()
              : Surface(
                  elevation: 0,
                  pad: const EdgeInsets.symmetric(horizontal: S.x4),
                  child: Column(
                    children: [
                      for (var i = 0; i < keyRows.length; i++) ...[
                        if (i > 0)
                          Divider(color: p.line, height: 1, indent: 30),
                        keyRows[i],
                      ],
                    ],
                  ),
                ),
          action: monitorTitle(context),
          onAction: () => editNightSignals(context, tiles, pinned),
        ),
      ],
      TodayBlock.comparison: [
        const SizedBox(height: S.x2),
        LinkRow(
          lang == 'de' ? 'Werte vergleichen' : 'Compare metrics',
          icon: LucideIcons.chartLine,
          onTap: () => showHealthComparison(context),
        ),
      ],
      TodayBlock.year: [
        const SizedBox(height: S.x3),
        LinkRow(
          lang == 'de' ? 'Jahresrückblick' : 'Year in review',
          icon: LucideIcons.calendarDays,
          color: C.red,
          onTap: () => showYearReview(context),
        ),
      ],
    };
    final layout=todayLayout();
    final shortcuts=StudioDestinations(onSleep:widget.onSleep,onHealth:widget.onHealth,onFood:() async {
      final saved=await LogFoodSheet.show(context,date:todayLabel(),start:FoodStart.search);
      if(mounted && saved==true) await reload();
    });
    final firstRings = layout.firstOrNull == TodayBlock.rings && !bigText(context)
        && (imported != null || todayRings?.sleepMin.isEmpty == false);
    final today = todayLabel();
    return healthPage(
      context,
      todayStamp,
      actionWidth: bigText(context) ? 80 : 132,
      trailing: dashboardActions(context, history, week),
      onRefresh: _refreshToday,
      children: [
        // The week strip drives the whole page: a tapped day, an arrow or a
        // sideways swipe re-reads every card below for that day, from the
        // local database (no sync per day). Future days are not selectable;
        // days without stored data stay selectable but read as empty.
        calendarHeader(studioCalendar(
          trailing: calendarRefresh(context, _refreshToday),
          selected: DateTime.parse(day), last: DateTime.parse(today),
          first: DateTime.parse((<String>[day, ...calendarDays]..sort()).first),
          weekPaging: true,
          empty: (d) => !loaded.contains('calendar')
              ? false
              : !calendarDays.contains(dayLabelOf(d)),
          onDay: (d) => _pick(dayLabelOf(d)),
        ), scrollAway: true),
        if (!isToday) ...[
          const SizedBox(height: S.x2),
          JumpChip(
            l?.healthToday ?? 'Today',
            key: const ValueKey('today-jump'),
            semanticLabel: l?.homeBackToToday ?? 'Back to today',
            icon: LucideIcons.calendarCheck,
            onTap: () => _pick(today),
          ),
        ],
        ListenableBuilder(
          listenable: Listenable.merge([WearablePreferences.instance, GarminConnectClient.instance]),
          builder: (context, _) => WearablePreferences.instance.source == WearableSourceMode.whoop
              ? const SizedBox.shrink()
              : Align(alignment: Alignment.centerLeft, child: syncedThroughLine(context, day, l)),
        ),
        // Both lived only on the band page, which Garmin mode no longer has.
        const TelemetryNotice(),
        if (isToday) const DetectedActivitiesCard(),
        if (!firstRings) shortcuts,
        if (importing) ...[
          const SizedBox(height: S.x2),
          const LinearProgressIndicator(),
        ],
        if (importFailed)
          TextButton(
            onPressed: _importDeliveredFile,
            child: Text(l?.whoopRetry ?? 'Retry WHOOP import'),
          ),
        for (final section in layout) ...[
          if (section is TodayChart)
            TodayChartCard(
              key: ValueKey(section.id),
              chart: section,
              day: day,
              refresh: _sessionRefresh,
            )
          else
            ...?sections[section],
          if(firstRings && section==TodayBlock.rings)...[
            const SizedBox(height:S.x2),shortcuts,
          ],
        ],
        // The day hour by hour, workouts included — the band page's door,
        // now for whichever day the strip has selected.
        const SizedBox(height: S.x4),
        detailLinkRow(context, LucideIcons.chartGantt,
            l?.homeBreakdownTitle ?? 'Breakdown of your day',
            l?.homeBreakdownSubtitle ?? 'Hour by hour',
            () => go(context, DayTimelineScreen(day: isToday ? null : day))),
        // The band page's way into the briefing screen, so Garmin mode (which
        // no longer has that page) keeps it. Today only: a briefing is
        // written for the current morning or evening, not for a past day.
        if (isToday) ...[
          const SizedBox(height: S.x2),
          _briefingDoor(context, day),
        ],
        if (failed.isNotEmpty)
          TextButton.icon(
            icon: const HealthIcon(Icons.refresh),
            onPressed: reload,
            label: Text(l?.homeTryAgain ?? 'Try again'),
          ),
        const SizedBox(height: S.x3),
        CupertinoButton(
          key: const ValueKey('customize-today'),
          onPressed: () async {
            await editTodayLayout(context);
            if (mounted) setState(() {});
          },
          child: Text(lang == 'de' ? 'Heute anpassen' : 'Customize Today'),
        ),
        const HelpEntry(topic: GuideTopic.today),
      ],
    );
  }

  /// Resolved at build and again at tap time, as on the band page: the
  /// morning/evening choice moves at 17:00 while Today sits in the shell.
  Widget _briefingDoor(BuildContext c, String day) {
    final l = AppLocalizations.of(c);
    ({BriefingPeriod period, Briefing? briefing}) now() {
      final period = currentBriefingPeriod(DateTime.now());
      return resolveBriefingToShow(
        period,
        BriefingStore.read(period, day: day),
        BriefingStore.read(BriefingPeriod.morning, day: day),
      );
    }

    final String? line = now().briefing?.oneLiner;
    return detailLinkRow(
      c,
      LucideIcons.sparkles,
      l?.homeBriefingTitle ?? 'Briefing',
      line == 'Nothing stood out tonight.'
          ? uiText(c, line!)
          : line ?? (l?.homeBriefingSubtitleEmpty ?? 'Tap to write today\'s summary'),
      () async {
        final screen = AiBriefingScreen(period: now().period);
        await Navigator.of(c).push(themedRoute<void>((_) => screen,
            name: screen.runtimeType.toString()));
        if (mounted) setState(() {});
      },
    );
  }
}

/// The costly reads of one past day, kept by [_GrowthDashboardState] so a step
/// back and forth in the week strip paints without a spinner.
class _PastDay {
  final HomeData? rings;
  final GarminTodayData? garmin;
  final KoerperCheckViewData? koerper;
  const _PastDay(this.rings, this.garmin, this.koerper);
}
