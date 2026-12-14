import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../data/day_label.dart';
import '../grammar.dart';
import '../profile/profile.dart';
import '../revision.dart';
import '../studio.dart';
import '../theme.dart';
import 'dashboard_layout.dart';
import 'health_comparison.dart';
import 'long_term_rollups_screen.dart';
import 'today_chart.dart';
import 'log_food.dart';
import 'workout_screen.dart' show loadExerciseRange;
import '../activity/exercise_history.dart';

class StatisticsScreen extends StatefulWidget {
  const StatisticsScreen({
    super.key,
    required this.onSleep,
    required this.onHealth,
  });
  final VoidCallback onSleep, onHealth;
  @override
  State<StatisticsScreen> createState() => _StatisticsScreenState();
}

class _StatisticsScreenState extends State<StatisticsScreen>
    with RevisionReload {
  static const groups = [
    [
      CompareMeasure.strain,
      CompareMeasure.strengthTime,
      CompareMeasure.recovery,
      CompareMeasure.active,
    ],
    [
      CompareMeasure.weight,
      CompareMeasure.intake,
      CompareMeasure.protein,
      CompareMeasure.carbs,
      CompareMeasure.fat,
      CompareMeasure.water,
    ],
    [
      CompareMeasure.steps,
      CompareMeasure.workoutHr,
      CompareMeasure.zonesLow,
      CompareMeasure.zonesHigh,
      CompareMeasure.vo2,
    ],
  ];
  int index = 0, refresh = 0, days = 7;
  @override
  void reload() => setState(() {
    refresh++;
    _lifts = _loadHistory();
  });
  // The card can be off screen when a revision lands. Attach the failure
  // handler immediately. The card still offers retry when it is built.
  Future<Map<String, List<ExerciseSession>>> _loadHistory() {
    final request = loadExerciseRange(28);
    request.ignore();
    return request;
  }

  late Future<Map<String, List<ExerciseSession>>> _lifts = _loadHistory();
  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    final p = P.of(context);
    final tone = [C.domMove, C.domFood, C.cardio][index];
    final day = todayLabel();
    return healthPage(
      context,
      de ? 'Statistiken' : 'Statistics',
      accent: tone,
      origin: (index - 1) * .63,
      trailing: const ProfileAvatar(),
      onRefresh: () async => reload(),
      children: [
        StudioTabs(
          ['Training', de ? 'Ernährung' : 'Nutrition', 'Cardio'],
          index,
          (i) => setState(() => index = i),
          accent: tone,
        ),
        const SizedBox(height: S.x1),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: S.x1,
          children: [
            StudioLink(
              de ? 'Schlaf' : 'Sleep',
              LucideIcons.moon,
              widget.onSleep,
              tint: C.blueSoft,
              key: const ValueKey('open-sleep'),
            ),
            StudioLink(
              de ? 'Gesundheit' : 'Health',
              LucideIcons.heartPulse,
              widget.onHealth,
              tint: C.domMove,
              key: const ValueKey('open-health'),
            ),
            StudioLink(
              de ? 'Monate & Jahre' : 'Months & Years',
              LucideIcons.calendarRange,
              () => goto(context, const LongTermRollupsScreen()),
              tint: C.purple,
              key: const ValueKey('open-long-term-rollups'),
            ),
            PopupMenuButton<int>(
              key: const ValueKey('stats-period'),
              tooltip: de ? 'Zeitraum' : 'Period',
              initialValue: days,
              onSelected: (v) => setState(() => days = v),
              itemBuilder: (_) => [
                for (final d in TodayChart.periods)
                  PopupMenuItem(
                    value: d,
                    child: Text(de ? '$d Tage' : '$d days'),
                  ),
              ],
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: S.tap),
                child: Center(
                  widthFactor: 1,
                  child: Container(
                    decoration: BoxDecoration(
                      color: p.inset,
                      borderRadius: R.rPill,
                      border: Border.all(color: p.cardEdge),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: S.x3,
                      vertical: S.x2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            de ? '$days Tage' : '$days days',
                            style: F.cap.copyWith(
                              color: p.ink,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: S.x1),
                        Icon(Icons.expand_more, size: 18, color: p.on(tone)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (index == 0)
          FutureBuilder<Map<String, List<ExerciseSession>>>(
            future: _lifts,
            builder: (_, snapshot) {
              if (snapshot.connectionState != ConnectionState.done ||
                  snapshot.data?.isEmpty == true) {
                return const SizedBox.shrink();
              }
              return ExerciseHistory(
                sessions: snapshot.data,
                onRetry: reload,
                loadRange: loadExerciseRange,
              );
            },
          ),
        for (final m in groups[index])
          TodayChartCard(
            key: ValueKey('stats-${m.key}'),
            chart: TodayChart(m, days),
            day: day,
            refresh: refresh,
            accent: tone,
            statistics: true,
            onLogFood: m == CompareMeasure.intake
                ? () async {
                    final saved = await LogFoodSheet.show(
                      context,
                      date: todayLabel(),
                    );
                    if (mounted && saved == true) reload();
                  }
                : null,
          ),
      ],
    );
  }
}
