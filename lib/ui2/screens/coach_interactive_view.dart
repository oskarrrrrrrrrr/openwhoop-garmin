// Draws the coach's interactive blocks (`choices`, `cards`) with the app's own
// widgets. A tap hands the option's prompt to [onPick]; the screen sends it as
// the user's next message, visibly, like a typed question.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../coach/coach_interactive.dart';
import '../ui2.dart';

const _accent = C.blue;

IconData _iconFor(String? name) => switch ((name ?? '').toLowerCase()) {
  'sleep' || 'bed' || 'moon' => LucideIcons.moon,
  'heart' || 'hrv' || 'pulse' => LucideIcons.heartPulse,
  'activity' || 'run' || 'workout' => LucideIcons.activity,
  'food' || 'nutrition' || 'meal' => LucideIcons.utensils,
  'recovery' || 'battery' => LucideIcons.batteryCharging,
  'strain' || 'load' || 'fire' => LucideIcons.flame,
  'calendar' || 'time' => LucideIcons.calendar,
  'chart' || 'trend' => LucideIcons.chartLine,
  'check' || 'done' => LucideIcons.circleCheck,
  _ => LucideIcons.sparkles,
};

Color _toneColor(String tone) => switch (tone) {
  'good' => C.green,
  'warn' => C.orange,
  'bad' => C.red,
  _ => _accent,
};

/// Whether [spec] is one of the interactive blocks this file draws.
bool isCoachInteractive(Map<String, dynamic>? spec) =>
    spec != null &&
    kCoachInteractiveTypes.contains('${spec['type']}'.toLowerCase());

class CoachInteractive extends StatelessWidget {
  final Map<String, dynamic> spec;

  /// Null while the coach is busy: the block stays visible but inert.
  final ValueChanged<String>? onPick;

  const CoachInteractive({super.key, required this.spec, required this.onPick});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final title = (spec['title'] ?? '').toString().trim();
    final type = '${spec['type']}'.toLowerCase();
    final body = type == 'cards' ? _cards(c, p) : _choices(c, p);
    return Padding(
      padding: const EdgeInsets.only(bottom: S.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: S.x2),
              child: Text(title, style: F.cap.copyWith(color: p.ink3)),
            ),
          AnimatedOpacity(
            duration: motion(c, Motion.base),
            opacity: onPick == null ? .5 : 1,
            child: body,
          ),
        ],
      ),
    );
  }

  void _pick(String prompt) {
    if (onPick == null) return;
    HapticFeedback.selectionClick();
    onPick!(prompt);
  }

  Widget _choices(BuildContext c, P p) => Wrap(
    spacing: S.x2,
    runSpacing: S.x2,
    children: [
      for (final o in coachChoicesOf(spec))
        Pressable(
          semanticLabel: o.label,
          onTap: onPick == null ? null : () => _pick(o.prompt),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: S.x4, vertical: 10),
            decoration: BoxDecoration(
              color: p.card,
              borderRadius: R.rPill,
              border: Border.all(color: p.line),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (o.icon != null) ...[
                  HealthIcon(_iconFor(o.icon), size: 15, color: p.on(_accent)),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    o.label,
                    style: F.cap.copyWith(
                      color: p.ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
    ],
  );

  Widget _cards(BuildContext c, P p) {
    final stacked = bigText(c);
    return Column(
      children: [
        for (final card in coachCardsOf(spec))
          Padding(
            padding: const EdgeInsets.only(bottom: S.x2),
            child: Pressable(
              semanticLabel: card.title,
              onTap: onPick == null
                  ? null
                  : () => _pick(card.prompt ?? card.title),
              child: Container(
                padding: const EdgeInsets.all(S.x4),
                decoration: BoxDecoration(
                  color: p.card,
                  borderRadius: R.rLg,
                  border: Border.all(color: p.line),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: p.wash(_toneColor(card.tone)),
                        shape: BoxShape.circle,
                      ),
                      child: HealthIcon(
                        _iconFor(card.icon),
                        size: 20,
                        color: p.on(_toneColor(card.tone)),
                      ),
                    ),
                    const SizedBox(width: S.x3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            card.title,
                            style: F.body.copyWith(
                              color: p.ink,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          // At large text the value moves under the title: a
                          // trailing figure at 3x pushes the row off screen.
                          if (card.value != null && stacked)
                            Text(
                              card.value!,
                              style: F.body.copyWith(
                                color: p.on(_toneColor(card.tone)),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          if (card.body != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                card.body!,
                                style: F.cap.copyWith(
                                  color: p.ink2,
                                  height: 1.35,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (card.value != null && !stacked) ...[
                      const SizedBox(width: S.x2),
                      Text(
                        card.value!,
                        style: F.body.copyWith(
                          color: p.on(_toneColor(card.tone)),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                    const SizedBox(width: S.x2),
                    HealthIcon(
                      LucideIcons.chevronRight,
                      size: 16,
                      color: p.ink3,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
