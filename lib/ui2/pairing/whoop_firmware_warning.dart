import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../l10n/app_localizations.dart';
import '../ui2.dart';

/// Shared by the connection picker and WHOOP pairing, including retries.
/// Keep this advisory: a firmware number alone cannot prove a band is locked.
class WhoopFirmwareWarning extends StatelessWidget {
  const WhoopFirmwareWarning({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = P.of(context);
    final l = AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    final tile = ExpansionTile(
      // In the expanded-size card the explicit warning and its border leave
      // the leading column free for the firmware and pairing instructions.
      leading: !compact && bigText(context)
          ? null
          : HealthIcon(LucideIcons.triangleAlert, color: p.on(C.orange)),
      tilePadding: const EdgeInsets.symmetric(horizontal: S.x3),
      childrenPadding: const EdgeInsets.fromLTRB(S.x3, 0, S.x3, S.x3),
      title: Text(compact ? l.whoopFirmwareQuickWarning : l.whoopFirmwareWarningTitle,
          style: (compact ? F.cap : F.body).copyWith(color: p.ink, fontWeight: FontWeight.w600)),
      subtitle: compact ? null : Text(l.whoopFirmwareWarningAction,
          style: F.cap.copyWith(color: p.ink2)),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact)
          Text(l.whoopFirmwareWarningAction, style: F.body.copyWith(color: p.ink)),
        for (final paragraph in l.whoopFirmwareWarningDetails.split('\n\n'))
          Padding(
            padding: const EdgeInsets.only(top: S.x2),
            child: Text(paragraph, style: F.body.copyWith(color: p.ink2)),
          ),
      ],
    );
    if (compact) return tile;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.wash(C.orange),
        border: Border.all(color: p.on(C.orange)),
        borderRadius: R.rLg,
      ),
      child: Material(type: MaterialType.transparency, child: tile),
    );
  }
}
