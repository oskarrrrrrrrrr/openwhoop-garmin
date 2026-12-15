import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/day_label.dart';
import '../../l10n/app_localizations.dart';
import '../grammar.dart';
import '../theme.dart';
import '../../data/calendar_entries.dart';
import '../../data/db.dart';
import '../../l10n/date_text.dart';
import '../activity/catalogue.dart';
import '../revision.dart';
import 'home_screen.dart' show weekdayShortName, repoOf;
import 'weekly_schedule.dart';
import 'weekly_planner.dart' show WeekActivityLabel;

typedef CalendarMark = ({String label, Color color});

List<CalendarMark> plannedMarks(
  BuildContext c,
  DateTime day,
  Set<int> fixed,
  WeeklySchedule? schedule,
) {
  final de = Localizations.localeOf(c).languageCode == 'de';
  final plan = [
    if (fixed.contains(day.weekday)) WeekActivity.strength,
    for (final s in schedule?.onDay(day.weekday) ?? const <WeekSession>[])
      s.activity,
  ];
  return [
    for (final a in plan)
      (
        label: '${a.label(de)} ${de ? "geplant" : "planned"}',
        color: switch (a) {
          WeekActivity.strength => C.domMove,
          WeekActivity.cardio => C.cardio,
          WeekActivity.mobility => C.blue,
          WeekActivity.rest => P.of(c).ink2,
        },
      ),
  ];
}

/// A local civil date is the only selection. Browsing a month never selects it.
Widget studioCalendar({
  required DateTime selected,
  required ValueChanged<DateTime> onDay,
  required DateTime last,
  DateTime? first,
  bool Function(DateTime)? enabled,
  Key Function(DateTime)? dayKey,
  List<CalendarMark> Function(DateTime)? marks,
  bool meals = false,
  Widget? trailing,
  String? boundary,
  bool weekPaging = false,
  bool Function(DateTime)? empty,
}) => _StudioCalendar(
  selected,
  onDay,
  first,
  last,
  enabled,
  dayKey,
  marks,
  meals,
  trailing,
  boundary,
  weekPaging,
  empty,
);

class _StudioCalendar extends StatefulWidget {
  const _StudioCalendar(
    this.selected,
    this.onDay,
    this.first,
    this.last,
    this.enabled,
    this.dayKey,
    this.marks,
    this.meals,
    this.trailing,
    this.boundary,
    this.weekPaging,
    this.empty,
  );
  final DateTime selected, last;
  final DateTime? first;
  final ValueChanged<DateTime> onDay;
  final bool Function(DateTime)? enabled;
  final Key Function(DateTime)? dayKey;
  final List<CalendarMark> Function(DateTime)? marks;
  final bool meals;
  final Widget? trailing;
  final String? boundary;

  /// The collapsed week pages by a week: visible arrows beside [trailing]
  /// (VoiceOver cannot swipe) and a sideways swipe on the strip. A page moves
  /// the SELECTION by seven days, clamped to [first]..[last], so the screen
  /// below always shows the day the strip has selected.
  final bool weekPaging;

  /// A selectable day with nothing recorded: drawn lighter, without the data
  /// dot, and announced as "no data". Null draws every day alike.
  final bool Function(DateTime)? empty;

  @override
  State<_StudioCalendar> createState() => _CalendarState();
}

class _CalendarState extends State<_StudioCalendar>
    with SingleTickerProviderStateMixin, RevisionReload {
  static const _rowHeight = 47.0;
  Map<String, List<CalendarEntry>> entries = const {};
  late final AnimationController reveal;

  @override
  void initState() {
    super.initState();
    reveal = AnimationController(vsync: this)
      ..addStatusListener((status) {
        // Release off-screen days and restore adjacent month dates once
        // the selected week has reached its resting position.
        if (status == AnimationStatus.dismissed && mounted) {
          setState(() => closingMonth = null);
        }
      });
    reload();
  }

  @override
  Future<void> reload() async {
    final token = beginRead(#entries);
    if (repoOf(context) == null) return;
    final visible = month ?? widget.selected;
    final meals = widget.meals;
    try {
      final result = await calendarEntries(
        await LocalDb.instance,
        visible,
        meals: meals,
        now: DateTime.now(),
      );
      if (stillNewest(#entries, token)) setState(() => entries = result);
    } catch (_) {
      // Unavailable storage cannot establish that an activity was completed.
      if (stillNewest(#entries, token)) setState(() => entries = const {});
    }
  }

  DateTime? month, closingMonth;
  ScrollNotificationObserverState? observer;
  double pull = 0;
  bool tracking = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = ScrollNotificationObserver.maybeOf(context);
    if (observer == next) return;
    observer?.removeListener(_scroll);
    observer = next;
    observer?.addListener(_scroll);
  }

  @override
  void dispose() {
    observer?.removeListener(_scroll);
    reveal.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_StudioCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!DateUtils.isSameDay(oldWidget.selected, widget.selected) ||
        oldWidget.meals != widget.meals) {
      month = null;
      tracking = false;
      if (reveal.status != AnimationStatus.reverse) {
        closingMonth = null;
        reveal.value = 0;
      }
      entries = const {};
      reload();
    }
  }

  // Only a new pull begun at the top opens the month. Arriving at the top
  // from below, ballistic bounce and horizontal carousels don't count.
  void _scroll(ScrollNotification n) {
    final m = n.metrics;
    if (n.depth != 0 || m.axis != Axis.vertical) return;
    if (month != null) {
      // Only a finger moving up closes the month. A spring returning to
      // rest after opening it must leave the calendar alone.
      final delta = switch (n) {
        ScrollUpdateNotification() => n.dragDetails?.primaryDelta,
        OverscrollNotification() => n.dragDetails?.primaryDelta,
        _ => null,
      };
      if (delta != null && delta < 0) _expand(false);
      return;
    }
    if (n is ScrollStartNotification) {
      tracking = n.dragDetails != null && m.pixels <= m.minScrollExtent + 1;
      pull = 0;
    }
    if (!tracking) return;
    if (n is ScrollEndNotification) {
      tracking = false;
      if (reveal.value > 0) _settle(false);
      return;
    }
    if (n is OverscrollNotification && n.dragDetails != null) {
      pull -= n.overscroll;
    }
    if (n is ScrollUpdateNotification && n.dragDetails != null) {
      pull = m.minScrollExtent - m.pixels;
    }
    if (pull >= 42) {
      tracking = false;
      _expand(true);
    } else if (Motion.enabled(context) && pull > 0) {
      // Start following the finger before committing to the full month.
      final start = reveal.isDismissed;
      reveal.value = pull / (5 * _rowHeight);
      if (start) setState(() {});
    } else if (pull <= 0 && reveal.value > 0 && !reveal.isAnimating) {
      tracking = false;
      _settle(false);
    }
  }

  void _settle(bool open) {
    final duration = motion(context, open ? Motion.slow : Motion.base);
    if (open) {
      reveal.animateTo(1, duration: duration, curve: Curves.easeOutCubic);
    } else {
      reveal.animateBack(0, duration: duration, curve: Curves.easeOutCubic);
    }
  }

  void _expand(bool open) {
    if (open == (month != null)) return;
    tracking = false;
    final d = widget.selected;
    final moved = month != null && !DateUtils.isSameMonth(month, d);
    // Keep the month being browsed until its rows are out of view. Returning
    // to a six-week month from a five-week one must not add a row on close.
    setState(() {
      closingMonth = open ? null : month;
      month = open ? DateTime(d.year, d.month) : null;
    });
    _settle(open);
    if (moved || open) reload();
  }

  DateTime _shift(int by) => DateTime(month!.year, month!.month + by);
  bool _allowed(int by) {
    final m = _shift(by);
    return !m.isAfter(widget.last) &&
        (widget.first == null ||
            DateTime(m.year, m.month + 1).isAfter(widget.first!));
  }

  void _move(int by) {
    if (month == null || !_allowed(by)) return;
    setState(() => month = _shift(by));
    reload();
  }

  /// Direction of the last week page, for the strip's slide.
  int _paged = 0;

  /// The day a week page lands on, or null when there is nowhere to go.
  DateTime? _weekTarget(int by) {
    final s = DateUtils.dateOnly(widget.selected);
    var t = DateTime(s.year, s.month, s.day + 7 * by);
    final last = DateUtils.dateOnly(widget.last);
    final first = widget.first == null ? null : DateUtils.dateOnly(widget.first!);
    if (t.isAfter(last)) t = last;
    if (first != null && t.isBefore(first)) t = first;
    return DateUtils.isSameDay(t, s) ? null : t;
  }

  void _week(int by) {
    if (month != null) return;
    final t = _weekTarget(by);
    if (t == null) return;
    setState(() => _paged = by);
    widget.onDay(t);
  }

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final dates = MaterialLocalizations.of(context);
    final l = AppLocalizations.of(context);
    final selected = widget.selected;
    final open = month != null;
    final expandedGrid = open || !reveal.isDismissed;
    final anchor =
        month ??
        closingMonth ??
        (expandedGrid ? DateTime(selected.year, selected.month) : selected);
    final start = DateTime(
      anchor.year,
      anchor.month,
      anchor.day + 1 - anchor.weekday,
    );
    final rows = expandedGrid
        ? (DateTime(anchor.year, anchor.month + 1, 0).day +
                      anchor.weekday -
                      2) ~/
                  7 +
              1
        : 1;
    final title = open
        ? dates.formatMonthYear(anchor)
        : Localizations.localeOf(context).languageCode == 'de'
        ? displayDate(context, selected)
        : dates.formatMediumDate(selected);
    final de = Localizations.localeOf(context).languageCode == 'de';
    final action = open
        ? (de ? 'Woche anzeigen' : 'Show week')
        : (de ? 'Monat anzeigen' : 'Show month');
    final today = DateTime.now();
    Widget cell(int i) {
      final day = DateTime(start.year, start.month, start.day + i);
      if (expandedGrid && day.month != anchor.month) {
        return const SizedBox.shrink();
      }
      final chosen = DateUtils.isSameDay(day, selected);
      final current = DateUtils.isSameDay(day, today);
      final active =
          !day.isAfter(widget.last) &&
          (widget.first == null ||
              !day.isBefore(DateUtils.dateOnly(widget.first!))) &&
          (widget.enabled?.call(day) ?? true);
      final id = dayLabelOf(day);
      final blank = active && (widget.empty?.call(day) ?? false);
      final recorded = entries[id] ?? const <CalendarEntry>[];
      final done = recorded.any((e) => e.done);
      final marks = <CalendarMark>[
        ...?widget.marks?.call(day),
        for (final e in recorded)
          if (widget.meals)
            (
              label: de ? 'Mahlzeit eingetragen' : 'Meal logged',
              color: C.domFood,
            )
          else
            _workoutMark(context, e, de),
      ];
      final tones = marks.map((m) => m.color).toSet().toList();
      // With [empty] given, a day that has data says so with a quiet dot.
      if (widget.empty != null && active && !blank && tones.isEmpty) {
        tones.add(chosen ? p.ink2 : p.ink3);
      }
      return Semantics(
        selected: chosen,
        enabled: active,
        child: Pressable(
          key:
              widget.dayKey?.call(day) ??
              ValueKey('calendar-day-${dayLabelOf(day)}'),
          semanticLabel: [
            dates.formatFullDate(day),
            if (current) l?.healthToday ?? 'Today',
            if (blank) l?.calendarNoData ?? 'No data',
            ...marks.map((m) => m.label).toSet(),
          ].join(', '),
          onTap: !active
              ? null
              : () {
                  _expand(false);
                  widget.onDay(day);
                },
          child: ExcludeSemantics(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: R.rSm,
                    color: chosen ? p.ink : null,
                    border: current && !chosen
                        ? Border.all(color: p.ink3)
                        : null,
                  ),
                  child: done
                      ? HealthIcon(
                          LucideIcons.circleCheck,
                          key: ValueKey('calendar-check-$id'),
                          size: 20,
                          color: chosen ? p.onInk : p.on(C.green),
                        )
                      : Text(
                          '${day.day}',
                          style: F.subhead.copyWith(
                            fontWeight: chosen
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: chosen
                                ? p.onInk
                                : blank
                                ? p.ink2
                                : active
                                ? p.ink
                                : p.ink3.withValues(alpha: .55),
                          ),
                        ),
                ),
                SizedBox(
                  height: 15,
                  child: Center(
                    child: ClipRRect(
                      borderRadius: R.rPill,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final color in tones)
                            Container(width: 6, height: 6, color: color),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget grid = Column(
      key: ValueKey('calendar-rows-${dayLabelOf(start)}-$rows'),
      children: [
        for (var row = 0; row < rows; row++)
          Row(
            children: [
              for (var i = 0; i < 7; i++) Expanded(child: cell(row * 7 + i)),
            ],
          ),
      ],
    );
    if (widget.weekPaging && !expandedGrid) {
      // The new week slides in from the side it was paged from. Reduce
      // Motion makes the duration zero, so the strip simply swaps.
      final dir = _paged.toDouble();
      final shownKey = grid.key;
      grid = AnimatedSwitcher(
        duration: motion(context, Motion.base),
        transitionBuilder: (child, animation) {
          final incoming = child.key == shownKey;
          final from = Offset((incoming ? dir : -dir) * .35, 0);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween(begin: from, end: Offset.zero).animate(
                CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
              child: child,
            ),
          );
        },
        child: grid,
      );
    }
    // Keep the last week accessible on short landscape screens. The title,
    // month controls, weekdays and bottom navigation stay outside the grid.
    final available =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewPaddingOf(context).vertical;
    final gridLimit = (available - 244).clamp(94.0, double.infinity);
    final clipped = rows * _rowHeight > gridLimit;
    final height = clipped ? gridLimit : rows * _rowHeight;
    final selectedRow = (selected.day + anchor.weekday - 2) ~/ 7;
    final anchorY =
        rows == 1 || clipped || !DateUtils.isSameMonth(anchor, selected)
        ? -1.0
        : 2 * selectedRow / (rows - 1) - 1;
    Widget weekArrow(int by) {
      final can = _weekTarget(by) != null;
      return Pressable(
        key: ValueKey('calendar-week-$by'),
        semanticLabel: by < 0
            ? (l?.calendarPreviousWeek ?? 'Previous week')
            : (l?.calendarNextWeek ?? 'Next week'),
        onTap: can ? () => _week(by) : null,
        child: ExcludeSemantics(
          child: HealthIcon(
            by < 0 ? LucideIcons.chevronLeft : LucideIcons.chevronRight,
            size: 20,
            color: can ? p.ink : p.ink3,
          ),
        ),
      );
    }
    return calendarGestures(
      context: context,
      expand: _expand,
      changeMonth: open ? _move : null,
      changeWeek: widget.weekPaging ? _week : null,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Pressable(
                  key: const ValueKey('calendar-toggle'),
                  semanticLabel: [
                    widget.boundary,
                    open ? title : dates.formatFullDate(selected),
                    action,
                  ].nonNulls.join(', '),
                  onTap: () => _expand(!open),
                  child: ExcludeSemantics(
                    child: Row(
                      children: [
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!open && widget.boundary != null)
                                Text(
                                  widget.boundary!,
                                  style: F.cap.copyWith(color: p.ink2),
                                ),
                              AnimatedSwitcher(
                                duration: motion(context, Motion.base),
                                child: Text(
                                  title,
                                  key: ValueKey(title),
                                  style: F.body.copyWith(color: p.ink2),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        AnimatedRotation(
                          turns: open ? .5 : 0,
                          duration: motion(context, Motion.base),
                          curve: Curves.easeOutCubic,
                          child: HealthIcon(
                            LucideIcons.chevronDown,
                            size: 15,
                            color: p.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (open)
                for (final by in [-1, 1])
                  Pressable(
                    key: ValueKey('calendar-month-$by'),
                    semanticLabel: by < 0
                        ? dates.previousMonthTooltip
                        : dates.nextMonthTooltip,
                    onTap: _allowed(by) ? () => _move(by) : null,
                    child: HealthIcon(
                      by < 0
                          ? LucideIcons.chevronLeft
                          : LucideIcons.chevronRight,
                      size: 20,
                      color: _allowed(by) ? p.ink : p.ink3,
                    ),
                  )
              else ...[
                if (widget.weekPaging) ...[weekArrow(-1), weekArrow(1)],
                ?widget.trailing,
              ],
            ],
          ),
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.25,
            child: Column(
              children: [
                Row(
                  children: [
                    for (var i = 1; i <= 7; i++)
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            weekdayShortName(i, l),
                            maxLines: 1,
                            style: F.cap.copyWith(color: p.ink2),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                AnimatedBuilder(
                  key: ValueKey(open ? 'calendar-month' : 'calendar-week'),
                  animation: reveal,
                  builder: (context, child) {
                    // Reveal rows above and below the same week. Only the
                    // clip and height change per frame, never the day cells.
                    return ClipRect(
                      child: Align(
                        alignment: Alignment(0, anchorY),
                        heightFactor:
                            (_rowHeight +
                                (height - _rowHeight) * reveal.value) /
                            height,
                        child: child,
                      ),
                    );
                  },
                  // A horizontal month change can add or remove a week.
                  // Animate the natural grid size independently of its clip.
                  child: AnimatedSize(
                    key: ValueKey(expandedGrid),
                    alignment: Alignment.topCenter,
                    duration: motion(context, Motion.base),
                    curve: Curves.easeOutCubic,
                    child: clipped
                        ? SizedBox(
                            height: gridLimit,
                            child: SingleChildScrollView(
                              key: ValueKey(
                                'calendar-grid-${anchor.year}-${anchor.month}',
                              ),
                              primary: false,
                              child: grid,
                            ),
                          )
                        : grid,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: S.x1),
          Divider(height: 1, color: p.cardEdge),
        ],
      ),
    );
  }
}

CalendarMark _workoutMark(BuildContext context, CalendarEntry entry, bool de) {
  final activity = activityByName(entry.type);
  final title =
      activity?.displayName(context) ??
      AppLocalizations.of(context)?.dayTimelineWorkout ??
      'Workout';
  final status = entry.done
      ? (de ? 'abgeschlossen' : 'completed')
      : (de ? 'läuft' : 'in progress');
  return (
    label: '$title $status',
    color: switch (activity?.track) {
      Track.sets => C.domMove,
      Track.stillness => C.blue,
      _ => C.cardio,
    },
  );
}
