// The coach's morning briefing on "Heute": the text plus 2-3 chips that open
// the coach with the briefing's compact facts as context. Design tokens only
// (P/F/S/R), so it follows dark mode, high contrast and large text.

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../ai/morning_briefing.dart';
import '../../l10n/app_localizations.dart';
import '../grammar.dart';
import '../theme.dart';
import 'coach.dart' show kCoachAccent;

class MorningBriefingCard extends StatelessWidget {
  final MorningBriefing briefing;

  /// Opens the coach with [prompt] (briefing text + facts already appended).
  final void Function(String prompt) onAsk;

  const MorningBriefingCard(
      {super.key, required this.briefing, required this.onAsk});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final chips = <(String, String)>[
      (l?.morningBriefingWhy ?? 'Why?',
          l?.morningBriefingWhyPrompt ?? 'Why does my morning briefing say this?'),
      (l?.morningBriefingPlan ?? 'Plan for today',
          l?.morningBriefingPlanPrompt ?? 'Make me a concrete plan for today.'),
      (l?.morningBriefingAsk ?? 'Ask the coach',
          l?.morningBriefingAskPrompt ?? "Let's talk about my morning briefing."),
    ];
    return Surface(
      elevation: 2,
      semanticLabel: null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(LucideIcons.sunrise, size: 18, color: kCoachAccent),
            const SizedBox(width: S.x2),
            Expanded(
              child: Text(l?.morningBriefingTitle ?? 'Morning briefing',
                  style: F.subhead.copyWith(color: p.ink)),
            ),
            if (briefing.source == MorningBriefingSource.rules)
              Flexible(
                child: Text(
                  l?.morningBriefingRulesBadge ?? 'From your data',
                  key: const ValueKey('morningBriefingRulesBadge'),
                  style: F.cap.copyWith(color: p.ink3),
                  textAlign: TextAlign.end,
                ),
              ),
          ]),
          const SizedBox(height: S.x3),
          Text(briefing.text, style: F.body.copyWith(color: p.ink)),
          const SizedBox(height: S.x3),
          Wrap(
            spacing: S.x2,
            runSpacing: S.x2,
            children: [
              for (final (label, prompt) in chips)
                ActionChip(
                  label: Text(label),
                  labelStyle: F.cap.copyWith(color: kCoachAccent),
                  side: BorderSide(color: kCoachAccent.withValues(alpha: .4)),
                  shape: const StadiumBorder(),
                  onPressed: () => onAsk(briefing.coachPrompt(prompt)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
