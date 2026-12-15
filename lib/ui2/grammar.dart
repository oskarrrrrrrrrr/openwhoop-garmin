// THE UX GRAMMAR
//
// Every card has a job. Cards are not decoration, and a screen that reaches
// for a card without being able to name which of the seven it is has not
// finished thinking.
//
//   A · Signal      one number, glanceable, lives in grids
//   B · Progress    something moving toward a goal
//   C · Trend       something changing over time
//   D · Insight     something the system noticed
//   E · Action      something the user should do
//   F · Status      something absent or uncertain
//   G · Deep dive   a gateway into serious data
//
// Plus the non-card primitives (rows, inline metrics, sections) and the
// widgets that encode the behavioural rules — Recommendation, GoalTrajectory,
// Observation, Consistency.
//
// Two rules the components enforce so screens cannot break them:
//
//   • ABSENCE IS A STATUS, NOT A DASH. There is no "empty" variant of Signal
//     or Trend. A metric with no value renders `StatusCard(what, why, fix:)`.
//     The audit found 102 bare `—` with no reason attached; the fix is that
//     the component that would draw one does not exist.
//   • EVERY TAP TARGET IS ≥ 44 pt. Not by convention — `Pressable` is the only
//     gesture primitive in lib/ui2 and `Scrubber` the only drag (the tokens
//     test enforces both, `Listener` included), and `Pressable` applies the
//     minimum itself. There is no longer an `expand: false` to opt out with,
//     and the golden sweep measures every Pressable in every case rather than
//     the five tabs of the shell.

import '../l10n/display_text.dart';
import '../l10n/app_localizations.dart';
import '../l10n/decimal_text.dart' show keepUnitsTogether, parseTypedNumber;
import '../l10n/presentation_text.dart';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:intl/intl.dart' show NumberFormat;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'presentation.dart';
import 'package:flutter/cupertino.dart' show CupertinoButton, CupertinoButtonSize, CupertinoIcons, CupertinoDialogAction, CupertinoPageScaffoldBackgroundColor, CupertinoSliverNavigationBar, CupertinoSliverRefreshControl;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/journal_fields.dart' show formatMinuteOfDay;
import '../models/metric.dart';
import 'skeleton/unit_paint.dart' show GuideUnitMark;
import 'charts.dart';
import 'scroll_hint.dart';
import 'theme.dart';
import 'studio.dart';
import 'system_controls.dart';
import 'named_page_scroll_view.dart';
import 'health_icon.dart';
export 'health_icon.dart';
import 'trend.dart';
import 'skeleton/guide_plot.dart' show GuideDecoration, GuidePlot;

/// Keep the same outline width when a choice is toggled so its label
/// stays still, even in a tight row of five mood buttons.
BoxDecoration selectionDecoration(P p, bool selected, {BorderRadius? radius}) =>
    BoxDecoration(
      color: selected ? p.wash(C.blue) : p.card2,
      borderRadius: radius ?? R.rPill,
      border: Border.all(color: selected ? p.on(C.blue) : Colors.transparent),
    );

class HealthChoice extends StatelessWidget {
  const HealthChoice({super.key, required this.label, required this.selected, required this.onSelected});
  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final side = BorderSide(color: selected ? p.on(C.blue) : Colors.transparent, width: 1);
    if (Theme.of(context).platform != TargetPlatform.iOS) {
      return ChoiceChip(label: label, selected: selected, onSelected: onSelected,
          showCheckmark: true, side: side);
    }
    return Semantics(selected: selected, child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(shape: StadiumBorder(side: side)),
      child: CupertinoButton(
        sizeStyle: CupertinoButtonSize.medium, minimumSize: const Size(S.tap, S.tap),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        borderRadius: R.rPill, color: selected ? p.wash(C.blue) : p.card2,
        onPressed: onSelected == null ? null : () => onSelected!(!selected),
        child: DefaultTextStyle(
          style: F.body.copyWith(color: p.ink),
          textAlign: TextAlign.center,
          child: selected ? Row(mainAxisSize: MainAxisSize.min, children: [
            HealthIcon(LucideIcons.check, size: 17, color: p.on(C.blue)),
            const SizedBox(width: S.x1),
            Flexible(child: label),
          ]) : label,
        ),
      ),
    ));
  }
}

/// A system pop-up menu on iPhone, with the same typed selection as the
/// dropdown on other platforms. Labels stay readable at accessibility sizes.
Widget healthMenu<T>(BuildContext context, {Key? key, required T value,
    required List<DropdownMenuItem<T>> items, required ValueChanged<T?>? onChanged,
    bool isExpanded = false, Color? dropdownColor, TextStyle? style}) {
  if (!SystemControls.enabled(context)) {
    return DropdownButton<T>(key: key, value: value, items: items, onChanged: onChanged,
        isExpanded: isExpanded, dropdownColor: dropdownColor, style: style);
  }
  final titles = [for (final item in items) (item.child as Text).data!];
  final selected = items.indexWhere((item) => item.value == value);
  // The text sets both the intrinsic width in a row and the wrapped height
  // inside a narrow alert. UIKit supplies the visible label and menu.
  return Container(
    key: key,
    constraints: const BoxConstraints(minHeight: S.tap),
    width: isExpanded ? double.infinity : null,
    child: Stack(alignment: AlignmentDirectional.centerStart, children: [
      ExcludeSemantics(child: Opacity(opacity: 0, child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 27, vertical: 8),
        child: Text(selected < 0 ? '' : titles[selected], style: style ?? F.body),
      ))),
      Positioned.fill(child: SystemControl.menu(titles: titles, index: selected,
          onActivate: onChanged == null ? null : (i) {
            if (i != null && i >= 0 && i < items.length) onChanged(items[i].value);
          })),
    ]),
  );
}

Widget healthAlert({Key? key, Widget? title, Widget? content, List<Widget>? actions,
    Color? backgroundColor}) => Builder(key: key, builder: (context) {
  if (Theme.of(context).platform != TargetPlatform.iOS) {
    return AlertDialog(title: title, content: content, actions: actions, backgroundColor: backgroundColor);
  }
  Widget material(Widget child) => Builder(builder: (c) =>
    Material(type: MaterialType.transparency, textStyle: DefaultTextStyle.of(c).style, child: child));
  return AlertDialog.adaptive(title: title, content: content == null ? null : material(content),
    actions: [for (final action in actions ?? const <Widget>[])
      if (action is TextButton && action.child != null && action.style == null)
        CupertinoDialogAction(onPressed: action.onPressed, child: action.child!)
      else material(action),
    ]);
});

/// ── PRESSABLE ── the only gesture primitive in lib/ui2 ────────────────────
///
/// Guarantees a 44 pt minimum hit area regardless of how small the visual is,
/// and gates its own press feedback through [motion]. Everything tappable in
/// this library — cards, links, tabs, buttons — is built on it.
class Pressable extends StatefulWidget {
  /// Image coordinates must refer to the unscaled bitmap even while pressed.
  /// Supply the equivalent manual input alongside this visual action.
  static Widget imageMap({required Key key, required String label,
      required ValueChanged<Offset> mark, required Widget child}) {
    return Semantics(image: true, label: label, child: ConstrainedBox(
      constraints: const BoxConstraints(minWidth: S.tap, minHeight: S.tap),
      child: GestureDetector(key: key, behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true, onTapUp: (tap) => mark(tap.localPosition),
        child: child),
    ));
  }

  final Widget child;
  final VoidCallback? onTap;

  /// Screen-reader label. Required for anything whose child is not plain text
  /// (an icon-only control), optional otherwise.
  final String? semanticLabel;

  // There is no `expand: false`. It used to exist, documented as "the hit area
  // is still expanded via the parent's slop" — no such mechanism was ever in
  // this codebase, so what it actually did was drop the 44 pt minimum at seven
  // call sites: an 18 × 18 destructive delete, two 20-22 pt closes and a
  // screen's primary action among them. An opt-out nobody can audit is not a
  // guarantee, so the opt-out is gone and the seven visuals are unchanged —
  // only their hit boxes grew.

  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.semanticLabel,
  });

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  bool _focused = false;

  // A null onTap unmounts the focus detector, which never reports the loss.
  @override
  void didUpdateWidget(Pressable old) {
    super.didUpdateWidget(old);
    if (widget.onTap == null) _focused = false;
  }

  // The guide run (guides/guide_dim.dart) paints its dim or skeleton INSIDE the
  // component, so it moves with the content in every frame. The mark sits BELOW this
  // control's own Semantics: the first render object of a Pressable (what
  // `tester.getSemantics(find.byType(Pressable))` reads) stays its semantics node, so
  // a screen reader and the tree tests see exactly what they saw before guides.
  @override
  Widget build(BuildContext c) {
    Widget out = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: S.tap, minHeight: S.tap),
      // widthFactor/heightFactor pin the Align to its child's size. Without
      // them Align fills every pixel it is offered, which turned each card
      // into a greedy box that ate the whole scroll view — caught by the
      // first golden, and invisible in any layout with a bounded parent.
      child: Align(
        alignment: Alignment.center,
        widthFactor: 1,
        heightFactor: 1,
        child: widget.child,
      ),
    );
    if (widget.onTap == null) {
      final marked = GuideUnitMark(component: c, child: out);
      return widget.semanticLabel == null
          ? marked
          : Semantics(label: widget.semanticLabel, child: marked);
    }
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      // Enter/Space (ActivateIntent is bound to both by default) fire onTap, and
      // a ring shows while focus is keyboard-driven.
      child: GuideUnitMark(component: c, child: FocusableActionDetector(
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: R.rMd,
            border: _focused
                ? Border.all(color: P.of(c).ink, width: 2)
                : null,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onTapDown: (_) => setState(() => _down = true),
            onTapUp: (_) => setState(() => _down = false),
            onTapCancel: () => setState(() => _down = false),
            child: Theme.of(c).platform == TargetPlatform.iOS
                ? AnimatedOpacity(opacity: _down ? .55 : 1,
                    duration: _down ? Duration.zero : motion(c, Motion.base), child: out)
                : AnimatedScale(scale: _down ? .975 : 1, duration: motion(c, Motion.fast), child: out),
          ),
        ),
      )),
    );
  }
}

/// ── SCRUBBER ── the only continuous drag in lib/ui2 ───────────────────────
///
/// It lives here for the same reason [Pressable] does: a drag is a gesture, and
/// a gesture nobody can audit is a control somebody cannot reach. The hypnogram
/// scrub used to be a bare `Listener` on a screen — a precise drag along a
/// 110 pt strip, over a silent painter, with no discrete alternative at all, so
/// per-stage timing was unreachable without a pointer.
///
/// What this adds over the `Listener` it replaces: the slider role, so VoiceOver
/// and Switch Control expose increase/decrease and can walk it a step at a time;
/// [describe], so the position is spoken rather than only drawn; and a tap
/// anywhere on the strip that jumps straight there, which is the whole gesture
/// for anyone who cannot hold a drag steady.
class Scrubber extends StatelessWidget {
  /// 0…1 along the strip. Null means nothing has been placed yet.
  final double? value;
  final ValueChanged<double> onChanged;

  /// What the control IS — 'Hypnogram'.
  final String label;

  /// What the current position READS as — '03:12, light sleep'. This is the
  /// entire readout for a screen-reader user, so it says the value, not the
  /// fraction.
  final String Function(double) describe;

  /// One increase/decrease step. The default walks the strip in twenty moves,
  /// which is about a twenty-minute resolution on a night.
  final double step;

  final Widget child;

  /// Maps a point in a two-dimensional plot to its ordered slider position.
  /// A time-series strip uses the horizontal fraction directly.
  final double Function(Offset fraction)? positionAt;

  /// PRESS AND HOLD instead of touch-and-drag, for a chart that sits inside a
  /// tappable card: a tap still opens the card, a hold reads a value, and
  /// [onEnd] fires when the finger lifts so the readout can go away.
  final bool hold;
  final VoidCallback? onEnd;

  const Scrubber({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
    required this.describe,
    required this.child,
    this.step = .05,
    this.positionAt,
    this.hold = false,
    this.onEnd,
  });

  @override
  Widget build(BuildContext c) {
    final v = value;
    // From nothing, increase enters at the start and decrease at the end —
    // either direction places the cursor rather than doing nothing.
    final up = ((v ?? -step) + step).clamp(0.0, 1.0);
    final down = ((v ?? 1 + step) - step).clamp(0.0, 1.0);
    // A local function so the heavy-work guard can follow the callback.
    void end() => onEnd?.call();
    return Semantics(
      label: label,
      slider: true,
      value: v == null
          ? (AppLocalizations.of(c)?.scrubberNothingSelected ??
                'Nothing selected')
          : describe(v),
      // Flutter requires both neighbours alongside a value, and it is right to:
      // they are what a screen reader reads as you step, so a slider that only
      // states where it IS gives no feedback for the action it just performed.
      increasedValue: describe(up),
      decreasedValue: describe(down),
      onIncrease: () => onChanged(up),
      onDecrease: () => onChanged(down),
      child: LayoutBuilder(
        builder: (_, box) {
          final w = box.maxWidth;
          void set(Offset o) {
            final x = w <= 0 ? 0.0 : (o.dx / w).clamp(0.0, 1.0);
            final map = positionAt;
            if (map == null) {
              onChanged(x);
              return;
            }
            final h = box.maxHeight;
            final y = h <= 0 || !h.isFinite ? 0.0 : (o.dy / h).clamp(0.0, 1.0);
            onChanged(map(Offset(x, y)));
          }
          if (hold) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPressStart: (e) => set(e.localPosition),
              onLongPressMoveUpdate: (e) => set(e.localPosition),
              onLongPressEnd: (_) => end(),
              onLongPressCancel: end,
              child: child,
            );
          }
          // Decide dominance before accepting the arena: a diagonal move can
          // cross horizontal slop while still belonging to the page scroll.
          // Raw recognizers don't inherit the device's touch slop the way
          // GestureDetector does, so hand it over explicitly.
          final gs = MediaQuery.maybeGestureSettingsOf(c);
          return RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: {
              TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                () => TapGestureRecognizer(),
                (r) => r
                  ..gestureSettings = gs
                  ..onTapUp = (e) => set(e.localPosition),
              ),
              _ScrubDragRecognizer: GestureRecognizerFactoryWithHandlers<_ScrubDragRecognizer>(
                () => _ScrubDragRecognizer(),
                (r) {
                  r.gestureSettings = gs;
                  r.dragStartBehavior = DragStartBehavior.down;
                  r.onlyAcceptDragOnThreshold = true;
                  r.onStart = (e) => set(e.localPosition);
                  r.onUpdate = (e) => set(e.localPosition);
                  r.onEnd = (_) => end();
                  r.onCancel = end;
                },
              ),
              LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(),
                (r) {
                  r.gestureSettings = gs;
                  r.onLongPressStart = (e) => set(e.localPosition);
                  r.onLongPressMoveUpdate = (e) => set(e.localPosition);
                  r.onLongPressEnd = (_) => end();
                  r.onLongPressCancel = end;
                },
              ),
            },
            child: child,
          );
        },
      ),
    );
  }
}

/// Owns the pending pointer displacement; Flutter owns the drag after intent
/// is accepted. A long press uses its separate recognizer and stays free-axis.
class _ScrubDragRecognizer extends HorizontalDragGestureRecognizer {
  Offset _pending = Offset.zero;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _pending = Offset.zero;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) _pending += event.delta;
    if (event is PointerPanZoomUpdateEvent) _pending = event.pan;
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind kind, double? slop) =>
      super.hasSufficientGlobalDistanceToAccept(kind, slop) &&
      _pending.dx.abs() > 1.5 * _pending.dy.abs();
}

/// One cell of a [ChartPanel]: a label and what the series reads at the shown
/// instant. A null [value] reads a dash — nothing was recorded there, and the
/// panel never fills it from a neighbour.
@immutable
class ChartPanelCell {
  final String label;
  final String? shortLabel;

  /// The series colour: the swatch beside the label.
  final Color? color;
  final String? value;

  /// The value's own ink; the plain ink when null.
  final Color? valueColor;

  /// Keep the swatch's width when [color] is null, so a cell whose colour
  /// depends on its value does not rewrap its label between values.
  final bool reserveSwatch;
  const ChartPanelCell(this.label,
      {this.color, this.value, this.valueColor, this.shortLabel, this.reserveSwatch = false});
}

/// ── CHART PANEL ── what a chart reads at one instant, always on screen ────
///
/// An inset box under the chart that is there at rest (`LATEST · <day>`, the
/// newest reading) and while a finger is on the chart (`SELECTED · <day>`), so
/// the chart never changes height under the thumb and nothing is readable only
/// while it is held. Every series is listed with its value at that instant; a
/// series with nothing there reads a dash — never a neighbour's value, never an
/// interpolation.
///
/// One semantic owner at a time. While a finger is on the chart the slider
/// ([Scrubber.describe]) speaks the whole selected reading, so the caption and
/// the cells are excluded. At rest the slider has nothing selected, so the
/// panel speaks the LATEST reading itself: the caption and every cell as one
/// `LATEST · <day>, label value, …` node. Either way each shown value is
/// spoken once. What the slider does not say is spoken here always: each of
/// [stats] as one `label value` node, and [onOpen] as an `Open <day>` button.
class ChartPanel extends StatelessWidget {
  /// The caption's time: a day or a clock time. Null reads a dash.
  final String? time;

  /// A finger is on the chart: SELECTED, with a border and caption in [color].
  final bool scrubbed;

  /// The series colour for the caption and the border while [scrubbed].
  final Color color;

  /// The series read at [time]. A single cell is drawn large.
  final List<ChartPanelCell> cells;

  /// Describes a missing selected reading for a daily chart. Other charts
  /// can have a different time resolution.
  final String? missingReading;

  /// Day and formatted value of the newest measurement in a selectable series.
  final (String, String)? latestReference;

  /// Summary figures of that one series (a 7-day average), spoken `label value`.
  final List<ChartPanelCell> stats;

  /// Every [time] the panel can show. The caption reserves the height of the
  /// tallest of them, so a scrub never reflows the panel.
  final List<String> timeSpan;

  /// Opens the shown day; null on a day with no value, and then the panel
  /// offers nothing to press and draws no chevron. When it is set the panel
  /// ends its value line in a chevron.
  final VoidCallback? onOpen;
  final String? openLabel;

  /// An optional small line under the cells (which devices fed the shown day).
  /// Never spoken on its own: at rest it ends the resting reading; while
  /// scrubbed the slider owns it.
  final String? note;

  /// Keep the note's line height even when [note] is empty, so the panel does
  /// not change size between days with and without one.
  final bool reserveNote;

  const ChartPanel({
    super.key,
    required this.time,
    required this.scrubbed,
    required this.color,
    required this.cells,
    this.missingReading,
    this.latestReference,
    this.stats = const [],
    this.timeSpan = const [],
    this.onOpen,
    this.openLabel,
    this.note,
    this.reserveNote = false,
  });

  static const panelKey = ValueKey('chart-panel');
  static const captionKey = ValueKey('chart-panel-caption');
  static const valueKey = ValueKey('chart-panel-value');
  static const noteKey = ValueKey('chart-panel-note');
  static const absent = '—';

  /// The tallest caption of a span, per (span, width, style, scale, direction,
  /// strings): measured once, not on every pointer move.
  static final _captionHeights = <Object, double>{};

  static const _border = 1.5;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final big = cells.length == 1;
    final compactComparison = latestReference != null && bigText(c);
    // Container counts the border as padding; take it off so a scrub moves
    // nothing inside the panel.
    final inset = scrubbed ? _border : 0.0;
    final panel = Container(
      key: panelKey,
      decoration: BoxDecoration(
        color: p.card2,
        borderRadius: R.rMd,
        border: scrubbed ? Border.all(color: color, width: _border) : null,
      ),
      padding: EdgeInsets.symmetric(
          horizontal: S.x3 - inset, vertical: S.x2 - inset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: !scrubbed,
            label: scrubbed ? null : _reading(c),
            child: ExcludeSemantics(child: _caption(c, p)),
          ),
          const SizedBox(height: S.x1),
          _withOpenMark(
            c,
            p,
            big: big,
            child: _equal(c, [
              for (final x in cells)
                ExcludeSemantics(child: _cell(c, p, x, big: big)),
            ]),
          ),
          if (latestReference case (final day, final reading)) ...[
            const SizedBox(height: S.x1),
            IndexedStack(
              alignment: AlignmentDirectional.centerStart,
              index: scrubbed && day != time ? 1 : 0,
              children: [
                Text(AppLocalizations.of(c)?.chartSelectDayHint ?? 'Tap or drag to select a day.',
                    style: F.cap.copyWith(color: p.ink2)),
                Text('$reading · ${AppLocalizations.of(c)?.chartPanelLatest ?? 'LATEST'} · $day',
                    style: F.cap.copyWith(color: p.ink)),
              ],
            ),
          ],
          if (stats.isNotEmpty) ...[
            const SizedBox(height: S.x2),
            _equal(c, [
              for (final x in stats)
                KeyedSubtree(
                  key: ValueKey('chart-panel-stat:${x.label}'),
                  child: Semantics(
                    container: true,
                    label: '${x.label} ${x.value ?? _none(c)}',
                    child: ExcludeSemantics(
                      child: compactComparison
                          ? Wrap(
                              spacing: S.x2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(x.shortLabel ?? x.label, style: F.over.copyWith(color: p.ink2)),
                                Text(x.value ?? absent, style: F.cap.copyWith(
                                    fontWeight: FontWeight.w700, color: x.value == null ? p.ink3 : p.ink)),
                              ],
                            )
                          : _cell(c, p, x),
                    ),
                  ),
                ),
            ]),
          ],
          if (reserveNote || (note ?? '').isNotEmpty) ...[
            const SizedBox(height: S.x1),
            ExcludeSemantics(
              child: Text(
                (note ?? '').isEmpty ? ' ' : note!,
                key: noteKey,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.over.copyWith(color: p.ink3),
              ),
            ),
          ],
        ],
      ),
    );
    if (onOpen == null) return panel;
    return Semantics(
      container: true,
      button: true,
      label: openLabel,
      onTap: onOpen,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onOpen,
        child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: S.tap), child: panel),
      ),
    );
  }

  /// What a screen reader says for a value that was not recorded.
  static String _none(BuildContext c) =>
      AppLocalizations.of(c)?.metricDetailNoRecordLabel ?? 'No record';

  /// The resting reading as one sentence: the caption, then each cell.
  String _reading(BuildContext c) {
    final l = AppLocalizations.of(c);
    final none = _none(c);
    final reading = [
      '${l?.chartPanelLatest ?? 'LATEST'} · ${time ?? absent}',
      for (final x in cells) '${x.label} ${x.value ?? none}',
    ].join(', ');
    return (note ?? '').isEmpty ? reading : '$reading · $note';
  }

  Widget _caption(BuildContext c, P p) {
    final l = AppLocalizations.of(c);
    final latest = l?.chartPanelLatest ?? 'LATEST';
    final selected = l?.chartPanelSelected ?? 'SELECTED';
    final measure = F.over.copyWith(fontWeight: FontWeight.w700);
    final style = measure.copyWith(color: scrubbed ? color : p.ink2);
    final scaler = MediaQuery.textScalerOf(c);
    final dir = Directionality.of(c);
    final now = time ?? absent;
    return LayoutBuilder(builder: (_, box) {
      double tallest(Iterable<String> times) {
        var h = 0.0;
        for (final mode in [latest, selected]) {
          for (final at in times) {
            final tp = TextPainter(
              text: TextSpan(text: '$mode · $at', style: measure),
              textDirection: dir,
              textScaler: scaler,
            )..layout(maxWidth: box.maxWidth);
            h = math.max(h, tp.height);
            tp.dispose();
          }
        }
        return h;
      }

      final key = (
        measure, scaler, box.maxWidth, dir, '$latest|$selected',
        Object.hashAll(timeSpan), timeSpan.length
      );
      var height = _captionHeights[key];
      if (height == null) {
        height = tallest(timeSpan);
        if (_captionHeights.length > 64) _captionHeights.clear();
        _captionHeights[key] = height;
      }
      // A caption the span does not hold is measured alone.
      if (!timeSpan.contains(now)) height = math.max(height, tallest([now]));
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Text('${scrubbed ? selected : latest} · $now',
            key: captionKey, style: style),
      );
    });
  }

  TextStyle _valueFont(BuildContext c, bool big) {
    if (!big) return F.cap;
    return latestReference != null && bigText(c) ? F.n24 : F.n34;
  }

  /// The cells with a chevron at the trailing edge, centred on the value line,
  /// when the day opens. A panel that offers to open ([openLabel]) keeps the
  /// chevron's width on a day that cannot, so scrubbing onto a gap day never
  /// rewraps a label or changes the height. The chevron is only a picture:
  /// the panel already speaks `Open <day>`.
  Widget _withOpenMark(BuildContext c, P p,
      {required bool big, required Widget child}) {
    if (onOpen == null && openLabel == null) return child;
    const size = 18.0;
    final tp = TextPainter(
      text: TextSpan(
          text: absent,
          style: _valueFont(c, big).copyWith(
              fontWeight: big ? FontWeight.w700 : FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()])),
      textDirection: Directionality.of(c),
      textScaler: MediaQuery.textScalerOf(c),
    )..layout();
    final line = tp.height;
    tp.dispose();
    final rtl = Directionality.of(c) == TextDirection.rtl;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(child: child),
        const SizedBox(width: S.x2),
        SizedBox(
          width: size,
          height: line,
          child: onOpen == null
              ? null
              : OverflowBox(
                  minHeight: size,
                  maxHeight: size,
                  child: ExcludeSemantics(
                    child: HealthIcon(
                        rtl ? LucideIcons.chevronLeft : LucideIcons.chevronRight,
                        size: size,
                        color: p.ink3),
                  ),
                ),
        ),
      ],
    );
  }

  /// Equal-width cells: one row when they fit, wrapped when they do not.
  Widget _equal(BuildContext c, List<Widget> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    final scale = math.max(1.0, MediaQuery.textScalerOf(c).scale(1));
    const gap = S.x3;
    final minW = 92.0 * scale;
    return LayoutBuilder(builder: (_, box) {
      final w = box.maxWidth;
      final cols = w.isFinite
          ? ((w + gap) / (minW + gap)).floor().clamp(1, items.length)
          : items.length;
      final cellW = w.isFinite ? ((w - gap * (cols - 1)) / cols) - .01 : minW;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var r = 0; r * cols < items.length; r++) ...[
            if (r > 0) const SizedBox(height: S.x2),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var k = 0; k < cols; k++) ...[
                    if (k > 0) const SizedBox(width: gap),
                    SizedBox(
                        width: cellW,
                        child: r * cols + k < items.length
                            ? items[r * cols + k]
                            : null),
                  ],
                ],
              ),
            ),
          ],
        ],
      );
    });
  }

  Widget _cell(BuildContext c, P p, ChartPanelCell cell, {bool big = false}) {
    final present = cell.value != null;
    final style = _valueFont(c, big).copyWith(
        color: present ? (cell.valueColor ?? p.ink) : p.ink3,
        fontWeight: big ? FontWeight.w700 : FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()]);
    // A dash is as tall as a number, so a gap does not shorten the panel.
    final tp = TextPainter(
      text: TextSpan(text: absent, style: style),
      textDirection: Directionality.of(c),
      textScaler: MediaQuery.textScalerOf(c),
    )..layout();
    final height = tp.height;
    tp.dispose();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (cell.color != null || cell.reserveSwatch) ...[
            Padding(
              padding: const EdgeInsets.only(top: 2.5),
              child: SizedBox(
                width: 9,
                height: 9,
                child: cell.color == null
                    ? null
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: cell.color,
                          border: Border.all(color: p.line, width: .5),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: S.x1),
          ],
          // A label is a constant, so it wraps rather than clipping.
          Expanded(
            child: Text(cell.shortLabel ?? cell.label,
                style: F.over.copyWith(
                    color: p.ink3, fontWeight: FontWeight.w600)),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: height),
            child: IndexedStack(
              key: big ? valueKey : null,
              alignment: AlignmentDirectional.centerStart,
              index: big && scrubbed && !present && missingReading != null ? 1 : 0,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(cell.value ?? absent, maxLines: 1, style: style),
                ),
                // The selected day and the latest day use the same height,
                // including when the explanation wraps at large text sizes.
                if (big && missingReading != null)
                  Row(children: [
                    Text(absent, style: style),
                    const SizedBox(width: S.x2),
                    Expanded(child: Text(missingReading!, style: F.cap.copyWith(color: p.ink2))),
                  ]),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The base card surface. Elevation, not outline.
class Surface extends StatelessWidget {
  final Widget child;
  final EdgeInsets pad;
  final VoidCallback? onTap;
  final Color? color;
  final int elevation;
  final String? semanticLabel;

  const Surface({
    super.key,
    required this.child,
    this.pad = const EdgeInsets.all(S.x4),
    this.onTap,
    this.color,
    this.elevation = 1,
    this.semanticLabel,
  });

  // The guide mark is INSIDE the Pressable (around the card), never outside it: the
  // Surface's first render object stays the Pressable's semantics node, as before guides.
  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Pressable(
      onTap: onTap,
      semanticLabel: semanticLabel,
      child: GuideUnitMark(component: c, child: Container(
        width: double.infinity,
        padding: pad,
        decoration: ShapeDecoration(
          color: color,
          gradient: color == null ? p.panel : null,
          shape: RoundedRectangleBorder(
            borderRadius: R.rLg,
            side: BorderSide(color: p.cardEdge, width: 0.5),
          ),
          shadows: elevation > 1 && !p.dark ? p.el(1) : null,
        ),
        child: child,
      )),
    );
  }
}

/// A decorated box that is ONE guide unit, though it is not a [Surface]: a guide run
/// dims it, or draws its placeholders, as a whole, so the dim reaches the edges of
/// the drawn box (decoration and padding) and nothing inside is dimmed a second time.
/// With [card] true it counts as a card of the page (the guide's three-card window);
/// without, it is a plain unit (the day selector bar). With no guide running it is a
/// plain proxy: no pixel, layout or semantics change.
class GuideBox extends StatelessWidget {
  final bool card;
  final Widget child;
  const GuideBox({super.key, this.card = false, required this.child});

  @override
  Widget build(BuildContext c) => GuideUnitMark(component: c, child: child);
}

/// Full-width section. Whitespace separates concepts, not borders.
class Section extends StatelessWidget {
  final bool wrapTitle;
  final String title;
  final String? action;
  final Widget child;
  final VoidCallback? onAction;

  const Section(
    this.title,
    this.child, {
    super.key,
    this.action,
    this.onAction,
    this.wrapTitle = false,
  });

  @override
  Widget build(BuildContext c) => GuideUnitMark(component: c, child: _section(c));

  Widget _section(BuildContext c) {
    final p = P.of(c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(S.x1, S.x6, S.x1, S.x2),
          child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
            spacing: S.x2, children: [
              Semantics(header: true, child: Text(title.toUpperCase(), semanticsLabel: title, style: F.cap.copyWith(color: p.ink2, fontWeight: FontWeight.w600))),
              if (action != null) Pressable(onTap: onAction, child: Text(action!,
                style: F.subhead.copyWith(color: p.on(C.blue)))),
            ]),

        ),
        child,
      ],
    );
  }
}

// ══════════════════ A · SIGNAL ══════════════════
/// One number. Glanceable. Lives in grids.
class SignalCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label, value, unit, sub;

  final VoidCallback? onTap;

  /// A small dial in the header row's slack — steps is the only caller today,
  /// showing progress toward its goal without a second card.
  final Widget? trailing;

  const SignalCard(
    this.icon,
    this.color,
    this.label,
    this.value, {
    super.key,
    this.unit = '',
    this.sub = '',
    this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Surface(
      onTap: onTap,
      semanticLabel: [
        label,
        [value, if (unit.isNotEmpty) uiText(c, unit)].join(' '),
        if (sub.isNotEmpty) sub,
      ].join(', '),
      child: ExcludeSemantics(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              healthIcon(icon, size: 16, color: p.ink),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: F.subhead.copyWith(color: p.ink),
                ),
              ),
              ?trailing,
              if (onTap != null && trailing == null) ...[
                const SizedBox(width: 4),
                HealthIcon(
                  CupertinoIcons.chevron_forward,
                  size: 13,
                  color: p.chevron,
                ),
              ],
            ],
          ),
          const SizedBox(height: S.x3),
          Wrap(
            spacing: S.x1,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Text(value, style: F.n24.copyWith(color: p.ink)),
              if (unit.isNotEmpty)
                Text(uiText(c, unit), style: F.cap.copyWith(color: p.ink2)),
            ],
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: S.x1),
            Text(
              sub,
              style: (value == '—' ? F.cap : F.over).copyWith(color: p.ink2),
            ),
          ],
        ],
      )),
    );
  }
}

// ══════════════════ B · PROGRESS ══════════════════
/// Something moving toward a goal. Current → target.
class ProgressCard extends StatelessWidget {
  final String label, value, target;
  final double frac;
  final Color color;
  final IconData? icon;

  const ProgressCard(
    this.label,
    this.value,
    this.target,
    this.frac,
    this.color, {
    super.key,
    this.icon,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final amount = Wrap(
      spacing: S.x2,
      children: [
        Text(
          value,
          style: F.cap.copyWith(color: p.ink, fontWeight: FontWeight.w600),
        ),
        Text(target, style: F.cap.copyWith(color: p.ink3)),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Label and amount share a line until the text scale makes that a choice
        // between truncating a measurement and growing the card. `1h 38m / of
        // 2h 00m` overflowed by 262 px at 3× — and by 105 px with the golden's
        // own two-character fixture, which is how it shipped.
        if (bigText(c))
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (icon != null) ...[
                    healthIcon(icon, size: 15, color: p.ink),
                    const SizedBox(width: S.x2),
                  ],
                  Expanded(
                    child: Text(label, style: F.cap.copyWith(color: p.ink2)),
                  ),
                ],
              ),
              const SizedBox(height: S.x1),
              amount,
            ],
          )
        else
          Row(
            children: [
              if (icon != null) ...[
                healthIcon(icon, size: 15, color: p.ink),
                const SizedBox(width: S.x2),
              ],
              Expanded(
                child: Text(label, style: F.cap.copyWith(color: p.ink2)),
              ),
              amount,
            ],
          ),
        const SizedBox(height: S.x2),
        if (frac.isFinite && frac > 1)
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: double.infinity,
              height: 18,
              child: CustomPaint(painter: _OverGoalBar(
                goal: 1 / frac,
                fill: p.on(color),
                surface: p.card,
                marker: p.ink,
                rtl: Directionality.of(c) == TextDirection.rtl,
              )),
            ),
            const SizedBox(height: S.x1),
            Text(NumberFormat.percentPattern(Localizations.localeOf(c).toLanguageTag()).format(frac),
                style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600)),
          ])
        else
          _Bar(frac: frac, color: color),
      ],
    );
  }
}

/// Solid up to the goal, hatched for the excess. The tick sits at the
/// goal's share of the measured total, including in right-to-left layouts.
class _OverGoalBar extends CustomPainter implements GuidePlot {
  const _OverGoalBar({
    required this.goal, required this.fill, required this.surface,
    required this.marker, required this.rtl,
  });

  final double goal;
  final Color fill, surface, marker;
  final bool rtl;

  @override
  Color get guideLineColor => fill;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final x = size.width * goal;
    final rail = Rect.fromLTRB(0, 4, size.width, size.height - 4);
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rail, const Radius.circular(5)));
    canvas.drawRect(rail, Paint()..color = fill);
    canvas.clipRect(Rect.fromLTRB(x, rail.top, size.width, rail.bottom));
    final stripe = Paint()..color = surface..strokeWidth = 2;
    for (double dx = x; dx < size.width + rail.height; dx += 7) {
      canvas.drawLine(Offset(dx, rail.top), Offset(dx - rail.height, rail.bottom), stripe);
    }
    canvas.restore();
    final tick = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(x, size.height / 2), width: 4, height: size.height),
      const Radius.circular(2),
    );
    canvas.drawRRect(tick.inflate(1), Paint()..color = surface);
    canvas.drawRRect(tick, Paint()..color = marker);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OverGoalBar old) =>
      old.goal != goal || old.fill != fill || old.surface != surface ||
      old.marker != marker || old.rtl != rtl;
}

/// The one progress bar. Everything with a fraction uses it.
class _Bar extends StatelessWidget {
  final double frac;
  final Color color;
  const _Bar({required this.frac, required this.color});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return ClipRRect(
      borderRadius: R.rPill,
      child: LinearProgressIndicator(
        value: frac.clamp(0, 1),
        minHeight: 8,
        backgroundColor: p.track,
        valueColor: AlwaysStoppedAnimation(p.on(color)),
      ),
    );
  }
}

// ══════════════════ C · TREND ══════════════════
/// Something changing. Value → context → direction.
///
/// Given a [band] and the [latest] reading it is the shared trend header: the
/// value, a word ("Normal for you" / "Above usual" / "Below usual"), an arrow,
/// the difference from usual, and a sparkline drawn over the band on an axis
/// scaled to it, so a calm month looks calm. Without one it is the plain card:
/// [delta] and [window] as the caller wrote them.
///
/// With [dayOf], pressing and holding the sparkline reads the day under the
/// finger in place of [window]; a tap still opens [onTap].
class TrendCard extends StatefulWidget {
  final String label, value, unit, delta, window;
  final bool up;

  /// Whether the move is good news — or NULL when there is nothing to compare
  /// against. Null draws no arrow and passes no judgement: the card states
  /// [delta] as the caller wrote it ("no baseline") and stops there. Unused
  /// when a [band] is given; the band decides.
  final bool? good;

  /// DENSE — see [MetricRow.series].
  final List<double?> series;
  final Color color;
  final VoidCallback? onTap;

  /// Your usual range. Non-null switches the card to the verdict header.
  final UsualRange? band;

  /// The reading judged against [band] — the number [value] prints.
  final double? latest;

  /// Null for a metric with no better direction.
  final bool? higherBetter;

  /// How a raw number in this metric prints, without its unit.
  final String Function(double)? format;

  /// The day a series slot stands for, for the press-and-hold readout.
  final String Function(int slot)? dayOf;

  const TrendCard(
    this.label,
    this.value,
    this.unit,
    this.delta,
    this.window,
    this.series,
    this.color, {
    super.key,
    this.up = false,
    this.good = true,
    this.onTap,
    this.band,
    this.latest,
    this.higherBetter = true,
    this.format,
    this.dayOf,
  });

  @override
  State<TrendCard> createState() => _TrendCardState();
}

class _TrendCardState extends State<TrendCard> {
  int? _held;

  String _fmt(double v) => widget.format?.call(v) ?? axisFixedOrInt(v);

  // Only an interval bracketed by readings establishes a break in the line.
  String? _lastGap(AppLocalizations? l) {
    final series = widget.series;
    var right = series.lastIndexWhere((v) => v?.isFinite == true);
    for (var i = right - 1; i >= 0; i--) {
      if (series[i]?.isFinite != true) continue;
      if (right > i + 1) {
        final dayOf = widget.dayOf;
        if (dayOf == null) return l?.coachChartGaps ?? 'Gaps mark missing values.';
        final dates = right == i + 2 ? dayOf(i + 1) : '${dayOf(i + 1)} – ${dayOf(right - 1)}';
        return l?.trendLatestGap(dates) ?? 'Latest gap in readings · $dates';
      }
      right = i;
    }
    return null;
  }

  @override
  Widget build(BuildContext c) {
    final w = widget;
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final displayUnit = uiText(c, w.unit);
    final u = displayUnit.isEmpty ? '' : ' $displayUnit';
    final band = w.latest?.isFinite == true ? w.band : null;
    final side = band?.side(w.latest!);
    final verdictDetail = band == null
        ? ''
        : vsUsualText(
            l,
            differenceText(l, w.latest! - band.usual, _fmt, displayUnit),
            '${_fmt(band.usual)}$u',
          );
    final rangeText = band == null ? null : usualRangeText(l, _fmt(band.lo), _fmt(band.hi), displayUnit);
    final gapText = _lastGap(l);
    final j = w.band == null && w.delta.isNotEmpty ? w.good : null;
    // The arrow says which WAY, the colour says whether that is good news, and
    // those are independent: "HRV down" and "resting heart rate down" draw the
    // same arrow in different hues. Hue alone is not a channel, so the reading
    // goes in the label too.
    //
    // With no baseline there is no way and no news — an arrow and a hue would
    // both be inventions, so neither is drawn and the label says nothing about
    // better or worse.
    final dir = j == null ? p.ink3 : p.on(j ? C.green : C.orange);
    final judgement = band != null
        ? '${usualWord(l, side!)}, $verdictDetail'
        : (j == null
            ? ''
            : uiText(c, j ? 'an improvement' : 'worse than usual'));
    final change = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (j != null) ...[
          HealthIcon(
            w.up ? LucideIcons.arrowUpRight : LucideIcons.arrowDownRight,
            size: 14,
            color: dir,
          ),
          const SizedBox(width: S.x1),
        ],
        Flexible(
          child: Text(w.delta,
              style: F.body.copyWith(color: dir, fontWeight: FontWeight.w600)),
        ),
      ],
    );
    final held = _held;
    final heldValue =
        held == null || held >= w.series.length ? null : w.series[held];
    final small = held == null || w.dayOf == null
        ? w.window
        : '${w.dayOf!(held)} · ${heldValue == null || !heldValue.isFinite ? (l?.metricDetailNoRecordLabel ?? 'No record') : '${_fmt(heldValue)}$u'}';

    final vals = [
      for (final v in w.series)
        if (v != null && v.isFinite) v,
    ];
    final axis = band?.axis(vals, ticks: 5, format: _fmt);
    final ink = p.on(C.blue);
    Widget plot = Stack(fit: StackFit.expand, children: [
      if (band != null && axis != null)
        BandLayer(band, axis, p.wash(C.blue)),
      CustomPaint(
        size: Size.infinite,
        painter: LineChart(w.series, ink,
            fill: false,
            markGaps: gapText != null,
            dots: band != null || (w.latest != null && w.series.isNotEmpty && w.series.last == w.latest),
            dotInk: p.card,
            axis: axis,
            selectedX: held == null || w.series.length < 2
                ? null
                : held / (w.series.length - 1)),
      ),
    ]);
    if (w.dayOf != null && w.series.length > 1) {
      // Excluded from semantics: the card's own label carries the summary and
      // the card is a button into the metric screen, whose chart is the
      // screen-reader slider.
      plot = ExcludeSemantics(
        child: Scrubber(
          hold: true,
          value: held == null ? null : held / (w.series.length - 1),
          step: 1 / (w.series.length - 1),
          label: w.label,
          describe: (v) => '',
          onChanged: (v) => setState(
              () => _held = (v * (w.series.length - 1)).round()),
          onEnd: () => setState(() => _held = null),
          child: plot,
        ),
      );
    }

    return Surface(
      onTap: w.onTap,
      semanticLabel:
          '${w.label}, ${w.value} $displayUnit${band == null && w.delta.isNotEmpty ? ', ${w.delta}' : ''} ${w.window}${judgement.isEmpty ? '' : ', $judgement'}${rangeText == null ? '' : ', $rangeText'}${gapText == null ? '' : ', $gapText'}'
              .trim(),
      child: ExcludeSemantics(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(w.label, style: F.subhead.copyWith(color: p.ink)),
              ),
              if (w.onTap != null) ...[
                const SizedBox(width: S.x1),
                HealthIcon(
                  CupertinoIcons.chevron_forward,
                  size: 13,
                  color: p.chevron,
                ),
              ],
            ],
          ),
          const SizedBox(height: S.x2),
          OverflowBar(
            alignment: MainAxisAlignment.start,
            spacing: S.x3,
            overflowSpacing: S.x1,
            overflowAlignment: OverflowBarAlignment.start,
            children: [
              Wrap(
                spacing: S.x1,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Text(w.value, style: F.n34.copyWith(color: p.ink)),
                  if (displayUnit.isNotEmpty)
                    Text(displayUnit, style: F.cap.copyWith(color: p.ink2)),
                ],
              ),
              if (band == null && w.delta.isNotEmpty) change,
            ],
          ),
          if (band != null) ...[
            const SizedBox(height: S.x1),
            ReadingVerdict(
              side: side!,
              detail: verdictDetail,
              higherBetter: w.higherBetter,
            ),
          ],
          if (small.isNotEmpty) ...[
            const SizedBox(height: S.x1),
            Text(small, style: F.cap.copyWith(color: p.ink2)),
          ],
          const SizedBox(height: S.x4),
          SizedBox(height: band == null ? 64 : 80, child: plot),
          for (final note in [rangeText, gapText].nonNulls) ...[
            const SizedBox(height: S.x2),
            Text(
              note == rangeText ? note.replaceAll('–', '–\u2060') : note,
              style: F.cap.copyWith(color: p.ink2),
            ),
          ],
        ],
      )),
    );
  }
}

// ══════════════════ D · INSIGHT ══════════════════
/// Something the system noticed. Recommendation → reason → action.
class InsightCard extends StatelessWidget {
  final String headline, reason, action;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  const InsightCard(
    this.headline,
    this.reason, {
    super.key,
    this.action = '',
    this.icon = LucideIcons.sparkles,
    this.color = C.blue,
    this.onTap,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final warning = color == C.red || color == C.orange;
    return Surface(
      onTap: onTap,
      elevation: 0,
      semanticLabel: '$headline. $reason',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: warning ? p.wash(color) : p.card2,
                  shape: const RoundedSuperellipseBorder(borderRadius: R.rSm),
                ),
                child: healthIcon(icon, size: 16, color: warning ? p.on(color) : p.ink),
              ),
              const SizedBox(width: S.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      style: F.subhead.copyWith(color: p.ink),
                    ),
                    const SizedBox(height: S.x1),
                    Text(
                      reason,
                      style: F.cap.copyWith(color: p.ink2, height: 1.5),
                    ),
                  ],
                ),
              ),
              if (onTap != null && action.isEmpty) ...[
                const SizedBox(width: S.x2),
                HealthIcon(CupertinoIcons.chevron_forward, size: 13, color: p.chevron),
              ],
            ],
          ),
          if (action.isNotEmpty) ...[
            const SizedBox(height: S.x2),
            Padding(
              padding: const EdgeInsets.only(left: S.x10 + S.x1),
              child: _Cta(action, p.on(C.blue)),
            ),
          ],
        ],
      ),
    );
  }
}

/// The "do the thing →" affordance. Always a label plus an arrow, never an
/// arrow alone.
class _Cta extends StatelessWidget {
  final String label;
  final Color color;

  /// The arrow is the promise that this goes somewhere. A `StatusCard` whose
  /// fix is advice ("Wear the band overnight") has nothing to tap, so it gets
  /// the emphasis without the arrow — 60% of cards were drawing a dead link.
  final bool arrow;
  const _Cta(this.label, this.color, {this.arrow = true});

  @override
  Widget build(BuildContext c) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          label,
          style: F.cap.copyWith(color: color, fontWeight: FontWeight.w600),
        ),
      ),
      if (arrow) ...[
        const SizedBox(width: 2),
        HealthIcon(CupertinoIcons.chevron_forward, size: 13, color: color),
      ],
    ],
  );
}

// ══════════════════ E · ACTION ══════════════════
/// Something the user should do.
class ActionCard extends StatelessWidget {
  final String title, meta, cta;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  const ActionCard(
    this.title,
    this.meta,
    this.cta,
    this.icon,
    this.color, {
    super.key,
    this.onTap,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final wide = bigText(c);
    // The CTA is never Flexible: it is a button label, and a clipped one reads
    // as a different word. Below the restack point it wins the row against the
    // title, which is the right loser; above it, it takes its own line.
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: 6),
      decoration: ShapeDecoration(color: p.ink, shape: const StadiumBorder()),
      child: Text(
        cta,
        style: F.cap.copyWith(color: p.onInk, fontWeight: FontWeight.w600),
      ),
    );
    final head = Row(
      children: [
        Container(
          width: S.tap,
          height: S.tap,
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: p.card2,
            shape: const RoundedSuperellipseBorder(borderRadius: R.rMd),
          ),
          child: healthIcon(icon, size: 20, color: p.ink),
        ),
        const SizedBox(width: S.x3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: F.body.copyWith(
                  color: p.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(meta, style: F.cap.copyWith(color: p.ink3)),
            ],
          ),
        ),
        if (!wide) ...[const SizedBox(width: S.x3), badge],
      ],
    );
    return Surface(
      onTap: onTap,
      semanticLabel: '$title. $meta. $cta',
      child: !wide
          ? head
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                head,
                const SizedBox(height: S.x3),
                Align(alignment: Alignment.centerLeft, child: badge),
              ],
            ),
    );
  }
}

// ══════════════════ F · STATUS ══════════════════

/// How much of the window a gap has to swallow before it is allowed to be the
/// reason. An hour: a radio hiccup or a shower is not why a night went
/// unscored, and offering one as the cause is the false diagnosis with an
/// unactionable fix that costs more trust than the bare absence did.
///
/// The WINDOW does the rest of the work — it decides WHERE a gap has to fall,
/// which is the part that separates "on the charger all night" from "took it
/// off at lunch". A proportional gate on top of it reads well and is wrong:
/// the night window is deliberately wide enough to hold any bedtime, so a
/// third of it is nearly five hours, and the ordinary three-hour charge that
/// really did cost the night would be thrown away for being too short.
const int _kGapMinSec = 60 * 60;

/// THE MEASURED REASON A METRIC IS MISSING, when the wear record holds one.
///
/// [wear] is one or two `getDayWear` maps — two when the window crosses
/// midnight, because a night's gap starts on the evening BEFORE the day it is
/// filed under. Touching off-stretches are joined across that seam first, or a
/// band off from 11:20 PM to 2:14 AM would be two sub-threshold gaps meeting at
/// midnight instead of the one three-hour hole it was.
///
/// Each map's `segments` are `{on, start, end, len_min}`
/// over the OBSERVABLE day, so the leading and trailing holes are on the list
/// too — a night whose records begin at 9 am really does carry its 00:00–09:00
/// gap. Reads as a wear MEASUREMENT only when the key is there: an ABSENT
/// `segments` is "we never looked", and `[]` from an older bundle is not
/// "the band was never off your wrist" either, so both return null.
///
/// [fromSec]/[toSec] are the window the missing metric was read from. The gap
/// has to be the one that plausibly explains THAT window — a hole at 3 pm says
/// nothing about a night — and when none does, this returns null and the caller
/// says nothing extra rather than reaching for the nearest gap it can find.
String? wearGapWhy(
  List<Map<String, dynamic>?> wear, {
  required int fromSec,
  required int toSec,
}) {
  if (toSec <= fromSec) return null;
  final off = <List<int>>[];
  for (final w in wear) {
    final segs = w?['segments'];
    if (segs is! List) continue;
    for (final s in segs) {
      if (s is! Map || s['on'] != false) continue;
      final a = (s['start'] as num?)?.toInt(), b = (s['end'] as num?)?.toInt();
      if (a != null && b != null && b > a) off.add([a, b]);
    }
  }
  if (off.isEmpty) return null;
  off.sort((x, y) => x[0].compareTo(y[0]));
  final joined = <List<int>>[off.first];
  for (final o in off.skip(1)) {
    if (o[0] <= joined.last[1]) {
      joined.last[1] = math.max(joined.last[1], o[1]);
    } else {
      joined.add(o);
    }
  }
  int? bestStart, bestEnd;
  var best = 0;
  for (final o in joined) {
    final overlap = math.min<int>(o[1], toSec) - math.max<int>(o[0], fromSec);
    if (overlap < _kGapMinSec || overlap <= best) continue;
    best = overlap;
    bestStart = o[0];
    bestEnd = o[1];
  }
  if (bestStart == null || bestEnd == null) return null;
  // The stretch's OWN bounds, not the part of it inside the window: the gap is
  // a thing that happened, and clipping it to the question would report a
  // shorter absence than the one that was measured.
  return 'Your band was off your wrist ${_clock(bestStart)} – '
      '${_clock(bestEnd)}.';
}

String _clock(int epochSec) {
  final d = DateTime.fromMillisecondsSinceEpoch(epochSec * 1000);
  return formatMinuteOfDay(d.hour * 60 + d.minute);
}

/// Something unavailable or uncertain. WHAT is missing → WHY → WHAT FIXES IT.
///
/// This is the only correct rendering of an absent metric anywhere in the app.
/// Never an error, never a bare dash, never a zero.
class StatusCard extends StatelessWidget {
  final String what, why, fix;
  final IconData icon;
  final VoidCallback? onFix;

  /// Replaces the [icon] glyph — a small spinner in place of a static icon is
  /// the whole difference between "this is missing" and "this is happening",
  /// and the rest of the card (title, body, fix) is identical either way.
  final Widget? leading;

  const StatusCard(
    this.what,
    this.why, {
    super.key,
    this.fix = '',
    this.icon = LucideIcons.circleHelp,
    this.onFix,
    this.leading,
    this.grouped = false,
  });
  final bool grouped;

  /// Build straight from an abstention — turns the metric's own note into the
  /// honest three-part copy instead of a dash. Returns null when [m] actually
  /// has a value.
  ///
  /// THE PIPELINE'S REASON OUTRANKS THE SCREEN'S. [why] is a sentence written
  /// into a widget by someone who never saw the day, so it is the FALLBACK, not
  /// the answer: whenever the metric came back carrying a reason of its own,
  /// that reason is what renders. And when there is neither — no note, no
  /// [why] — the card says it does not know. It used to say "No measurement
  /// covering this period", which is a cause, and it was printed on days with
  /// 89 % wear and a scored night.
  /// [gap] is a MEASURED reason from the wear record — see [wearGapWhy]. It
  /// ranks between the two existing sources, which is the only place it can
  /// honestly sit: the pipeline saw the day and keeps the first sentence, so a
  /// gap is ADDED to it, while a [why] written into a widget by someone who
  /// never saw the day is replaced by the thing that was measured. Null gap
  /// leaves every existing card byte-identical.
  static StatusCard? forMetric(
    String what,
    Metric? m, {
    String unit = 'nights',
    String why = '',
    String? gap,
    AppLocalizations? localizations,
    bool grouped = false,
    VoidCallback? onFix,
  }) {
    if (m != null && !m.isEmpty) return null;
    final need = needMessageFromNote(m?.note, unit: unit);
    // A need_baseline note is rendered as the FIX ("Need 3 more nights"), so
    // its why stays the generic one — every other note is the why itself.
    final told = need == null
        ? metricReason(localizations, m?.note, unit: unit, compact: gap != null)
        : null;
    String? measured = told;
    if (told != null && gap != null) {
      measured = '$told\n${presentationText(localizations, gap)}';
    }
    return StatusCard(
      what,
      measured ?? gap ??
              (why.isNotEmpty
                  ? why
                  : need != null
                      ? 'Not enough history yet to know what normal looks like for you.'
                      : 'Nothing recorded says why this is missing.'),
      fix: need ?? '',
      grouped: grouped,
      onFix: onFix,
    );
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final largeTitle = MediaQuery.textScalerOf(c).scale(F.body.fontSize!) >
        2 * F.body.fontSize!;
    return Surface(
      elevation: 0,
      color: p.card,
      pad: grouped
          ? const EdgeInsets.symmetric(vertical: S.x3)
          : EdgeInsets.symmetric(vertical: S.x4, horizontal: largeTitle ? S.x2 : S.x4),
      onTap: onFix,
      semanticLabel: [
        uiText(c, what),
        if (why.isNotEmpty) presentationText(AppLocalizations.of(c), why),
        if (fix.isNotEmpty) presentationText(AppLocalizations.of(c), fix),
      ].join('\n'),
      child: ExcludeSemantics(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (!largeTitle || leading != null || icon != LucideIcons.circleHelp) ...[
                leading ?? healthIcon(icon, size: 16, color: p.ink2),
                const SizedBox(width: S.x2),
              ],
              Expanded(
                child: Text(
                  uiText(c, what),
                  style: F.subhead.copyWith(color: p.ink),
                ),
              ),
            ],
          ),
          // A card may be a title and an action with no body. That is the
          // minimal-text ideal, not a broken card — what it must never be is a
          // title alone, which is why `fix` and `why` cannot both be empty at
          // the call sites that matter.
          if (why.isNotEmpty) ...[
            const SizedBox(height: S.x2),
            Text(
              presentationText(AppLocalizations.of(c), why),
              style: F.cap.copyWith(color: p.ink3, height: 1.5),
            ),
          ],
          if (fix.isNotEmpty) ...[
            const SizedBox(height: S.x3),
            _Cta(
              presentationText(AppLocalizations.of(c), fix),
              p.on(C.blue),
              arrow: onFix != null,
            ),
          ],
        ],
      )),
    );
  }
}

// ══════════════════ G · DEEP DIVE ══════════════════
/// A gateway into serious data.
class DeepDiveCard extends StatelessWidget {
  final String label, value, unit, cta;
  final Widget? preview;
  final Color color;
  final VoidCallback? onTap;

  const DeepDiveCard(
    this.label,
    this.value,
    this.unit,
    this.cta,
    this.color, {
    super.key,
    this.preview,
    this.onTap,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Surface(
      onTap: onTap,
      semanticLabel: '$label, $value${unit.isEmpty ? '' : ' ${uiText(c, unit)}'}. $cta',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label, style: F.subhead.copyWith(color: p.ink)),
              ),
              if (onTap != null) ...[
                const SizedBox(width: S.x1),
                HealthIcon(
                  CupertinoIcons.chevron_forward,
                  size: 13,
                  color: p.chevron,
                ),
              ],
            ],
          ),
          const SizedBox(height: S.x2),
          Wrap(
            spacing: S.x1,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Text(value, style: F.n24.copyWith(color: p.ink)),
              if (unit.isNotEmpty)
                Text(uiText(c, unit), style: F.body.copyWith(color: p.ink2)),
            ],
          ),
          if (preview != null) ...[const SizedBox(height: S.x3), preview!],
          const SizedBox(height: S.x3),
          _Cta(cta, p.on(C.blue)),
        ],
      ),
    );
  }
}

// ══════════════════ ROWS — for lists, not cards ══════════════════

/// Which way is good news for THIS metric.
///
/// Resting heart rate falling is good, HRV rising is good, and skin
/// temperature moving is neither — it is a deviation signal, and calling a
/// rise "worse" would be a claim this project does not make. Metrics with no
/// settled direction get [neither] and an arrow with no hue: the direction is
/// still stated, the judgement is not invented.
enum Rising { good, bad, neither }

/// Which way a series is going, or null when there is no basis for saying.
enum Trend { rising, falling, steady }

/// The direction of the newest few days against the ones before them.
///
/// THE RULE, so it is one rule and not a feeling: the mean of the newest 3
/// recorded values against the mean of up to 14 before them, and the move
/// only counts as a direction if it clears HALF A STANDARD DEVIATION of that
/// baseline (Cohen's small effect, 1988). Inside that, a day-to-day wobble
/// and a trend look identical, and an arrow would be pointing at a coin flip
/// — so it reads [Trend.steady].
///
/// Null is a different answer from steady: fewer than 3 + 4 recorded values
/// is not a weak comparison, it is no comparison, and the row draws nothing
/// rather than a flat arrow that would read as a measured "no change".
///
/// A baseline with zero spread (a quantized series that really did sit still)
/// does NOT abstain — any move off it is a real move. Abstaining on a zero
/// spread is the readiness bug this codebase has already paid for once.
Trend? trendOf(List<double?> series) {
  final v = [
    for (final x in series)
      if (x != null && x.isFinite) x,
  ];
  const recentN = 3, baseMax = 14, baseMin = 4;
  if (v.length < recentN + baseMin) return null;
  double mean(Iterable<double> l) =>
      l.fold<double>(0, (a, b) => a + b) / l.length;
  final recent = v.sublist(v.length - recentN);
  final base = v.sublist(
      math.max(0, v.length - recentN - baseMax), v.length - recentN);
  final mb = mean(base);
  final delta = mean(recent) - mb;
  final sd = math.sqrt(
      base.map((x) => (x - mb) * (x - mb)).fold<double>(0, (a, b) => a + b) /
          (base.length - 1));
  if (delta.abs() <= 0.5 * sd) return Trend.steady;
  return delta > 0 ? Trend.rising : Trend.falling;
}

/// Whether this move is good news — hue only, never direction.
///
/// Steady is not good or bad news, and a metric with no settled direction has
/// no news at all: both draw in ink.
bool? _trendFavorable(Trend? trend, Rising rising) {
  if (trend == null || trend == Trend.steady || rising == Rising.neither) return null;
  return (trend == Trend.rising) == (rising == Rising.good);
}

/// What the arrow says, in words, for the screen reader — including the case
/// where there is no arrow, so an empty slot is not a silent hole.
String _trendWord(Trend? t) => switch (t) {
      Trend.rising => 'trending up',
      Trend.falling => 'trending down',
      Trend.steady => 'steady',
      null => 'no trend yet, not enough days recorded',
    };

/// Emphasise digits in a localized duration without changing the order,
/// spacing, units or accessible text supplied by the existing formatter.
Widget durationReading(BuildContext c, String label, {Key? key}) {
  final p = P.of(c);
  if (bigText(c) || !RegExp('[0-9]').hasMatch(label)) {
    final text = RegExp(r'[0-9]+').allMatches(label).length > 1
        ? keepUnitsTogether(label) : label;
    return Text(text, key: key, semanticsLabel: label, style: F.n24.copyWith(color: p.ink));
  }
  return Text.rich(
    TextSpan(children: [
      for (final part in RegExp(r'([0-9]+)|[^0-9]+').allMatches(label))
        TextSpan(text: part[0], style: part[1] == null
            ? F.head.copyWith(color: p.ink3)
            : F.n34.copyWith(color: p.ink)),
    ]),
    key: key,
    semanticsLabel: label,
  );
}

/// A metric in a list: name → value → trend.
class MetricRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String name, sub, value, unit;

  /// DENSE — one slot per calendar day, `null` for a day with no record. A
  /// compacted list draws a gap as continuity.
  ///
  /// All rows use [trendOf] for direction. Only the full-width summary
  /// has room to additionally show the last seven daily slots.
  final List<double?> series;

  /// Which way is good news here. Defaults to [Rising.neither] — a caller that
  /// has not said gets a direction and no judgement, never a guess.
  final Rising rising;

  final bool summary;
  final String? status;
  final VoidCallback? onTap;

  const MetricRow(
    this.icon,
    this.color,
    this.name,
    this.value, {
    super.key,
    this.summary = false,
    this.sub = '',
    this.unit = '',
    this.series = const [],
    this.rising = Rising.neither,
    this.status,
    this.onTap,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final displayUnit = uiText(c, unit);
    final trend = trendOf(series);
    final favorable = _trendFavorable(trend, rising);
    final l = AppLocalizations.of(c);
    final judgement = status != null || favorable == null ? null : favorable
        ? l?.metricTrendFavorable ?? 'Favorable trend'
        : l?.metricTrendUnfavorable ?? 'Unfavorable trend';
    final nameText = Text(name, style: F.body.copyWith(color: p.ink));
    final showShortHistory = series.isNotEmpty &&
        trend == null && status == null && value.isNotEmpty && value != '—';
    final big = bigText(c);
    final notes = <Widget>[
      if (sub.isNotEmpty && (!summary || big)) Text(sub, style: F.cap.copyWith(color: p.ink2)),
      if (status != null)
        Text(status!, style: F.cap.copyWith(color: p.on(C.green))),
      if (judgement != null)
        Text(judgement, style: F.cap.copyWith(color: p.ink2)),
      if (showShortHistory)
        ExcludeSemantics(child: Text(uiText(c, _trendWord(null)),
            style: F.cap.copyWith(color: p.ink2))),
    ];
    final valueText = Text(
      value,
      style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600),
      // At large text the value has a line of its own (see below), and a
      // value that is a WORD ('What applies to you' → a phrase) can still be
      // wider than that line. It wraps there rather than overflowing the row.
      maxLines: big ? null : 1,
      overflow: big ? null : TextOverflow.ellipsis,
    );
    final unitText = Text(displayUnit, style: F.cap.copyWith(color: p.ink2));
    // At accessibility sizes a translated unit can be wider than the
    // entire trailing column. Let the unit start its own line in that case.
    final amount = big
        ? Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: S.x1,
            children: [valueText, if (unit.isNotEmpty) unitText],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              valueText,
              if (unit.isNotEmpty) ...[const SizedBox(width: 2), unitText],
            ],
          );
    final trailing = status != null || trend == null
        ? const SizedBox.shrink()
        : HealthIcon(
            switch (trend) {
              Trend.rising => LucideIcons.arrowUpRight,
              Trend.falling => LucideIcons.arrowDownRight,
              Trend.steady => LucideIcons.arrowRight,
            },
            size: big ? MediaQuery.textScalerOf(c).scale(18) : 18,
            // THE GLYPH CARRIES THE DIRECTION and the hue only carries the
            // judgement, because roughly one man in twelve cannot read the
            // hue at all. Green/orange is the pair TrendCard already spends on
            // this judgement — red in this system is the heart's category
            // colour, not a verdict.
            color: favorable == null ? p.ink3 : p.on(favorable ? C.green : C.orange),
          );
    return Pressable(
      onTap: onTap,
      // WHAT THE ROW SHOWS IS WHAT IT SAYS. `status` REPLACES the arrow in the
      // trailing slot, so announcing the trend under it described a glyph that
      // is not on screen — a row reading 'ON TRACK' told a screen reader
      // 'trending up'.
      semanticLabel: value == '—' && sub.isNotEmpty ? null :
          '$name, $value $displayUnit ${status ?? uiText(c, _trendWord(trend))}${judgement == null ? '' : ', $judgement'}${sub.isEmpty ? '' : ', $sub'}'
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim(),
      child: summary ? Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            if (!big) ...[
              RowGlyph(healthIcon(icon, size: 18, color: p.ink)),
              const SizedBox(width: S.x2),
            ],
            Expanded(child: Text(name, style: F.head.copyWith(color: p.ink))),
            if (!big && sub.isNotEmpty) ...[
              const SizedBox(width: S.x2),
              Flexible(fit: FlexFit.tight, child: Text(sub, textAlign: TextAlign.end,
                style: F.cap.copyWith(color: p.ink3))),
            ],
            if (onTap != null) ...[
              const SizedBox(width: S.x1),
              HealthIcon(LucideIcons.chevronRight, size: 14, color: p.chevron),
            ],
          ]),
          const SizedBox(height: S.x2),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: S.x1,
              children: [
                if (unit.isEmpty)
                  durationReading(c, value)
                else
                  Text(value, style: (big ? F.n24 : F.n34).copyWith(color: p.ink)),
                if (unit.isNotEmpty)
                  Text(displayUnit, style: F.head.copyWith(color: p.ink3)),
                if (status == null && trend != null) trailing,
              ],
            )),
            if (!big && series.isNotEmpty)
              appleHealthBars(c, series.skip(math.max(0, series.length - 7)).toList(), C.blue),
          ]),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: S.x1),
            ...notes,
          ],
        ],
      ) : Padding(
        padding: const EdgeInsets.symmetric(vertical: S.x2),
        child: big
            // A dense row cannot stay one line at accessibility sizes without
            // truncating the measurement, and a truncated measurement is worse
            // than a taller row.
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  healthIcon(icon, size: 18, color: p.ink),
                  const SizedBox(width: S.x3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: S.x2,
                          children: [
                            nameText,
                            if (value.isNotEmpty || unit.isNotEmpty)
                              Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: S.x1,
                                children: [amount, if (status == null && trend != null) trailing],
                              ),
                          ],
                        ),
                        ...notes,
                      ],
                    ),
                  ),
                ],
              )
            // THE ROW RULE, and it holds for every label→value row in the app:
            // the name is the only flexible part, so the measurement keeps its
            // natural width and every row in a list ends on one right edge.
            // Two flex children split the width by ratio instead, which left
            // each value block starting and ending at its own x — a column of
            // readings that did not read as a column.
            : Row(
                children: [
                  healthIcon(icon, size: 18, color: p.ink),
                  const SizedBox(width: S.x3),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [nameText, ...notes],
                  )),
                  const SizedBox(width: S.x2),
                  amount,
                  if (status == null && trend != null) ...[
                    const SizedBox(width: S.x2),
                    SizedBox(width: 18, child: trailing),
                  ],
                  if (onTap != null) ...[
                    const SizedBox(width: 6),
                    HealthIcon(
                      CupertinoIcons.chevron_forward,
                      size: 13,
                      color: p.chevron,
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}

/// Related numbers that belong on one line, not in four cards.
class InlineMetrics extends StatelessWidget {
  final List<(String, String, Color)> items;
  final CrossAxisAlignment crossAxisAlignment;
  final TextStyle? labelStyle;
  const InlineMetrics(this.items, {
    super.key,
    this.crossAxisAlignment = CrossAxisAlignment.center,
    this.labelStyle,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final cells = [
      for (final (label, value, _) in items)
        Semantics(
          container: true, excludeSemantics: true, label: '$label, $value',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: labelStyle ?? F.cap.copyWith(color: p.ink2)),
              const SizedBox(height: S.x1),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(value, style: F.n17.copyWith(color: p.ink), maxLines: 1),
              ),
            ],
          ),
        ),
    ];
    if (items.length == 2 && bigText(c)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start,
          spacing: S.x3, children: cells);
    }
    return Row(crossAxisAlignment: crossAxisAlignment,
        children: [for (final cell in cells) Expanded(child: cell)]);
  }
}

// ══════════════════ BEHAVIOURAL RULES ══════════════════

/// Recommendation → reason → action. Never a recommendation on its own; an
/// instruction the user cannot audit is an instruction they stop trusting.
class Recommendation extends StatelessWidget {
  final String rec, reason, action;
  final String? history;
  final Color color;
  final VoidCallback? onTap;

  const Recommendation(
    this.rec,
    this.reason,
    this.action, {
    super.key,
    this.color = C.green,
    this.history,
    this.onTap,
  }) : assert(history == null || onTap == null);

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    // An Apple Health highlight card: headline, the reason in secondary text,
    // and the action as a tinted row under a hairline — never a loose link.
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(rec, style: F.head.copyWith(color: p.ink)),
        const SizedBox(height: S.x1),
        Text(reason, style: F.subhead.copyWith(color: p.ink2, height: 1.35)),
        if (history case final detail?) ...[
          const SizedBox(height: S.x2),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text(action, style: F.body.copyWith(color: p.on(C.blue))),
            childrenPadding: const EdgeInsets.only(bottom: S.x3),
            children: [
              Text(detail, style: F.body.copyWith(color: p.ink2, height: 1.4)),
            ],
          ),
        ] else if (onTap != null) ...[
          const SizedBox(height: S.x3),
          Divider(height: 1, color: p.line),
          const SizedBox(height: S.x3),
          Row(
            children: [
              Expanded(
                child: Text(action, style: F.body.copyWith(color: p.on(C.blue))),
              ),
              const SizedBox(width: S.x2),
              HealthIcon(CupertinoIcons.chevron_forward, size: 14, color: p.chevron),
            ],
          ),
        ],
      ],
    );
    return Surface(
      elevation: 0,
      onTap: onTap,
      semanticLabel: onTap == null ? null : '$rec. $reason. $action',
      child: content,
    );
  }
}

/// A dial and its comparison. When the reading no longer fits inside the
/// circle, give the text the width of the card beside a compact dial.
class RingReading extends StatelessWidget {
  final IconData? icon;
  final Widget? reading;
  const RingReading({
    this.icon, this.reading,
    super.key,
    required this.painter,
    required this.title,
    required this.value,
    required this.reference,
    this.unit,
    this.detail,
    this.valueColor,
    this.wideReading = false,
  });

  final CustomPainter painter;
  final bool wideReading;
  final String title, value, reference;
  final String? unit, detail;
  final Color? valueColor;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final style = F.n24.copyWith(color: valueColor ?? p.ink);
    final number = Text(value, style: style);
    final suffix = unit == null ? null : Text(unit!, style: F.cap.copyWith(color: p.ink2));
    return Semantics(
      container: true,
      label: [
        title,
        [value, ?unit].join(' '),
        reference,
        ?detail,
      ].join('. '),
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (c, box) {
          if (icon != null && painter is ActivityRing) {
            final large = bigText(c) || box.maxWidth < 280;
            final color = (painter as ActivityRing).color;
            final ring = SizedBox.square(
              dimension: large ? 76 : 114,
              child: CustomPaint(painter: painter, child: Center(
                child: HealthIcon(icon!, color: color, size: large ? 25 : 35))),
            );
            final heading = Text(title, style: F.head.copyWith(color: p.ink2));
            final body = [
              Wrap(spacing: S.x1, crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  reading ?? Text(value, style: (large ? F.n24 : F.n34).copyWith(color: valueColor ?? p.ink)),
                  ?suffix,
                ]),
              if (reference.isNotEmpty)
                Text(reference, style: F.subhead.copyWith(color: p.ink)),
              if (detail case final text?)
                Text(text, style: F.cap.copyWith(color: p.ink2)),
            ];
            if (large) {
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [ring, const SizedBox(width: S.x3), Expanded(child: heading)]),
                const SizedBox(height: S.x2), ...body,
              ]);
            }
            return Row(children: [
              ring, const SizedBox(width: S.x4),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [heading, const SizedBox(height: S.x1), ...body])),
            ]);
          }
          final measure = TextPainter(
            text: TextSpan(text: value, style: style),
            textDirection: Directionality.of(c),
            textScaler: MediaQuery.textScalerOf(c),
          )..layout();
          final valueFits = measure.size.longestSide < 80;
          measure.text = TextSpan(text: unit, style: F.cap);
          measure.layout();
          final inside = !bigText(c) && valueFits && measure.width < 80 && box.maxWidth >= 260;
          measure.dispose();
          final dial = SizedBox.square(
            dimension: inside ? 112 : 48,
            child: CustomPaint(
              painter: painter,
              child: inside ? Center(child: Column(
                mainAxisSize: MainAxisSize.min, children: [number, ?suffix],
              )) : null,
            ),
          );
          final heading = Text(title, style: F.head.copyWith(color: p.ink));
          final readings = [
            if (!inside)
              Wrap(spacing: S.x1, crossAxisAlignment: WrapCrossAlignment.center,
                children: [number, ?suffix]),
            const SizedBox(height: S.x1),
            Text(reference, style: F.body.copyWith(color: p.ink)),
            if (detail case final text?)
              Text(text, style: F.cap.copyWith(color: p.ink2)),
          ];
          if (wideReading && !inside) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [dial, const SizedBox(width: S.x3), Expanded(child: heading)]),
              ...readings,
            ]);
          }
          return Row(children: [
            dial, const SizedBox(width: S.x3),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [heading, ...readings])),
          ]);
        },
      ),
    );
  }
}

/// Current → target → the rate that connects them.
class GoalTrajectory extends StatelessWidget {
  final String label, current, target, rate;
  /// Null when the goal has no recorded starting point for a progress bar.
  final double? frac;
  final Color color;

  /// Direction of change over time. A comparison against a target has no slope.
  final bool? rateDown;

  const GoalTrajectory(
    this.label,
    this.current,
    this.target,
    this.rate,
    this.frac,
    this.color, {
    super.key,
    this.rateDown = true,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final ink = p.on(color);
    return Surface(
      semanticLabel:
          AppLocalizations.of(
            c,
          )?.supplementGoalSemantic(label, current, target, rate) ??
          '$label, $current toward $target. $rate',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: F.cap.copyWith(color: p.ink2)),
          const SizedBox(height: S.x3),
          // Wrap, not Row: at large text scales the goal label drops to its own
          // line rather than pushing the number off the card. A truncated
          // measurement is worse than a taller card.
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: S.x3,
            runSpacing: S.x1,
            children: [
              Text(current, style: F.n34.copyWith(color: p.ink)),
              Text(
                AppLocalizations.of(c)?.supplementGoalValue(target) ??
                    'Goal $target',
                style: F.cap.copyWith(color: p.ink3),
              ),
            ],
          ),
          const SizedBox(height: S.x3),
          if (frac case final progress?) ...[
            _Bar(frac: progress, color: color),
            const SizedBox(height: S.x2),
          ],
          Row(
            children: [
              if (rateDown case final down?) ...[
                HealthIcon(down ? LucideIcons.trendingDown : LucideIcons.trendingUp,
                    size: 14, color: ink),
                const SizedBox(width: S.x1),
              ],
              Flexible(
                child: Text(rate, style: F.cap.copyWith(color: ink)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A health observation that may deserve a clinician. Not gamification, not a
/// diagnosis — a statement of what was measured and what it might be worth.
class Observation extends StatelessWidget {
  final String headline, detail, advice;
  final VoidCallback? onTap;

  const Observation(
    this.headline,
    this.detail, {
    super.key,
    this.advice = '',
    this.onTap,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final ink = p.on(C.orange);
    return Pressable(
      onTap: onTap,
      semanticLabel:
          (AppLocalizations.of(
                    c,
                  )?.supplementObservationSemantic(headline, detail, advice) ??
                  'Health observation. $headline. $detail. $advice')
              .trim(),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(S.x4),
        decoration: BoxDecoration(
          color: p.card,
          borderRadius: R.rLg,
          border: Border.all(color: p.line, width: 0.5),
          boxShadow: p.el(1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: p.wash(C.orange),
                    shape: BoxShape.circle,
                  ),
                  child: HealthIcon(LucideIcons.stethoscope, size: 13, color: ink),
                ),
                const SizedBox(width: S.x2),
                Flexible(
                  child: Text(
                    uiText(c, 'HEALTH OBSERVATION'),
                    style: F.over.copyWith(color: ink),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: S.x3),
            Text(
              headline,
              style: F.body.copyWith(
                color: p.ink,
                fontWeight: FontWeight.w600,
                height: 1.45,
              ),
            ),
            const SizedBox(height: S.x2),
            Text(detail, style: F.cap.copyWith(color: p.ink2, height: 1.5)),
            if (advice.isNotEmpty) ...[
              const SizedBox(height: S.x2),
              Text(advice, style: F.cap.copyWith(color: p.ink3, height: 1.5)),
            ],
            if (onTap != null) ...[
              const SizedBox(height: S.x3),
              _Cta(uiText(c, 'View data'), ink),
            ],
          ],
        ),
      ),
    );
  }
}

enum ConsistencyUnit { days, nights, doses, dataTypes }

/// Consistency, never a streak. "18 of 24 days" cannot reset to zero, so a
/// missed day costs a day rather than costing everything.
class Consistency extends StatelessWidget {
  final int have, of;
  final String label;
  final Color color;

  /// What the segments COUNT. Days for a habit, doses for a medication — the
  /// adherence card fed this a dose count while the widget printed "of N days"
  /// and drew one segment per day, so 10 of 14 doses read as 10 of 14 days.
  final ConsistencyUnit unit;

  const Consistency(this.have, this.of, this.label, this.color,
      {super.key, this.unit = ConsistencyUnit.days});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final n = of <= 0 ? 0 : of;
    final l = AppLocalizations.of(c) ?? lookupAppLocalizations(const Locale('en'));
    final count = switch (unit) {
      ConsistencyUnit.days => l.consistencyDays(have, n),
      ConsistencyUnit.nights => l.consistencyNights(have, n),
      ConsistencyUnit.doses => l.consistencyDoses(have, n),
      ConsistencyUnit.dataTypes => l.consistencyDataTypes(have, n),
    };
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: '$count. $label',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(count, style: F.n24.copyWith(color: p.ink)),
          const SizedBox(height: S.x2),
          Row(
            children: [
              for (var i = 0; i < n; i++)
                Expanded(
                  child: Container(
                    margin: EdgeInsets.only(right: i == n - 1 ? 0 : 2),
                    height: 6,
                    decoration: BoxDecoration(
                      color: i < have ? p.on(color) : p.track,
                      borderRadius: const BorderRadius.all(Radius.circular(2)),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: S.x2),
          Text(label, style: F.cap.copyWith(color: p.ink3)),
        ],
      ),
    );
  }
}

// ══════════════════ FORM INPUT ══════════════════

/// What a typed number actually was. THREE answers, not two.
///
/// Every form in the app folded "nothing typed" and "cannot read that" into
/// the same null and then saved: a weight typed as "78 kg" cleared the stored
/// weight, an energy typed as "1,200" turned a costed meal into an uncosted
/// occasion, and a lab value with its unit on it dropped the whole result —
/// each of them under a screen that closed as if it had saved.
///
/// Nothing here guesses. A decimal comma is read only where it cannot be a
/// thousands separator ("4,5"); "1,200" is 1.2 to half of Europe and 1200 to
/// the other half, so it is [bad] and the user is asked, never averaged into a
/// number they did not type. See [parseTypedNumber].
class Typed {
  const Typed._(this.value, this.bad);

  /// The parsed number, or null when the field was left blank.
  final double? value;

  /// Something was typed and it is not a number. Never save one of these.
  final bool bad;

  bool get blank => value == null && !bad;

  static Typed of(String text) {
    final s = text.trim();
    if (s.isEmpty) return const Typed._(null, false);
    final v = parseTypedNumber(s);
    return v == null ? const Typed._(null, true) : Typed._(v, false);
  }
}

/// Say what could not be read, naming the fields. One line, no ceremony —
/// the point is that the form stops instead of saving a hole.
void sayUnreadable(BuildContext c, List<String> fields) {
  if (fields.isEmpty) return;
  ScaffoldMessenger.of(c).showSnackBar(
    SnackBar(
      content: Text(
        fields.length == 1
            ? AppLocalizations.of(
                    c,
                  )?.supplementUnreadableField(fields.first) ??
                  '${fields.first} is not a number. Nothing was saved.'
            : AppLocalizations.of(
                    c,
                  )?.supplementUnreadableFields(fields.join(', ')) ??
                  '${fields.join(', ')} are not numbers. Nothing was saved.',
      ),
    ),
  );
}

/// Say which fields hold a number that cannot be a real body — a birth year
/// in the age box, feet.inches in an inches box. Same contract as
/// [sayUnreadable]: the form stops and nothing is saved.
void sayImplausible(BuildContext c, List<String> fields) {
  if (fields.isEmpty) return;
  final joined = fields.join(', ');
  ScaffoldMessenger.of(c).showSnackBar(
    SnackBar(
      content: Text(
        AppLocalizations.of(c)?.profileImplausibleFields(joined) ??
            'Check $joined: out of range, so nothing was saved.',
      ),
    ),
  );
}

/// The one destructive confirm. Names what goes and what stays, and there is
/// no undo behind any caller of it.
///
/// On-system rather than an `AlertDialog`: this package bans `fontSize:` and
/// `Colors.white` in its own tests and a Material dialog smuggles both in.
Future<bool> confirmRemove(
  BuildContext c, {
  required String title,
  required String body,
  String remove = 'Remove',
  String keep = 'Keep it',
}) async {
  final ok = await showHealthSheet<bool>(
    context: c,
    sheetAnimationStyle: sheetMotion(c),
    backgroundColor: P.of(c).card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(R.xxl)),
    ),
    builder: (s) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(S.x5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: F.head.copyWith(color: P.of(s).ink)),
            const SizedBox(height: S.x2),
            Text(body, style: F.cap.copyWith(color: P.of(s).ink2, height: 1.5)),
            const SizedBox(height: S.x5),
            BigButton(
              uiText(s, remove),
              icon: LucideIcons.trash2,
              color: C.red,
              onTap: () => Navigator.of(s).pop(true),
            ),
            const SizedBox(height: S.x3),
            BigButton(
              uiText(s, keep),
              soft: true,
              onTap: () => Navigator.of(s).pop(false),
            ),
          ],
        ),
      ),
    ),
  );
  return ok == true;
}

// ══════════════════ CHROME ══════════════════

/// Contextual sub-navigation inside a domain. Never a bottom tab — the bottom
/// bar has five destinations and will not grow a sixth.
class SubTabs extends StatefulWidget {
  final List<String> items;
  final int index;
  final ValueChanged<int> onTap;
  final Color color;

  /// Indices that are shown but not tappable — a device that physically cannot
  /// supply this metric (final-plan §6.3). Drawn, because an option that
  /// silently is not there is the thing users hunt for; untappable, because
  /// there is nothing behind it.
  final Set<int> disabled;

  /// Keep every destination and its guided-navigation target on screen.
  final bool wrap;

  const SubTabs(
    this.items,
    this.index,
    this.onTap, {
    super.key,
    this.color = C.green,
    this.disabled = const {},
    this.wrap = false,
  });

  @override
  State<SubTabs> createState() => _SubTabsState();
}

class _SubTabsState extends State<SubTabs> {
  final _keys = <int, GlobalKey>{};
  final _scroll = ScrollController();

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final selected = _keys[widget.index]?.currentContext?.findRenderObject();
      if (selected != null) {
        final viewport = RenderAbstractViewport.maybeOf(selected);
        if (viewport == null) return;
        final position = _scroll.position;
        final offset = viewport
            .getOffsetToReveal(selected, 0.4, axis: Axis.horizontal)
            .offset
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
        _scroll.jumpTo(offset);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  // Chip widths follow the text scale; re-reveal only when it changes.
  TextScaler? _scaler;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = MediaQuery.textScalerOf(context);
    if (_scaler != null && _scaler != s) _reveal();
    _scaler = s;
  }

  // Parents rebuild the items list on every setState, so compare contents:
  // an identity check would snap the row back under the user's finger.
  @override
  void didUpdateWidget(SubTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index ||
        !listEquals(oldWidget.items, widget.items)) {
      _reveal();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final items = widget.items;
    final index = widget.index;
    final disabled = widget.disabled;
    if (!widget.wrap && items.length == 3 && disabled.isEmpty &&
        (widget.color == C.domMove || widget.color == C.domFood)) {
      return StudioTabs(items,index,widget.onTap,accent:widget.color);
    }
    if (widget.wrap && disabled.isEmpty) return _wrapped(c);
    if (items.length >= 2 && items.length <= 5 && disabled.isEmpty) {
      if (bigText(c)) return _wrapped(c);
      return AppleSegmented(
        items: items,
        index: index,
        onTap: widget.onTap,
        proportional: items.length >= 4,
      );
    }
    return _scrolling(c);
  }

  Widget _wrapped(BuildContext c) {
    final p = P.of(c);
    final large = bigText(c);
    return Container(
      padding: EdgeInsets.symmetric(vertical: 3, horizontal: large ? 0 : 3),
      decoration: ShapeDecoration(
        color: p.segTrack,
        shape: const RoundedSuperellipseBorder(borderRadius: R.rMd),
      ),
      child: Wrap(
        alignment: large ? WrapAlignment.spaceAround : WrapAlignment.start,
        spacing: 3,
        runSpacing: 3,
        children: [
          for (var i = 0; i < widget.items.length; i++)
            Semantics(
              selected: i == widget.index,
              inMutuallyExclusiveGroup: true,
              child: Pressable(
                onTap: () => widget.onTap(i),
                child: Container(
                  constraints: const BoxConstraints(minHeight: S.tap, minWidth: S.tap),
                  padding: EdgeInsets.symmetric(horizontal: large ? 3 : S.x3, vertical: 6),
                  decoration: ShapeDecoration(
                    color: i == widget.index ? p.segThumb : null,
                    shadows: i == widget.index ? p.el(1) : const [],
                    shape: const RoundedSuperellipseBorder(borderRadius: R.rSm),
                  ),
                  child: Text(
                    widget.items[i],
                    textAlign: TextAlign.center,
                    style: F.cap.copyWith(
                      color: p.ink,
                      letterSpacing: large ? -.35 : -.15,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _scrolling(BuildContext c) {
    final p = P.of(c);
    final items = widget.items;
    final index = widget.index;
    final disabled = widget.disabled;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(color: p.card2, borderRadius: R.rMd),
      height: math.max(S.tap + 4, MediaQuery.textScalerOf(c).scale(40)),
      // ScrollHint draws nothing at all while the row fits, and scales with
      // how much is left to scroll.
      child: ScrollHint(
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(right: S.x6),
          child: Row(
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const SizedBox(width: 2),
                Builder(
                  builder: (_) {
                    final off = disabled.contains(i);
                    final on = i == index && !off;
                    return Semantics(
                      selected: on,
                      inMutuallyExclusiveGroup: true,
                      child: Pressable(
                      key: _keys.putIfAbsent(i, () => GlobalKey()),
                      onTap: off ? null : () => widget.onTap(i),
                      semanticLabel: off
                          ? (AppLocalizations.of(
                                  c,
                                )?.supplementUnavailable(items[i]) ??
                                '${items[i]}, unavailable')
                          : null,
                      child: AnimatedContainer(
                        duration: motion(c, Motion.base),
                        constraints: const BoxConstraints(minWidth: S.tap),
                        padding: const EdgeInsets.symmetric(horizontal: S.x3),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: on ? (p.dark ? p.line : p.card) : null,
                          boxShadow: on ? p.el(1) : const [],
                          borderRadius: R.rSm,
                        ),
                        child: Text(
                          items[i],
                          style: F.cap.copyWith(
                            color: off ? p.ink3 : p.ink,
                            fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                      ),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Page frames lift this row above their scrolling content. In standalone
/// layouts the same child remains usable without a viewport.
Widget calendarHeader(Widget child, {bool scrollAway = false}) =>
    _CalendarHeader(child, scrollAway);

class _CalendarHeader extends StatelessWidget {
  const _CalendarHeader(this.child, this.scrollAway);
  final bool scrollAway;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

bool _hasCalendar(List<Widget> children) => children.any((w) => w is _CalendarHeader);

// One backdrop spans the title and calendar. Separate blur clips leave a
// visible seam, even when both use the same tint and radius.
Widget _calendarGlass(BuildContext context, double distance, Widget child) {
  final p = P.of(context);
  final progress = distance <= 0 ? 0.0 : p.highContrast || !Motion.enabled(context)
      ? 1.0 : Curves.easeOut.transform((distance / 48).clamp(0.0, 1.0));
  final tint = p.calendarGlass;
  final blur = 18 * progress;
  return BackdropFilter(
    enabled: progress > 0 && !p.highContrast,
    filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
    child: ColoredBox(
      color: tint.withValues(alpha: tint.a * progress),
      child: child,
    ),
  );
}

/// PinnedHeaderSliver measures the expanding calendar, including large type
/// and four-, five- or six-week months. Only cover the fade once cards pass
/// underneath. Keep the calendar mounted across the transition.
List<Widget> calendarPageSlivers(List<Widget> children, EdgeInsets inset, {Widget? heading}) {
  final header = children.whereType<_CalendarHeader>().firstOrNull;
  // Home gives the week its own scroll extent. Keep it mounted so a new
  // pull at offset zero still reaches the same calendar and selected week.
  final scrollAway = header?.scrollAway ?? false;
  // Horizontal safe area (landscape notch) on top of the page edge. A page
  // already inside a `SafeArea` has no inset left, so this adds nothing there.
  final calendar = header == null ? null : SafeArea(
    top: false,
    bottom: false,
    child: Padding(
      padding: EdgeInsets.only(left: inset.left, right: inset.right),
      child: header,
    ),
  );
  return [
    if (calendar != null && !scrollAway || heading != null)
      SliverLayoutBuilder(builder: (context, constraints) {
        return PinnedHeaderSliver(
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
            child: _calendarGlass(
              context,
              constraints.scrollOffset + constraints.overlap,
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?heading,
                  if (!scrollAway && calendar != null) calendar,
                ],
              ),
            ),
          ),
        );
      }),
    if (scrollAway) SliverToBoxAdapter(child: calendar),
    SliverSafeArea(
      top: false,
      bottom: false,
      sliver: SliverPadding(
        padding: inset,
        sliver: SliverList.list(children: header == null
            ? children : [for (final child in children) if (child != header) child]),
      ),
    ),
  ];
}

const calendarPhysics = ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

/// The profile action keeps its semantics and tap target as the title collapses.
class _RootTitle extends SliverPersistentHeaderDelegate {
  const _RootTitle(this.title, this.action, this.safeTop, this.actionWidth, {this.leading});
  final Widget? leading;
  final double actionWidth;
  final String title;
  final Widget action;
  final double safeTop;

  @override
  double get minExtent => safeTop + 48;
  @override
  double get maxExtent => safeTop + 60;

  Widget calendarTitle(BuildContext context, Key key) =>
      SizedBox(key: key, height: maxExtent, child: _row(context, 0));

  Widget _row(BuildContext context, double t) {
    final p = P.of(context);
    final compact = Motion.enabled(context) ? t : t < .5 ? 0.0 : 1.0;
    final edge = pageEdge(context);
    return Padding(
      padding: EdgeInsets.only(top: safeTop, left: edge.left, right: edge.right),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.25,
        child: Stack(fit: StackFit.expand, children: [
          if (leading != null)
            Align(alignment: AlignmentDirectional.centerStart, child: leading),
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: leading == null ? 52 * compact : 56,
              end: leading == null ? actionWidth : math.max(actionWidth, 56 * compact),
            ),
            child: Align(
              alignment: AlignmentDirectional(compact - 1, 0),
              child: Semantics(header: true, child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(title.toUpperCase(), semanticsLabel: title, maxLines: 1,
                  style: TextStyle.lerp(F.masthead, F.head, compact)!.copyWith(color: p.ink)),
              )),
            ),
          ),
          Align(alignment: AlignmentDirectional.centerEnd, child: action),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final p = P.of(context);
    final t = (shrinkOffset / (maxExtent - minExtent)).clamp(0.0, 1.0);
    final row = _row(context, t);
    if (!overlapsContent && t < 1) return row;
    if (p.highContrast) return ColoredBox(color: p.bg, child: row);
    return ClipRect(child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
      child: ColoredBox(color: p.glassBar, child: row),
    ));
  }

  @override
  bool shouldRebuild(_RootTitle old) =>
      title != old.title || leading != old.leading || action != old.action || actionWidth != old.actionWidth || safeTop != old.safeTop;
}

/// A root tab's navigation title follows the scroll position on iPhone.
Widget healthPage(BuildContext context, String title, {required Widget trailing, double actionWidth=52,
    Color accent = C.domHome, double origin = -.63,
    required List<Widget> children, Future<void> Function()? onRefresh}) {
  Widget frame(Widget child) => StudioFade(accent: accent, origin: origin, child: child);
  final bottomClearance = math.max(
    S.x16 + 32,
    MediaQuery.viewPaddingOf(context).bottom + 92,
  );
  // Apple HIG iOS 26 standard 16 pt horizontal screen margins.
  final inset = EdgeInsets.fromLTRB(S.edge, S.x2, S.edge, bottomClearance);
  final pinned = _hasCalendar(children);
  if (Theme.of(context).platform == TargetPlatform.iOS) {
    const physics = BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
    final top = MediaQuery.paddingOf(context).top;
    final heading = _RootTitle(title, trailing, top, actionWidth);
    const headingKey = ValueKey('root-page-heading');
    final slivers = [
      if (!pinned)
        SliverPersistentHeader(key: headingKey, pinned: true, delegate: heading),
      if (onRefresh != null) CupertinoSliverRefreshControl(onRefresh: onRefresh),
      ...calendarPageSlivers(children, inset,
          heading: pinned ? heading.calendarTitle(context, headingKey) : null),
    ];
    return frame(NamedPageScrollView(title: title, slivers: slivers, physics: pinned ? calendarPhysics : physics));
  }
  if (pinned) {
    final page = SafeArea(bottom: false, child: CustomScrollView(
      physics: calendarPhysics,
      slivers: calendarPageSlivers(children, inset,
        heading: Padding(padding: const EdgeInsets.symmetric(horizontal: S.edge),
          child: ScreenTitle(title, trailing: trailing))),
    ));
    return frame(onRefresh == null ? page : RefreshIndicator(onRefresh: onRefresh, child: page));
  }
  final list = SafeArea(
    bottom: false,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: inset,
      children: [ScreenTitle(title, trailing: trailing), ...children],
    ),
  );
  return frame(onRefresh == null ? list : RefreshIndicator.adaptive(onRefresh: onRefresh, child: list));
}

/// A custom page heading that also bounds an interactive guide's working area.
class PageHeading extends StatelessWidget {
  final Widget child;
  const PageHeading({super.key, required this.child});

  @override
  Widget build(BuildContext context) => child;
}

class ScreenTitle extends StatelessWidget {
  final String title;
  final Widget? trailing;
  const ScreenTitle(this.title, {super.key, this.trailing});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    if (bigText(c) && trailing != null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title.toUpperCase(), semanticsLabel: title, style: F.masthead.copyWith(color: p.ink)), trailing!,
      ]);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(S.x1, S.x2, S.x1, S.x3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title.toUpperCase(), semanticsLabel: title,
              style: F.masthead.copyWith(color: p.ink),
              maxLines: bigText(c) ? null : 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A small labelled chip. Status, tag, category.
class Pill extends StatelessWidget {
  final String text;
  final Color color;
  final IconData? icon;
  final bool wrap;
  const Pill(this.text, this.color, {super.key, this.icon, this.wrap = false});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final signal = color == C.red || color == C.orange || color == C.blue;
    final ink = signal ? p.on(color) : p.ink2;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: 5),
      decoration: BoxDecoration(color: signal ? p.wash(color) : p.card2, borderRadius: R.rPill),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            healthIcon(icon, size: 12, color: ink),
            const SizedBox(width: S.x1),
          ],
          Flexible(
            child: Text(
              text,
              style: F.cap.copyWith(color: ink, fontWeight: FontWeight.w600),
              maxLines: wrap ? null : 1,
              overflow: wrap ? TextOverflow.visible : TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// A small tappable chip: the one shape for "jump back" actions such as
/// "Back to today". The capsule is only as wide as its label, but the touch
/// target is at least [S.tap] in both directions (`Pressable`), and it sits on
/// the content edge — never indented like a bare `TextButton`.
class JumpChip extends StatelessWidget {
  final String text;
  final IconData icon;
  final VoidCallback onTap;
  final String? semanticLabel;
  const JumpChip(this.text, {super.key, required this.icon, required this.onTap,
      this.semanticLabel});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Pressable(
        semanticLabel: semanticLabel ?? text,
        onTap: onTap,
        child: ExcludeSemantics(
          child: Container(
            constraints: const BoxConstraints(minHeight: 32),
            padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: 6),
            decoration: BoxDecoration(
              color: p.card2,
              borderRadius: R.rPill,
              border: Border.all(color: p.cardEdge),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                HealthIcon(icon, size: 14, color: p.ink),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(text,
                      style: F.subhead.copyWith(color: p.ink, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The iOS 26 segmented control: a capsule track with a capsule thumb that
/// slides between segments. No separators, no border.
class AppleSegmented extends StatelessWidget {
  final List<String> items;
  final int index;
  final ValueChanged<int> onTap;
  final bool proportional;

  const AppleSegmented({
    super.key,
    required this.items,
    required this.index,
    required this.onTap,
    this.proportional = false,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final scaler = MediaQuery.textScalerOf(c);
    final style = F.cap.copyWith(
      color: p.ink,
      fontWeight: FontWeight.w600,
      letterSpacing: items.length >= 5 ? -0.3 : -0.1,
    );
    final flex = [
      for (final t in items) proportional ? (t.length.clamp(4, 20) + 4) : 1,
    ];
    final total = flex.fold<int>(0, (a, b) => a + b);
    // The drawn capsule is Apple's 32-36 pt; the hit band around it is the
    // full 44 pt floor, so every segment clears the tap minimum.
    final visual = scaler.scale(34).clamp(34.0, 48.0);
    final height = visual < S.tap ? S.tap : visual;
    final inset = (height - visual) / 2;
    return SizedBox(
      height: height,
      child: LayoutBuilder(builder: (context, box) {
        const pad = 2.0;
        final w = box.maxWidth - pad * 2;
        double left(int i) {
          var x = 0;
          for (var k = 0; k < i; k++) {
            x += flex[k];
          }
          return pad + w * x / total;
        }

        final sel = index.clamp(0, items.length - 1);
        if (SystemControls.enabled(context) && !bigText(context) &&
            w >= S.tap * items.length) {
          // Keep the wrapping layout for localized titles that would clip.
          var needed = 0.0;
          for (final item in items) {
            final text = TextPainter(
              text: TextSpan(text: item, style: style),
              textDirection: Directionality.of(context),
              textScaler: scaler,
            )..layout();
            needed += math.max(S.tap, text.width + S.x4);
            text.dispose();
          }
          if (needed <= w) {
            return SystemControl.segments(
              titles: items, index: sel,
              onActivate: (i) {
                if (i != null && i >= 0 && i < items.length && i != index) onTap(i);
              },
            );
          }
        }
        // Like UIKit's control, the thumb can be dragged: the segment under
        // the finger becomes the selection.
        int at(double x) {
          var edge = pad;
          for (var k = 0; k < items.length; k++) {
            edge += w * flex[k] / total;
            if (x < edge) return k;
          }
          return items.length - 1;
        }
        void dragTo(double x) {
          final i = at(x);
          if (i != index) {
            HapticFeedback.selectionClick();
            onTap(i);
          }
        }
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragUpdate: (e) => dragTo(e.localPosition.dx),
          onHorizontalDragEnd: (_) {},
          child: Stack(children: [
            Positioned(
              left: 0,
              right: 0,
              top: inset,
              bottom: inset,
              child: DecoratedBox(
                decoration: ShapeDecoration(color: p.segTrack, shape: const StadiumBorder()),
              ),
            ),
            AnimatedPositioned(
              duration: motion(c, Motion.slow),
              curve: Curves.easeOutCubic,
              left: left(sel),
              top: inset + pad,
              bottom: inset + pad,
              width: w * flex[sel] / total,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: p.segThumb,
                  shape: const StadiumBorder(),
                  shadows: p.dark
                      ? null
                      : [BoxShadow(color: p.segShadow, blurRadius: 8, offset: const Offset(0, 3))],
                ),
              ),
            ),
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: pad),
                child: Row(children: [
                  for (var i = 0; i < items.length; i++)
                    Expanded(
                      flex: flex[i],
                      child: Semantics(
                        label: items[i],
                        button: true,
                        selected: i == sel,
                        inMutuallyExclusiveGroup: true,
                        excludeSemantics: true,
                        onTap: () => onTap(i),
                        child: Pressable(
                          onTap: () {
                            if (i != sel) {
                              HapticFeedback.selectionClick();
                              onTap(i);
                            }
                          },
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(items[i], maxLines: 1, softWrap: false, style: style),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
          ]),
        );
      }),
    );
  }
}

/// Peer actions use the same layout on every tab. Keep the two buttons
/// full width when the labels need the horizontal space.
Widget shortcutPair(BuildContext c, Widget first, Widget second) {
  if (bigText(c) || MediaQuery.sizeOf(c).width < 355) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      first, const SizedBox(height: S.x2), second,
    ]);
  }
  return IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Expanded(child: first), const SizedBox(width: S.x3), Expanded(child: second),
  ]));
}

Widget summaryHeading(BuildContext c, Widget glyph, String title, {Widget? sub, Widget? trailing}) {
  final p = P.of(c);
  final large = bigText(c);
  return Row(children: [
    if (!large) ...[
      Container(
        height: 48, width: 48, alignment: Alignment.center,
        decoration: BoxDecoration(shape: BoxShape.circle, color: p.card2),
        child: glyph,
      ),
      const SizedBox(width: S.x3),
    ],
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: (large ? F.head : F.t2).copyWith(color: p.ink)),
      ?sub,
    ])),
    ?trailing,
  ]);
}

Widget actionShortcut(
  BuildContext context,
  IconData icon,
  String label,
  VoidCallback? onTap, {
  String? semanticLabel,
  String sub = '',
}) {
  final p = P.of(context);
  final glyph = healthIcon(icon, size: 23, color: p.ink);
  final title = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(label, style: F.head.copyWith(color: p.ink)),
    if (sub.isNotEmpty) Text(sub, style: F.cap.copyWith(color: p.ink2)),
  ]);
  final wide = bigText(context) || MediaQuery.sizeOf(context).width < 355;
  return Pressable(
    semanticLabel: semanticLabel ?? (sub.isEmpty ? label : '$label, $sub'),
    onTap: onTap,
    child: ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.all(S.x4),
        width: double.infinity,
        decoration: ShapeDecoration(
          color: p.card,
          shape: const RoundedSuperellipseBorder(borderRadius: R.rLg),
        ),
        child: wide
            ? Row(
                children: [
                  glyph,
                  const SizedBox(width: S.x3),
                  Expanded(child: title),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    glyph,
                    Icon(CupertinoIcons.chevron_forward, size: 14, color: p.chevron),
                  ]),
                  const SizedBox(height: S.x3),
                  title,
                ],
              ),
      ),
    ),
  );
}

/// Shared by settings, navigation and dashboard rows. Render the symbol
/// separately so a brand glyph or SF Symbol can use the same backing.
class RowGlyph extends StatelessWidget {
  const RowGlyph(this.child, {super.key, this.danger = false});
  final Widget child;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    return Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: danger ? p.wash(C.red) : p.card2,
      ),
      child: child,
    );
  }
}

/// One grouped-list row with an optional symbol and disclosure chevron.
class LinkRow extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color color;
  final String value;
  final VoidCallback? onTap;
  final String? semanticLabel;

  const LinkRow(this.label, {super.key, this.icon, this.color = C.blue,
      this.value = '', this.onTap, this.semanticLabel});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Semantics(
      button: true,
      enabled: onTap != null,
      excludeSemantics: true,
      label: semanticLabel ?? label,
      onTap: onTap,
      child: Surface(
        pad: const EdgeInsets.symmetric(horizontal: S.x4, vertical: S.x3),
        onTap: onTap,
        // The press target carries the same name the row announces, so a
        // finder or a guide can address it by what it says.
        semanticLabel: semanticLabel ?? label,
        child: Row(children: [
          if (icon != null) ...[
            RowGlyph(healthIcon(icon, size: 18, color: p.ink)),
            const SizedBox(width: S.x3),
          ],
          Expanded(
            child: Text(label,
                style: F.body.copyWith(color: onTap == null ? p.ink3 : p.ink)),
          ),
          if (value.isNotEmpty) ...[
            const SizedBox(width: S.x2),
            Text(value, style: F.body.copyWith(color: p.ink2)),
          ],
          const SizedBox(width: S.x2),
          Icon(CupertinoIcons.chevron_forward, size: 15, color: p.chevron),
        ]),
      ),
    );
  }
}

/// The primary commitment button. [soft] is the secondary form.
class BigButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color color;
  final bool soft;
  final bool? _monochrome;
  bool get monochrome => _monochrome ?? color != C.red;

  /// Shows a small spinner in place of [icon] (work in progress).
  final bool busy;
  final VoidCallback? onTap;

  const BigButton(
    this.label, {
    super.key,
    this.icon,
    this.color = C.green,
    this.soft = false,
    bool? monochrome,
    this.busy = false,
    this.onTap,
  }) : _monochrome = monochrome;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    // A destructive action retains its red warning on every platform.
    final tint = color == C.red ? C.red : C.blue;
    final fill = monochrome ? p.ink : p.fill(tint);
    final ink = onTap == null && !busy ? p.ink3
        : monochrome ? (soft ? p.ink : p.onInk)
        : soft ? p.on(tint) : p.inkOnFill;
    final background = soft ? (monochrome ? p.segTrack : p.wash(tint)) : fill;
    final symbol = healthSymbolName(icon);
    if (SystemControls.enabled(c) && !bigText(c) && (icon == null || symbol != null)) {
      return LayoutBuilder(builder: (context, box) {
        final text = TextPainter(
          text: TextSpan(text: label, style: F.head),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final fits = box.hasBoundedWidth && text.width + (icon != null || busy ? 92 : 56) <= box.maxWidth;
        text.dispose();
        // Keep wrapping and accessibility sizes on the intrinsic layout.
        if (!fits) return _content(p, background, ink);
        return Semantics(
          button: true, enabled: onTap != null,
          child: Pressable(
            onTap: onTap, semanticLabel: label,
            child: ExcludeSemantics(child: IgnorePointer(child: SizedBox(
              width: double.infinity, height: 52,
              child: SystemControl.action(
                label: label, symbol: symbol,
                // UIKit applies its own tint to coloured secondary actions.
                // Neutral training actions use the exact Flutter fill, alpha included.
                tint: monochrome ? background : fill, monochrome: monochrome,
                soft: soft, busy: busy, onTap: onTap,
              ),
            ))),
          ),
        );
      });
    }
    return _content(p, background, ink);
  }

  Widget _content(P p, Color background, Color ink) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: Pressable(
      onTap: onTap,
      child: Container(
        // A minimum, never a fixed height — at accessibility text sizes the
        // label is taller than 52 and a fixed box would clip it.
        constraints: const BoxConstraints(minHeight: 52),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: S.x4, vertical: S.x3),
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: onTap == null && !busy ? p.card2 : background,
          shape: StadiumBorder(
            side: soft && onTap != null
                ? BorderSide(color: p.cardEdge, width: 0.5)
                : BorderSide.none,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator.adaptive(strokeWidth: 2, valueColor: AlwaysStoppedAnimation(ink))),
              const SizedBox(width: S.x2),
            ] else if (icon != null) ...[
              healthIcon(icon, size: 18, color: ink),
              const SizedBox(width: S.x2),
            ],
            Flexible(
              child: Text(
                label,
                style: F.head.copyWith(color: ink),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    ));
  }
}

// ══════════════════ CHART FRAME ══════════════════
/// Names the recorded stages beside their lanes and shows totals when space allows.
Widget hypnogramFrame(BuildContext c, List<SleepStage?> stages, double lane,
    Map<SleepStage, String> totals, Widget plot, {
    required String title, required String unit, required List<String> times,
    String? footnote, String? selectedReading, bool fullStageNames = false,
}) {
  final p = P.of(c);
  final l = AppLocalizations.of(c);
  final ink = Hypnogram.cols(p);
  final scaler = MediaQuery.textScalerOf(c);
  final dir = Directionality.of(c);
  final nameStyle = F.over.copyWith(fontWeight: FontWeight.w600);
  double widest(Iterable<String> ts, TextStyle st) {
    var w = 0.0;
    for (final t in ts) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: st),
          textScaler: scaler,
          textDirection: dir,
          maxLines: 1)
        ..layout();
      w = math.max(w, tp.width);
      tp.dispose();
    }
    return w.ceilToDouble();
  }

  // A lane the night never used, and has no figure for, stays unnamed: a
  // band that folds REM into light should not print REM at all.
  bool named(SleepStage s) => totals[s] != null || stages.contains(s);
  String shortName(SleepStage s) => named(s) ? s.label(l) : '';

  Widget column(String Function(SleepStage) text, double width,
          {bool right = false, bool coloured = false}) =>
      SizedBox(
        width: width,
        child: Column(children: [
          for (final s in SleepStage.values)
            SizedBox(
              height: lane,
              child: Align(
                alignment:
                    right ? Alignment.centerRight : Alignment.centerLeft,
                child: Text(
                  text(s),
                  textAlign: right ? TextAlign.right : TextAlign.left,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: coloured
                      ? nameStyle.copyWith(color: ink[s])
                      : F.over.copyWith(color: p.ink2),
                ),
              ),
            ),
        ]),
      );

  return LayoutBuilder(builder: (c, box) {
    final w = box.maxWidth;
    final shortWidth = math.min(widest(SleepStage.values.map(shortName), nameStyle), w * .3);
    final totW = widest(totals.values, F.over);
    final spaceWithTotals = w - totW - 2 * S.x2 - w * .55;
    final withTotals = !bigText(c) && totals.isNotEmpty && shortWidth <= spaceWithTotals;
    String fullName(SleepStage s) => named(s) ? s.fullLabel(l) : '';
    final fullWidth = fullStageNames ? widest(SleepStage.values.map(fullName), nameStyle) : 0.0;
    // A wide name column can leave too little room for three whole clocks.
    // In that case centre the endpoint labels on the ends of the plot, giving
    // them half a clock of space on either side while keeping its midpoint.
    final clockWidth = widest(times, F.over);
    final plotAfterNames = w - fullWidth - S.x2;
    final centreEnds = fullStageNames && !withTotals && times.length == 3 &&
        plotAfterNames < 3 * clockWidth;
    final endGutter = centreEnds ? clockWidth / 2 : 0.0;
    final useFullNames = fullStageNames &&
        fullWidth <= (withTotals ? spaceWithTotals : w * .33) &&
        (!centreEnds || plotAfterNames + endGutter >= 3 * clockWidth);
    final name = useFullNames ? fullName : shortName;
    final nameW = useFullNames ? fullWidth : shortWidth;
    final side = useFullNames ? endGutter : 0.0;
    return ChartFrame(
      title: title,
      unit: unit,
      height: lane * 4,
      xLabels: times,
      xLabelInsets: EdgeInsets.only(
        left: math.max(0, nameW + S.x2 - side),
        right: withTotals ? totW + S.x2 : 0,
      ),
      wrapXLabels: true,
      selectedReading: selectedReading,
      footnote: footnote,
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Spoken by the totals column, or by the scrubber's own readout.
        ExcludeSemantics(child: column(name, nameW, coloured: true)),
        const SizedBox(width: S.x2),
        Expanded(child: plot),
        if (side > 0) SizedBox(width: side),
        if (withTotals) ...[
          const SizedBox(width: S.x2),
          Semantics(
            label: [
              for (final s in SleepStage.values)
                if (totals[s] case final t?) '${s.label(l)} $t',
            ].join(', '),
            child: ExcludeSemantics(
                child: column((s) => totals[s] ?? '', totW, right: true)),
          ),
        ],
      ]),
    );
  });
}

/// Everything a chart needs in order to be read: what it is, what it is
/// measured in, what the heights mean, what the colours mean, and what the
/// horizontal axis covers.
///
/// A painter draws a shape. The shape is only information once something says
/// `bpm` next to it and puts a `56` beside a gridline, and until this existed
/// lib/ui2 drew forty charts and printed neither. The rules it enforces:
///
///   • THE UNIT IS ALWAYS IN THE HEADER. Not in a caption under the card, not
///     implied by the metric name. [unit] is required, and there is no variant
///     without it.
///   • THE LABELS AND THE CURVE SHARE ONE [AxisSpec]. Pass the same instance to
///     [yAxis] and to the painter (`LineChart(d, colour, axis: spec)`). The
///     frame prints [AxisSpec.format] at each gridline and the painter maps
///     values through [AxisSpec.t], so they cannot disagree. A painter left to
///     auto-scale is a chart whose gridlines are decoration.
///   • ABSENCE IS NOT AN EMPTY AXIS. Pass [empty] — normally `const NoData()` —
///     when there is no series. The frame keeps the title and the unit and
///     drops the axis entirely, because an axis with nothing on it reads as a
///     measurement of zero.
///   • MORE THAN ONE COLOUR MEANS A [legend]. `Hypnogram.legend` and
///     `IntervalLadder.legend` are derived from the painters' own palettes — pass those rather than
///     retyping them, so a recolour can never orphan its key.
///
/// [xLabels] are laid out first-flush-left, last-flush-right and the rest
/// centred, on cells that line up with the data: with three labels they mark
/// the start, middle and end of what is actually drawn. They must describe the
/// range on screen — a fixed `['30 days ago', '15', 'Today']` under a
/// seven-day window is worse than no labels at all.
class ChartFrame extends StatelessWidget {
  final String title;

  /// `bpm`, `ms`, `min`, `°`. Always rendered.
  final String unit;

  /// The painter, normally a `CustomPaint(size: Size.infinite, painter: …)`.
  final Widget child;

  /// Plot height in logical pixels. Text scale does not stretch it; the tick
  /// labels thin themselves instead (see the note in `build`).
  final double height;

  final AxisSpec? yAxis;
  /// Tick labels from sibling plots that share this horizontal time axis.
  final List<String> sharedGutterLabels;
  final List<String> xLabels;
  /// Additional gutters occupied by labels inside the plot.
  final EdgeInsets xLabelInsets;
  /// Bar groups occupy equal-width slots with a label under each centre.
  final bool centerXLabels;
  /// Allow local clock labels (including AM/PM) to wrap at large text sizes.
  final bool wrapXLabels;
  /// Visible counterpart of the value spoken by an interactive plot.
  final String? selectedReading;
  final List<(String, Color)> legend;
  final String? footnote;

  /// The series behind [child], for the SPOKEN version of the chart. A painter
  /// is a picture and a picture has no screen-reader form, so before this a
  /// fully-specified frame read out its title, its unit and then the three bare
  /// axis tick numbers — and not one value from the data.
  ///
  /// Pass the same list the painter draws. The frame says the latest value,
  /// the range and which way it moved; it never reads thirty numbers aloud.
  /// Empty means the chart genuinely has no series to summarise (a hypnogram,
  /// a route), and the legend and x range carry it instead.
  final List<double?> series;

  /// Non-null means THERE IS NO DATA: rendered in place of the plot, axis and
  /// x-labels. `const NoData()` is the house form.
  final Widget? empty;

  /// Vertical marks at 0…1 across the plot. NOT data — a mark says the days
  /// either side of it are not strictly comparable, and the only thing that can
  /// say WHY is [footnote], which is also the mark's only screen-reader form.
  /// Pass one without the other and the picture gains a line nobody can read.
  ///
  /// Drawn dotted, in the axis's own muted ink, so it can never be mistaken for
  /// a measured line. It does not take taps.
  final List<double> xMarks;
  final String? xMarkLabel;

  /// Your usual range, drawn behind [child] on [yAxis] and spoken as part of
  /// the summary. Ignored without a [yAxis]: a band needs the scale it sits on.
  /// Build the axis with [UsualRange.axis] so the band is always on screen.
  final UsualRange? band;

  /// The band's ink. Defaults to a wash of the muted ink.
  final Color? bandColor;

  /// Enables a dated text reading for measured excursions outside the band.
  final String Function(int index)? bandDayLabel;

  const ChartFrame({
    super.key,
    required this.title,
    required this.unit,
    required this.child,
    this.height = 120,
    this.yAxis,
    this.sharedGutterLabels = const [],
    this.xLabels = const [],
    this.xLabelInsets = EdgeInsets.zero,
    this.centerXLabels = false,
    this.wrapXLabels = false,
    this.selectedReading,
    this.legend = const [],
    this.footnote,
    this.empty,
    this.series = const [],
    this.xMarks = const [],
    this.xMarkLabel,
    this.band,
    this.bandColor,
    this.bandDayLabel,
  });

  /// Width and height of [s] as it will actually be laid out — including the
  /// user's text scale. Estimating this from a character count is how axis
  /// gutters end up clipping `7h 30m` at 2× on exactly the devices whose
  /// owners chose 2× because they need it.
  static Size _measure(String s, TextStyle st, TextScaler sc, TextDirection d) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: st),
      textDirection: d,
      textScaler: sc,
      maxLines: 1,
    )..layout();
    return tp.size;
  }

  /// The chart in a sentence: what it ends on, what it spanned, and which way
  /// it went. Null when there is nothing to say.
  ///
  /// A summary, deliberately — not a reading of the series. Thirty numbers read
  /// aloud is the same non-information as a picture, and a screen reader cannot
  /// skim. The shape and the extremes are what a sighted glance takes from it,
  /// so they are what this says.
  String? _spoken(BuildContext c) {
    final l = AppLocalizations.of(c);
    // No plot, nothing to summarise. The [empty] child says why in the
    // caller's own words and is left in the tree to say it — a 'No data' here
    // would be a second, blunter announcement of the same absence.
    if (empty != null) return null;
    final v = [
      for (final x in series)
        if (x != null && x.isFinite) x,
    ];
    if (v.isEmpty) return null;
    final fmt = yAxis?.format ?? axisFixedOrInt;
    var lo = v.first, hi = v.first;
    for (final x in v) {
      if (x < lo) lo = x;
      if (x > hi) hi = x;
    }
    final last = v.last;
    // No unit here: the sentence has already said "measured in $unit", and a
    // formatter like [axisHm] writes its own — which is how this read out
    // "Latest 7h 42m min".
    final parts = [
      l?.supplementChartLatest(presentationText(l, fmt(last))) ??
          'Latest ${fmt(last)}',
    ];
    if (v.length > 1 && xMarks.isEmpty) {
      if (hi > lo) {
        parts.add(
          l?.supplementChartRange(
                presentationText(l, fmt(lo)),
                presentationText(l, fmt(hi)),
              ) ??
              'ranging ${fmt(lo)} to ${fmt(hi)}',
        );
      }
      final delta = last - v.first;
      // A move smaller than a twentieth of the range is not a direction.
      final noise = (hi - lo) / 20;
      parts.add(
        delta.abs() <= noise
            ? l?.supplementChartSteady(v.length) ??
                  'roughly level across ${v.length} readings'
            : l?.supplementChartChange(
                    uiText(c, delta > 0 ? 'up' : 'down'),
                    presentationText(l, fmt(delta.abs())),
                    v.length,
                  ) ??
                  '${delta > 0 ? 'up' : 'down'} ${fmt(delta.abs())} '
                  'across ${v.length} readings',
      );
    }
    return parts.join(', ');
  }

  Widget _header(BuildContext c, P p, bool stacked) {
    final name = Text(title, style: F.cap.copyWith(color: p.ink, fontWeight: FontWeight.w600));
    if (unit.isEmpty) return name;
    final measure = Text(uiText(c, unit), style: F.over.copyWith(color: p.ink3));
    if (!stacked) {
      return OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.start,
        spacing: S.x2,
        children: [name, measure],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [name, measure],
    );
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final scaler = MediaQuery.textScalerOf(c);
    final dir = Directionality.of(c);
    // ink3 is the muted token that is *solved* to 4.5:1 on every surface — the
    // axis is the smallest type on the card, so it gets the floor, not a
    // lighter grey chosen by eye.
    final tick = F.over.copyWith(color: p.ink3);

    final a = empty == null ? yAxis : null;
    var labels = const <String>[];
    var gutter = 0.0, lineH = 0.0;
    if (a != null) {
      lineH = _measure('0', tick, scaler, dir).height;
      // At 2× text a 120 pt plot fits three labels; a 60 pt one fits two. Thin
      // the LABELS rather than the axis — min and max are unchanged, so the
      // curve keeps the exact scale the caller pinned and the remaining
      // gridlines still sit on real values.
      final fits = (height / (lineH * 1.35)).floor();
      final n = a.ticks.clamp(2, fits < 2 ? 2 : fits);
      labels = [
        for (final v in AxisSpec(
          min: a.min,
          max: a.max,
          ticks: n,
          format: a.format,
        ).tickValues)
          a.format(v),
      ];
      for (final s in [...labels, ...sharedGutterLabels]) {
        final w = _measure(s, tick, scaler, dir).width;
        if (w > gutter) gutter = w;
      }
    }
    final inset = a == null ? 0.0 : gutter + S.x2;
    final l = AppLocalizations.of(c);
    String excursion(Side side, int slot, double value) {
      final label = side == Side.below
          ? l?.chartLowestOutside ?? 'Lowest'
          : l?.chartHighestOutside ?? 'Highest';
      final reading = keepUnitsTogether('${a!.format(value)} ${uiText(c, unit)}'.trim());
      final day = bandDayLabel!(slot).replaceAll(' ', '\u00a0');
      final repeated = series.take(slot).contains(value);
      final when = repeated ? "${l?.chartPanelLatest ?? 'LATEST'} · $day" : day;
      return '$label · $reading · $when';
    }
    final excursions = [
      if (a != null && band != null && bandDayLabel != null)
        for (final (side, slot, value) in band!.outsideReadings(series))
          excursion(side, slot, value),
    ];

    return Semantics(
      container: true,
      // Keeps `child` as its own node. Without it a container merges every
      // descendant into itself, so an interactive child's label is swallowed
      // by the frame's sentence and the control is unreachable — the same
      // outcome `excludeSemantics` had, by a different route.
      explicitChildNodes: true,
      // NOT `excludeSemantics: true`. That suppressed the bare axis ticks and
      // the doubled header — which was the point — but it deletes EVERY
      // descendant semantics node, and `child` is a descendant. On the sleep
      // screen the child is the `Scrubber`, so the one interactive control in
      // the chart vanished from the accessibility tree entirely. The
      // decoration is excluded piece by piece below instead, and `child` is
      // left reachable.
      label: [
        title,
        if (unit.isNotEmpty) AppLocalizations.of(c)?.supplementMeasuredIn(uiText(c, unit)) ??
            'measured in $unit',
        ?_spoken(c),
        if (band != null && a != null)
          usualRangeText(
            AppLocalizations.of(c),
            presentationText(AppLocalizations.of(c), a.format(band!.lo)),
            presentationText(AppLocalizations.of(c), a.format(band!.hi)),
            '',
          ),
        if (xLabels.length > 1)
          AppLocalizations.of(
                c,
              )?.supplementChartFromTo(xLabels.first, xLabels.last) ??
              'from ${xLabels.first} to ${xLabels.last}',
        if (legend.isNotEmpty)
          AppLocalizations.of(c)?.supplementChartLegend(
                [for (final (l, _) in legend) l].join(', '),
              ) ??
              'Key: ${[for (final (l, _) in legend) l].join(', ')}',
        ...excursions,
        ?footnote,
      ].join('. '),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── header: what it is, and what it is measured in ──
          // Title and unit share a line until the text scale makes that a
          // choice between truncating the title and dropping the unit — at
          // which point the unit moves under it. Neither is ever dropped.
          ExcludeSemantics(child: _header(c, p, scaler.scale(1) > 1.3)),
          const SizedBox(height: S.x3),

          if (empty == null && xMarkLabel != null && xMarks.isNotEmpty)
            ExcludeSemantics(child: Padding(
              padding: EdgeInsets.only(left: inset),
              child: Align(
                alignment: Alignment(2 * xMarks.first.clamp(0, 1) - 1, 0),
                child: Text(xMarkLabel!, style: tick),
              ),
            )),

          // ── plot, or the honest absence of one ──
          if (empty != null)
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: Center(child: empty),
            )
          else
            SizedBox(
              height: height,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (a != null) ...[
                    // Tick numbers, spoken already as part of the frame's sentence.
                    ExcludeSemantics(
                      child: SizedBox(
                        width: gutter,
                        child: Stack(
                          children: [
                            for (var i = 0; i < labels.length; i++)
                              Positioned(
                                left: 0,
                                right: 0,
                                // Centred on its gridline, then clamped inside the
                                // plot so the top and bottom labels are not half cut.
                                top:
                                    (i / (labels.length - 1) * height -
                                            lineH / 2)
                                        .clamp(
                                          0.0,
                                          (height - lineH).clamp(0.0, height),
                                        ),
                                child: Text(
                                  labels[i],
                                  style: tick,
                                  textAlign: TextAlign.right,
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: S.x2),
                  ],
                  Expanded(
                    child: Stack(
                      children: [
                        if (a != null)
                          Positioned.fill(
                            child: CustomPaint(
                              painter: _Gridlines(labels.length, p.line),
                            ),
                          ),
                        if (band != null && a != null)
                          Positioned.fill(
                            child: BandLayer(
                              band!,
                              a,
                              bandColor ?? p.wash(p.ink3),
                            ),
                          ),
                        Positioned.fill(child: child),
                        // Above the curve, because a fill would swallow it —
                        // and it never absorbs a pointer, so the scrub
                        // underneath still works.
                        if (xMarks.isNotEmpty)
                          Positioned.fill(
                            child: CustomPaint(
                              painter: _XMarks(xMarks, p.ink3),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

          // ── x axis ──
          if (empty == null && xLabels.isNotEmpty)
            ExcludeSemantics(
              child: Padding(
                padding: EdgeInsets.only(top: S.x1, left: inset) + xLabelInsets,
                child: Row(
                  crossAxisAlignment: wrapXLabels ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                  children: [
                    for (var i = 0; i < xLabels.length; i++)
                      Expanded(
                        child: Text(
                          xLabels[i],
                          style: tick,
                          textAlign: centerXLabels
                              ? TextAlign.center
                              : i == 0
                              ? TextAlign.start
                              : i == xLabels.length - 1
                              ? TextAlign.end
                              : TextAlign.center,
                          maxLines: wrapXLabels ? null : 1,
                          overflow: wrapXLabels ? TextOverflow.visible : TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
            ),

          if (selectedReading != null)
            ExcludeSemantics(child: Padding(
              padding: const EdgeInsets.only(top: S.x2),
              child: Text(selectedReading!, style: F.cap.copyWith(color: p.ink)),
            )),

          // ── legend ──
          // The band gets a visible key of its own; it is spoken once
          // already, in the frame's label above.
          if (legend.isNotEmpty || (band != null && a != null))
            ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.only(top: S.x3),
                child: Wrap(
                  spacing: S.x3,
                  runSpacing: S.x1,
                  children: [
                    for (final (label, colour) in legend)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colour,
                              // The swatch is the mark's real colour so the two match,
                              // and a pale mark still needs an edge to be findable.
                              border: Border.all(color: p.line, width: .5),
                            ),
                          ),
                          const SizedBox(width: S.x1),
                          // Flexible, because `Wrap` hands each item the frame's full
                          // width and no more: a key like "Breathing (br/min)" is wider
                          // than a 390 pt card at 2× text and overflowed the item
                          // rather than wrapping inside it.
                          Flexible(child: Text(label, style: tick)),
                        ],
                      ),
                    if (band != null && a != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 14,
                            height: 9,
                            decoration: BandLayer.decoration(p, bandColor ?? p.wash(p.ink3)),
                          ),
                          const SizedBox(width: S.x1),
                          Flexible(
                            child: Text(
                              usualRangeText(
                                AppLocalizations.of(c),
                                presentationText(
                                    AppLocalizations.of(c), a.format(band!.lo)),
                                presentationText(
                                    AppLocalizations.of(c), a.format(band!.hi)),
                                '',
                              ),
                              style: tick,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),

          for (final reading in excursions)
            ExcludeSemantics(child: Padding(
              padding: const EdgeInsets.only(top: S.x1),
              child: Text(reading, style: F.cap.copyWith(color: p.ink)),
            )),
          if (footnote != null)
            ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.only(top: S.x2),
                child: Text(footnote!, style: F.cap.copyWith(color: p.ink3)),
              ),
            ),
        ],
      ),
    );
  }
}

/// The horizontal rules behind a plot, at the same fractions [ChartFrame]
/// prints its labels — one count, passed to both, so they cannot drift.
class _Gridlines extends CustomPainter implements GuideDecoration {
  final int n;
  final Color color;
  const _Gridlines(this.n, this.color);

  @override
  void paint(Canvas cv, Size s) {
    if (n < 2 || s.height <= 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var i = 0; i < n; i++) {
      // Inset half a stroke so the first and last rules are drawn, not clipped.
      final y = (i / (n - 1) * s.height).clamp(.5, s.height - .5);
      cv.drawLine(Offset(0, y), Offset(s.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _Gridlines o) => o.n != n || o.color != color;
}

/// A break in the x direction — where the days on one side were not produced
/// the same way as the days on the other. Dotted and hairline-thin: provenance
/// is worth seeing and is not worth alarming anybody about.
class _XMarks extends CustomPainter implements GuideDecoration {
  final List<double> at;
  final Color color;
  const _XMarks(this.at, this.color);

  // The marker is painted above the plot. Let the plot receive all gestures.
  @override
  bool hitTest(Offset position) => false;

  @override
  void paint(Canvas cv, Size s) {
    if (s.width <= 0 || s.height <= 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (final f in at) {
      final x = (f.clamp(0.0, 1.0) * s.width).clamp(.5, s.width - .5);
      for (var y = 0.0; y < s.height; y += 6) {
        final end = y + 3 > s.height ? s.height : y + 3;
        cv.drawLine(Offset(x, y), Offset(x, end), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _XMarks o) => o.color != color || o.at != at;
}

/// The body of an empty [ChartFrame]. Says what is missing in words.
///
/// This is not a replacement for [StatusCard] — a metric that has no value
/// still renders one, with its why and its fix. This is the smaller case: the
/// number exists, the SERIES behind the picture does not.
class NoData extends StatelessWidget {
  final String message;
  const NoData({super.key, this.message = 'No data yet'});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        HealthIcon(LucideIcons.chartLine, size: 15, color: p.ink3),
        const SizedBox(width: S.x2),
        Flexible(
          child: Text(
            message,
            style: F.cap.copyWith(color: p.ink3),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

/// Apple iOS 26 Liquid Glass chrome surface for floating navigation-layer
/// controls (avatar, back button, date capsule). Never used on content cards.
Widget appleGlass(
  BuildContext context, {
  required Widget child,
  bool circle = false,
  BorderRadius borderRadius = R.rPill,
  EdgeInsetsGeometry? padding,
  double? width,
  double? height,
}) {
  final p = P.of(context);
  final shape = circle
      ? CircleBorder(side: BorderSide(color: p.glassEdge, width: 0.75))
      : RoundedSuperellipseBorder(
          borderRadius: borderRadius,
          side: BorderSide(color: p.glassEdge, width: 0.75),
        );
  final content = Container(
    width: width,
    height: height,
    padding: padding,
    alignment: circle ? Alignment.center : null,
    decoration: ShapeDecoration(color: p.highContrast ? p.card : p.glass, shape: shape),
    child: child,
  );
  final clipped = circle
      ? ClipOval(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: content,
          ),
        )
      : ClipRSuperellipse(
          borderRadius: borderRadius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: content,
          ),
        );
  return DecoratedBox(
    decoration: ShapeDecoration(
      shape: shape,
      shadows: p.el(1),
    ),
    child: clipped,
  );
}

/// Compact Apple Health mini vertical bar sparkline (7 recent days).
/// Only draws real stored non-null values; highlights the newest bar in
/// [accent] while older bars stay quiet in `p.track`.
Widget appleHealthBars(
  BuildContext context,
  List<double?> values,
  Color accent, {
  double width = 76,
  double height = 34,
}) {
  final valid = values.whereType<double>().where((v) => v.isFinite);
  if (valid.length < 2) return const SizedBox.shrink();
  final p = P.of(context);
  return ExcludeSemantics(
    child: SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _AppleHealthBarsPainter(
          values: values,
          accent: p.fill(accent),
          muted: p.track,
        ),
      ),
    ),
  );
}

class _AppleHealthBarsPainter extends CustomPainter implements GuidePlot {
  final List<double?> values;
  final Color accent, muted;
  _AppleHealthBarsPainter({
    required this.values,
    required this.accent,
    required this.muted,
  });

  @override
  Color get guideLineColor => accent;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    if (n == 0) return;
    double maxV = 0, minV = 0;
    int lastValid = -1;
    for (var i = 0; i < n; i++) {
      final v = values[i];
      if (v == null || !v.isFinite) continue;
      maxV = math.max(maxV, v);
      minV = math.min(minV, v);
      lastValid = i;
    }
    if (lastValid < 0) return;
    final span = maxV - minV;
    final baseline = span == 0 ? size.height : size.height * (maxV / span);
    const gap = 4.0;
    final barW = ((size.width - gap * (n - 1)) / n).clamp(3.0, 10.0);
    final totalW = barW * n + gap * (n - 1);
    final startX = size.width - totalW;
    final radius = Radius.circular(barW / 2);
    for (var i = 0; i < n; i++) {
      final v = values[i];
      if (v == null || !v.isFinite) continue;
      final x = startX + i * (barW + gap);
      if (v == 0) {
        // A measured zero gets a dot. Only a missing day stays blank.
        final r = math.min(2.5, math.min(size.height, barW) / 2);
        canvas.drawCircle(Offset(x + barW / 2, baseline.clamp(r, size.height - r)),
            r, Paint()..color = i == lastValid ? accent : muted);
        continue;
      }
      final h = size.height * (v.abs() / span);
      final rect = RRect.fromRectAndCorners(
        Rect.fromLTWH(x, v > 0 ? baseline - h : baseline, barW, h),
        topLeft: v > 0 ? radius : const Radius.circular(2),
        topRight: v > 0 ? radius : const Radius.circular(2),
        bottomLeft: v < 0 ? radius : const Radius.circular(2),
        bottomRight: v < 0 ? radius : const Radius.circular(2),
      );
      canvas.drawRRect(
        rect,
        Paint()..color = i == lastValid ? accent : muted,
      );
    }
  }

  @override
  bool shouldRepaint(_AppleHealthBarsPainter old) =>
      old.accent != accent || old.muted != muted || !listEquals(old.values, values);
}

/// Canonical Apple iOS 26 pushed-page scaffold with collapsible Large Title,
/// frosted Liquid Glass back button, and translucent scroll-under header.
Widget appleSubPage(
  BuildContext c,
  String title,
  List<Widget> body, {
  String sub = '',
  Color accent = C.domHome,
  bool metricHeader = false,
  Widget? trailing,
  VoidCallback? onBack,
  bool allowTitleWrap = false,
  Widget? bottomBar,
  ScrollController? controller,
}) {
  final p = P.of(c);
  final pinned = _hasCalendar(body);
  final pop = onBack ?? () => Navigator.of(c).maybePop();
  if (Theme.of(c).platform == TargetPlatform.iOS && !(allowTitleWrap && bigText(c))) {
    final bottom = bottomBar != null
        ? S.x6
        : math.max(S.x12, MediaQuery.viewPaddingOf(c).bottom + S.x6);
    final back = toolbarButton(
      c,
      symbol: 'chevron.backward',
      onTap: pop,
      label: AppLocalizations.of(c)?.supplementNavBack ?? 'Back',
      fallback: HealthIcon(CupertinoIcons.back, size: 19, color: p.ink),
    );
    // UIKit's large title is single-line. Give long localized titles a
    // scrolling heading of their own instead of losing the last words.
    final measure = TextPainter(
      text: TextSpan(text: title, style: F.t2),
      textDirection: Directionality.of(c),
      maxLines: 1,
      textScaler: MediaQuery.textScalerOf(c),
    )..layout(maxWidth: MediaQuery.sizeOf(c).width - pageEdge(c).horizontal);
    final wrap = measure.didExceedMaxLines;
    measure.dispose();
    final heading = _RootTitle(title, trailing ?? const SizedBox.shrink(),
        MediaQuery.paddingOf(c).top, trailing == null ? 0 : 52, leading: back);
    const headingKey = ValueKey('metric-page-heading');
    final scroll = CustomScrollView(
      controller: controller,
      physics: pinned ? calendarPhysics : const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      slivers: [
        if (!pinned && metricHeader)
          SliverPersistentHeader(key: headingKey, pinned: true, delegate: heading)
        else if (!pinned && wrap)
          SliverAppBar(
            pinned: true,
            automaticallyImplyLeading: false,
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            scrolledUnderElevation: 0,
            flexibleSpace: Builder(builder: (context) => ColoredBox(
              color: context.dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>()?.isScrolledUnder == true
                  ? p.bg : Colors.transparent,
            )),
            // The default 56-pt leading slot centres a 44-pt button 6 pt
            // from the screen edge. Put it on the page edge instead.
            leadingWidth: S.edge + S.tap,
            leading: Padding(
              padding: const EdgeInsetsDirectional.only(start: S.edge),
              child: Align(alignment: AlignmentDirectional.centerStart, child: back),
            ),
            actions: trailing == null ? null : [trailing, const SizedBox(width: S.edge)],
          )
        else if (!pinned)
          CupertinoPageScaffoldBackgroundColor(
            color: Colors.transparent,
            child: CupertinoSliverNavigationBar(
              largeTitle: Text(title, style: F.t2.copyWith(color: p.ink, fontWeight: FontWeight.w800)),
              leading: back,
              trailing: trailing,
              automaticallyImplyLeading: false,
              transitionBetweenRoutes: false,
              automaticBackgroundVisibility: true,
              border: null,
              backgroundColor: p.highContrast ? p.bg : p.glassBar,
            ),
          ),
        ...calendarPageSlivers([
            if (wrap && !metricHeader && !pinned)
              Padding(
                padding: const EdgeInsets.only(left: S.x1, bottom: S.x4),
                child: Semantics(header: true, child: Text(title,
                    style: F.t2.copyWith(color: p.ink, fontWeight: FontWeight.w800))),
              ),
            if (sub.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: S.x1, bottom: S.x3),
                child: Text(sub, style: F.cap.copyWith(color: p.ink2)),
              ),
            ...body,
          ], EdgeInsets.fromLTRB(S.edge, S.x2, S.edge, bottom),
          heading: pinned ? heading.calendarTitle(c, headingKey) : null),
      ],
    );
    return Scaffold(
      backgroundColor: p.bg,
      body: StudioFade(accent: accent, child: bottomBar == null
          ? scroll
          : Column(
              children: [
                Expanded(child: scroll),
                bottomBar,
              ],
            )),
    );
  }
  final nav = NavBar(
    title,
    sub: sub,
    allowTitleWrap: allowTitleWrap,
    trailing: trailing,
    onBack: pop,
  );
  return Scaffold(
    backgroundColor: p.bg,
    body: StudioFade.safe(
      accent: accent,
      child: Column(children: [
        if (!pinned) nav,
        Expanded(
          child: pinned ? CustomScrollView(
            controller: controller,
            physics: calendarPhysics,
            slivers: calendarPageSlivers(body, const EdgeInsets.fromLTRB(S.edge, 0, S.edge, S.x12), heading: nav),
          ) : ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(S.edge, 0, S.edge, S.x12),
            children: body,
          ),
        ),
        ?bottomBar,
      ]),
    ),
  );
}

/// Toolbar action styled like an Apple iOS 26 Liquid Glass circular button
/// without spawning an extra UIKit platform view on every pushed screen.
Widget toolbarButton(BuildContext context, {required String label, required String symbol,
    String? initial, required VoidCallback onTap, required Widget fallback}) {
  final p = P.of(context);
  if (SystemControls.enabled(context)) {
    return Pressable(
      semanticLabel: label,
      onTap: onTap,
      child: ExcludeSemantics(child: IgnorePointer(child: SizedBox.square(
        dimension: S.tap,
        child: SystemControl.button(
          label: label, symbol: symbol, initial: initial, onTap: onTap,
        ),
      ))),
    );
  }
  if (Theme.of(context).platform == TargetPlatform.iOS) {
    return Pressable(
      semanticLabel: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: appleGlass(
          context,
          circle: true,
          width: 36,
          height: 36,
          child: initial != null
              ? Text(initial, style: F.cap.copyWith(color: p.ink, fontWeight: FontWeight.w600))
              : fallback,
        ),
      ),
    );
  }
  return Pressable(semanticLabel: label, onTap: onTap, child: fallback);
}

/// The horizontal page edge at [context]: [S.edge] plus whatever horizontal
/// safe-area inset is still unconsumed there (a landscape notch). Inside a
/// `SafeArea` the inset is already spent, so this is exactly [S.edge] — the
/// header and the content below it land on the same line either way.
EdgeInsets pageEdge(BuildContext context) {
  final safe = MediaQuery.paddingOf(context);
  return EdgeInsets.only(left: safe.left + S.edge, right: safe.right + S.edge);
}

/// The pushed-screen header. Back → title → one optional action.
///
/// It brings its own page edge ([pageEdge]), so a caller drops it straight
/// into a `Column` — wrapping it in another horizontal padding doubles the
/// margin, and leaving the padding out used to push the back button against
/// (and on iPhone, past) the screen edge.
class NavBar extends StatelessWidget {
  final String title;
  final String sub;
  final Widget? trailing;
  final VoidCallback? onBack;
  final bool allowTitleWrap;

  /// Width of the trailing slot. Only [ActivitySummary] widens it, to fit a
  /// share icon beside an edit-type one — every other caller keeps the
  /// one-icon default.
  final double trailingWidth;

  const NavBar(
    this.title, {
    super.key,
    this.sub = '',
    this.trailing,
    this.onBack,
    this.trailingWidth = S.tap,
    this.allowTitleWrap = false,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final wrapTitle = allowTitleWrap && bigText(c);
    return Padding(
      key: const ValueKey('nav-bar-edge'),
      padding: pageEdge(c),
      child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        children: [
          toolbarButton(c, symbol: 'chevron.backward',
            onTap: onBack ?? () => Navigator.maybePop(c),
            label: AppLocalizations.of(c)?.supplementNavBack ?? 'Back',
            fallback: HealthIcon(
              CupertinoIcons.back,
              size: 19,
              color: Theme.of(c).platform == TargetPlatform.iOS ? p.ink : p.on(C.blue),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  style: F.head.copyWith(color: p.ink),
                  maxLines: wrapTitle ? null : 1,
                  overflow: wrapTitle ? TextOverflow.visible : TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub,
                    style: F.over.copyWith(color: p.ink3),
                    maxLines: wrapTitle ? null : 1,
                    overflow: wrapTitle ? TextOverflow.visible : TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
              ],
            ),
          ),
          if (trailing != null || !wrapTitle)
            ConstrainedBox(
              constraints: BoxConstraints(minWidth: trailingWidth),
              child: Align(
                alignment: Alignment.centerRight,
                widthFactor: 1,
                child: trailing,
              ),
            ),
        ],
      ),
      ),
    );
  }
}

/// A pull on a calendar page is reserved for the month.
Widget calendarRefresh(BuildContext context, Future<void> Function() refresh) {
  final de = Localizations.localeOf(context).languageCode == 'de';
  return Pressable(
    key: const ValueKey('calendar-refresh'),
    semanticLabel: de ? 'Aktualisieren' : 'Refresh',
    onTap: refresh,
    child: HealthIcon(LucideIcons.refreshCw, size: 17, color: P.of(context).ink2),
  );
}

/// The date button and month arrows offer the same operations without dragging.
Widget calendarGestures({
  required BuildContext context,
  required Widget child,
  required ValueChanged<bool> expand,
  required ValueChanged<int>? changeMonth,
  ValueChanged<int>? changeWeek,
}) {
  // The collapsed week must let an upward drag scroll the enclosing page.
  // Observe a downward pull without winning the vertical gesture arena.
  // A clearly sideways swipe pages the week when [changeWeek] is given; it is
  // observed the same way, so it never competes with the page's own scroll.
  if (changeMonth == null) {
    final scroll = Scrollable.maybeOf(context, axis: Axis.vertical);
    Offset? start;
    int? pointer;
    var atTop = false;
    return Listener(
      key: const ValueKey('studio-calendar'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        final position = scroll?.position;
        atTop = position == null || position.pixels <= position.minScrollExtent + 1;
        if (!atTop && changeWeek == null) return;
        pointer = e.pointer;
        start = e.position;
      },
      onPointerCancel: (_) => start = null,
      onPointerUp: (e) {
        if (start == null || e.pointer != pointer) return;
        final delta = e.position - start!;
        start = null;
        if (changeWeek != null && delta.dx.abs() >= 42 &&
            delta.dx.abs() > 1.5 * delta.dy.abs()) {
          changeWeek(delta.dx < 0 ? 1 : -1);
          return;
        }
        if (atTop && delta.dy >= 42 && delta.dy > delta.dx.abs()) expand(true);
      },
      child: child,
    );
  }
  double x = 0;
  return GestureDetector(
    key: const ValueKey('studio-calendar'),
    excludeFromSemantics: true,
    behavior: HitTestBehavior.opaque,
    dragStartBehavior: DragStartBehavior.down,
    onVerticalDragUpdate: (d) {
      if (d.delta.dy < 0) expand(false);
    },
    onHorizontalDragStart: (_) => x = 0,
    onHorizontalDragUpdate: (d) => x += d.delta.dx,
    onHorizontalDragEnd: (_) {
      if (x.abs() >= 36) changeMonth(x < 0 ? 1 : -1);
    },
    child: child,
  );
}
