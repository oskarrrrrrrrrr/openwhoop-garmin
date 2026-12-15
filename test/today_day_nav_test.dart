// Today's week strip drives the whole page (Screen-Time-style day
// navigation): a tapped day, a week arrow or "Today" re-reads every card in
// place; future days are locked; the strip is usable without swiping.
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/ui2/koerper_check/koerper_check_card.dart';
import 'package:openstrap_edge/ui2/grammar.dart' show Pressable;
import 'package:openstrap_edge/ui2/screens/growth_dashboard.dart';
import 'package:openstrap_edge/ui2/screens/home_screen.dart';
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';

class _Days extends GuideFakeRepo {
  final yesterday = dayLabelBefore(todayLabel(), 1)!;
  final weekAgo = dayLabelBefore(todayLabel(), 7)!;

  @override
  Future<List<String>> availableDays() async =>
      [weekAgo, yesterday, todayLabel()];

  @override
  Future<Map<String, dynamic>> getDayOverview(String date) async => {
        'readiness': date == yesterday
            ? 46
            : date == weekAgo
                ? 38
                : null,
      };
}

Finder _key(String id) => find.byKey(ValueKey(id));

HomeData _rings(WidgetTester t) =>
    t.widget<RingTrio>(find.byKey(const ValueKey('today-rings'))).d;

Future<void> _tapDay(WidgetTester t, String id) async {
  if (_key('calendar-day-$id').evaluate().isEmpty) {
    await t.tap(_key('calendar-week--1'));
    await settleLiveGuide(t, frames: 12);
  }
  await t.tap(_key('calendar-day-$id').hitTestable());
  await settleLiveGuide(t, frames: 12);
}

void main() {
  setUpAll(() => r2OpenDb('today_day_nav_test.db'));
  tearDownAll(LocalDb.close);

  testWidgets('a picked day changes every card in place, "Today" returns',
      (t) async {
    final repo = _Days();
    final app = await pumpLiveGuideApp(t, repo: repo);
    try {
      expect(find.byType(GrowthDashboard), findsOneWidget);
      expect(_rings(t).dayId, todayLabel());
      expect(_rings(t).readiness.value, 72);
      expect(_key('today-jump'), findsNothing);

      await _tapDay(t, repo.yesterday);
      // In place: no band page pushed on top.
      expect(find.byType(HomeScreen), findsNothing);
      expect(_rings(t).dayId, repo.yesterday);
      expect(_rings(t).readiness.value, 46);
      expect(find.text('YESTERDAY'), findsOneWidget, reason: 'title names the day');
      // Today-only instructions are gone; the day's own cards stay.
      expect(_key('today-morning-briefing'), findsNothing);
      expect(_key('today-jump'), findsOneWidget);

      await Scrollable.ensureVisible(t.element(_key('today-jump')), alignment: .5);
      await settleLiveGuide(t);
      await t.tap(find.descendant(
          of: _key('today-jump'), matching: find.byType(Pressable)));
      await settleLiveGuide(t, frames: 12);
      expect(_rings(t).dayId, todayLabel());
      expect(_rings(t).readiness.value, 72);
      expect(find.text('TODAY'), findsOneWidget);
      expect(_key('today-jump'), findsNothing);
    } finally {
      await t.pumpWidget(const SizedBox());
      app.dispose();
    }
  });

  testWidgets('the week arrows page by a week and never into the future',
      (t) async {
    final repo = _Days();
    final app = await pumpLiveGuideApp(t, repo: repo);
    try {
      // On today there is no later week.
      final next = t.getSemantics(_key('calendar-week-1')).getSemanticsData();
      expect(next.label, 'Next week');
      expect(next.hasAction(SemanticsAction.tap), isFalse);

      final previous =
          t.getSemantics(_key('calendar-week--1')).getSemanticsData();
      expect(previous.label, 'Previous week');
      expect(previous.hasAction(SemanticsAction.tap), isTrue);
      await t.tap(_key('calendar-week--1'));
      await settleLiveGuide(t, frames: 12);
      expect(_rings(t).dayId, repo.weekAgo);
      expect(_rings(t).readiness.value, 38);

      await t.tap(_key('calendar-week-1'));
      await settleLiveGuide(t, frames: 12);
      expect(_rings(t).dayId, todayLabel(), reason: 'clamped at today');
    } finally {
      await t.pumpWidget(const SizedBox());
      app.dispose();
    }
  });

  testWidgets('a sideways swipe on the strip pages the week', (t) async {
    final repo = _Days();
    final app = await pumpLiveGuideApp(t, repo: repo);
    try {
      final strip = find.byKey(const ValueKey('studio-calendar'));
      await t.dragFrom(t.getCenter(strip), const Offset(160, 0));
      await settleLiveGuide(t, frames: 12);
      expect(_rings(t).dayId, repo.weekAgo);
      await t.dragFrom(t.getCenter(strip), const Offset(-160, 0));
      await settleLiveGuide(t, frames: 12);
      expect(_rings(t).dayId, todayLabel());
    } finally {
      await t.pumpWidget(const SizedBox());
      app.dispose();
    }
  });

  testWidgets('future days are locked; days are labelled buttons', (t) async {
    final repo = _Days();
    final app = await pumpLiveGuideApp(t, repo: repo);
    try {
      final now = DateTime.now();
      final tomorrow = dayLabelOf(DateTime(now.year, now.month, now.day + 1));
      final todayNode =
          t.getSemantics(_key('calendar-day-${todayLabel()}')).getSemanticsData();
      expect(todayNode.label, contains('Today'));
      expect(todayNode.flagsCollection.isSelected, Tristate.isTrue);
      expect(todayNode.flagsCollection.isButton, isTrue);
      if (_key('calendar-day-$tomorrow').evaluate().isNotEmpty) {
        final future =
            t.getSemantics(_key('calendar-day-$tomorrow')).getSemanticsData();
        expect(future.hasAction(SemanticsAction.tap), isFalse);
        await t.tap(_key('calendar-day-$tomorrow'), warnIfMissed: false);
        await settleLiveGuide(t);
        expect(_rings(t).dayId, todayLabel());
      }
      // A past day without stored data says so; one with data does not.
      final start = DateTime.parse(repo.weekAgo);
      final blank = dayLabelOf(DateTime(start.year, start.month, start.day + 1));
      await t.tap(_key('calendar-week--1'));
      await settleLiveGuide(t, frames: 12);
      if (_key('calendar-day-$blank').evaluate().isNotEmpty) {
        expect(
            t.getSemantics(_key('calendar-day-$blank')).getSemanticsData().label,
            contains('No data'));
      }
      final picked =
          t.getSemantics(_key('calendar-day-${repo.weekAgo}')).getSemanticsData();
      expect(picked.label, isNot(contains('No data')));
      expect(picked.flagsCollection.isSelected, Tristate.isTrue);
    } finally {
      await t.pumpWidget(const SizedBox());
      app.dispose();
    }
  });

  testWidgets('a past day reads its own Körper-Check verdict', (t) async {
    final repo = _Days();
    final asked = <String>[];
    final app = await pumpLiveGuideApp(
      t,
      repo: repo,
      home: Scaffold(
        body: GrowthDashboard(
          active: true,
          onFood: () {},
          onBand: () {},
          koerperCheckForDay: (day) async {
            asked.add(day);
            return null; // no verdict of its own: no card, never another night's
          },
        ),
      ),
    );
    try {
      await _tapDay(t, repo.yesterday);
      expect(asked, contains(repo.yesterday));
      expect(find.byType(KoerperCheckCard), findsNothing);
    } finally {
      await t.pumpWidget(const SizedBox());
      app.dispose();
    }
  });

  // why: Garmin mode lost the band page, and with it the one quick door into
  // the briefing screen; Today carries it now, for today only.
  testWidgets('Today carries the briefing door; a past day does not',
      (t) async {
    final repo = _Days();
    final app = await pumpLiveGuideApp(
      t,
      repo: repo,
      home: Scaffold(
        body: GrowthDashboard(active: true, onFood: () {}, onBand: () {}),
      ),
    );
    try {
      final list = find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down);
      await t.scrollUntilVisible(find.text('Briefing'), 240,
          scrollable: list.first);
      expect(find.text('Briefing'), findsOneWidget);
      await t.scrollUntilVisible(_key('calendar-week--1'), -240,
          scrollable: list.first);
      await _tapDay(t, repo.yesterday);
      await t.scrollUntilVisible(find.text('Breakdown of your day'), 240,
          scrollable: list.first);
      expect(find.text('Briefing'), findsNothing);
    } finally {
      await t.pumpWidget(const SizedBox());
      app.dispose();
    }
  });
}
