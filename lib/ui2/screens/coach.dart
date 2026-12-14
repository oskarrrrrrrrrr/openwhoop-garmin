import 'dart:async';
import 'coach_text.dart';
// COACH — the door onto the agentic AI that was already built.
//
// `lib/coach` has had a working tool-calling loop for months: read-only SQL over
// the derived views, figures the app draws natively, and confirmation-gated
// writes. It had no screen, so none of it could run. This is the screen.
//
// Three rules this file keeps:
//
//   1. LOCAL FIRST. The app is zero-egress by design, so the setup screen offers
//      Ollama and LM Studio before it offers anyone's cloud. A cloud key is a
//      deliberate choice, and the screen says what leaving the device means.
//   2. EVERY WRITE IS CONFIRMED. `confirm` is wired to a real dialog carrying
//      the tool's own human-readable summary. There is no path from a tool call
//      to a write that does not pass through it, and a destructive action gets
//      its own wording rather than the same "Confirm" as an add.
//   3. NO SECOND DESIGN SYSTEM. Figures are `CoachFigure` (the app's own
//      painters); everything else is grammar.dart. The one thing that is not is
//      the markdown body, because there is no house widget for prose.

import '../../data/db.dart';
import '../../l10n/display_text.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import '../../coach/coach_apple.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../ai/briefing.dart' show BriefingPeriod, BriefingPeriodLabel, currentBriefingPeriod;
import 'package:url_launcher/url_launcher.dart';
import '../../coach/coach_chatgpt.dart';
import '../../coach/coach_config.dart';
import '../../coach/coach_engine.dart';
import '../../state/app_state.dart';
import '../../theme/theme_switcher.dart' show themedRoute;
import '../ui2.dart';
import 'ai_briefing.dart';
import '../../integrations/oauth_loopback.dart';
import '../../integrations/openrouter.dart';
import 'coach_figures.dart';
import 'coach_interactive_view.dart';
import 'coach_model_sheet.dart';
import '../../coach/coach_voice.dart';
import 'local_coach.dart';
import 'home_screen.dart' show go, pad, repoOf;
import 'journal_compose.dart' show OsTextField;

/// The coach's accent. Not a domain colour: the coach reads across all five.
const Color kCoachAccent = C.blue;

/// Whether the coach has a model behind it — false when there is no
/// [CoachConfig] above us, which is every golden.
///
/// Home shows its sparkles button only when this is true. An icon that opens a
/// setup form nobody asked for is clutter on a screen built around three rings,
/// and the place to go and set the thing up is Profile, with the other
/// settings. [keyUnreadable] counts as configured: the key IS saved, this
/// process just could not read it through a locked keychain, and hiding the
/// button there would tell a configured user their coach had vanished.
bool coachReady(BuildContext c) {
  try {
    final cfg = c.watch<CoachConfig>();
    return cfg.configured || cfg.keyUnreadable;
  } catch (_) {
    return false;
  }
}

/// [coachReady] for an event handler, which must not listen.
///
/// `watch` outside `build` trips a provider assert, and the catch above turns
/// that into a plain "not configured" — so a tap handler asking [coachReady]
/// sends a fully configured user to the setup form every time.
bool coachReadyNow(BuildContext c) {
  try {
    final cfg = c.read<CoachConfig>();
    return cfg.configured || cfg.keyUnreadable;
  } catch (_) {
    return false;
  }
}

/// What the Profile row should say under "AI coach", or null when there is no
/// [CoachConfig] above this context at all.
///
/// Same try/catch as [coachReady] and for the same reason: the golden harness
/// mounts screens without the app's providers, and a throw there is a red test
/// about the harness rather than about the screen. Null and "Not set up" are
/// deliberately the same sentence to the reader — from the row's point of view
/// an unreadable config and an unset one both mean the setup form is what the
/// tap should open.
String? coachSubtitle(BuildContext c) {
  try {
    final cfg = c.watch<CoachConfig>();
    return cfg.configured
        ? cfg.model
        : (AppLocalizations.of(c)?.coachNotSetUp ?? 'Not set up');
  } catch (_) {
    return null;
  }
}

class CoachScreen extends StatefulWidget {
  /// A message to send the moment the engine is up — visibly, as the user's
  /// own turn, so the model runs its tools on it like any other question
  /// (nothing is injected as trusted prose). [startNewSession] opens a fresh
  /// conversation for it first.
  final String? initialMessage;
  final bool startNewSession;

  const CoachScreen({
    super.key,
    this.initialMessage,
    this.startNewSession = false,
  });

  @override
  State<CoachScreen> createState() => _CoachScreenState();
}

enum _CoachActivity { idle, replying, changingChat }

class _CoachScreenState extends State<CoachScreen> {
  CoachEngine? _engine;
  final List<CoachItem> _items = [];
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _busyState = ValueNotifier(_CoachActivity.idle);
  final _voice = CoachVoice();
  bool get _busy => _busyState.value != _CoachActivity.idle;
  String? _status;

  static List<String> _starters(BuildContext c) {
    final l = AppLocalizations.of(c);
    // Apple's on-device model answers from the last two weeks and cannot
    // chart or log, so it is offered only the questions it can answer.
    if (c.watch<CoachConfig>().usesApple) {
      return [
        l?.coachStarterRecovery ?? 'How recovered am I today, and why?',
        l?.coachStarterSleep ?? 'How has my sleep been this week?',
      ];
    }
    return [
      l?.coachStarterRecovery ?? 'How recovered am I today, and why?',
      l?.coachStarterHrvChart ?? 'Chart my HRV over the last month',
      l?.coachStarterSleep ?? 'How has my sleep been this week?',
      l?.coachStarterAteYesterday ?? 'What did I eat yesterday?',
      l?.coachStarterLogWater ?? 'Log 500 ml of water for today',
      l?.coachStarterLogRun ?? 'I ran for 40 minutes this morning — log it',
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initEngine());
  }

  Future<void> _initEngine() async {
    if (!mounted) return;
    final repo = repoOf(context);
    if (repo == null) return;
    // A local count of coach opens; leaves the phone only inside a database
    // the user chose to contribute.
    unawaited(LocalDb.bumpUsageCounter('coach_open'));
    final app = context.read<AppState>();
    final cfg = context.read<CoachConfig>();
    final engine = CoachEngine(
      config: cfg,
      api: repo,
      storageKey: (app.user?['id'] ?? 'local').toString(),
    );
    await engine.restore();
    if (!mounted) {
      engine.dispose();
      return;
    }
    if (widget.startNewSession) engine.newSession();
    setState(() {
      _engine = engine;
      _items
        ..clear()
        ..addAll(engine.transcript);
      _animateFrom = _items.length;
      _animated.clear();
    });
    _scrollDown();
    final first = widget.initialMessage;
    if (first != null && first.trim().isNotEmpty && !_sentInitial) {
      _sentInitial = true;
      await _send(first);
    }
  }

  bool _sentInitial = false;

  @override
  void dispose() {
    _busyState.dispose();
    _voice.dispose();
    _input.dispose();
    _scroll.dispose();
    // Not `_engine?.dispose()`: a `send` can still be in flight (a local
    // model's first response can take minutes), and closing the shared HTTP
    // client out from under it aborts the request instead of letting it land.
    // `requestDispose` defers the actual close until `send`'s own `finally`
    // sees it — see coach_engine.dart.
    _engine?.requestDispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    final t = text.trim();
    final engine = _engine;
    if (t.isEmpty || _busy || engine == null) return;
    _input.clear();
    setState(() => _busyState.value = _CoachActivity.replying);
    // Read before the await: `send` can outlive this screen.
    final app = context.read<AppState>();
    var wrote = false;
    try {
      // `send` can block for up to 120 s, so every callback below can land after
      // the user has popped the screen.
      await engine.send(
        t,
        onItem: (it) {
          if (!mounted) return;
          setState(() => _items.add(it));
          _scrollDown();
        },
        onStatus: (s) {
          if (mounted) setState(() => _status = s);
        },
        confirm: (req) async {
          if (!mounted) return false;
          final ok = await _confirm(req);
          if (ok) wrote = true;
          return ok;
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _items.add(
            CoachItem.error(
              e is CoachException
                  ? e.message
                  : (AppLocalizations.of(context)?.coachSomethingWrong('$e') ??
                      'Something went wrong: $e'),
            ),
          );
        });
      }
    } finally {
      // Unlocked only once the save is done: the menu's new / open / delete
      // change the engine's open chat, and the save is still reading it.
      try {
        await engine.persist(); // survive reopen
      } finally {
        if (mounted) {
          setState(() {
            _busyState.value = _CoachActivity.idle;
            _status = null;
          });
        }
      }
      // A confirmed write can change what the reminders should say — a dose
      // marked or added, a day rated — and they are armed ahead of time.
      if (wrote) await app.refreshAiReminders();
      _scrollDown();
    }
  }

  /// THE write gate. Every action tool routes through here, and the dialog
  /// carries the tool's own summary rather than a generic "the AI wants to do
  /// something" — a confirmation that does not say what it confirms is a tap
  /// target, not consent.
  Future<bool> _confirm(ActionRequest req) async {
    final destructive = req.tool.startsWith('delete_');
    final p = P.of(context);
    final l = AppLocalizations.of(context);
    final ok = await showHealthDialog<bool>(
      context: context,
      builder: (d) => healthAlert(
        backgroundColor: p.card,
        title: Text(
          uiText(context, req.title),
          style: F.head.copyWith(color: p.ink),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              coachActionSummary(context, req),
              style: F.body.copyWith(color: p.ink2, height: 1.4),
            ),
            const SizedBox(height: S.x3),
            Text(
              destructive
                  ? (l?.coachDestructiveWarning ??
                      'This removes data from this device and cannot be undone.')
                  : (l?.coachSafeWarning ?? 'Nothing is written until you tap below.'),
              style: F.cap.copyWith(color: p.ink3),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(d).pop(false),
            child: Text(l?.actionCancel ?? 'Cancel', style: F.body.copyWith(color: p.ink2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(d).pop(true),
            child: Text(
              destructive ? (l?.coachDeleteIt ?? 'Delete it') : (l?.coachSaveIt ?? 'Save it'),
              style: F.body.copyWith(
                color: p.on(destructive ? C.red : kCoachAccent),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  // Switching or clearing the session while a reply is in flight would hand
  // the engine's live history and transcript to another chat: `send` keeps
  // appending its tool calls and answer to them, and the `persist()` in
  // `_send`'s finally writes them under whichever session is current then,
  // so the reply lands in the wrong chat and the question is lost.
  void _newChat() {
    if (_busy) return;
    _engine?.newSession();
    setState(() {
      _items.clear();
      _animateFrom = 0;
      _animated.clear();
    });
  }

  // Opening or deleting a chat swaps the engine's open chat, so the composer
  // stays locked until that is done, the same way the menu does during a send.
  Future<void> _sessionChange(Future<void> Function() change) async {
    setState(() => _busyState.value = _CoachActivity.changingChat);
    try {
      await change();
    } finally {
      if (mounted) setState(() => _busyState.value = _CoachActivity.idle);
    }
  }

  Future<void> _openSession(String id) async {
    if (_busy) return;
    final engine = _engine;
    if (engine == null) return;
    await _sessionChange(() => engine.openSession(id));
    if (!mounted) return;
    setState(() {
      _items
        ..clear()
        ..addAll(engine.transcript);
      _animateFrom = _items.length;
      _animated.clear();
    });
    _scrollDown();
  }

  void _scrollDown() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: motion(context, Motion.slow),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _settings() async {
    if (_busy) return;
    final cfg = context.read<CoachConfig>();
    final previous = (cfg.apiBase, cfg.usesChatGpt, cfg.chatgpt.session?.sub);
    await Navigator.of(context).push(
      themedRoute<void>((_) => const CoachSetup(), name: 'CoachSetup'),
    );
    if (!mounted) return;
    // Do not continue a chat containing health data at a different provider.
    if (previous != (cfg.apiBase, cfg.usesChatGpt, cfg.chatgpt.session?.sub)) {
      _newChat();
    }
  }

  Future<void> _menu() async {
    final engine = _engine;
    final p = P.of(context);
    final l = AppLocalizations.of(context);
    // The menu is a separate route; listen through persistence so its rows
    // become available when the reply is safely stored, even while open.
    await showHealthSheet<void>(
      context: context,
      backgroundColor: p.card,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ValueListenableBuilder<_CoachActivity>(
          valueListenable: _busyState,
          builder: (sheet, activity, _) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(S.x4, 0, S.x4, S.x4),
            children: [
              _MenuRow(
                LucideIcons.plus,
                l?.coachNewChat ?? 'New chat',
                onTap: activity != _CoachActivity.idle
                    ? null
                    : () {
                        Navigator.of(sheet).pop();
                        _newChat();
                      },
              ),
              _MenuRow(
                LucideIcons.sunrise,
                l?.supplementMorningBriefing0da62b ?? 'Morning briefing',
                onTap: () {
                  Navigator.of(sheet).pop();
                  go(context, const AiBriefingScreen(period: BriefingPeriod.morning));
                },
              ),
              _MenuRow(
                LucideIcons.settings,
                l?.coachSetupNavTitle ?? 'AI settings',
                onTap: activity != _CoachActivity.idle
                    ? null
                    : () {
                        Navigator.of(sheet).pop();
                        _settings();
                      },
              ),
              _MenuRow(
                LucideIcons.database,
                Localizations.localeOf(sheet).languageCode == 'de'
                    ? 'Lokaler Coach'
                    : 'Local coach',
                onTap: () {
                  Navigator.of(sheet).pop();
                  go(context, localCoachScreen(onSetup: () {
                    Navigator.of(context).pop();
                    _settings();
                  }));
                },
              ),
              if (currentBriefingPeriod(DateTime.now()) == BriefingPeriod.evening)
                _MenuRow(
                  LucideIcons.fileText,
                  uiText(sheet, BriefingPeriod.evening.title),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    go(context, const AiBriefingScreen(period: BriefingPeriod.evening));
                  },
                ),
              if (activity == _CoachActivity.changingChat)
                const Center(child: CircularProgressIndicator.adaptive())
              else if (engine != null) ...[
                const SizedBox(height: S.x4),
                Text(
                  l?.coachPastChats ?? 'PAST CHATS',
                  style: F.over.copyWith(color: p.ink3),
                ),
                const SizedBox(height: S.x2),
                FutureBuilder<List<CoachSessionMeta>>(
                  future: engine.listSessions(),
                  builder: (_, snap) {
                    if (!snap.hasData && snap.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator.adaptive());
                    }
                    final list = snap.data ?? const <CoachSessionMeta>[];
                    if (list.isEmpty) {
                      return Text(
                        l?.coachNoChatsYet ??
                            'Nothing yet — this is your first conversation.',
                        style: F.cap.copyWith(color: p.ink3),
                      );
                    }
                    return CoachChatList(
                      sessions: list.take(20).toList(),
                      locked: activity == _CoachActivity.replying,
                      onOpen: (id) {
                        if (_busy) return;
                        Navigator.of(sheet).pop();
                        _openSession(id);
                      },
                      onDelete: (id) async {
                        if (_busy) return;
                        final wasOpen = id == engine.sessionId;
                        await _sessionChange(() => engine.deleteSession(id));
                        if (wasOpen && mounted) setState(_items.clear);
                      },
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

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final cfg = c.watch<CoachConfig>();
    if (!cfg.configured && !cfg.keyUnreadable) {
      return localCoachScreen(onSetup: _settings);
    }
    final ready = cfg.configured && !cfg.keyUnreadable && _engine != null;
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _header(c, p, cfg),
            Expanded(
              child: AnimatedSwitcher(
                duration: motion(c, Motion.slow),
                switchInCurve: Curves.easeOutCubic,
                child: KeyedSubtree(
                  key: ValueKey(_items.isEmpty),
                  child: _body(c, p, cfg),
                ),
              ),
            ),
            if (ready)
              SafeArea(top: false, child: _composer(c, p)),
          ],
        ),
      ),
    );
  }

  bool get _de => Localizations.localeOf(context).languageCode == 'de';

  String? _effortLabel(CoachConfig cfg) =>
      switch (cfg.supportsReasoningEffort ? cfg.reasoningEffort : null) {
        'low' => _de ? 'Schnell' : 'Fast',
        'medium' => 'Standard',
        'high' => _de ? 'Gründlich' : 'Thorough',
        _ => null,
      };

  /// ChatGPT-style top bar: the model is the title and opens the picker.
  Widget _header(BuildContext c, P p, CoachConfig cfg) {
    final l = AppLocalizations.of(c);
    final canPop = Navigator.of(c).canPop();
    final effort = _effortLabel(cfg);
    Widget icon(IconData i, String label, VoidCallback? onTap) => Pressable(
          semanticLabel: label,
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(child: HealthIcon(i, size: 22, color: onTap == null ? p.ink3 : p.ink)),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(S.x2, S.x1, S.x2, S.x1),
      child: Row(
        children: [
          if (canPop)
            icon(LucideIcons.chevronLeft, _de ? 'Zurück' : 'Back', () => Navigator.of(c).maybePop())
          else
            icon(LucideIcons.history, l?.coachMenuSemantic ?? 'Chat history', _busy ? null : _menu),
          Expanded(
            child: Center(
              child: Pressable(
                semanticLabel: _de ? 'Modell wählen' : 'Choose model',
                onTap: _busy || !cfg.configured
                    ? null
                    : () => showCoachModelSheet(context, onMoreSettings: _settings),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              cfg.model,
                              overflow: TextOverflow.ellipsis,
                              style: F.subhead.copyWith(color: p.ink, fontWeight: FontWeight.w700),
                            ),
                          ),
                          const SizedBox(width: 4),
                          HealthIcon(LucideIcons.chevronDown, size: 16, color: p.ink3),
                        ],
                      ),
                      Text(
                        [
                          l?.coachNavTitle ?? 'Coach',
                          if (cfg.usesChatGpt) 'ChatGPT',
                          ?effort,
                        ].join(' · '),
                        style: F.cap.copyWith(color: p.ink3),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (canPop) icon(LucideIcons.history, l?.coachMenuSemantic ?? 'Chat history', _busy ? null : _menu),
          icon(LucideIcons.squarePen, l?.coachNewChat ?? 'New chat',
              _busy || _items.isEmpty ? null : _newChat),
        ],
      ),
    );
  }

  Widget _body(BuildContext c, P p, CoachConfig cfg) {
    final l = AppLocalizations.of(c);
    // The key IS saved, this process just could not read it. Showing the setup
    // wall here would tell the user their key is gone and invite them to paste
    // it again.
    if (cfg.keyUnreadable) {
      return ListView(
        padding: pad,
        children: [
          const SizedBox(height: S.x4),
          StatusCard(
            l?.coachKeyStillSavedTitle ?? 'Your key is still saved',
            l?.coachKeyStillSavedBody ??
                'It could not be read from the keychain this time, which happens '
                    'when the app is woken while the phone is locked.',
            fix: l?.coachTryAgainFix ?? 'Try again',
            icon: LucideIcons.lock,
            onFix: () async {
              await cfg.refreshKeyOnResume();
              if (mounted) setState(() {});
            },
          ),
        ],
      );
    }
    if (_engine == null) {
      if (repoOf(c) != null) {
        return const Center(child: CircularProgressIndicator.adaptive());
      }
      final de = Localizations.localeOf(c).languageCode == 'de';
      return ListView(
        padding: pad,
        children: [
          const SizedBox(height: S.x4),
          StatusCard(
            de ? 'Lokale Daten nicht verfügbar' : 'Local data unavailable',
            de
                ? 'Der Datenspeicher ist noch nicht bereit. Versuche es erneut.'
                : 'The local data store is not ready yet. Try again.',
            fix: l?.coachTryAgainFix ?? 'Try again',
            onFix: _initEngine,
            icon: LucideIcons.database,
          ),
        ],
      );
    }
    if (_items.isEmpty) return _emptyState(c, p, cfg);
    final showTyping = _busyState.value == _CoachActivity.replying;
    return ListView.builder(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(S.x4, S.x3, S.x4, S.x4),
      itemCount: _items.length + (showTyping ? 1 : 0),
      itemBuilder: (_, i) {
        if (i == _items.length) {
          return _TypingIndicator(
            status: _status == null
                ? null
                : coachPresentationText(AppLocalizations.of(context), _status!),
          );
        }
        final animate = i >= _animateFrom && _animated.add(i);
        final bubble = _Bubble(
          item: _items[i],
          onSettings: _busy ? null : _settings,
          onModel: _busy ? null : () => showCoachModelSheet(context, onMoreSettings: _settings),
          // Only the latest turn's options stay live; older ones are history.
          onPick: _busy || _items.skip(i + 1).any((it) => it.kind == CoachItemKind.user)
              ? null
              : _send,
        );
        return animate ? _Appear(child: bubble) : bubble;
      },
    );
  }

  /// Items restored from disk are shown as-is; only new ones animate in.
  int _animateFrom = 0;
  final Set<int> _animated = {};

  Widget _emptyState(BuildContext c, P p, CoachConfig cfg) {
    final de = _de;
    final starters = _starters(c);
    final cards = <({IconData icon, Color color, String title, String prompt})>[
      (
        icon: LucideIcons.batteryCharging,
        color: C.green,
        title: de ? 'Erholung heute' : 'Recovery today',
        prompt: starters[0],
      ),
      if (starters.length > 2)
        (
          icon: LucideIcons.chartLine,
          color: C.purple,
          title: de ? 'HRV-Trend' : 'HRV trend',
          prompt: starters[1],
        ),
      (
        icon: LucideIcons.moon,
        color: C.indigo,
        title: de ? 'Schlaf der Woche' : 'Sleep this week',
        prompt: starters.length > 2 ? starters[2] : starters[1],
      ),
      if (starters.length > 3)
        (
          icon: LucideIcons.utensils,
          color: C.orange,
          title: de ? 'Ernährung' : 'Nutrition',
          prompt: starters[3],
        ),
    ];
    final quick = starters.length > 4 ? starters.sublist(4) : const <String>[];
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(S.x5, S.x5, S.x5, S.x4),
      children: [
        const Center(child: _CoachOrb()),
        const SizedBox(height: S.x5),
        Text(
          de ? 'Was möchtest du wissen?' : 'What would you like to know?',
          textAlign: TextAlign.center,
          style: F.t2.copyWith(color: p.ink),
        ),
        const SizedBox(height: S.x2),
        Text(
          de
              ? 'Ich kenne deinen Schlaf, deine Erholung, dein Training und deine Ernährung.'
              : 'I know your sleep, recovery, training and nutrition.',
          textAlign: TextAlign.center,
          style: F.body.copyWith(color: p.ink2),
        ),
        const SizedBox(height: S.x6),
        // Two cards per row, each row as tall as its taller card: a fixed
        // aspect ratio clipped the text at large type sizes.
        for (var r = 0; r < cards.length; r += 2)
          Padding(
            padding: EdgeInsets.only(top: r == 0 ? 0 : S.x3),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = r; i < r + 2; i++) ...[
                    if (i > r) const SizedBox(width: S.x3),
                    Expanded(
                      child: i < cards.length
                          ? _Appear(
                              delay: Motion.stagger * i,
                              child: _StarterCard(
                                icon: cards[i].icon,
                                color: cards[i].color,
                                title: cards[i].title,
                                prompt: cards[i].prompt,
                                onTap: () => _send(cards[i].prompt),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          ),
        const SizedBox(height: S.x3),
        _Appear(
          delay: Motion.stagger * cards.length,
          child: _StarterCard(
            icon: LucideIcons.sunrise,
            color: C.yellow,
            title: AppLocalizations.of(c)?.supplementMorningBriefing0da62b ?? 'Morning briefing',
            prompt: de ? 'Dein Tag auf einen Blick' : 'Your day at a glance',
            wide: true,
            onTap: () => go(c, const AiBriefingScreen(period: BriefingPeriod.morning)),
          ),
        ),
        if (quick.isNotEmpty) ...[
          const SizedBox(height: S.x5),
          Wrap(
            spacing: S.x2,
            runSpacing: S.x2,
            alignment: WrapAlignment.center,
            children: [
              for (final q in quick)
                Pressable(
                  semanticLabel: q,
                  onTap: () => _send(q),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: S.x4, vertical: 10),
                    decoration: BoxDecoration(
                      borderRadius: R.rPill,
                      border: Border.all(color: p.line),
                    ),
                    child: Text(q, style: F.cap.copyWith(color: p.ink2)),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _toggleVoice() async {
    final voice = _voice;
    if (voice.listening) {
      await voice.stop();
      return;
    }
    FocusScope.of(context).unfocus();
    final before = _input.text.trim();
    final ok = await voice.start(
      languageCode: Localizations.localeOf(context).languageCode,
      onText: (t) {
        final text = before.isEmpty ? t : '$before $t';
        _input.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      },
    );
    if (!ok && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_de
            ? 'Spracheingabe nicht verfügbar. Erlaube Mikrofon und Spracherkennung in den iOS-Einstellungen.'
            : 'Voice input unavailable. Allow microphone and speech recognition in Settings.'),
      ));
    }
  }

  Widget _composer(BuildContext c, P p) {
    final l = AppLocalizations.of(c);
    return Padding(
      padding: const EdgeInsets.fromLTRB(S.x3, S.x2, S.x3, S.x3),
      child: ListenableBuilder(
        listenable: Listenable.merge([_input, _voice, _busyState]),
        builder: (c, _) {
          final listening = _voice.listening;
          final hasText = _input.text.trim().isNotEmpty;
          return AnimatedContainer(
            duration: motion(c, Motion.base),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.fromLTRB(S.x4, 4, 5, 4),
            decoration: BoxDecoration(
              color: p.card,
              borderRadius: R.rXxl,
              border: Border.all(
                color: listening ? p.on(kCoachAccent).withValues(alpha: .6) : p.line,
              ),
              boxShadow: p.el(2),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: listening && !hasText
                        ? _Waveform(voice: _voice, label: _de ? 'Ich höre zu …' : 'Listening …')
                        : Semantics(
                            label: l?.coachAskLabel ?? 'Ask the coach',
                            textField: true,
                            child: TextField(
                              onTapOutside: (_) => FocusScope.of(c).unfocus(),
                              controller: _input,
                              minLines: 1,
                              maxLines: 6,
                              enabled: !_busy,
                              style: F.body.copyWith(color: p.ink, height: 1.35),
                              cursorColor: p.on(kCoachAccent),
                              textCapitalization: TextCapitalization.sentences,
                              textInputAction: TextInputAction.send,
                              onSubmitted: _busy ? null : _send,
                              decoration: InputDecoration(
                                isCollapsed: true,
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(vertical: 6),
                                hintText: _de ? 'Frag deinen Coach' : 'Ask your coach',
                                hintStyle: F.body.copyWith(color: p.ink3),
                              ),
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 6),
                _RoundButton(
                  icon: listening ? LucideIcons.square : LucideIcons.mic,
                  semanticLabel: listening
                      ? (_de ? 'Aufnahme beenden' : 'Stop dictation')
                      : (_de ? 'Spracheingabe' : 'Dictate'),
                  filled: listening,
                  color: listening ? C.red : null,
                  onTap: _busy ? null : _toggleVoice,
                ),
                AnimatedSize(
                  duration: motion(c, Motion.base),
                  curve: Curves.easeOutCubic,
                  child: hasText || _busy
                      ? Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: _RoundButton(
                            icon: _busy ? LucideIcons.loader : LucideIcons.arrowUp,
                            semanticLabel: l?.coachSendLabel ?? 'Send',
                            filled: true,
                            onTap: _busy || !hasText
                                ? null
                                : () {
                                    _voice.stop();
                                    _send(_input.text);
                                  },
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Fades and lifts a new message into place.
class _Appear extends StatelessWidget {
  final Widget child;
  final Duration delay;
  const _Appear({required this.child, this.delay = Duration.zero});

  @override
  Widget build(BuildContext c) {
    final total = Motion.enter + delay;
    final start = delay.inMilliseconds / total.inMilliseconds;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: motion(c, total),
      builder: (_, t, child) {
        final v = Curves.easeOutCubic.transform(((t - start) / (1 - start)).clamp(0.0, 1.0));
        return Opacity(
          opacity: v,
          child: Transform.translate(offset: Offset(0, 10 * (1 - v)), child: child),
        );
      },
      child: child,
    );
  }
}

/// The coach's mark: a softly breathing gradient orb.
class _CoachOrb extends StatefulWidget {
  const _CoachOrb();
  @override
  State<_CoachOrb> createState() => _CoachOrbState();
}

class _CoachOrbState extends State<_CoachOrb> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: Motion.orb);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    Motion.loop(_c, enabled: Motion.enabled(context), reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => AnimatedBuilder(
        animation: _c,
        builder: (_, _) {
          final t = Curves.easeInOut.transform(_c.value);
          final p = P.of(c);
          return Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                transform: GradientRotation(t * 3.1416),
                colors: const [C.blue, C.purple, C.pink, C.teal, C.blue],
              ),
              boxShadow: [
                BoxShadow(
                  color: C.purple.withValues(alpha: .25 + .2 * t),
                  blurRadius: 24 + 12 * t,
                ),
              ],
            ),
            child: Center(
              child: Icon(LucideIcons.sparkles, color: p.inkOnFill, size: 30),
            ),
          );
        },
      );
}

class _StarterCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String prompt;
  final bool wide;
  final VoidCallback onTap;
  const _StarterCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.prompt,
    required this.onTap,
    this.wide = false,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final badge = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(color: p.wash(color), borderRadius: R.rSm),
      child: Center(child: HealthIcon(icon, size: 19, color: p.on(color))),
    );
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(prompt,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: F.cap.copyWith(color: p.ink3, height: 1.3)),
      ],
    );
    return Pressable(
      semanticLabel: '$title. $prompt',
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(S.x4),
        decoration: BoxDecoration(
          color: p.card,
          borderRadius: R.rLg,
          border: Border.all(color: p.line),
        ),
        child: wide
            ? Row(children: [
                badge,
                const SizedBox(width: S.x3),
                Expanded(child: text),
                HealthIcon(LucideIcons.chevronRight, size: 16, color: p.ink3),
              ])
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [badge, const SizedBox(height: S.x3), text],
              ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String semanticLabel;
  final bool filled;
  final Color? color;
  final VoidCallback? onTap;
  const _RoundButton({
    required this.icon,
    required this.semanticLabel,
    required this.onTap,
    this.filled = false,
    this.color,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final bg = !filled ? Colors.transparent : (color ?? (onTap == null ? p.card2 : p.ink));
    final fg = filled ? (color != null ? p.inkOnFill : (onTap == null ? p.ink3 : p.onInk)) : p.ink2;
    return Pressable(
      semanticLabel: semanticLabel,
      onTap: onTap,
      child: AnimatedContainer(
        duration: motion(c, Motion.base),
        width: 40,
        height: 40,
        decoration: BoxDecoration(shape: BoxShape.circle, color: bg),
        child: Center(
          child: AnimatedSwitcher(
            duration: motion(c, Motion.fast),
            transitionBuilder: (w, a) => ScaleTransition(scale: a, child: w),
            child: HealthIcon(icon, key: ValueKey(icon), size: 19, color: fg),
          ),
        ),
      ),
    );
  }
}

/// Live microphone level while dictating.
class _Waveform extends StatelessWidget {
  final CoachVoice voice;
  final String label;
  const _Waveform({required this.voice, required this.label});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final level = voice.level;
    const bars = 18;
    return SizedBox(
      height: 28,
      child: Row(
        children: [
          for (var i = 0; i < bars; i++)
            AnimatedContainer(
              duration: motion(c, Motion.fast),
              margin: const EdgeInsets.symmetric(horizontal: 1.5),
              width: 3,
              height: 4 + 22 * level * (0.35 + 0.65 * ((i * 7919) % 13) / 12),
              decoration: BoxDecoration(
                color: p.on(kCoachAccent),
                borderRadius: R.rDot,
              ),
            ),
          const SizedBox(width: S.x3),
          Expanded(
            child: Text(label,
                overflow: TextOverflow.ellipsis, style: F.cap.copyWith(color: p.ink3)),
          ),
        ],
      ),
    );
  }
}

/// Three dots and what the coach is doing right now.
class _TypingIndicator extends StatefulWidget {
  final String? status;
  const _TypingIndicator({this.status});
  @override
  State<_TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<_TypingIndicator> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: Motion.typing);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    Motion.loop(_c, enabled: Motion.enabled(context));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Padding(
      padding: const EdgeInsets.only(bottom: S.x4, top: S.x1),
      child: Row(
        children: [
          AnimatedBuilder(
            animation: _c,
            builder: (_, _) => Row(
              children: [
                for (var i = 0; i < 3; i++)
                  Builder(builder: (_) {
                    final t = ((_c.value - i * .15) % 1.0);
                    final up = t < .5 ? Curves.easeOut.transform(t * 2) : Curves.easeIn.transform(2 - t * 2);
                    return Container(
                      margin: const EdgeInsets.only(right: 5),
                      width: 8,
                      height: 8,
                      transform: Matrix4.translationValues(0, -4 * up, 0),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: p.on(kCoachAccent).withValues(alpha: .45 + .55 * up),
                      ),
                    );
                  }),
              ],
            ),
          ),
          if (widget.status != null) ...[
            const SizedBox(width: S.x2),
            Expanded(
              child: AnimatedSwitcher(
                duration: motion(c, Motion.base),
                child: Text(widget.status!,
                    key: ValueKey(widget.status),
                    overflow: TextOverflow.ellipsis,
                    style: F.cap.copyWith(color: p.ink3)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// One transcript entry. The user's turn is a soft bubble; the answer is the
/// page (no card chrome — a card around every answer makes a chat read as a
/// feed); figures keep their own frame.
class _Bubble extends StatelessWidget {
  final CoachItem item;
  final VoidCallback? onSettings;
  final ValueChanged<String>? onPick;
  final VoidCallback? onModel;
  const _Bubble({required this.item, required this.onSettings, this.onPick, this.onModel});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    switch (item.kind) {
      case CoachItemKind.user:
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(bottom: S.x4, left: S.x12),
            padding: const EdgeInsets.symmetric(
              horizontal: S.x4,
              vertical: 10,
            ),
            decoration: BoxDecoration(
              color: p.card2,
              borderRadius: R.rLg,
            ),
            child: Text(
              item.text ?? '',
              style: F.body.copyWith(color: p.ink, height: 1.4),
            ),
          ),
        );
      case CoachItemKind.assistant:
        return Padding(
          padding: const EdgeInsets.only(bottom: S.x4),
          child: CoachAnswerText(
            item.text ?? '',
            style: F.body.copyWith(color: p.ink, height: 1.5),
          ),
        );
      case CoachItemKind.chart:
        return Padding(
          padding: const EdgeInsets.only(bottom: S.x4),
          child: CoachFigure(spec: item.chart!.toJson()),
        );
      case CoachItemKind.render:
        if (isCoachInteractive(item.render)) {
          return CoachInteractive(spec: item.render!, onPick: onPick);
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: S.x4),
          child: CoachFigure(spec: item.render!),
        );
      case CoachItemKind.error:
        return Padding(
          padding: const EdgeInsets.only(bottom: S.x4),
          child: CoachErrorCard(
            item.text ?? '',
            onSettings: onSettings,
            onModel: onModel,
          ),
        );
    }
  }
}

/// A failed coach turn. A plan or rate limit names the model and offers to
/// switch it, since another model on the same plan usually still answers;
/// anything else points at the AI settings.
class CoachErrorCard extends StatelessWidget {
  final String raw;
  final VoidCallback? onSettings;
  final VoidCallback? onModel;
  const CoachErrorCard(this.raw, {super.key, this.onSettings, this.onModel});

  static bool isLimit(String raw) {
    final t = raw.toLowerCase();
    return t.contains('usage limit') || t.contains('rate limit');
  }

  @override
  Widget build(BuildContext c) {
    final de = Localizations.localeOf(c).languageCode == 'de';
    if (isLimit(raw)) {
      return StatusCard(
        de ? 'Limit für dieses Modell erreicht' : 'Limit reached for this model',
        de
            ? 'Dein ChatGPT-Tarif lässt gerade keine weiteren Anfragen mit diesem Modell zu. Wähle ein anderes Modell oder versuch es später noch einmal.'
            : 'Your ChatGPT plan allows no more requests with this model right now. Pick another model or try again later.',
        icon: LucideIcons.gauge,
        fix: de ? 'Modell wechseln' : 'Switch model',
        onFix: onModel ?? onSettings,
      );
    }
    return StatusCard(
      AppLocalizations.of(c)?.coachErrorTitle ?? 'That did not go through',
      coachPresentationText(AppLocalizations.of(c), raw),
      icon: LucideIcons.triangleAlert,
      fix: AppLocalizations.of(c)?.coachSetupNavTitle ?? 'AI settings',
      onFix: onSettings,
    );
  }
}

/// The markdown body of a coach answer.
///
/// The text is model output, so it is untrusted: it reflects whatever provider
/// or proxy is configured and anything that was in the model's context. Left to
/// its defaults, GptMarkdown renders `![](url)` with a NetworkImage, which makes
/// the phone GET that URL the moment the bubble paints, and again every time a
/// saved conversation reopens. A reply could carry health values it just read
/// over SQL out in the query string to any host, without a tap. Images are
/// therefore drawn as an inert placeholder and never fetched.
class CoachAnswerText extends StatelessWidget {
  const CoachAnswerText(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return GptMarkdown(
      text,
      style: style,
      imageBuilder: (context, url, width, height) => Text(
        AppLocalizations.of(context)?.coachImagePrivacy ??
            'External image hidden for privacy.',
        style: F.cap.copyWith(color: P.of(context).ink2),
      ),
    );
  }
}

/// The past-chats rows of the coach menu. [locked] while a reply is coming
/// in: the running send writes into the open chat, so neither opening another
/// one nor deleting one may happen under it.
class CoachChatList extends StatelessWidget {
  final List<CoachSessionMeta> sessions;
  final bool locked;
  final void Function(String id) onOpen;
  final Future<void> Function(String id) onDelete;
  const CoachChatList({
    super.key,
    required this.sessions,
    required this.locked,
    required this.onOpen,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext c) {
    final l = AppLocalizations.of(c);
    return Column(
      children: [
        if (locked && sessions.isNotEmpty)
          Semantics(
            liveRegion: true,
            child: Text(
              l?.coachWaitForChat ??
                  'You can open or delete chats after this reply finishes.',
              style: F.cap.copyWith(color: P.of(c).ink2),
            ),
          ),
        for (final (index, s) in sessions.indexed) ...[
          if (index > 0) Divider(height: 1, color: P.of(c).line),
          _MenuRow(
            locked ? LucideIcons.lock : LucideIcons.messageSquare,
            s.title.trim().isNotEmpty
                ? s.title
                : s.preview.trim().isNotEmpty
                    ? s.preview
                    : (l?.coachUntitledChat ?? 'Untitled chat'),
            sub: s.title.trim().isNotEmpty && s.title.trim() != s.preview.trim()
                ? s.preview
                : '',
            onTap: locked ? null : () => onOpen(s.id),
            onRemove: locked ? null : () => onDelete(s.id),
          ),
        ],
      ],
    );
  }
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String sub;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  const _MenuRow(
    this.icon,
    this.title, {
    this.sub = '',
    this.onTap,
    this.onRemove,
  });

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final open = Semantics(
      enabled: onTap != null,
      child: Pressable(
        onTap: onTap,
        child: Row(
          children: [
            HealthIcon(icon, size: 18, color: p.ink2),
            const SizedBox(width: S.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: F.body.copyWith(color: onTap == null ? p.ink2 : p.ink)),
                  if (sub.isNotEmpty)
                    Text(sub, style: F.cap.copyWith(color: p.ink2)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    final remove = onRemove == null ? null : Pressable(
      semanticLabel: l?.coachDeleteChat(title) ?? 'Delete $title',
      onTap: onRemove,
      child: ExcludeSemantics(
        child: Text(l?.coachDeleteIt ?? 'Delete',
            style: F.cap.copyWith(color: p.on(C.red))),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.x1),
      child: remove == null
          ? open
          : bigText(c)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [open, remove],
                )
              : Row(
                  children: [Expanded(child: open), const SizedBox(width: S.x2), remove],
                ),
    );
  }
}

// ═══════════════════════ setup ═══════════════════════

/// A provider preset. Local ones come first and carry no key, because a model
/// running on the user's own machine is the only configuration where the health
/// data never leaves their control.
class _Preset {
  final String label, sub, baseUrl;
  final bool local;
  const _Preset(this.label, this.sub, this.baseUrl, {this.local = false});
}

List<_Preset> _presets(BuildContext c) {
  final local = AppLocalizations.of(c)?.coachLocalSub ??
      'On this network. Nothing leaves your machine.';
  return <_Preset>[
    _Preset('Ollama', local, 'http://localhost:11434/v1', local: true),
    _Preset('LM Studio', local, 'http://localhost:1234/v1', local: true),
    _Preset('OpenAI', 'api.openai.com', 'https://api.openai.com/v1'),
    _Preset('Anthropic', 'api.anthropic.com', 'https://api.anthropic.com/v1'),
    _Preset('OpenRouter', 'openrouter.ai', 'https://openrouter.ai/api/v1'),
  ];
}

class CoachSetup extends StatefulWidget {
  const CoachSetup({super.key});

  @override
  State<CoachSetup> createState() => _CoachSetupState();
}

class _CoachSetupState extends State<CoachSetup> with WidgetsBindingObserver {
  late final TextEditingController _base;
  late final TextEditingController _key;
  LoopbackAuth? _openRouter;
  late final TextEditingController _search;
  late final TextEditingController _timeout;
  late CoachApi _api;

  /// "ChatGPT" is chosen instead of a base URL + key. Saved by [_save] only;
  /// signing in alone does not switch how the coach is paid for.
  late bool _chatgpt;

  /// Apple's on-device model is the coach's provider. Saved the moment the
  /// switch moves; while on, the other provider fields are hidden.
  late bool _apple;
  AppleAiStatus? _appleStatus;
  String? _appleMsg;
  late final ChatGptAuth _chatgptAuth; // for dispose, which must not read context
  bool _signingIn = false;
  /// The model Save will store when nothing has been typed: the saved one at
  /// first, then whatever list row was last tapped. Typing in [_search]
  /// clears it (see [_onSearchChanged]) so a typed id is never silently
  /// overridden by a selection the form wasn't showing.
  String _model = '';
  String _lastSearch = '';
  List<String> _models = const [];
  bool _loading = false;
  bool _saving = false;
  String? _msg;
  String? _saveError;
  bool get _de => Localizations.localeOf(context).languageCode == 'de';

  String get _endpoint => _base.text.trim().isEmpty
      ? CoachConfig.defaultBaseUrl
      : _base.text.trim();

  String? get _endpointError {
    if (_chatgpt) return null;
    final uri = Uri.tryParse(_endpoint);
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty ||
        uri.hasQuery || uri.hasFragment || _endpoint.contains(RegExp(r'\s')) ||
        !(uri.isScheme('https') || (uri.isScheme('http') && _isLocal))) {
      return _de
          ? 'Gib eine gültige HTTPS-Basis-URL ohne Zugangsdaten, Abfrage oder Fragment ein. Im lokalen Netz geht auch HTTP.'
          : 'Enter a valid HTTPS base URL without credentials, query or fragment. Local endpoints can also use HTTP.';
    }
    return null;
  }

  /// The origin whatever key is currently STORED (in the keychain, not just
  /// visible in [_key]) belongs to. Set at init and only ever advanced by
  /// [_onBaseChanged] or a successful [_save] — never by [_key] itself, so
  /// that clearing the field programmatically doesn't erase the record of an
  /// origin change still needing [_pendingKeyDelete] applied.
  late String _keyOrigin;

  /// True once the base URL has moved to a different origin than [_keyOrigin]
  /// and no replacement key has been typed since. [_save] must force-delete
  /// the stored key in this case rather than leaving it untouched — the
  /// field reading empty is NOT proof there is nothing to delete: a key that
  /// exists but could not be read (`CoachConfig.keyUnreadable`) also seeds
  /// [_key] empty, and without this flag that "empty" was indistinguishable
  /// from "no key ever existed", so the old, unreadable key survived the
  /// origin change and was later sent to the new endpoint.
  bool _pendingKeyDelete = false;

  @override
  void initState() {
    super.initState();
    final cfg = context.read<CoachConfig>();
    _base = TextEditingController(text: cfg.baseUrl);
    _key = TextEditingController(text: cfg.apiKey ?? '');
    _search = TextEditingController();
    _timeout = TextEditingController(text: cfg.timeoutSeconds.toString());
    // The saved bring-your-own route and model, not the Apple display values:
    // they are what switching Apple off must bring back.
    _chatgpt = cfg.savedUsesChatGpt;
    _api = _chatgpt ? CoachApi.responses : cfg.api;
    _apple = cfg.usesApple;
    _refreshAppleStatus();
    // Apple Intelligence may be turned on in Settings while this is open.
    WidgetsBinding.instance.addObserver(this);
    _chatgptAuth = cfg.chatgpt;
    _model = cfg.savedModel;
    _keyOrigin = coachEndpointOrigin(cfg.baseUrl);
    // The base URL decides which preset is lit and whether a key is needed, and
    // the search box filters the list — both are read during build, so both
    // have to rebuild it (both listeners call setState).
    _base.addListener(_onBaseChanged);
    // Deliberately NOT tracked via a _key listener: an early attempt cleared
    // _pendingKeyDelete as soon as the user typed a replacement, but typing
    // one and then erasing it left the flag cleared with nothing to show for
    // it — coachApiKeyToSave, called from _save with the CURRENT _key.text,
    // already derives "is there a real replacement right now" correctly by
    // checking the trimmed text itself; _pendingKeyDelete only needs to say
    // whether the endpoint changed, not track the field's history.
    _search.addListener(_onSearchChanged);
  }

  /// The model field is both a filter and a free-text id, and Save prefers
  /// [_model]. Left set, a saved 'gpt-4o' would win over anything typed, so a
  /// retyped id (or a local model typed after pointing the base URL at
  /// Ollama) was dropped while the screen still closed as if it had saved.
  /// Tapping a row after filtering doesn't touch the text, so that pick
  /// survives. Only a real text edit counts — the controller also notifies on
  /// cursor and selection moves.
  void _onSearchChanged() {
    final text = _search.text;
    if (text != _lastSearch) {
      _lastSearch = text;
      _model = '';
    }
    if (mounted) setState(() {});
  }

  /// Clears a carried-over key rather than letting Save silently send it to a
  /// DIFFERENT origin than the one it was typed for — switching presets, or
  /// editing the base URL to point somewhere else, must not reuse a cloud key
  /// against a new local/private endpoint (or vice versa) without the user
  /// re-entering it.
  void _onBaseChanged() {
    final origin = coachEndpointOrigin(_endpoint);
    if (origin != _keyOrigin) {
      _keyOrigin = origin;
      _api = CoachApi.defaultFor(_base.text);
      // A list fetched from the old endpoint names models the new one may
      // not serve. The selected model itself stays, shown under the Model
      // field, so a same-provider URL edit doesn't force retyping it.
      _models = const [];
      _pendingKeyDelete = true;
      if (_key.text.isNotEmpty) _key.clear();
      _msg = 'The API key was cleared because the endpoint changed.';
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshAppleStatus();
  }

  Future<AppleAiStatus> _refreshAppleStatus() async {
    final st = await AppleOnDevice.status();
    if (mounted) setState(() => _appleStatus = st);
    return st;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _openRouter?.cancel();
    if (_signingIn) _chatgptAuth.cancelSignIn();
    _base.dispose();
    _key.dispose();
    _search.dispose();
    _timeout.dispose();
    super.dispose();
  }

  bool get _isLocal => !_chatgpt && isLocalCoachHost(_base.text.trim());

  Future<void> _fetch() async {
    final problem = _endpointError;
    if (problem != null) {
      setState(() => _msg = problem);
      return;
    }
    final chatgpt = _chatgptAuth;
    setState(() {
      _saveError = null;
      _loading = true;
      _msg = null;
    });
    // A reply for an endpoint the user has since edited away from would list
    // models the new one may not serve.
    final asked = _endpoint;
    // Switching between ChatGPT and a preset need not change the base URL.
    final askedChatgpt = _chatgpt;
    bool stale() => _endpoint != asked || _chatgpt != askedChatgpt;
    try {
      final ids = askedChatgpt
          ? await chatgpt.listModels()
          : await CoachEngine.fetchModels(asked, _key.text.trim());
      if (!mounted || stale()) return;
      final l = AppLocalizations.of(context);
      setState(() {
        _models = ids;
        _msg = ids.isEmpty
            ? (l?.coachNoModelsListed ??
                'That endpoint listed no models. Type one below instead.')
            : (l?.coachModelsFound(ids.length) ?? '${ids.length} models. Tap one.');
      });
    } catch (e) {
      if (!mounted || stale()) return;
      final l = AppLocalizations.of(context);
      setState(
        () => _msg = e is CoachException || e is ChatGptException
            ? '$e'
            : (l?.coachEndpointUnreachable('$e') ?? 'Could not reach that endpoint: $e'),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (_saving || _loading || _signingIn) return;
    final chosen = _model.isNotEmpty ? _model : _search.text.trim();
    final l = AppLocalizations.of(context);
    final cfg = context.read<CoachConfig>();
    final nav = Navigator.of(context);
    final missingKey = !_chatgpt && !_isLocal && _key.text.trim().isEmpty;
    String? problem = _endpointError;
    if (_chatgpt && !_chatgptAuth.sharing) {
      problem = _de
          ? 'Melde dich bei ChatGPT an und erlaube die Nutzung deines Tarifs.'
          : 'Sign in to ChatGPT and allow plan usage first.';
    } else if (missingKey && !cfg.hasKey) {
      problem ??= _de
          ? 'Für diesen Anbieter brauchst du einen API-Schlüssel. Für den lokalen Coach ist keiner nötig.'
          : 'This provider requires an API key. The local coach needs no key.';
    } else if (chosen.isEmpty) {
      problem ??= l?.coachPickModelFirst ?? 'Pick or type a model first.';
    }
    if (problem != null) {
      setState(() => _saveError = problem);
      return;
    }
    if (missingKey) {
      // Keep deliberate key removal possible, without silently disabling a
      // working cloud setup when changing the endpoint clears the field.
      final remove = await showHealthDialog<bool>(
        context: context,
        builder: (d) => healthAlert(
          title: Text(_de ? 'API-Schlüssel entfernen?' : 'Remove API key?'),
          content: Text(_de
              ? 'Damit wird der KI-Chat deaktiviert. Der lokale Coach bleibt verfügbar.'
              : 'This disables AI chat. The local coach remains available.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(l?.actionCancel ?? 'Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text(_de ? 'Schlüssel entfernen' : 'Remove key'),
            ),
          ],
        ),
      );
      if (!mounted || remove != true) return;
    }
    setState(() {
      _saveError = null;
      _saving = true;
    });
    // The field is hidden for a cloud endpoint (it has no effect there — see
    // CoachConfig.requestTimeout), so its stale text must not overwrite the
    // saved local timeout. Garbage or blank input for a local endpoint leaves
    // the existing timeout untouched (CoachConfig also rejects <=0) rather
    // than blocking the rest of the save over one bad field.
    final timeoutSeconds = _isLocal ? int.tryParse(_timeout.text.trim()) : null;
    try {
      if (_chatgpt) {
        await cfg.save(useChatGpt: true, model: chosen);
      } else {
        await cfg.save(
          useChatGpt: false,
          baseUrl: _endpoint,
          apiKey: coachApiKeyToSave(
            keyText: _key.text,
            storedKeyReadable: cfg.apiKey != null,
            pendingKeyDelete: _pendingKeyDelete,
          ),
          model: chosen,
          api: _api,
          timeoutSeconds: timeoutSeconds,
        );
      }
      if (!mounted) return;
      _pendingKeyDelete = false;
      if (nav.canPop() && ModalRoute.of(context)?.isCurrent == true) nav.pop();
    } catch (_) {
      if (mounted) {
        setState(() => _saveError = _de
            ? 'Speichern fehlgeschlagen. Entsperre dein Gerät und versuche es erneut.'
            : 'Could not save. Unlock your device and try again.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _closeBrowser() async {
    try {
      if (await supportsCloseForLaunchMode(LaunchMode.inAppBrowserView)) {
        await closeInAppWebView();
      }
    } catch (_) {}
  }

  /// The redirect lands on a loopback listener inside this app, so the page
  /// opens in an in-app browser (SFSafariViewController / Custom Tab): with
  /// the system browser in front, iOS suspends the app and the listener dies.
  /// Fills the key field with a key the user approves on openrouter.ai, then
  /// lists models; Save stores it like a pasted key.
  Future<void> _signInOpenRouter() async {
    _openRouter?.cancel();
    final auth = _openRouter = LoopbackAuth(host: 'localhost');
    final base = _base.text.trim();
    setState(() => _msg = null);
    try {
      final key = await openRouterSignIn(
          auth, (uri) => launchUrl(uri, mode: LaunchMode.inAppBrowserView));
      // A newer attempt owns the browser now: leave it alone.
      if (!identical(_openRouter, auth)) return;
      await _closeBrowser();
      // The key belongs to OpenRouter: drop it if the provider was changed
      // while the browser was open.
      if (!mounted || !identical(_openRouter, auth) || _base.text.trim() != base) return;
      setState(() => _key.text = key);
      await _fetch();
    } catch (e) {
      if (!identical(_openRouter, auth)) return;
      await _closeBrowser();
      if (mounted && identical(_openRouter, auth)) setState(() => _msg = '$e');
    } finally {
      if (identical(_openRouter, auth)) _openRouter = null;
    }
  }

  Future<void> _signInChatGpt() async {
    final chatgpt = _chatgptAuth;
    if (!await confirmChatGptTerms(context) || !mounted) return;
    setState(() {
      _signingIn = true;
      _msg = null;
    });
    try {
      await chatgpt.signIn(
        (uri) => launchUrl(uri, mode: LaunchMode.inAppBrowserView),
      );
      await _closeBrowser();
      if (!mounted) return;
      setState(() {
        _chatgpt = true;
        _models = const [];
        _model = '';
        if (!chatgpt.sharing) {
          _msg = uiText(context,
              'Signed in, but ChatGPT plan usage was not allowed. Continue with ChatGPT again and allow it to use your plan here.');
        }
      });
      if (!chatgpt.sharing) return;
      if (await chatgpt.takeWelcome() && mounted) await _welcome();
      if (mounted) await _fetch();
    } catch (e) {
      await _closeBrowser();
      if (mounted) {
        setState(() => _msg = e is ChatGptException ? e.message : 'ChatGPT sign-in failed: $e');
      }
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  /// Leaves the coach set to ChatGPT, now not configured, rather than
  /// quietly falling back to an API key the user may be billed for.
  Future<void> _signOutChatGpt() async {
    final revoked = await _chatgptAuth.signOut();
    if (!mounted) return;
    setState(() {
      _models = const [];
      _msg = revoked
          ? uiText(context, 'Signed out of ChatGPT.')
          : uiText(context,
              'Signed out here, but ChatGPT did not confirm it. You can also disconnect OpenStrap in ChatGPT settings.');
    });
  }

  Future<void> _welcome() => showHealthSheet<void>(
        context: context,
        sheetAnimationStyle: sheetMotion(context),
        backgroundColor: P.of(context).card,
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
                Text(uiText(s, 'You’re using your ChatGPT plan'),
                    style: F.head.copyWith(color: P.of(s).ink)),
                const SizedBox(height: S.x2),
                Text(
                  uiText(s,
                      'Eligible usage in this app uses your ChatGPT plan. Manage usage in your ChatGPT settings.'),
                  style: F.cap.copyWith(color: P.of(s).ink2, height: 1.5),
                ),
                const SizedBox(height: S.x5),
                BigButton(
                  uiText(s, 'Got it'),
                  color: kCoachAccent,
                  onTap: () => Navigator.of(s).pop(),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _presetTile(BuildContext c, P p, _Preset preset) => Padding(
      padding: const EdgeInsets.only(bottom: S.x2),
      child: Surface(
        elevation: 0,
        color: !_chatgpt &&
                _base.text.trim() == preset.baseUrl
            ? p.wash(
                kCoachAccent,
              )
            : p.card2,
        onTap: () => setState(() {
          // BEFORE assigning _base.text: that assignment
          // fires _onBaseChanged synchronously, which
          // may set _msg to explain a cleared key —
          // clearing _msg after it runs would silently
          // discard that explanation.
          _msg = null;
          // A sign-in still out would otherwise land later and switch the
          // coach back to ChatGPT over this choice.
          if (_signingIn) _chatgptAuth.cancelSignIn();
          _chatgpt = false;
          _search.clear();
          _saveError = null;
          _base.text = preset.baseUrl;
          _api = CoachApi.defaultFor(preset.baseUrl);
          _models = const [];
          _model = '';
        }),
        child: Row(
          children: [
            HealthIcon(
              preset.local
                  ? LucideIcons.house
                  : LucideIcons.cloud,
              size: 17,
              color: p.on(
                kCoachAccent,
              ),
            ),
            const SizedBox(width: S.x3),
            Expanded(
              child: Column(
                crossAxisAlignment:
                    CrossAxisAlignment.start,
                children: [
                  Text(
                    preset.label,
                    style: F.body.copyWith(
                      color: p.ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    preset.sub,
                    style: F.cap.copyWith(color: p.ink3),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

  Widget _chatGptCard(BuildContext c, P p) {
    final chatgpt = c.watch<CoachConfig>().chatgpt;
    final session = chatgpt.session;
    final sub = session == null
        ? uiText(c, 'Use your ChatGPT plan')
        : chatgpt.sharing
            ? '${uiText(c, 'Using your ChatGPT plan')} · ${session.email}'
            : '${uiText(c, 'Plan usage not allowed')} · ${session.email}';
    return Padding(
      padding: const EdgeInsets.only(bottom: S.x2),
      child: Surface(
        elevation: 0,
        color: _chatgpt ? p.wash(kCoachAccent) : p.card2,
        onTap: _signingIn
            ? null
            : () {
                // Selected before a sign-in starts too, so its fields (and the
                // "Cancel sign-in" button) show while the browser is up.
                setState(() {
                  _msg = null;
                  _chatgpt = true;
                  _search.clear();
                  _saveError = null;
                  _models = const [];
                  _model = '';
                });
                if (!chatgpt.sharing) _signInChatGpt();
              },
        child: Row(
          children: [
            HealthIcon(LucideIcons.sparkles, size: 17, color: p.on(kCoachAccent)),
            const SizedBox(width: S.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('ChatGPT',
                      style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w600)),
                  Text(sub, style: F.cap.copyWith(color: p.ink3)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _chatGptFields(BuildContext c, P p) {
    final chatgpt = c.watch<CoachConfig>().chatgpt;
    return [
      const SizedBox(height: S.x2),
      Text(
        uiText(c,
            'Complete eligible AI requests in this app with usage included in your ChatGPT plan or credits balance. OpenStrap never charges for this.'),
        style: F.cap.copyWith(color: p.ink3, height: 1.5),
      ),
      const SizedBox(height: S.x4),
      if (!chatgpt.sharing)
        BigButton(
          _signingIn
              ? uiText(c, 'Cancel sign-in')
              : uiText(c, 'Continue with ChatGPT'),
          icon: _signingIn ? LucideIcons.x : LucideIcons.logIn,
          color: kCoachAccent,
          soft: _signingIn,
          onTap: _signingIn ? _chatgptAuth.cancelSignIn : _signInChatGpt,
        ),
      if (chatgpt.signedIn) ...[
        if (!chatgpt.sharing) const SizedBox(height: S.x3),
        BigButton(
          uiText(c, 'Manage usage'),
          icon: LucideIcons.externalLink,
          color: kCoachAccent,
          soft: true,
          onTap: () => launchUrl(Uri.parse(kChatGptUsageUrl),
              mode: LaunchMode.externalApplication),
        ),
        const SizedBox(height: S.x3),
        BigButton(
          uiText(c, 'Sign out of ChatGPT'),
          icon: LucideIcons.logOut,
          soft: true,
          onTap: _signOutChatGpt,
        ),
      ],
      const SizedBox(height: S.x3),
      Text(
        uiText(c,
            'Your questions and the rows the coach reads are sent to OpenAI under your ChatGPT account, where your ChatGPT data controls, including model training, may apply. Check them in ChatGPT settings. See exactly what is sent on "What was sent".'),
        style: F.cap.copyWith(color: p.ink3, height: 1.5),
      ),
    ];
  }

  /// Apple's on-device model: one switch, and what state the model is in.
  Widget _appleCard(BuildContext c, P p) {
    final st = _appleStatus;
    final ready = st == AppleAiStatus.available;
    return Surface(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration:
                BoxDecoration(color: p.card2, borderRadius: R.rSm),
            child: HealthIcon(LucideIcons.sparkles, size: 18, color: p.ink),
          ),
          const SizedBox(width: S.x3),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(uiText(c, 'Apple Intelligence on this iPhone'),
                  style: F.head.copyWith(color: p.ink)),
              Text(uiText(c, 'Needs iOS 26 and Apple Intelligence turned on. No key needed.'),
                  style: F.cap.copyWith(color: p.ink2)),
            ]),
          ),
          Switch.adaptive(
            value: _apple,
            // Off until the first availability check is in: nothing is saved
            // on a guess.
            onChanged: st == null
                ? null
                : (on) async {
                    final cfg = context.read<CoachConfig>();
                    if (on) {
                      // Checked again, not the cached status: the user may
                      // have just turned Apple Intelligence on in Settings.
                      final fresh = await _refreshAppleStatus();
                      if (!mounted) return;
                      if (fresh != AppleAiStatus.available) {
                        setState(() => _appleMsg = fresh.message);
                        return;
                      }
                    }
                    try {
                      await cfg.save(useApple: on);
                    } catch (_) {
                      if (mounted) {
                        setState(() => _appleMsg =
                            AppLocalizations.of(context)
                                    ?.logWorkoutCouldNotSave ??
                                'Could not save that — try again.');
                      }
                      return;
                    }
                    if (mounted) {
                      setState(() {
                        _apple = on;
                        _appleMsg = null;
                        _msg = null;
                        if (!on) {
                          // Back to the saved route and model.
                          _chatgpt = cfg.savedUsesChatGpt;
                          _api = _chatgpt ? CoachApi.responses : cfg.api;
                          _model = cfg.savedModel;
                        }
                      });
                    }
                  },
          ),
        ]),
        const SizedBox(height: S.x3),
        Text(
            st == null
                ? uiText(c, 'Checking Apple Intelligence…')
                : uiText(c, st.message),
            style: F.cap.copyWith(color: ready ? p.on(C.green) : p.ink3)),
        if (_apple) ...[
          const SizedBox(height: S.x2),
          Text(
              uiText(c,
                  'The coach, briefings and journal now use Apple’s small on-device model. It answers from your last two weeks and can’t log things for you; switch it off to use a bigger model instead.'),
              style: F.cap.copyWith(color: p.ink3)),
        ],
        if (_appleMsg != null) ...[
          const SizedBox(height: S.x2),
          Text(uiText(c, _appleMsg!), style: F.cap.copyWith(color: p.on(C.red))),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final q = _search.text.trim().toLowerCase();
    final shown = q.isEmpty
        ? _models
        : [
            for (final m in _models)
              if (m.toLowerCase().contains(q)) m,
          ];
    return appleSubPage(
      c,
      l?.coachSetupNavTitle ?? 'AI settings',
      [
                  if (repoOf(c) != null) ...[
                    BigButton(
                      Localizations.localeOf(c).languageCode == 'de'
                          ? 'Lokaler Coach ohne KI'
                          : 'Local coach without AI',
                      icon: LucideIcons.database,
                      soft: true,
                      onTap: () => go(c, localCoachScreen(
                        onSetup: () => Navigator.of(c).pop(),
                      )),
                    ),
                    const SizedBox(height: S.x3),
                  ],
                  // Apple's on-device model exists only on iPhone (iOS 26+).
                  if (defaultTargetPlatform == TargetPlatform.iOS) ...[
                    _appleCard(c, p),
                    const SizedBox(height: S.x4),
                  ],
                  if (!_apple) Section(
                    l?.coachWhereModelRuns ?? 'Where the model runs',
                    Column(
                      children: [
                        // After the local presets: they are the only option
                        // where the data never leaves the user's control.
                        for (final preset in _presets(c).where((x) => x.local))
                          _presetTile(c, p, preset),
                        _chatGptCard(c, p),
                        for (final preset in _presets(c).where((x) => !x.local))
                          _presetTile(c, p, preset),
                      ],
                    ),
                  ),
                  if (_apple)
                    const SizedBox.shrink()
                  else if (_chatgpt)
                    ..._chatGptFields(c, p)
                  else ...[
                    const SizedBox(height: S.x2),
                    OsTextField(
                      controller: _base,
                      label: l?.coachBaseUrlLabel ?? 'Base URL',
                      hint: 'http://localhost:11434/v1',
                    ),
                    if (_isLocal)
                      Text(
                        _de
                            ? 'localhost bezeichnet dieses Gerät. Läuft das Modell auf deinem Computer, verwende dessen erreichbare Netzwerkadresse mit Port und /v1. Fragen und Daten gehen an diesen Rechner.'
                            : 'localhost means this device. For a model on your computer, use its reachable network address with port and /v1. Questions and data go to that computer.',
                        style: F.cap.copyWith(color: p.ink2),
                      ),
                    const SizedBox(height: S.x4),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l?.coachApiFormatLabel ?? 'API',
                            style: F.over.copyWith(color: p.ink3)),
                        const SizedBox(height: S.x2),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: S.x3),
                          decoration: BoxDecoration(
                            color: p.card,
                            borderRadius: R.rMd,
                            border: Border.all(color: p.line),
                          ),
                          child: Semantics(
                            label: l?.coachApiFormatLabel ?? 'API',
                            child: DropdownButtonHideUnderline(
                              child: healthMenu<CoachApi>(context,
                                value: _api,
                                isExpanded: true,
                                dropdownColor: p.card,
                                style: F.body.copyWith(color: p.ink),
                                items: const [
                                  DropdownMenuItem(
                                    value: CoachApi.responses,
                                    child: Text('Responses'),
                                  ),
                                  DropdownMenuItem(
                                    value: CoachApi.chatCompletions,
                                    child: Text('Chat Completions'),
                                  ),
                                ],
                                onChanged: (api) {
                                  if (api != null) setState(() => _api = api);
                                },
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: S.x2),
                        Text(
                          l?.coachApiFormatHelp ??
                              'Choose the API your endpoint supports. Responses '
                                  'supports OpenAI reasoning with tools.',
                          style: F.cap.copyWith(color: p.ink3, height: 1.5),
                        ),
                      ],
                    ),
                    const SizedBox(height: S.x4),
                    OsTextField(
                      controller: _key,
                      label: _isLocal
                          ? (l?.coachApiKeyLocalLabel ?? 'API key (not needed locally)')
                          : (l?.coachApiKeyLabel ?? 'API key'),
                      hint: 'sk-…',
                    ),
                    if (coachEndpointOrigin(_base.text.trim()) == 'https://openrouter.ai') ...[
                      const SizedBox(height: S.x3),
                      BigButton(
                        uiText(c, 'Sign in with OpenRouter'),
                        icon: LucideIcons.logIn,
                        color: kCoachAccent,
                        soft: true,
                        onTap: _loading ? null : _signInOpenRouter,
                      ),
                    ],
                    const SizedBox(height: S.x3),
                    // The one sentence that decides whether a cloud key is a
                    // reasonable choice. It is here, next to the field, and not
                    // in a settings page nobody opens. Private hosts only: a
                    // 100.64.0.0/10 address needs no key but may not be yours.
                    Text(
                      isPrivateCoachHost(_base.text.trim())
                          ? (l?.coachLocalDataNote ??
                              'Your questions and the rows the coach reads stay on '
                                  'your own machine.')
                          : (l?.coachCloudDataNote ??
                              'Your questions and the rows the coach reads are sent '
                                  'to this endpoint. See exactly what that is on '
                                  '"What was sent".'),
                      style: F.cap.copyWith(color: p.ink3, height: 1.5),
                    ),
                  ],
                  // Apple on-device needs no endpoint, model list or Save.
                  if (!_apple) ...[
                  const SizedBox(height: S.x4),
                  BigButton(
                    _loading ? (l?.coachAsking ?? 'Asking…') : (l?.coachListModels ?? 'List models'),
                    icon: LucideIcons.refreshCw,
                    color: kCoachAccent,
                    soft: true,
                    onTap: _loading ||
                            (_chatgpt &&
                                !context.watch<CoachConfig>().chatgpt.sharing)
                        ? null
                        : _fetch,
                  ),
                  if (_msg != null) ...[
                    const SizedBox(height: S.x3),
                    Text(coachPresentationText(l, _msg!), style: F.cap.copyWith(color: p.ink3)),
                  ],
                  const SizedBox(height: S.x4),
                  OsTextField(
                    controller: _search,
                    label: l?.coachModelLabel ?? 'Model',
                    hint: l?.coachModelHint ?? 'search, or type an id',
                  ),
                  if (_model.isNotEmpty) ...[
                    const SizedBox(height: S.x2),
                    Text(
                      l?.coachModelSelected(_model) ?? 'Saving model: $_model',
                      style: F.cap.copyWith(color: p.ink3),
                    ),
                  ],
                  const SizedBox(height: S.x1),
                  Builder(
                    builder: (_) => Padding(
                      padding: const EdgeInsets.only(top: S.x2),
                      child: Column(
                        children: [
                          for (final m in shown.take(60))
                            Pressable(
                              onTap: () => setState(() => _model = m),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: S.x3,
                                ),
                                child: Row(
                                  children: [
                                    HealthIcon(
                                      m == _model
                                          ? LucideIcons.circleCheck
                                          : LucideIcons.circle,
                                      size: 16,
                                      color: m == _model
                                          ? p.on(kCoachAccent)
                                          : p.ink3,
                                    ),
                                    const SizedBox(width: S.x3),
                                    Expanded(
                                      child: Text(
                                        m,
                                        style: F.cap.copyWith(color: p.ink),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (_isLocal) ...[
                    const SizedBox(height: S.x4),
                    OsTextField(
                      controller: _timeout,
                      label: uiText(c, 'Request timeout (seconds)'),
                      hint: '300',
                      keyboard: TextInputType.number,
                    ),
                    const SizedBox(height: S.x3),
                    Text(
                      uiText(
                        c,
                        'A local model can take a while to load before its first reply. Default is 5 minutes (300s). Cloud providers always use 2 minutes.',
                      ),
                      style: F.cap.copyWith(color: p.ink3, height: 1.5),
                    ),
                  ],
                  const SizedBox(height: S.x4),
                  if (_saveError != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(_saveError!, style: F.body.copyWith(color: p.on(C.red))),
                    ),
                  BigButton(
                    l?.actionSave ?? 'Save',
                    icon: LucideIcons.check,
                    color: kCoachAccent,
                    onTap: _saving || _signingIn || _loading ? null : _save,
                  ),
                  ], // end of the bring-your-own-model fields
      ],
      sub: l?.coachSetupNavSub ?? 'Bring your own model',
    );
  }
}

/// Shown before every ChatGPT sign-in. Signing in puts the coach's requests
/// under the user's own OpenAI account, so OpenAI's terms and usage policies
/// apply to them; the sign-in only starts after an explicit Continue.
/// Returns false when the sheet is cancelled or dismissed.
Future<bool> confirmChatGptTerms(BuildContext context) async {
  final ok = await showHealthSheet<bool>(
    context: context,
    isScrollControlled: true,
    sheetAnimationStyle: sheetMotion(context),
    backgroundColor: P.of(context).card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(R.xxl)),
    ),
    builder: (s) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(S.x5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(uiText(s, 'Before you sign in'),
                style: F.head.copyWith(color: P.of(s).ink)),
            const SizedBox(height: S.x2),
            Text(
              uiText(s,
                  'Signing in uses your own ChatGPT account and plan. Your use of it here is covered by OpenAI’s Terms of Use and Usage Policies, so please read them before you continue.'),
              style: F.cap.copyWith(color: P.of(s).ink2, height: 1.5),
            ),
            const SizedBox(height: S.x4),
            BigButton(
              uiText(s, 'OpenAI Terms of Use'),
              icon: LucideIcons.externalLink,
              color: kCoachAccent,
              soft: true,
              onTap: () => launchUrl(Uri.parse(kOpenAiTermsUrl),
                  mode: LaunchMode.externalApplication),
            ),
            const SizedBox(height: S.x3),
            BigButton(
              uiText(s, 'OpenAI Usage Policies'),
              icon: LucideIcons.externalLink,
              color: kCoachAccent,
              soft: true,
              onTap: () => launchUrl(Uri.parse(kOpenAiUsagePoliciesUrl),
                  mode: LaunchMode.externalApplication),
            ),
            const SizedBox(height: S.x5),
            BigButton(
              uiText(s, 'I’ve read them, continue'),
              color: kCoachAccent,
              onTap: () => Navigator.of(s).pop(true),
            ),
            const SizedBox(height: S.x3),
            BigButton(
              uiText(s, 'Cancel'),
              soft: true,
              onTap: () => Navigator.of(s).pop(false),
            ),
          ],
        ),
      ),
    ),
  );
  return ok ?? false;
}
