// The token guard for lib/ui2.
//
// A design system is only a system while every screen spends the same
// vocabulary. The one it replaces did not have this test, and the audit found
// the result: 223 call sites on a caption colour that fails AA, raw hex
// scattered through screens, a dozen one-off font sizes, and thirteen infinite
// animation loops with nothing gating them.
//
// None of that is caught by review at the fortieth screen. It is caught here,
// on the first one.
//
// Built on test/support/dart_source.dart so a token named inside a comment or
// a string literal is not a violation — the naive per-line regex this
// replaced flagged its own documentation.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/l10n/app_localizations.dart';
import 'package:openstrap_edge/ui2/activity/summary.dart';
import 'package:openstrap_edge/ui2/profile/gallery.dart';
import 'package:openstrap_edge/ui2/screens/screens.dart';
import 'package:openstrap_edge/ui2/ui2.dart';

import 'support/dart_source.dart';

/// Where the vocabulary is *defined*. This one file is allowed to write raw
/// colours and sizes; it is the only place they may appear.
const _tokenFile = 'lib/ui2/theme.dart';

/// Where `Pressable` is defined — the one place a raw gesture is legal.
const _gestureFile = 'lib/ui2/grammar.dart';

final _rules = <_Rule>[
  _Rule(
    'raw fontSize:',
    RegExp(r'\bfontSize\s*:'),
    'Type comes from F (F.body, F.cap, F.n34 …). Seven steps, no eighth.',
    allow: {_tokenFile},
  ),
  _Rule(
    'raw Color(0x…)',
    // Fully transparent is not a colour, it is the absence of one, and every
    // theme agrees on it.
    RegExp(r'Color\(0x(?!00000000\))'),
    'Colour comes from C / P. If a new pigment is genuinely needed it is '
        'declared in theme.dart and swept by ui2_contrast_test.',
    allow: {_tokenFile},
  ),
  _Rule(
    'Colors.white / Colors.black',
    RegExp(r'\bColors\.(white|black)\b'),
    'Hard white is a hole in a dark card. Use p.card / p.ink / p.inkOnFill.',
  ),
  _Rule(
    'numeric BorderRadius.circular',
    RegExp(r'BorderRadius\.circular\(\s*\d'),
    'Radii come from R (R.rSm … R.rPill).',
    allow: {_tokenFile},
  ),
  _Rule(
    'infinite .repeat()',
    RegExp(r'\.repeat\s*\('),
    'Ambient loops belong to Motion, which owns their reduced-motion gate.',
    allow: {_tokenFile},
  ),
  _Rule(
    'ungated Duration(',
    // `motion(context, …)` is the gate. Motion.fast/base/slow are the token
    // constants it is fed.
    RegExp(r'Duration\((?!\s*\))'),
    'Durations come from Motion.fast/base/slow and pass through '
        'motion(context, …) so reduced motion collapses them to zero.',
    // home_screen's `_tapGrace` is a `Timer` bridging a tap to the first
    // sync signal, not an animation — reduced motion has no opinion on how
    // long a network round trip gets before the button gives up on it, and
    // `Timer` has no non-`Duration` constructor to dodge this the way
    // beats.dart's wall-clock math does.
    allow: {_tokenFile, 'lib/ui2/screens/home_screen.dart'},
  ),
  _Rule(
    'raw gesture detector',
    // `Listener` is on this list because it was NOT, and the hypnogram scrub
    // walked straight through the gap: a precise continuous drag, no discrete
    // alternative, no semantics, over a silent painter. Raw pointer events are
    // a gesture whatever the widget is called.
    RegExp(r'\b(GestureDetector|InkWell|RawGestureDetector|Listener)\b'),
    'Pressable is the only gesture primitive and Scrubber the only drag — they '
        'are what apply the 44 pt minimum and the slider semantics, so a call '
        'site that bypasses them is a call site that opts out of them.',
    allow: {_gestureFile, 'lib/ui2/guides/live_guide_overlay.dart', 'lib/ui2/skeleton/skeleton.dart'},
  ),
];

class _Rule {
  final String name;
  final RegExp pattern;
  final String why;
  final Set<String> allow;
  _Rule(this.name, this.pattern, this.why, {this.allow = const {}});
}

// Keep source line numbers while distinguishing these two call sites from
// animation timings and user-facing Flutter gesture controls.
String _guardCode(String source, String path) {
  var code = stripCommentsAndStrings(source);
  // hms takes elapsed workout time and returns its display string.
  code = code.replaceAllMapped(
    RegExp(r'\bhms\s*\(\s*const\s+Duration(?=\s*\()'),
    (m) => m[0]!.replaceFirst('Duration', ''),
  );
  if (path == 'lib/ui2/system_controls.dart') {
    // Only the coordinate relay enabled by the native tab bar handshake.
    // The channel/semantics test below exercises this exact overlay.
    code = code.replaceFirstMapped(
      RegExp(r'\bif\s*\(\s*_routeTabTaps\s*\)\s*GestureDetector(?=\s*\()'),
      (m) => m[0]!.replaceFirst('GestureDetector', ''),
    );
  }
  return code;
}

// Some gallery cases compose their widgets through production builders.
// A case here must actually mount each named type at phone width below.
const _builtInGallery = <String, List<Type>>{
  'link_row': [LinkRow, RowGlyph],
  'chart_ring': [RingReading],
  'chart_bars': [ChartPanel],
  'chart_line': [BandLayer],
  'activity_pace_bar': [PaceBar],
  'sub_tabs': [SubTabs],
  'sub_tabs_scrolling': [ScrollHint],
  'timeline_day': [MomentRow],
  'rough_night_asking': [JournalTagChoice],
  'workout_quick_tile': [WorkoutQuickTile],
  'strength_set_effort': [StrengthRpePicker, StrengthRpeHelp],
  'sleep_missing_readings': [SleepMissingReadings],
  'named_day_timeline': [NamedPageScrollView],
};

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // On the Android gallery path use its bundled fallback at the token
    // family names. Otherwise flutter_tester paints Ahem blocks for SF.
    for (final family in {F.cap.fontFamily!, F.display.fontFamily!}) {
      final loader = FontLoader(family);
      for (final weight in [400, 500, 600, 700, 800]) {
        loader.addFont(rootBundle.load('assets/fonts/Manrope/Manrope-$weight.ttf'));
      }
      await loader.load();
    }
  });
  final root = Directory('lib/ui2');

  test('lib/ui2 exists and is where the design system lives', () {
    expect(root.existsSync(), isTrue, reason: 'run this from the package root');
    expect(
      root.listSync().whereType<File>().where((f) => f.path.endsWith('.dart')),
      isNotEmpty,
    );
  });

  final files =
      root
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  for (final rule in _rules) {
    test('no ${rule.name} outside the token boundary', () {
      final hits = <String>[];
      for (final f in files) {
        final rel = f.path.replaceFirst(RegExp(r'^\./'), '');
        if (rule.allow.contains(rel)) continue;
        final lines = _guardCode(f.readAsStringSync(), rel).split('\n');
        for (var i = 0; i < lines.length; i++) {
          if (rule.pattern.hasMatch(lines[i])) {
            hits.add('$rel:${i + 1}  ${lines[i].trim()}');
          }
        }
      }
      expect(hits, isEmpty, reason: '${rule.why}\n\n${hits.join('\n')}');
    });
  }

  test('formatting an elapsed workout time exempts only that constructor', () {
    final code = _guardCode(
      'value: hms(const Duration(hours: 10)), '
          'duration: const Duration(milliseconds: 300)',
      'gallery.dart',
    );
    expect(RegExp(r'Duration\(').allMatches(code), hasLength(1));
    expect(code, contains('duration: const Duration(milliseconds: 300)'));
  });

  test('only the gated native tab relay can use a raw tap detector', () {
    const source = 'if (_routeTabTaps) GestureDetector(), GestureDetector()';
    expect(
      'GestureDetector'.allMatches(
        _guardCode(source, 'lib/ui2/system_controls.dart'),
      ),
      hasLength(1),
    );
    expect(
      _guardCode(source, 'lib/ui2/system_controls.dart'),
      endsWith(', GestureDetector()'),
    );
    expect(
      'GestureDetector'.allMatches(_guardCode(source, 'other.dart')),
      hasLength(2),
    );
  });

  testWidgets('native tab relay sends the touch-up point to UIKit', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final forwarded = <MethodCall>[];
    MethodChannel? controlChannel;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final id = call.arguments['id'];
        controlChannel = MethodChannel('openstrap/system_control/$id');
        messenger.setMockMethodCallHandler(controlChannel!, (call) async {
          if (call.method == 'routesTabTaps') return true;
          forwarded.add(call);
          return null;
        });
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      if (controlChannel != null) {
        messenger.setMockMethodCallHandler(controlChannel!, null);
      }
    });
    var activated = false;
    await t.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 300,
            height: 60,
            child: SystemControl.tabs(
              titles: const ['Home', 'Training'],
              symbols: const ['house', 'figure.run'],
              index: 0,
              onActivate: (_) => activated = true,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final relay = find.descendant(
      of: find.byType(SystemControl),
      matching: find.byType(GestureDetector),
    );
    final detector = t.widget<GestureDetector>(relay);
    expect(detector.excludeFromSemantics, isTrue);
    expect(detector.behavior, HitTestBehavior.translucent);
    final origin = t.getTopLeft(relay);
    await t.tapAt(origin + const Offset(223, 37));
    await t.pump();
    expect(forwarded.where((c) => c.method == 'tapTab').single.arguments, [
      223.0,
      37.0,
    ]);
    expect(activated, isFalse, reason: 'UIKit resolves the item at the point.');
  });

  for (final scale in [1.0, 2.0, 3.1]) {
    testWidgets(
      'gallery compositions mount their real components at ${scale}x',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(375, 812);
        addTearDown(t.view.reset);
        final cases = galleryCases();
        for (final entry in _builtInGallery.entries) {
          await t.pumpWidget(
            MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildTheme(
                Brightness.light,
              ).copyWith(platform: TargetPlatform.android),
              builder: (c, child) => MediaQuery(
                data: MediaQuery.of(
                  c,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: SingleChildScrollView(child: cases[entry.key]!),
              ),
            ),
          );
          await t.pumpAndSettle();
          for (final type in entry.value) {
            expect(
              find.byType(type),
              findsWidgets,
              reason: '${entry.key} must mount $type',
            );
          }
          if (entry.key == 'strength_set_effort') {
            final ten = find.bySemanticsLabel('RPE 10');
            final before = t.getRect(ten);
            await t.tap(ten);
            await t.pumpAndSettle();
            expect(
              t.widget<StrengthRpePicker>(find.byType(StrengthRpePicker)).value,
              10,
            );
            expect(t.getRect(ten), before);
          }
          if (entry.key == 'sleep_missing_readings') {
            await t.tap(find.byType(LinkRow));
            await t.pumpAndSettle();
            expect(find.byType(StatusCard), findsOneWidget);
            Navigator.pop(t.element(find.byType(StatusCard)));
            await t.pumpAndSettle();
          }
        }
      },
    );
  }

  test('every ui2 file is reachable from the barrel', () {
    final barrel = File('lib/ui2/ui2.dart').readAsStringSync();
    // The VOCABULARY is what the barrel publishes — the files directly in
    // lib/ui2. Screens live in subdirectories (onboarding/, profile/,
    // screens/) and are imported by the router by path: exporting them from
    // the barrel every screen imports would be a cycle, and a screen nobody
    // can reach is caught by the router failing to compile, not by a grep.
    // The token rules above still sweep every file, subdirectories included.
    for (final f in root.listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (!name.endsWith('.dart') || name == 'ui2.dart') continue;
      expect(
        barrel,
        contains("export '$name';"),
        reason:
            '$name is not exported from lib/ui2/ui2.dart — a component '
            'nobody can import is a component nobody will use.',
      );
    }
  });

  test('every component is in the gallery', () {
    final gallery = stripCommentsAndStrings(File('lib/ui2/profile/gallery.dart').readAsStringSync());
    final identifiers = RegExp(r'\b[A-Z]\w*\b').allMatches(gallery).map((m) => m[0]!).toSet();
    final mountedTypes = {for (final types in _builtInGallery.values) ...types.map((t) => t.toString())};
    final missing = <String>[];
    for (final f
        in root
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))) {
      for (final line in codeLines(f.readAsStringSync())) {
        // Public only. A private class is one file's own scaffolding, not a
        // piece of the vocabulary anybody else can spend.
        final m = RegExp(
          r'^class ([A-Z]\w*) extends St(ateless|ateful)Widget',
        ).firstMatch(line);
        final name = m?.group(1);
        if (name == null || _notComponents.contains(name)) continue;
        if (!identifiers.contains(name) && !mountedTypes.contains(name)) missing.add(name);
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          'The gallery claims to hold every component in lib/ui2, and '
          'these are not in it:\n  ${missing.join('\n  ')}\n\n'
          'Add a case to gallery.dart, or add the name to _notComponents in '
          'this file with the reason it is a screen and not a component. '
          'A gallery that is only MOSTLY complete is one nobody trusts, and '
          'the sweeps it feeds (overflow at 3.1x, the 44 pt tap floor) only '
          'cover what is in it.',
    );
  });
}

/// Whole screens and routes — the things a gallery cannot put in a scroll
/// because they are `Scaffold`s, own a lifecycle, or read the database. Every
/// name here is deliberate: a new widget that is neither in the gallery nor on
/// this list fails the test above, so the choice has to be made rather than
/// drifted into.
const _notComponents = {
  // Loaders: read the database and the Garmin insights file, then draw
  // FitnessAgeCard / SleepRegularityCard, which are in the gallery.
  'FitnessAgeSection', 'SleepRegularitySection',
  // Loader: reads the cached Garmin history and runs the Körper-Check
  // engine, then hands the verdict to a builder (KoerperCheckCard, which is
  // in the gallery). Pumped by test/ui2/koerper_check_today_test.dart.
  'KoerperCheckToday',
  // "Ich bin krank" / "Fehlalarm" for one night: reads and writes the Garmin
  // feedback store and reprojects through AppState. Mounted by the expanded
  // KoerperCheckCard and the detail page when an AppState is present.
  'KoerperCheckFeedback',
  // Full routes with DB-backed readers, editors, or a live exercise clock.
  // Full routes with file pickers, profile state, or local session edits.
  'FoodPlatePortionPage', 'PhenoAgeScreen', 'BandStressPage', 'WhoopStressScreen', 'HealthspanEntry', 'WhoopTransfer', 'WorkoutSplitEditor',
  // These require a live repository or a persisted workout with an ID.
  // Covered by today_dashboard, weekly_behaviors, workout_links and workout_strength_review.
  'TodayChartCard', 'TodayShortcuts', 'WeeklyBehaviors', 'WorkoutAttachmentCard', 'WorkoutStrengthReview',
  'StatisticsScreen', 'TrendsScreen', 'GrowthCyclePage', 'YearReviewPage', 'MobilityRoutine', 'PersonalLiftEditor',
  'NutritionSettings', 'NutritionSupplements',
  // These launchers own the session host and the persisted opt-in respectively.
  'SavedWorkoutEntry', 'PregnancyMode',
  // Ghost run: live panel and summary cards read old routes through a loader
  // and own a race (GhostPanel is pumped by test/ghost_live_test.dart).
  'GhostLive', 'GhostPanel', 'GhostSummary', 'GhostSummaryCard',
  // Training's session card reads set history and the week from the database
  // (mounted on the Training tab, which the activity tests pump).
  'TodaySessionCard',
  // shell and routing
  'AppShell', 'Domain', 'GalleryScreen',
  // Garmin: the Connect sign-in/sync route owns the OAuth session and the
  // GDPR import, the rollups route reads years of days from the database.
  'GarminConnectScreen', 'LongTermRollupsScreen',
  'PageHeading', // Geometry marker for the guide; the child supplies its look.
  // WHOOP MG ECG routes: the Heart Screener entry reads the database and
  // pushes; the capture screen owns a live BLE reading (a gallery case would
  // start one); the detail screen reads and deletes a reading and routes to
  // the coach; the wrist sheet pops a Navigator. `EcgCaptureBody` is the
  // pure half of the capture screen and is what ecg_ui_test.dart pumps,
  // phase by phase.
  'EcgEntryCard', 'EcgHomeScreen', 'EcgCaptureScreen', 'EcgDetailScreen',
  'EcgWristSheet',
  // onboarding routes
  'BootSplash', 'WelcomeScreen', 'WelcomeView', 'PairingScreen', 'PairingView',
  'ProfileSetupScreen', 'ProfileSetupView',
  // Connected apps: a settings screen that signs in to and reads each service.
  'ConnectedApps',
  // The summary's heat and altitude line: it reads the stored route and, with
  // the weather integration on, asks the network. conditions_test.dart pumps
  // it against a fake repository.
  'ConditionsNote',
  // profile routes
  'ProfileHome', 'ProfileHomeView', 'MoreSettings', 'MoreSettingsView',
  'NotificationSettings', 'NotificationSettingsView', 'EditProfile',
  'EditProfileView', 'DataScreen', 'AlarmScreen', 'AlarmScreenView',
  'ReportIssueScreen',
  // The Apple Health / Health Connect sub-screen: a Scaffold route over
  // AppState whose manage rows open the OS health-store grant sheet and the
  // system settings on tap — a gallery case would fire a real HealthKit
  // prompt from a screenshot sweep.
  'HealthStoreScreen',
  // Developer-only route: drives a live image transfer to the strap, so a
  // gallery case would start one.
  'FirmwareFlashScreen',
  // Owns a live calibration routine: a ticker over the band's step stream and
  // phone pedometer reads, and it writes calibration rows when it finishes.
  'StepCalibrationScreen',
  'MyDevices', 'MyDevicesView', 'DeviceDetail', 'DeviceDetailView', 'RePair',
  // The strap-buzz relay picker: a Scaffold route over a live
  // NotificationRelay, whose list is whatever the OS notification stream has
  // handed us this session. `BandNotificationsView` is the pure half and is
  // what `band_notifications_test.dart` pumps.
  'BandNotifications', 'BandNotificationsView',
  // Both are Scaffold routes that read the database and ask the OS for a
  // permission on tap — a gallery case would either mock all of that or
  // trigger a real health-store prompt from a screenshot sweep.
  'PhoneImport', 'AutomationSettings',
  // The second-sensor pairing route. A Scaffold that owns a BLE scan, reads
  // the `device` table and asks CoreBluetooth whether AccessorySetupKit has
  // provisioned anything — a gallery case would be a photograph of a fixture,
  // and a screenshot sweep would start a real radio scan. `PairSensorView` is
  // the pure half and is what `pair_sensor_test.dart` pumps, at a real phone
  // width, in each of its states.
  'PairSensorScreen', 'PairSensorView',
  // The unified device picker — first pair, re-pair, and add-a-sensor now
  // all reach this one screen. Same reason as PairSensorScreen above (owns a
  // live BLE scan across every notify-class registry entry at once, reads
  // the `device` table, checks the iOS ASK gate on init) plus its own:
  // `PairingScreen` is one of its sub-routes, and a gallery case pushing
  // into that would try the SAME live-radio work a second time.
  // `DevicePickerView` is the pure half; `device_picker_test.dart` pumps it
  // in each of its states instead.
  'DevicePickerScreen', 'DevicePickerView',
  // The per-signal priority editor. A Scaffold route that reads AppState and
  // `signal_priority` on load (M6) — the gallery has no Provider<AppState>
  // above it, so a case would crash the sweep at its own postFrameCallback
  // rather than render a fixture. No pure half exists yet to pump instead
  // (there is nothing today to hand it — every install has one device); add
  // one and a gallery case together if that changes.
  'SignalPriorityScreen',
  // A wearable's numbers for today: a Scaffold route that reads the active
  // wearable, the day and the device's observations. `WearableDayView` is
  // the pure half and is what `wearable_numbers_test.dart` pumps.
  'WearableDayScreen', 'WearableDayView',
  // Home and Health's loader for the active wearable's cells: it reads the
  // database. `WearableCellsCard` is its pure half, and has a gallery case.
  'WearableCells',
  // A paired device's beta "use this device" switch: reads and flips the
  // device flags in the database, and opens a confirm sheet that re-derives.
  // Pumped off a real database by device_use_switch_test.dart.
  'DeviceUseSwitch',
  // The double-tap picker. A Scaffold route whose whole content is decided by
  // what the OS answered to a method channel, so a gallery case would be a
  // photograph of a fixture rather than of the screen. Rendered instead by
  // band_gestures_test.dart, at a real phone width, in both the has-native and
  // the native-unreachable state.
  'BandGestures', 'BandGesturesView',
  // Dashboard loads daily data. Soreness is edited in a modal route.
  'GrowthDashboard', 'SorenessSheet',
  // The skeleton overlay (lib/ui2/skeleton). Its gallery cases wait for the Help
  // list (gallery.dart is not edited in phases 1-2); until then
  // test/ui2/skeleton_*_test.dart pump them. SkeletonBar/SkeletonBlock would fit
  // a cell; they wait only because gallery.dart is not edited in these phases.
  // (The guide review views GuideStepView/GuideView are test tooling, not in lib.)
  // GuideMarkerPill and GuideFooterCard (lib/ui2/guides/guide_markers.dart) are
  // parts of a guide step drawn by the live overlay and the review views; they are
  // pumped by test/ui2/guide_view_test.dart and the live-guide tests, and a gallery
  // cell would show a yellow pill / a footer card with nothing to point at.
  'SkeletonBar', 'SkeletonBlock', 'Skeletonize', 'GuideMarkerPill', 'GuideFooterCard',
  // Live guides: the card and the overlay exist only while a guide runs over the
  // user's own screens (a cell cannot hold a full-screen overlay; the card needs a
  // GuideRun). HelpScreen is a screen. Pumped by test/ui2/guide_step_card_test.dart,
  // live_guide_overlay_test.dart and help_screen_test.dart.
  'GuideStepCard', 'LiveGuideOverlay', 'HelpScreen',
  // Guide markers have no independent appearance; covered by structural tests.
  'GuideBox', 'GuideLocation', 'GuideHandCursor', 'GuideTapHand',
  'GuideScrollIndicator', 'GuideNavigationHeader',
  // The pairing screens' building blocks (lib/ui2/pairing): each is one
  // swappable piece of a pairing screen, driven by registry data and pumped,
  // state by state, by ui2_pairing_blocks_test.dart,
  // ui2_pairing_help_reset_test.dart, ui2_pair_band_view_test.dart and
  // ui2_device_slot_card_test.dart. A
  // gallery cell is too narrow for the slot table and the sheets, and the
  // sheets open over a route.
  'SlotTable', 'SlotMark', 'PairNote', 'CategoryFilterPills',
  'TroubleConnectingCard', 'ResetStepsView', 'PairingModeSection',
  'PairBandView',
  'PairChoiceSheet', 'PairStepRow', 'TextLinkButton', 'ChoiceRow',
  'DeviceSlotCard',
  // tabs and drill-downs
  'HomeScreen', 'HealthScreen', 'WorkoutScreen', 'NutritionScreen',
  'WellnessScreen', 'CycleTab', 'MetricDetail', 'ReadinessDetail',
  'SleepDetail', 'SleepTab', 'CircadianDetail', 'DayStrainDetail',
  'DayStepsDetail',
  'ZonesDetail',
  // Reads the day bundle AND the raw beat store to draw one night's Poincaré
  // cloud — a gallery case would have to mock 27 000 beat intervals.
  'Beats',
  // A list of two links into Beats and the body clock's research view.
  'AdvancedScreen',
  'Investigate',
  'JournalCompose', 'JournalFindings',
  'LogFoodSheet', 'CalmBreathing',
  // Where the hydration notification lands: a Scaffold route that reads and
  // writes the day's journal metrics. The one control on it — FieldStepper —
  // IS in the gallery.
  // The coach chat and its BYOK setup: Scaffold routes that own an engine, a
  // 120 s network call and the keychain. `CoachFigure` — the part a gallery can
  // actually hold — IS in it.
  'CoachScreen', 'CoachSetup', 'AiBriefingScreen',
  // The two day-scoped Scaffold routes: each resolves a day, then reads the
  // bundle plus three or four stores to fill it. Their BODIES are what a
  // gallery can hold and both are in it as cases — `timeline_day`,
  // `what_changed` and their empty and calibrating states — along with the one
  // row component each is built out of.
  'DayTimelineScreen', 'WhatChangedScreen',
  // Two more day/history Scaffold routes. `NapsScreen` resolves a day, reads
  // the bundle AND `sleep_nap`, and every control on it writes an edit and
  // forces a re-derive; `FindingsLog` is a Scaffold over a recomputed history.
  // The ROWS both are built out of — `nap_row`, `nap_row_none`,
  // `nap_unjudged`, `finding_row`, `finding_row_plain` — are in the gallery.
  'NapsScreen', 'FindingsLog',
  // a live session — a stateful screen with a clock, per archetype
  'LiveShell', 'LiveTick', 'LiveMeasured', 'LiveStrength', 'LiveSwim',
  'LiveFlow', 'LiveMatch', 'LiveInterval',
  // the activity flow: pick → set up → do → summarise → share
  'ActivityPicker', 'ActivitySetup', 'ActivitySummary', 'ShareSheet',
  // The two write routes for a session the band did not capture as it
  // happened. Both are Scaffolds that read `sessions` / `workout_suggestions`
  // and write through the repo; the second also asks the OS for a date and a
  // time picker on tap. Covered by `log_workout_test.dart`, which pumps each
  // at a real phone width against injected rows.
  'WorkoutSuggestionScreen', 'LogWorkout',
  'DetectedActivitiesScreen', 'NapProposalEditor', // Full review/editor routes.
};
