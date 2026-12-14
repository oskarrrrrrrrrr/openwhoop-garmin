import 'skeleton/guide_plot.dart' show GuideDecoration;
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'grammar.dart';
import 'theme.dart';

/// The section glow is behind the status bar and stays still during scrolling.
/// High contrast keeps the plain background, as in Statistics.
class StudioFade extends StatelessWidget {
  const StudioFade({
    super.key,
    required this.child,
    this.accent = C.domHome,
    this.origin = -.63,
  }) : _safe = false;

  /// Standalone pages place controls below the system insets, but the
  /// backdrop still reaches the physical edges of the screen.
  const StudioFade.safe({
    super.key,
    required this.child,
    this.accent = C.domHome,
  }) : origin = -.63,
       _safe = true;

  final bool _safe;
  final Widget child;
  final Color accent;
  final double origin;

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final intensity = p.highContrast ? 0.0 : .67;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(origin, -1.08),
          radius: .89,
          colors: [
            Color.alphaBlend(accent.withValues(alpha: intensity), p.bg),
            p.bg,
          ],
        ),
      ),
      child: ScrollNotificationObserver(child: _safe ? SafeArea(child: child) : child),
    );
  }
}

/// Compact shortcuts keep the whole pill tappable, including at large type.
class StudioLink extends StatelessWidget {
  const StudioLink(this.text, this.icon, this.open, {super.key, this.tint});
  final String text;
  final IconData icon;
  final VoidCallback? open;
  final Color? tint;
  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    return Pressable(
      onTap: open,
      semanticLabel: text,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          borderRadius: R.rPill,
          color: p.inset,
          border: Border.all(color: p.cardEdge),
          boxShadow: p.el(1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            HealthIcon(
              icon,
              size: 16,
              color: tint == null ? p.ink2 : p.on(tint!),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                style: F.cap.copyWith(
                  color: p.ink,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class StudioTabs extends StatelessWidget {
  const StudioTabs(
    this.labels,
    this.index,
    this.select, {
    super.key,
    required this.accent,
  });
  final List<String> labels;
  final int index;
  final ValueChanged<int> select;
  final Color accent;
  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        for (final (i, label) in labels.indexed)
          Semantics(
            selected: index == i,
            inMutuallyExclusiveGroup: true,
            child: Pressable(
              onTap: () => select(i),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      width: 2,
                      color: i == index
                          ? p.on(accent)
                          : p.ink.withValues(alpha: 0),
                    ),
                  ),
                ),
                child: Text(
                  label,
                  style: F.subhead.copyWith(
                    fontWeight: FontWeight.w700,
                    color: index == i ? p.ink : p.ink2,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Decorative only. No particle, calendar dot or orbit encodes a reading.
enum StudioArt { rest, calendar, supplements }

class StudioIllustration extends StatelessWidget {
  const StudioIllustration(this.art, {super.key, this.size = 90});
  final StudioArt art;
  final double size;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(painter: _Artwork(art, P.of(context))),
      ),
    ),
  );
}

class _Artwork extends CustomPainter implements GuideDecoration {
  const _Artwork(this.art, this.p);
  final StudioArt art;
  final P p;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 100, size.height / 100);
    const center = Offset(50, 50);
    final paint = Paint();
    if (art == StudioArt.calendar) {
      final rect = RRect.fromRectAndRadius(
        const Rect.fromLTWH(20, 14, 72, 72),
        const Radius.circular(12),
      );
      canvas.drawRRect(rect, paint..color = p.track);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(21, 29, 70, 56),
          const Radius.circular(10),
        ),
        paint..color = p.card2,
      );
      for (final x in [36.0, 76.0]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, 9, 5, 13),
            const Radius.circular(3),
          ),
          paint..color = p.ink3,
        );
      }
      for (var i = 0; i < 30; i++) {
        canvas.drawCircle(
          Offset(30 + (i % 6) * 10, 38 + (i ~/ 6) * 10),
          2.2,
          paint
            ..color = [
              C.domMove,
              p.line,
              C.cardio,
              C.domFood,
              p.line,
              p.line,
              p.line,
            ][i % 7],
        );
      }
      canvas.drawCircle(const Offset(18, 65), 16, paint..color = p.inset);
      paint
        ..color = C.domMove
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(const Offset(7, 65), const Offset(29, 65), paint);
      for (final dx in [10.0, 13.0, 23.0, 26.0]) {
        final h = dx == 10 || dx == 26 ? 3.5 : 6.0;
        canvas.drawLine(Offset(dx, 65 - h), Offset(dx, 65 + h), paint);
      }
      return;
    }
    if (art == StudioArt.supplements) {
      for (final r in [18.0, 31.0, 44.0]) {
        canvas.drawCircle(
          center,
          r,
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = p.on(C.domFood).withValues(alpha: .5),
        );
      }
      paint.style = PaintingStyle.fill;
      for (final point in [
        const Offset(32, 50),
        const Offset(80, 42),
        const Offset(50, 94),
      ]) {
        canvas.drawCircle(point, 4, paint..color = p.on(C.domFood));
      }
      return;
    }
    final rng = math.Random(934);
    for (var i = 0; i < 26; i++) {
      final a = rng.nextDouble() * 2 * math.pi;
      final r = 24 + 25 * rng.nextDouble();
      canvas.drawCircle(
        center + Offset.fromDirection(a, r),
        rng.nextDouble() * .8,
        paint
          ..color = (i % 59 == 0 ? C.domMove : p.ink).withValues(
            alpha: rng.nextDouble() * .65 + .12,
          ),
      );
    }
    if (art == StudioArt.rest) {
      final silhouette = Path.combine(
        PathOperation.difference,
        Path()..addOval(Rect.fromCircle(center: center, radius: 23)),
        Path()
          ..addOval(Rect.fromCircle(center: const Offset(60, 42), radius: 22)),
      );
      canvas.drawPath(silhouette, paint..color = p.ink);
    }
  }

  @override
  bool shouldRepaint(_Artwork old) =>
      old.art != art ||
      old.p.dark != p.dark ||
      old.p.highContrast != p.highContrast;
}

class StudioDestinations extends StatelessWidget {
  const StudioDestinations({
    super.key,
    required this.onSleep,
    required this.onHealth,
    this.onFood,
  });
  final VoidCallback? onSleep, onHealth, onFood;
  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      alignment: WrapAlignment.spaceEvenly,
      children: [
        if (onSleep != null)
          StudioLink(
            de ? 'Schlaf' : 'Sleep',
            LucideIcons.moon,
            onSleep,
            tint: C.blueSoft,
            key: const ValueKey('open-sleep'),
          ),
        if (onHealth != null)
          StudioLink(
            de ? 'Gesundheit' : 'Health',
            LucideIcons.heartPulse,
            onHealth,
            tint: C.domMove,
            key: const ValueKey('open-health'),
          ),
        if (onFood != null)
          StudioLink(
            de ? 'Eintragen' : 'Log food',
            LucideIcons.utensils,
            onFood,
            tint: C.domFood,
          ),
      ],
    );
  }
}
