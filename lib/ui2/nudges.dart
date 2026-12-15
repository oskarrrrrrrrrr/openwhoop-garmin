// Soft, dismissible community asks — never a blocking dialog, never sticky.
// Two independent nudges (join Discord / support the project on GitHub
// Sponsors), each shown at most once per cooldown and never again once the
// user says so, via the same `Prefs` facade every other one-time UI flag
// uses. Show one request at a time; each keeps its own cooldown.

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../l10n/app_localizations.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import '../state/prefs.dart';
import 'ui2.dart';

enum _Ask { discord, donate }

/// Home renders one of these per eligible ask, right under the rings.
class CommunityNudge extends StatefulWidget {
  const CommunityNudge({super.key});

  /// Gallery view without touching the actual dismissal or cooldown state.
  static Widget preview() => ExcludeFocus(
    child: IgnorePointer(
      child: _AskCard(_Ask.discord, onSnooze: (_) {}, onSilence: (_) {}),
    ),
  );

  @override
  State<CommunityNudge> createState() => _CommunityNudgeState();
}

class _CommunityNudgeState extends State<CommunityNudge> {
  // Two weeks between reappearances of a snoozed ask — long enough that it
  // never reads as nagging, short enough it is not gone for good on a tap
  // that was just a slip.
  static const _cooldownMs = 14 * 24 * 60 * 60 * 1000;

  static String _dismissedKey(_Ask a) => 'nudge.${a.name}.dismissed';
  static String _lastShownKey(_Ask a) => 'nudge.${a.name}.last_shown_ms';

  static bool _eligible(_Ask a) {
    // Developer mode is someone deliberately testing the app, not a real
    // reader being nagged — silencing or a cooldown here would just make
    // this unreachable on every build after the first tap.
    if (Prefs.getBool(Prefs.devMode, false)) return true;
    if (Prefs.getBool(_dismissedKey(a), false)) return false;
    final last = Prefs.getInt(_lastShownKey(a), 0);
    return DateTime.now().millisecondsSinceEpoch - last > _cooldownMs;
  }

  // Discord above the sponsor ask when both are due — joining a community
  // is a smaller thing to ask for than money.
  late List<_Ask> _asks;

  @override
  void initState() {
    super.initState();
    _asks = [for (final a in _Ask.values) if (_eligible(a)) a];
    // Mark each shown ask as seen NOW, not only on snooze/silence — otherwise
    // the cooldown never actually starts and leaving Home without tapping
    // anything shows the same ask again on the very next rebuild.
    _recordVisibleAsk();
  }

  void _recordVisibleAsk() {
    if (_asks.isNotEmpty) {
      Prefs.setInt(_lastShownKey(_asks.first), DateTime.now().millisecondsSinceEpoch);
    }
  }

  void _snooze(_Ask a) {
    Prefs.setInt(_lastShownKey(a), DateTime.now().millisecondsSinceEpoch);
    _hide(a);
  }

  void _silence(_Ask a) {
    Prefs.setBool(_dismissedKey(a), true);
    _hide(a);
  }

  void _hide(_Ask a) {
    // The card's CTA awaits open3rdPartyLink before calling this — if the
    // widget tree was torn down while that was in flight, setState here
    // would throw after dispose.
    if (!mounted) return;
    // Dev mode ignores its own dismissal/cooldown (see _eligible) — writing
    // it above is harmless, but re-adding it here is what testing it needs.
    final devMode = Prefs.getBool(Prefs.devMode, false);
    setState(() {
      if (devMode) {
        _asks.remove(a);
        _asks.add(a);
      } else {
        _asks.clear();
      }
    });
    _recordVisibleAsk();
  }

  @override
  Widget build(BuildContext c) => Column(
      children: [if (_asks.isNotEmpty) _AskCard(_asks.first, onSnooze: _snooze, onSilence: _silence)]);
}

class _AskCard extends StatelessWidget {
  final _Ask ask;
  final void Function(_Ask) onSnooze, onSilence;

  const _AskCard(this.ask, {required this.onSnooze, required this.onSilence});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final (glyph, color, title, body, cta, url) = switch (ask) {
      _Ask.discord => (
          brandGlyph('assets/icons/discord.svg'),
          C.indigo,
          l?.nudgeDiscordTitle ?? 'Come say hi',
          l?.nudgeDiscordBody ??
              'Other OpenStrap users hang out on Discord — bugs, ideas, and '
                  'people running the same band as you.',
          l?.nudgeDiscordCta ?? 'Join Discord',
          kDiscordUrl,
        ),
      _Ask.donate => (
          (Color tint) =>
              HealthIcon(LucideIcons.heartHandshake, size: 16, color: tint),
          C.pink,
          l?.nudgeDonateTitle ?? 'Enjoying OpenStrap?',
          l?.nudgeDonateBody ??
              'It is a free, open-source project with no subscription. '
                  'Sponsoring keeps it maintained.',
          l?.nudgeDonateCta ?? 'Support the project',
          kSponsorUrl,
        ),
    };

    return Padding(
      padding: const EdgeInsets.only(top: S.x5),
      child: Surface(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            RowGlyph(glyph(p.ink)),
            const SizedBox(width: S.x3),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: F.body.copyWith(
                            color: p.ink, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(body, style: F.over.copyWith(color: p.ink3)),
                  ]),
            ),
          ]),
          const SizedBox(height: S.x3),
          BigButton(cta,
              icon: LucideIcons.externalLink,
              color: color,
              soft: true,
              onTap: () async {
                // Only silence permanently once the link actually opened —
                // a failed launch (no app registered, no browser default)
                // should not look "acted on".
                if (await open3rdPartyLink(url)) {
                  onSilence(ask);
                } else {
                  onSnooze(ask);
                }
              }),
          const SizedBox(height: S.x2),
          Wrap(spacing: S.x2, runSpacing: S.x3, children: [
            TextButton(
              onPressed: () => onSnooze(ask),
              child: Text(l?.nudgeNotNow ?? 'Hide for 14 days'),
            ),
            TextButton(
              onPressed: () => onSilence(ask),
              child: Text(l?.nudgeDontShowAgain ?? "Don't show this again"),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// One-time notice that anonymous diagnostics are on by default. Shown once per
/// install while diagnostics are still on; "Got it" or "Turn off" ends it.
class TelemetryNotice extends StatefulWidget {
  /// Gallery only: render regardless of consent and dismissal.
  final bool always;
  const TelemetryNotice({super.key, this.always = false});

  @override
  State<TelemetryNotice> createState() => _TelemetryNoticeState();
}

class _TelemetryNoticeState extends State<TelemetryNotice> {
  static const _seenKey = 'nudge.telemetry.dismissed';
  bool _seen = Prefs.getBool(_seenKey, false);
  bool _turningOff = false;
  bool _saveFailed = false; // keeps the card (and its retry) up after a failed save

  // No AppState above (tests, previews) means nothing to disclose.
  static bool _consentOn(BuildContext c) {
    try {
      return c.select<AppState, bool>((a) => a.telemetryConsent);
    } on ProviderNotFoundException {
      return false;
    }
  }

  void _done() {
    Prefs.setBool(_seenKey, true);
    setState(() => _seen = true);
  }

  Future<void> _turnOff() async {
    if (_turningOff) return;
    final app = context.read<AppState>();
    setState(() => _turningOff = true);
    try {
      await app.setTelemetryConsent(false);
      if (mounted) _done();
    } catch (_) {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _turningOff = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    if (!widget.always && (_seen || (!_turningOff && !_saveFailed && !_consentOn(c)))) {
      return const SizedBox.shrink();
    }
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    return Padding(
      padding: const EdgeInsets.only(top: S.x5, bottom: S.x3),
      // A plain grouped card with two text actions, as iOS words a one-time
      // privacy notice — no tinted panel, no stacked full-width buttons.
      child: Surface(
        elevation: 0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _saveFailed
                  ? (l?.settingsCrashReportsRowTitle ?? 'Crash reports')
                  : (l?.diagnosticsActive ?? 'Diagnostics are on'),
              style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: S.x2),
            Text(
              l?.settingsCrashReportsRowSub ??
                  'Crash reports and usage counts, tied to a random install ID. No health data',
              style: F.subhead.copyWith(color: p.ink2),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              collapsedShape: const Border(),
              title: Text(l?.settingsCrashReportsRowTitle ?? 'Crash reports',
                  style: F.body.copyWith(color: p.on(C.blue))),
              children: [
                Text(l?.diagnosticsDetails ??
                    'To diagnose technical problems, Firebase receives the phone model, OS and app versions, battery levels, band connection status and performance timings.'),
              ],
            ),
            if (_saveFailed)
              Semantics(
                liveRegion: true,
                child: Text(l?.diagnosticsSaveFailed ??
                    'Diagnostics are off for this session. Try turning them off again to save the setting.'),
              ),
            Divider(height: 1, color: p.line),
            // Side by side while both labels fit on one line each; stacked
            // and centred as soon as they do not (large Dynamic Type, a long
            // translation). A label never wraps inside its button.
            OverflowBar(
              key: const ValueKey('diagnostics-actions'),
              alignment: MainAxisAlignment.spaceEvenly,
              overflowAlignment: OverflowBarAlignment.center,
              children: [
                TextButton(
                  key: const ValueKey('diagnostics-turn-off'),
                  style: TextButton.styleFrom(minimumSize: const Size(S.tap, S.tap)),
                  onPressed: _turningOff ? null : _turnOff,
                  child: _turningOff
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator.adaptive(strokeWidth: 2))
                      : Text(l?.diagnosticsTurnOff ?? 'Turn off',
                          textAlign: TextAlign.center,
                          style: F.body.copyWith(color: p.on(C.red))),
                ),
                if (!_saveFailed && !_turningOff)
                  TextButton(
                    key: const ValueKey('diagnostics-keep-on'),
                    style: TextButton.styleFrom(minimumSize: const Size(S.tap, S.tap)),
                    onPressed: _done,
                    child: Text(l?.diagnosticsKeepOn ?? 'Keep on',
                        textAlign: TextAlign.center,
                        style: F.body.copyWith(
                            color: p.on(C.blue), fontWeight: FontWeight.w600)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
