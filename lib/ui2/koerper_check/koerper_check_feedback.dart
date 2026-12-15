// Körper-Check feedback: "Ich bin krank" / "Fehlalarm" for one night, stored
// on this device. Shown on the detail page and in the expanded card on Today
// (one widget, so both places read and write the same answer).

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../import/garmin_ingest.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import 'koerper_check_view_data.dart';

class KoerperCheckFeedback extends StatefulWidget {
  final KoerperCheckViewData data;
  const KoerperCheckFeedback({super.key, required this.data});
  @override
  State<KoerperCheckFeedback> createState() => _KoerperCheckFeedbackState();
}

class _KoerperCheckFeedbackState extends State<KoerperCheckFeedback> {
  bool? answer;
  bool busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      answer = await GarminIngest.checkFeedback(widget.data.date);
    } catch (_) {
      // Unreadable: start without a previous answer, chips still usable.
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _say(String Function(AppLocalizations l) text) {
    if (!mounted) return;
    final l = AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text(l))));
  }

  Future<void> _save(bool sick) async {
    final app = context.read<AppState>();
    setState(() => busy = true);
    try {
      final next = answer == sick ? null : sick;
      try {
        await GarminIngest.recordCheckFeedback(widget.data.date, next,
            signals: {
              for (final s in widget.data.signals)
                if (s.outside) s.signal.name,
            });
      } catch (_) {
        _say((l) => l.devicesRequestNotSaved);
        return;
      }
      answer = next;
      // The answer is stored. A reprojection that cannot run now (a Garmin
      // sync is already running, or it failed) is no failure to save: the
      // next sync evaluates every night with the answer.
      try {
        await app.reprojectGarminDays();
      } catch (_) {
        _say((l) => l.checkFeedbackSavedLater);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));
    return Padding(
      padding: const EdgeInsets.only(top: S.x4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: S.x2, children: [
          for (final sick in [true, false])
            if (sick || answer == false || widget.data.signals.any((s) => s.outside))
              ChoiceChip(label: Text(sick ? l.checkSickLocal : l.checkFalseLocal),
                selected: answer == sick, onSelected: busy ? null : (_) => _save(sick)),
        ]),
        Text(l.checkLocalNote, style: F.cap.copyWith(color: P.of(context).ink2)),
      ]),
    );
  }
}
