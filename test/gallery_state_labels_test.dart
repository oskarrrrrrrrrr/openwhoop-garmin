import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/data/med_store.dart';
import 'package:openstrap_edge/state/clock_format.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/profile/gallery.dart';
import 'package:openstrap_edge/ui2/screens/wellness_screen.dart';
import 'package:openstrap_edge/ui2/screens/rough_night.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

import 'support/bundled_fonts.dart';
import 'support/shown_text.dart';

const _cases = {
  'G018': 'ecg_capture_body',
  'G028': 'deep_dive',
  'G056': 'rename_band_dialog',
  'G062': 'live_hr_card',
  'G064': 'mood_picker_blank',
  'G065': 'field_stepper',
  'G068': 'driver_row',
  'G069': 'med_row',
  'G078': 'nap_auto_log_row',
  'G083': 'finding_row_plain',
  'G089': 'screen_title',
  'G114': 'live_stat_row',
  'G160': 'big_button_no_icon',
  'G161': 'sub_tabs_five',
  'G165': 'inline_metrics_two',
  'G166': 'metric_row_absent',
};

Future<void> _show(WidgetTester t, Widget child, double scale) async {
  ClockFormatController.seed(ClockFormat.h24);
  addTearDown(ClockFormatController.debugReset);
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('de'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: buildTheme(
        Brightness.light,
      ).copyWith(platform: TargetPlatform.iOS),
      home: Builder(
        builder: (c) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: RepaintBoundary(
                key: const ValueKey('capture'),
                child: ColoredBox(
                  color: P.of(c).bg,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Future<void> _capture(WidgetTester t, String name) async {
  final dir = Platform.environment['OPENSTRAP_STATE_CARD_DIR'];
  if (dir == null) return;
  final boundary = t.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('capture')),
  );
  await t.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$dir/$name.png').writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

void _whole(WidgetTester t, String text) {
  final para = t.renderObject<RenderParagraph>(find.text(text));
  expect(para.didExceedMaxLines, isFalse, reason: text);
  expect(para.size.width, greaterThan(0));
}

/// [_whole] for a title that ScreenTitle/Section draw upper-cased and speak
/// as written: find it drawn or spoken, check the drawn string is the whole
/// title, then measure the paragraph under the Text's Semantics wrapper.
void _wholeShown(WidgetTester t, String text) {
  final shown = findShown(text);
  expect(t.widget<Text>(shown).data, text.toUpperCase(), reason: text);
  final para = t.renderObject<RenderParagraph>(
    find.descendant(of: shown, matching: find.byType(RichText)),
  );
  expect(para.didExceedMaxLines, isFalse, reason: text);
  expect(para.size.width, greaterThan(0));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFonts();
    final system = File('/System/Library/Fonts/SFNS.ttf');
    for (final family in {
      F.cap.fontFamily!,
      F.display.fontFamily!,
      '.SF Pro Text',
      '.SF Pro Display',
      'Roboto',
    }) {
      final loader = FontLoader(family);
      if (Platform.isMacOS && system.existsSync()) {
        loader.addFont(
          system.readAsBytes().then((b) => ByteData.sublistView(b)),
        );
      } else {
        for (final weight in [400, 500, 600, 700, 800]) {
          loader.addFont(
            rootBundle.load('assets/fonts/Manrope/Manrope-$weight.ttf'),
          );
        }
      }
      await loader.load();
    }
  });
  final l = lookupAppLocalizations(const Locale('de'));
  for (final entry in _cases.entries) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('${entry.key} · ${entry.value} · Deutsch ${scale}x', (
        t,
      ) async {
        await _show(t, galleryCases()[entry.value]!, scale);
        await _capture(t, '${entry.key}-${scale.toInt()}x');
        switch (entry.key) {
          case 'G018':
            _whole(t, l.ecgMeasuring);
            _whole(t, l.ecgProgress(42));
          case 'G062':
            _whole(t, l.liveHrNotSaved);
            _whole(t, l.liveHrTraceCaption(30, 64, 71));
          case 'G064':
            _whole(t, l.journalComposeNotAnsweredYet);
            for (var n = 1; n <= 5; n++) {
              _whole(t, '$n');
            }
            await t.tap(find.bySemanticsLabel(l.journalComposeMoodOfFiveLabel(2)));
            await t.pumpAndSettle();
            _whole(t, l.journalComposeMoodOfFiveLabel(2));
            _whole(t, l.journalComposeClear);
            await _capture(t, 'G064-selected-${scale.toInt()}x');
            await t.tap(find.text('2'));
            await t.pumpAndSettle();
            _whole(t, l.journalComposeNotAnsweredYet);
          case 'G065':
            _whole(t, '±250 ml');
            await t.tap(find.bySemanticsLabel(RegExp('Koffein, Erhöhen, 25 mg')));
            await t.pumpAndSettle();
            _whole(t, '25 mg');
            await _capture(t, 'G065-first-dose-${scale.toInt()}x');
          case 'G083':
            _whole(t, l.supplementYourRestingHRHasRisen59f637);
          case 'G089':
            _wholeShown(t, l.readinessDetailTitle);
            _whole(t, l.homeCaloriesEstimated);
          case 'G028':
            final frame = t.widget<ChartFrame>(find.byType(ChartFrame));
            final values = frame.series.whereType<double>().toList();
            final lowest = values.indexOf(values.reduce(math.min)) + 1;
            expect(frame.xLabels, ['1', '${values.length}']);
            _whole(t, '${l.healthHeartRateVariability} · ${l.galleryNightLastReading}');
            _whole(t, l.galleryLowestReading(lowest, values.length));
            expect(frame.title, l.gallerySyntheticExample);
          case 'G056':
            expect(find.text(l.devicesNameCharset), findsNothing);
            final rules = find.text(l.devicesNameRules);
            void expectRulesState(bool expanded) {
              expect(t.getSemantics(rules), isSemantics(
                label: l.devicesNameRules,
                isButton: true,
                hasTapAction: true,
                hasExpandedState: true,
                isExpanded: expanded,
              ));
            }
            expectRulesState(false);
            await t.tap(rules);
            await t.pumpAndSettle();
            expectRulesState(true);
            await _capture(t, 'G056-Regeln-${scale.toInt()}x');
            _whole(t, l.devicesNameCharset);
            expect(
              t.widget<Text>(find.text(l.devicesNameCharset)).style!.fontSize,
              17,
            );
            await t.tap(rules);
            await t.pumpAndSettle();
            expectRulesState(false);
            expect(find.text(l.devicesNameCharset), findsNothing);
            await t.enterText(find.byType(TextField), '<');
            await t.ensureVisible(find.text(l.actionSave));
            await t.tap(find.text(l.actionSave));
            await t.pumpAndSettle();
            _whole(t, '${l.devicesNameCharsetError} «<»');
            await t.enterText(find.byType(TextField), 'Training_01');
            await t.ensureVisible(find.text(l.actionSave));
            await t.tap(find.text(l.actionSave));
            await t.pumpAndSettle();
            _whole(t, 'Training_01');
            await t.tap(find.text(l.devicesName));
            await t.pumpAndSettle();
            expect(t.widget<TextField>(find.byType(TextField)).controller!.text, 'Training_01');
            await t.enterText(find.byType(TextField), 'Test');
            await t.ensureVisible(find.text(l.actionCancel));
            await t.tap(find.text(l.actionCancel));
            await t.pumpAndSettle();
            _whole(t, 'Training_01');
          case 'G068':
            _whole(t, '68 ms · ${l.galleryMean14Nights} 61 ms');
            _whole(t, l.homeWhySleepDetail(l.supplementMinutesValue('52')));
            _whole(
              t,
              "${l.supplementHoursMinutesValue('7', '08')} · ${l.sleepDetailYourNeedIs(l.supplementHoursMinutesValue('8', '00'))}",
            );
          case 'G069':
            final rows = t.widgetList<MedRow>(find.byType(MedRow)).toList();
            expect(rows.length, 3);
            final labels = [
              l.wellnessStateTaken,
              l.wellnessStateNotTaken,
              l.wellnessStateDueLater,
            ];
            for (var i = 0; i < rows.length; i++) {
              final slot = rows[i].slot;
              _whole(
                t,
                '${i == 2 ? l.wellnessMedAsDirected : slot.def.doseLabel} · ${slot.timeLabel} · ${labels[i]}',
              );
            }
          case 'G078':
            final hint = find.text(l.napAutoLogSub);
            _whole(t, l.napAutoLogSub);
            expect(
              t.getTopLeft(hint).dy,
              greaterThanOrEqualTo(t.getBottomLeft(find.byType(Switch)).dy),
            );
            expect(t.getSize(hint).width, greaterThan(300));
          case 'G114':
            for (final (label, value) in [
              (l.ecgAvgHr, '148 bpm'),
              (l.wearableRowCalories, '812 kcal'),
              (l.wearableRowStrain, '14,6 / 21'),
            ]) {
              _whole(t, value);
              _whole(t, label);
              expect(find.bySemanticsLabel('$label, $value'), findsOneWidget);
              if (scale == 2) {
                expect(t.getTopLeft(find.text(value)).dy,
                    greaterThanOrEqualTo(t.getBottomLeft(find.text(label)).dy));
              }
            }
          case 'G160':
            _whole(t, l.roughNightSelectFactor);
            expect(t.widget<BigButton>(find.byType(BigButton)).onTap, isNull);
            var saved = false;
            await _show(
              t,
              RoughNightSaveButton(
                hasSelection: true,
                onSave: () => saved = true,
              ),
              scale,
            );
            expect(find.text(l.roughNightSelectFactor), findsNothing);
            await t.tap(find.text(l.roughNightLogIt));
            expect(saved, isTrue);
          case 'G161':
            expect(t.widget<SubTabs>(find.byType(SubTabs)).index, 0);
            await t.ensureVisible(find.text(l.metricDetailRange7Days));
            await t.tapAt(t.getCenter(find.text(l.metricDetailRange7Days)));
            await t.pumpAndSettle();
            expect(t.widget<SubTabs>(find.byType(SubTabs)).index, 1);
            final selected = find.ancestor(
              of: find.text(l.metricDetailRange7Days),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.selected == true,
              ),
            );
            expect(selected, findsOneWidget);
            await _capture(t, 'G161-7-Tage-${scale.toInt()}x');
          case 'G165':
            final items = t
                .widget<InlineMetrics>(find.byType(InlineMetrics))
                .items;
            for (final (label, value, _) in items) {
              _whole(t, label);
              _whole(t, value);
              expect(find.bySemanticsLabel('$label, $value'), findsOneWidget);
            }
          case 'G166':
            _whole(t, l.supplementNeedNights(4));
            _whole(t, '—');
            expect(
              t
                  .widget<Text>(find.text(l.supplementNeedNights(4)))
                  .style!
                  .fontSize,
              13,
            );
            expect(
              find.bySemanticsLabel(RegExp(l.supplementNeedNights(4))),
              findsWidgets,
            );
        }
        expect(t.takeException(), isNull);
      });
    }
  }
  testWidgets(
    'G069 keeps a custom medication name and free-text dose exactly',
    (t) async {
      const row = MedRow(
        slot: MedSlot(
          def: MedDef(
            key: 'example',
            label: 'My label',
            doseUnit: 'As directed',
          ),
          date: '2026-08-14',
          slotMin: 480,
          state: DoseState.upcoming,
        ),
      );
      await _show(t, row, 1);
      expect(find.text('My label'), findsOneWidget);
      expect(find.textContaining('As directed'), findsOneWidget);
      expect(find.textContaining(l.wellnessMedAsDirected), findsNothing);
    },
  );
}
