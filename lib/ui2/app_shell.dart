// Main navigation. Keep the existing domain indices stable for links and guides.
import 'system_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../l10n/app_localizations.dart';
import 'grammar.dart';
import 'theme.dart';

/// Persisted destination identifiers. Visual order is independent of these indices.
enum ShellDomain {
  today(
    'Today',
    'list.bullet.rectangle.fill',
    CupertinoIcons.square_grid_2x2_fill,
    C.domHome,
  ),
  sleep('Sleep', 'bed.double.fill', CupertinoIcons.bed_double_fill, C.domSleep),
  activity(
    'Activity',
    'figure.strengthtraining.traditional',
    LucideIcons.dumbbell,
    C.domMove,
  ),
  health('Health', 'heart.fill', CupertinoIcons.heart_fill, C.domHealth),
  nutrition('Nutrition', 'fork.knife', LucideIcons.utensils, C.domFood),
  // Shown as "Trends". The enum name stays: its index is persisted.
  statistics('Trends', 'chart.line.uptrend.xyaxis', LucideIcons.trendingUp, C.domHome),
  // Appended last: indices are persisted (Prefs.shellTabV2) and used by guides.
  coach('Coach', 'sparkles', LucideIcons.sparkles, C.blue);

  const ShellDomain(this.label, this.symbol, this.icon, this.accent);

  static const tabOrder = [today, activity, nutrition, sleep, health];

  /// The everyday dock, left to right. Six entries, not seven: Nutrition is
  /// a daily log reached from Today's food card (and Activity's fuel link),
  /// so it sits under Today rather than costing every other label width.
  /// Coach is last, set apart and tinted, so it stays one thumb-reach away.
  static const dockOrder = [today, sleep, activity, health, statistics, coach];

  /// The dock entry that is lit while this domain is on screen. Every
  /// domain maps to exactly one entry, so the dock never lights the wrong one.
  ShellDomain get dockEntry => this == nutrition ? today : this;

  final String label, symbol;
  final IconData icon;

  /// [label] in the user's language. Own keys rather than the screen titles,
  /// so two tabs can never end up with the same translated word.
  String title(BuildContext c) {
    final l = AppLocalizations.of(c);
    return switch (this) {
          ShellDomain.today => l?.tabToday,
          ShellDomain.sleep => l?.tabSleep,
          ShellDomain.activity => l?.tabActivity,
          ShellDomain.health => l?.tabHealth,
          ShellDomain.statistics => l?.tabTrends,
          ShellDomain.nutrition => l?.nutritionTitle,
          ShellDomain.coach => l?.coachNavTitle,
        } ??
        label;
  }

  /// The word under this domain's dock icon. Its own short keys, written to
  /// fit a six-slot dock on a 320 pt phone at 10 pt ([title] is the full name).
  String dockLabel(BuildContext c) {
    final l = AppLocalizations.of(c);
    return switch (this) {
          ShellDomain.today => l?.dockToday,
          ShellDomain.sleep => l?.dockSleep,
          ShellDomain.activity => l?.dockActivity,
          ShellDomain.health => l?.dockHealth,
          ShellDomain.statistics => l?.dockTrends,
          ShellDomain.nutrition => l?.nutritionTitle,
          ShellDomain.coach => l?.dockCoach,
        } ??
        label;
  }

  /// The domain's pigment. Use `P.of(context).on(accent)` for text and
  /// `.fill(accent)` for a filled surface — the raw value is not AA-safe.
  final Color accent;
}

// There is no `Domain` InheritedWidget. There was one, promising that a screen
// "and anything it pushes" could pick up its accent without threading it — but
// nothing ever read it, and a pushed route could not have: `MaterialApp.home`
// is the gate, so `Navigator.of` pushes above the shell entirely. Screens take
// their accent as a parameter, which is honest about where it comes from.

class AppShell extends StatefulWidget {
  /// Builds the body of one domain. Called lazily — a tab is not built until
  /// it is first selected, then kept alive by the [IndexedStack].
  final Widget Function(BuildContext context, ShellDomain domain) builder;

  final ShellDomain initial;
  final bool compactNavigation;

  /// Notified on every tab change, including a re-tap of the current tab
  /// (which domains conventionally use to scroll to top) and a return via Back.
  final void Function(ShellDomain domain)? onSelect;

  /// Pinned between the domain and the tab bar, above every tab. This is not
  /// a general slot — it exists for state that is RUNNING and is not on
  /// screen, which today means a minimised workout. A domain's own content
  /// belongs inside the domain.
  final Widget? banner;

  /// External selection control. When provided, the shell follows changes to
  /// it and switches tabs WITHOUT being recreated, so a programmatic jump
  /// (a notification deep link) keeps every visited tab's state — scroll
  /// position included — alive in the [IndexedStack].
  final ValueNotifier<ShellDomain>? selection;

  const AppShell({
    super.key,
    required this.builder,
    this.initial = ShellDomain.today,
    this.compactNavigation = false,
    this.onSelect,
    this.banner,
    this.selection,
  });

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  late ShellDomain _current = widget.initial;
  late final Set<ShellDomain> _built = {widget.initial};
  // Tabs are kept alive, not pushed onto the Navigator. Keep their history
  // here so Android Back can return to the previous tab. A restored tab or
  // cold-launch deep link has Today as its way back into the app.
  late final List<ShellDomain> _history = [
    if (widget.initial != ShellDomain.today) ShellDomain.today,
  ];

  @override
  void initState() {
    super.initState();
    widget.selection?.addListener(_followSelection);
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selection != oldWidget.selection) {
      oldWidget.selection?.removeListener(_followSelection);
      widget.selection?.addListener(_followSelection);
      // Reconcile with the new notifier's current value. didUpdateWidget
      // runs during the build phase, so the onSelect callback is deferred
      // to after the frame — it may setState on the parent.
      final s = widget.selection;
      if (s != null && s.value != _current) {
        final d = s.value;
        _select(d, notify: false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // Discard the callback if the shell was unmounted, the notifier
          // was swapped, or the selection moved on since scheduling —
          // reporting the stale domain would write it back via onSelect.
          if (mounted && widget.selection == s && s.value == d) {
            widget.onSelect?.call(d);
          }
        });
      }
    }
  }

  @override
  void dispose() {
    widget.selection?.removeListener(_followSelection);
    super.dispose();
  }

  void _followSelection() {
    final s = widget.selection;
    if (s == null) return;
    if (s.value != _current) _select(s.value);
  }

  void _select(ShellDomain d, {bool notify = true}) {
    setState(() {
      // Each tab at most once, most recent last, so switching back and forth
      // between two tabs does not add a Back press per switch. Today stays in
      // as the way back into the app even while it is the tab on screen.
      if (d != _current) {
        _history.remove(_current);
        // Leaving Today puts it back at the bottom, never on top: it is the
        // last stop before Back leaves the app.
        if (_current == ShellDomain.today) {
          _history.insert(0, _current);
        } else {
          _history.add(_current);
        }
        if (d != ShellDomain.today) _history.remove(d);
      }
      _current = d;
      _built.add(d);
    });
    if (notify) widget.onSelect?.call(d);
  }

  void _back() {
    if (_history.isEmpty) return;
    setState(() {
      _current = _history.removeLast();
      _built.add(_current);
    });
    widget.onSelect?.call(_current);
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return PopScope<Object?>(
      canPop: _history.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        backgroundColor: p.bg,
        // With a live player, reserve the tab bar's actual laid-out height.
        // A fixed inset leaves the player under the tabs at large text sizes.
        extendBody: widget.banner == null,
        body: Column(
          children: [
            Expanded(
              child: IndexedStack(
                index: _current.index,
                children: [
                  // An unvisited tab is an empty box, not a built screen — the
                  // old shell built all forty screens' worth of state on launch.
                  for (final d in ShellDomain.values)
                    if (_built.contains(d))
                      widget.builder(c, d)
                    else
                      const SizedBox.shrink(),
                ],
              ),
            ),
            ?widget.banner,
          ],
        ),
        bottomNavigationBar: widget.compactNavigation || _current == ShellDomain.statistics ||
            _current == ShellDomain.coach
          ? _Dock(current: _current, onTap: _select)
          : _TabBar(current: _current, onTap: _select),
      ),
    );
  }
}

class _TabBar extends StatelessWidget {
  final ShellDomain current;
  final ValueChanged<ShellDomain> onTap;

  const _TabBar({required this.current, required this.onTap});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    if (SystemControls.enabled(c)) {
      final bottom = MediaQuery.viewPaddingOf(c).bottom;
      return SizedBox(
        height: 60 + bottom,
        child: SystemControl.tabs(
          titles: [for (final domain in ShellDomain.tabOrder) domain.title(c)],
          symbols: [for (final domain in ShellDomain.tabOrder) domain.symbol],
          index: ShellDomain.tabOrder.indexOf(current),
          onActivate: (index) {
            if (index != null &&
                index >= 0 &&
                index < ShellDomain.tabOrder.length) {
              onTap(ShellDomain.tabOrder[index]);
            }
          },
        ),
      );
    }
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(S.x3, S.x1, S.x3, S.x2),
      child: appleGlass(c,
        padding: const EdgeInsets.all(5),
        child: LayoutBuilder(builder: (context, bounds) {
          final order = ShellDomain.tabOrder;
          final intrinsic = [
            for (final domain in order) _labelWidth(context, domain.title(context)),
          ];
          final sum = intrinsic.fold<double>(0, (a, b) => a + b);
          final free = bounds.maxWidth - sum;
          final widths = [
            for (final width in intrinsic)
              free >= 0 ? width + free / order.length : width * bounds.maxWidth / sum,
          ];
          final selected = order.indexOf(current);
          return Stack(children: [
            AnimatedPositionedDirectional(
              duration: motion(c, Motion.base),
              curve: Curves.easeOutCubic,
              start: widths.take(selected).fold<double>(0, (a, b) => a + b),
              width: widths[selected],
              top: 0,
              bottom: 0,
              child: DecoratedBox(decoration: BoxDecoration(color: p.segTrack, borderRadius: R.rPill)),
            ),
            IntrinsicHeight(child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, domain) in order.indexed)
                  SizedBox(width: widths[index], child: _Tab(
                    key: ValueKey(domain),
                    domain: domain,
                    on: domain == current,
                    onTap: () => onTap(domain),
                  )),
              ],
            )),
          ]);
        }),
      ),
    );
  }
  double _labelWidth(BuildContext context, String label) {
    final text = TextPainter(
      text: TextSpan(text: label, style: F.over.copyWith(letterSpacing: 0)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = (text.width.ceilToDouble() + S.x2).clamp(S.tap.toDouble(), double.infinity);
    text.dispose();
    return width;
  }

}

class _Tab extends StatelessWidget {
  final ShellDomain domain;
  final bool on;
  final VoidCallback onTap;

  const _Tab({super.key, required this.domain, required this.on, required this.onTap});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final ink = on ? p.on(C.blue) : p.ink;
    final label = domain.title(c);
    return Semantics(
      selected: on,
      child: Pressable(
        onTap: onTap,
        semanticLabel: label,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: S.x1),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SystemSymbol(domain.symbol, domain.icon, size: 24, color: ink),
              Tooltip(message: label, excludeFromSemantics: true,
                child: ExcludeSemantics(child: FittedBox(fit: BoxFit.scaleDown, child: Text(
                  label, textAlign: TextAlign.center,
                  style: F.over.copyWith(letterSpacing: 0, color: ink,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w500),
                )))),
            ],
          ),
        ),
      ),
    );
  }
}


/// The everyday navigation: a floating, labelled dock over [ShellDomain.dockOrder].
/// Guides keep the five-tab [_TabBar], whose destinations they address.
class _Dock extends StatelessWidget {
  const _Dock({required this.current, required this.onTap});
  final ShellDomain current;
  final ValueChanged<ShellDomain> onTap;

  /// Labels follow Dynamic Type up to here, then stop: the dock is a fixed
  /// strip of six, and iOS's own tab bar caps its labels the same way. The
  /// full name stays available on long press.
  static const maxLabelScale = 1.3;

  /// The smallest a label is ever drawn, in real points. A label that would
  /// need less to fit its slot wraps instead (the dock copy is written to fit
  /// a 320 pt phone at this size, so in practice none does).
  static const minLabelSize = 10.0;

  // Hairline before Coach: 1 pt plus 2 pt either side.
  static const _divider = 5.0;
  static const _itemPadding = 1.0;
  static const _border = 1.0;

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final selected = current.dockEntry;
    return SafeArea(top: false, minimum: const EdgeInsets.fromLTRB(S.x3, S.x1, S.x3, 14),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: p.bg.withValues(alpha: .97),
          borderRadius: R.rPill, border: Border.all(color: p.line), boxShadow: p.el(3)),
        // The slot width is known here, outside IntrinsicHeight (which cannot
        // host a LayoutBuilder), so each label can be sized to its slot.
        child: LayoutBuilder(builder: (context, box) {
          final slot = (box.maxWidth - _divider) / ShellDomain.dockOrder.length;
          // The pill's border counts as padding too (Container adds it), and
          // half a point keeps rounding from wrapping a label that just fits.
          final labelWidth = slot - 2 * (_itemPadding + _border) - .5;
          return IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final d in ShellDomain.dockOrder) ...[
              if (d == ShellDomain.coach)
                Padding(padding: const EdgeInsets.symmetric(vertical: 12, horizontal: (_divider - 1) / 2),
                  child: SizedBox(width: 1, child: ColoredBox(color: p.line))),
              Expanded(child: _DockItem(domain: d, on: d == selected,
                labelWidth: labelWidth, onTap: () => onTap(d))),
            ],
          ]));
        }),
      ));
  }

  /// The scale [label] is drawn at over [F.over] in a slot [width] wide: the
  /// user's text size (capped at [maxLabelScale]), shrunk only as far as
  /// needed to fit, never below [minLabelSize] points. Measured in the bold
  /// weight so a label does not change size when it is selected.
  static TextScaler labelScaler(BuildContext c, String label, double width) {
    final preferred = MediaQuery.textScalerOf(c).scale(1).clamp(1.0, maxLabelScale);
    final tp = TextPainter(
      text: TextSpan(text: label, style: _labelStyle),
      textDirection: Directionality.of(c), textScaler: TextScaler.linear(preferred),
      maxLines: 1,
    )..layout();
    final natural = tp.width;
    tp.dispose();
    if (natural <= width) return TextScaler.linear(preferred);
    final base = F.over.fontSize!;
    final fitted = (base * preferred * width / natural * 10).floorToDouble() / 10;
    return TextScaler.linear((fitted < minLabelSize ? minLabelSize : fitted) / base);
  }

  static final _labelStyle = F.over.copyWith(letterSpacing: 0, fontWeight: FontWeight.w700);
}

class _DockItem extends StatelessWidget {
  const _DockItem({required this.domain, required this.on, required this.labelWidth,
    required this.onTap});
  final ShellDomain domain;
  final bool on;
  final double labelWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final coach = domain == ShellDomain.coach;
    // VoiceOver and Voice Control use the word on screen; the long press
    // shows the full name where the dock copy is a shorter one.
    final label = domain.dockLabel(context);
    final scaler = _Dock.labelScaler(context, label, labelWidth);
    final ink = coach ? p.on(domain.accent) : on ? p.ink : p.ink2;
    // One node per entry: the label, the button role, the tap and the
    // selected state must sit together, or VoiceOver reads "selected" off a
    // parent node every entry shares (Pressable opens a node of its own).
    return MergeSemantics(child: Semantics(
      selected: on, inMutuallyExclusiveGroup: true,
      child: Pressable(
        key: ValueKey(domain), semanticLabel: label, onTap: onTap,
        child: Tooltip(message: domain.title(context), excludeFromSemantics: true,
          child: AnimatedContainer(
            duration: motion(context, Motion.base), curve: Curves.easeOutCubic,
            // Full slot width: every lit pill has the same shape, whatever its label.
            constraints: const BoxConstraints(minHeight: 54, minWidth: double.infinity),
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: _Dock._itemPadding),
            decoration: BoxDecoration(
              borderRadius: R.rPill,
              color: on ? (coach ? domain.accent.withValues(alpha: p.dark ? .24 : .12) : p.track) : null,
              border: Border.all(width: _Dock._border, color: on ? p.glassEdge : Colors.transparent)),
            child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              HealthIcon(domain == ShellDomain.today ? CupertinoIcons.house_fill : domain.icon,
                color: ink, size: 22),
              const SizedBox(height: 2),
              ExcludeSemantics(child: Text(label,
                key: ValueKey('dock-label-${domain.name}'),
                // Carries the user's text size, capped and fitted to the slot.
                textScaler: scaler,
                maxLines: 2, textAlign: TextAlign.center,
                style: _Dock._labelStyle.copyWith(height: 1.2, color: ink,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500))),
            ]),
          )),
      ),
    ));
  }
}
