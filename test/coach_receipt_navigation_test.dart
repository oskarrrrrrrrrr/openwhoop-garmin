// Saved synthetic conversations and briefing snapshots exercise the real routes
// without asking a model or configuring a provider.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:openstrap_edge/ai/briefing.dart';
import 'package:openstrap_edge/ai/briefing_engine.dart';
import 'package:openstrap_edge/coach/coach_config.dart';
import 'package:openstrap_edge/coach/coach_engine.dart';
import 'package:openstrap_edge/data/day_label.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:openstrap_edge/ui2/profile/gallery.dart';
import 'package:openstrap_edge/ui2/screens/ai_briefing.dart';
import 'package:openstrap_edge/ui2/screens/coach.dart';
import 'package:openstrap_edge/ui2/ui2.dart';
import 'support/bundled_fonts.dart' show loadFonts;
import 'support/guide_r2_scenes.dart' show r2OpenDb;
import 'support/live_guide_harness.dart';

const _output = String.fromEnvironment('COACH_RECEIPT_IMAGES');
const _question = 'Wie hoch ist mein Ruhepuls?';
const _answer = 'Dein erfasster Ruhepuls liegt bei 52 bpm.';
const _inputs = {
  'resting_hr': 52,
  'withheld': ['hrv_rmssd', 'sleep (no scored night)'],
};

class _Config extends CoachConfig {
  @override
  bool get configured => true;
  @override
  String get model => 'Testmodell';
}

class _Documents extends PathProviderPlatform {
  _Documents(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  // Saved chats live in Application Support since PS-15.
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Future<void> _offline(Future<void> Function() actions) async {
  var requests = 0;
  await http.runWithClient(
    actions,
    () => MockClient((_) async {
      requests++;
      throw StateError('Reading a saved chat must not send a request');
    }),
  );
  expect(requests, 0);
}

Future<void> _capture(WidgetTester t, GlobalKey key, String name) async {
  expect(t.takeException(), isNull);
  if (_output.isEmpty) return;
  await t.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_output/$name.png').writeAsBytes(data!.buffer.asUint8List());
    image.dispose();
  });
}

void _measure(WidgetTester t, String label, Finder text) {
  if (_output.isEmpty) return;
  final rich = find.descendant(of: text, matching: find.byType(RichText));
  final paragraph = t.renderObject<RenderParagraph>(rich);
  final boxes = paragraph.getBoxesForSelection(TextSelection(
    baseOffset: 0,
    extentOffset: paragraph.text.toPlainText().length,
  ));
  final lines = boxes.map((box) => box.top).toSet().length;
  final rect = t.getRect(rich);
  debugPrint('MEASURE $label width=${rect.width.toStringAsFixed(1)} '
      'top=${rect.top.toStringAsFixed(1)} bottom=${rect.bottom.toStringAsFixed(1)} '
      'lines=$lines');
}

Future<void> _waitFor(WidgetTester t, Finder f) async {
  for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
    await settleLiveGuide(t, frames: 2);
  }
  expect(
    f,
    findsWidgets,
    reason: t
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data)
        .join(' | '),
  );
}

Future<void> _reveal(WidgetTester t, Finder f) async {
  if (f.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      f,
      210,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await t.ensureVisible(f);
  await settleLiveGuide(t, frames: 3);
  expect(f.hitTestable(), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory scratch;
  late PathProviderPlatform oldPaths;
  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('coach-receipt-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(scratch.path);
    await r2OpenDb('${scratch.path}/fixture.sqlite');
    await loadFonts();
    // Flutter widget tests need explicit faces for the platform family names.
    // Use the bundled fallback on CI and the native iOS face for review images.
    final font = _output.isEmpty
        ? await rootBundle.load('assets/fonts/Manrope/Manrope-400.ttf')
        : ByteData.sublistView(await File('/System/Library/Fonts/SFNS.ttf').readAsBytes());
    for (final family in [
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
      '.SF Pro Text',
      '.SF Pro Display',
      'Roboto',
    ]) {
      await (FontLoader(family)..addFont(Future.value(font))).load();
    }
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = oldPaths;
    await LocalDb.close();
    await scratch.delete(recursive: true);
  });
  test(
    'Chat excerpts keep whole words and leave saved turns intact',
    () => _offline(() async {
      final cfg = _Config();
      final engine = CoachEngine(
        config: cfg,
        api: GuideFakeRepo(),
        storageKey: 'excerpt',
      );
      addTearDown(engine.dispose);
      addTearDown(cfg.dispose);
      const question =
          'Wie unterscheidet sich meine nächtliche Herzfrequenzvariabilität vom letzten Monat?';
      const answer =
          'In der letzten Woche lagen die erfassten Werte im persönlichen Bereich. Herzfrequenzvariabilität schwankt.';
      engine.transcript.addAll([
        CoachItem.user(question),
        CoachItem.assistant(answer),
      ]);
      await engine.persist();
      final meta = (await engine.listSessions()).single;
      expect(meta.title, 'Wie unterscheidet sich meine nächtliche…');
      expect(
        meta.preview,
        'In der letzten Woche lagen die erfassten Werte im persönlichen Bereich.…',
      );
      await engine.openSession(meta.id);
      expect(engine.transcript.map((item) => item.text), [question, answer]);
    }),
  );

  for (final scale in [1.0, 2.0]) {
    final suffix = '${scale.round()}x';
    testWidgets('German gallery receipts and locked rows at $suffix', (
      t,
    ) async {
      final key = GlobalKey();
      final l = lookupAppLocalizations(const Locale('de'));
      final cases = galleryCases();
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(375, 812);
      addTearDown(t.view.reset);
      for (final (id, name) in [
        ('G053', 'coach_fig_unsupported'),
        ('G054', 'coach_sent_payload'),
        ('G057', 'coach_chat_list'),
        ('G058', 'coach_chat_list_locked'),
      ]) {
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: const Locale('de'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildTheme(Brightness.light),
              builder: (c, child) => MediaQuery(
                data: MediaQuery.of(
                  c,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: ListView(
                  key: ValueKey(id),
                  padding: const EdgeInsets.all(16),
                  children: [cases[name]!],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        switch (id) {
          case 'G053':
            expect(find.textContaining('sankey'), findsNothing);
            expect(
              find.textContaining(l.coachChartAlternative),
              findsOneWidget,
            );
          case 'G054':
            expect(find.textContaining('api.openai.com'), findsOneWidget);
            expect(find.text(l.aiBriefingCloudPrivacy), findsOneWidget);
            final sleep = t.getRect(find.text('432 Min.'));
            expect(sleep.bottom, lessThanOrEqualTo(t.view.physicalSize.height));
            _measure(t, '$id-$suffix recipient', find.textContaining('api.openai.com'));
            _measure(t, '$id-$suffix sleep', find.text('432 Min.'));
            for (final value in [
              '62/100',
              '54 bpm',
              '48 ms',
              '−0,4',
              '432 Min.',
            ]) {
              expect(find.text(value), findsOneWidget);
            }
          case 'G057':
            expect(find.text(l.galleryCoachLighterWeek), findsOneWidget);
            _measure(t, '$id-$suffix title', find.text(l.galleryCoachHrvQuestion));
            _measure(t, '$id-$suffix preview', find.text(l.galleryCoachShortNights));
            expect(find.text(l.coachUntitledChat), findsNothing);
            expect(find.text(l.coachDeleteIt), findsNWidgets(2));
            if (scale == 2) {
              final first = find.text(l.galleryCoachShortNights);
              final remove = find.text(l.coachDeleteIt).first;
              expect(t.getRect(first).bottom, lessThanOrEqualTo(t.getRect(remove).top));
              final paragraph = t.renderObject<RenderParagraph>(
                find.descendant(of: first, matching: find.byType(RichText)),
              );
              expect(paragraph.constraints.maxWidth, greaterThan(300));
            }
          case 'G058':
            expect(find.text(l.coachWaitForChat), findsOneWidget);
            expect(
              find.byWidgetPredicate(
                (w) => w is HealthIcon && w.icon == LucideIcons.lock,
              ),
              findsOneWidget,
            );
            expect(find.text(l.coachDeleteIt), findsNothing);
        }
        await _capture(t, key, '$id-$suffix');
        if (id == 'G054' && scale == 2) {
          await _reveal(t, find.text('Daten im Wortlaut'));
          await _capture(t, key, '$id-werte-$suffix');
        }
      }
    });
  }

  // The engine serializes file writes across all its instances. Drive both
  // sizes on one test clock so that queue can deliver its next completion.
  testWidgets(
    'Saved chat, briefing receipt, exact copy and delete at 1x and 2x',
    (t) => _offline(() async {
      for (final scale in [1.0, 2.0]) {
        final suffix = '${scale.round()}x';
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final l = lookupAppLocalizations(const Locale('de'));
        final key = GlobalKey();
        final cfg = _Config();
        addTearDown(cfg.dispose);
        final id = '170000000000${scale.round()}';
        final otherId = '180000000000${scale.round()}';
        final docs = Directory('${scratch.path}/$suffix')..createSync();
        PathProviderPlatform.instance = _Documents(docs.path);
        await t.runAsync(() async {
          for (final (sid, title, preview) in [
            (id, _question, _answer),
            (otherId, '', l.galleryCoachLighterWeek),
          ]) {
            await File('${docs.path}/coach_s_local_$sid.json').writeAsString(
              jsonEncode({
                'title': title,
                'transcript': [
                  CoachItem.user(title.isEmpty ? preview : title).toJson(),
                  if (title.isNotEmpty) CoachItem.assistant(preview).toJson(),
                ],
              }),
            );
          }
          await File('${docs.path}/coach_idx_local.json').writeAsString(
            jsonEncode([
              CoachSessionMeta(id, _question, 2, _answer).toJson(),
              CoachSessionMeta(
                otherId,
                '',
                1,
                l.galleryCoachLighterWeek,
              ).toJson(),
            ]),
          );
        });
        t.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        t.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        final app = await pumpLiveGuideApp(
          t,
          home: const CoachScreen(startNewSession: true),
          locale: const Locale('de'),
          size: const Size(375, 812),
          textScale: scale,
          captureKey: key,
          coachConfig: cfg,
        );
        await Prefs.reload();
        BriefingStore.write(
          Briefing(
            day: todayLabel(),
            period: BriefingPeriod.morning,
            oneLiner: 'Dein Ruhepuls beträgt 52 bpm.',
            breakdownMd: '',
            generatedAtMs: 0,
            inputs: _inputs,
            endpoint: 'https://briefing.example/v1',
            model: 'Demo',
          ),
        );
        final menu = find.byWidgetPredicate(
          (w) => w is Pressable && w.semanticLabel == l.coachMenuSemantic,
        );
        // The empty chat greets; history is the header's clock icon.
        await _waitFor(t, find.text('Was möchtest du wissen?'));
        final history = menu;
        expect(history.hitTestable(), findsOneWidget);
        _measure(t, 'N07-$suffix history', history);
        await _capture(t, key, 'N07-einstieg-$suffix');
        await t.tap(history);
        await settleLiveGuide(t);
        await _waitFor(t, find.text(_question));
        await _capture(t, key, 'G057-auswahl-$suffix');
        await t.tap(find.text(_question));
        await settleLiveGuide(t);
        await _waitFor(t, find.text(_answer, findRichText: true));
        await _capture(t, key, 'N07-gespraech-$suffix');
        // With a chat open, the briefing lives in the history menu.
        await t.tap(menu.hitTestable());
        await settleLiveGuide(t);
        await t.tap(find.text(l.supplementMorningBriefing0da62b).hitTestable());
        await settleLiveGuide(t);
        expect(
          t.widget<AiBriefingScreen>(find.byType(AiBriefingScreen)).period,
          BriefingPeriod.morning,
        );
        _measure(t, 'N07-$suffix recipient', find.textContaining('briefing.example'));
        _measure(t, 'N07-$suffix value', find.text('52 bpm'));
        expect(find.text('52 bpm').hitTestable(), findsOneWidget);
        final viewport = t.getRect(find.byType(CustomScrollView).last);
        if (_output.isNotEmpty) {
          debugPrint('N07-$suffix viewport bottom=${viewport.bottom.toStringAsFixed(1)}');
        }
        expect(t.getRect(find.text('52 bpm')).bottom, lessThanOrEqualTo(viewport.bottom));
        expect(find.textContaining('Demo'), findsOneWidget);
        final firstReason = find.textContaining('HRV (RMSSD) — Kein Grund erfasst.');
        // The large title pushes the receipt down; a reason under the fold
        // must still be reachable by scrolling.
        if (t.getRect(firstReason).bottom > viewport.bottom) {
          await t.drag(find.byType(CustomScrollView).last, const Offset(0, -120));
          await settleLiveGuide(t);
        }
        expect(t.getRect(firstReason).bottom, lessThanOrEqualTo(viewport.bottom));
        await _capture(t, key, 'N07-briefing-$suffix');
        final sleepReason = find.textContaining('Schlaf — Es gibt keine bewertete Nacht');
        if (t.getRect(sleepReason).bottom > viewport.bottom) {
          await t.drag(find.byType(CustomScrollView).last, const Offset(0, -180));
          await settleLiveGuide(t);
        }
        for (final reason in [firstReason, sleepReason]) {
          final rect = t.getRect(reason);
          expect(rect.top, greaterThanOrEqualTo(viewport.top));
          expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
        }
        await _capture(t, key, 'N07-gruende-$suffix');
        await _reveal(t, find.text(l.aiBriefingOriginalData));
        await t.tap(find.text(l.aiBriefingOriginalData));
        await settleLiveGuide(t);
        final raw = find.byType(SelectableText);
        expect(t.widget<SelectableText>(raw).data, briefingDataText(_inputs));
        final copy = find.byIcon(Icons.copy);
        await _reveal(t, copy);
        String? copied;
        final messenger = t.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await t.tap(copy);
        await settleLiveGuide(t, frames: 3);
        expect(copied, briefingDataText(_inputs));
        await _capture(t, key, 'N07-kopiert-$suffix');
        await t.tap(find.bySemanticsLabel(l.supplementNavBack).hitTestable());
        await settleLiveGuide(t);
        await _waitFor(t, find.text(_answer, findRichText: true));
        await t.tap(menu);
        await settleLiveGuide(t);
        final remove = find.byWidgetPredicate(
          (w) =>
              w is Pressable &&
              w.semanticLabel == l.coachDeleteChat(l.galleryCoachLighterWeek),
        );
        await _waitFor(t, remove);
        await _reveal(t, remove);
        await t.tap(remove);
        await settleLiveGuide(t);
        await _waitFor(
          t,
          find.byWidgetPredicate(
            (w) =>
                w is Pressable &&
                w.semanticLabel == l.coachDeleteChat(_question),
          ),
        );
        expect(find.text(l.galleryCoachLighterWeek), findsNothing);
        await _waitFor(
          t,
          find.descendant(
            of: find.byType(CoachChatList),
            matching: find.text(_question),
          ),
        );
        expect(
          File('${docs.path}/coach_s_local_$otherId.json').existsSync(),
          isFalse,
        );
        await _capture(t, key, 'G057-geloescht-$suffix');
        app.runner.exit();
        await t.pumpWidget(const SizedBox());
        app.dispose();
        await t.pump();
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        debugDefaultTargetPlatformOverride = null;
      }
    }),
  );
}
