// The coach's model picker: a ChatGPT-style sheet with the account's models
// and a thinking-depth slider. Opened from the model pill in the coach header.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../coach/coach_config.dart';
import '../../coach/coach_engine.dart';
import '../ui2.dart';

const _accent = C.blue;

/// Models listed per route this run, so reopening the sheet is instant.
final Map<String, List<String>> _modelCache = {};

String _routeKey(CoachConfig cfg) =>
    cfg.usesChatGpt ? 'chatgpt:${cfg.chatgpt.session?.sub ?? ''}' : cfg.apiBase;

/// A one-line, plain-language hint for a model id. Heuristic on purpose:
/// providers publish no such field.
String? coachModelHint(String id, bool de) {
  final m = id.toLowerCase();
  if (m.contains('nano') || m.contains('mini') || m.contains('haiku') || m.contains('flash')) {
    return de ? 'Schnell und sparsam' : 'Fast and light';
  }
  if (m.contains('codex')) return de ? 'Auf Code spezialisiert' : 'Tuned for code';
  if (m.contains('pro') || m.contains('opus') || m.contains('max')) {
    return de ? 'Höchste Qualität, langsamer' : 'Highest quality, slower';
  }
  return null;
}

/// `gpt-6.3-astra` → (family: 'astra', version: '6.3'); null when the id has
/// no such shape.
({String family, String version})? coachModelFamily(String id) {
  final m = RegExp(r'^[a-z]+-(\d+(?:\.\d+)*)-([a-z]+)$').firstMatch(id.toLowerCase());
  if (m == null) return null;
  return (family: m.group(2)!, version: m.group(1)!);
}

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

Future<void> showCoachModelSheet(BuildContext context, {VoidCallback? onMoreSettings}) {
  final p = P.of(context);
  return showHealthSheet<void>(
    context: context,
    backgroundColor: p.card,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => _ModelSheet(onMoreSettings: onMoreSettings),
  );
}

class _ModelSheet extends StatefulWidget {
  final VoidCallback? onMoreSettings;
  const _ModelSheet({this.onMoreSettings});

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  List<String>? _models;
  String? _error;
  late final CoachConfig _cfg = context.read<CoachConfig>();
  late double _effort = _effortIndex(_cfg.reasoningEffort).toDouble();

  bool get _de => Localizations.localeOf(context).languageCode == 'de';

  static int _effortIndex(String? e) {
    final i = CoachConfig.reasoningEfforts.indexOf(e ?? '');
    return i < 0 ? 0 : i + 1;
  }

  List<String> get _effortLabels => _de
      ? const ['Auto', 'Schnell', 'Standard', 'Gründlich']
      : const ['Auto', 'Fast', 'Standard', 'Thorough'];

  List<String> get _effortHints => _de
      ? const [
          'Das Modell entscheidet selbst, wie lange es nachdenkt.',
          'Kurze Antworten in Sekunden.',
          'Guter Mittelweg aus Tempo und Tiefe.',
          'Denkt länger nach, für knifflige Auswertungen.',
        ]
      : const [
          'The model decides how long to think.',
          'Short answers in seconds.',
          'A good balance of speed and depth.',
          'Thinks longer, for tricky analyses.',
        ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = _cfg;
    if (cfg.usesApple) {
      setState(() => _models = [cfg.model]);
      return;
    }
    final key = _routeKey(cfg);
    final cached = _modelCache[key];
    if (cached != null) {
      setState(() => _models = cached);
      return;
    }
    try {
      final ids = cfg.usesChatGpt
          ? await cfg.chatgpt.listModels()
          : await CoachEngine.fetchModels(cfg.apiBase, cfg.apiKey ?? '');
      _modelCache[key] = ids;
      if (mounted) setState(() => _models = ids);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pick(String id) async {
    HapticFeedback.selectionClick();
    await _cfg.save(model: id);
    if (mounted) setState(() {});
  }

  Future<void> _setEffort(double v) async {
    final i = v.round();
    await _cfg.setReasoningEffort(i == 0 ? null : CoachConfig.reasoningEfforts[i - 1]);
  }

  String? _family;

  List<String> _families(List<String> models) {
    final out = <String>[];
    for (final id in models) {
      final f = coachModelFamily(id)?.family;
      if (f != null && !out.contains(f)) out.add(f);
    }
    return out;
  }

  /// The models of the chosen family, newest first; everything when the ids
  /// carry no family.
  List<String> _visible(List<String> models, String current) {
    final fams = _families(models);
    if (fams.length < 2) return models;
    final fam = _family ?? coachModelFamily(current)?.family ?? fams.first;
    final list = [for (final id in models) if (coachModelFamily(id)?.family == fam) id];
    int cmp(String a, String b) {
      final va = coachModelFamily(a)!.version.split('.').map(int.parse).toList();
      final vb = coachModelFamily(b)!.version.split('.').map(int.parse).toList();
      for (var i = 0; i < 3; i++) {
        final x = i < va.length ? va[i] : 0, y = i < vb.length ? vb[i] : 0;
        if (x != y) return y.compareTo(x);
      }
      return 0;
    }
    return list..sort(cmp);
  }

  Widget _familySelector(BuildContext c, P p, List<String> fams, String selected) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: p.bg, borderRadius: R.rPill, border: Border.all(color: p.line)),
      child: LayoutBuilder(builder: (c, box) {
        final w = box.maxWidth / fams.length;
        final i = fams.indexOf(selected).clamp(0, fams.length - 1);
        return Stack(
          children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              left: w * i,
              top: 0,
              bottom: 0,
              width: w,
              child: DecoratedBox(
                decoration: BoxDecoration(color: p.wash(_accent), borderRadius: R.rPill,
                    border: Border.all(color: p.on(_accent).withValues(alpha: .5))),
              ),
            ),
            Row(
              children: [
                for (final f in fams)
                  Expanded(
                    child: Semantics(
                      selected: f == selected,
                      child: Pressable(
                        semanticLabel: _cap(f),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _family = f);
                        },
                        child: SizedBox(
                          height: 40,
                          child: Center(
                            child: Text(_cap(f),
                                style: F.body.copyWith(
                                    color: f == selected ? p.on(_accent) : p.ink2,
                                    fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      }),
    );
  }

  Widget _modelTile(BuildContext c, P p, CoachConfig cfg, String id, String current) {
    final fam = coachModelFamily(id);
    final hint = coachModelHint(id, _de);
    final selected = id == current;
    return Padding(
      padding: const EdgeInsets.only(bottom: S.x2),
      child: Semantics(
        selected: selected,
        child: Pressable(
          semanticLabel: id,
          onTap: cfg.usesApple ? null : () => _pick(id),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: S.x4, vertical: S.x3),
            decoration: BoxDecoration(
              color: selected ? p.wash(_accent) : p.bg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: selected ? p.on(_accent).withValues(alpha: .5) : p.line),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(fam == null ? id : '${_cap(fam.family)} ${fam.version}',
                          style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w700)),
                      Text(hint ?? (fam == null ? '' : id),
                          style: F.cap.copyWith(color: p.ink3)),
                    ],
                  ),
                ),
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 180),
                  opacity: selected ? 1 : 0,
                  child: HealthIcon(LucideIcons.circleCheck, size: 22, color: p.on(_accent)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final cfg = c.watch<CoachConfig>();
    final current = cfg.model;
    final models = [
      ...?_models,
      if (_models != null && current.isNotEmpty && !_models!.contains(current)) current,
    ];
    final effortIndex = _effort.round();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * .8),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(S.x5, 0, S.x5, S.x5),
          children: [
            Text(_de ? 'Modell' : 'Model', style: F.head.copyWith(color: p.ink)),
            const SizedBox(height: S.x1),
            Text(
              cfg.usesChatGpt
                  ? (_de ? 'Über deinen ChatGPT-Tarif' : 'Through your ChatGPT plan')
                  : cfg.usesApple
                      ? (_de ? 'Läuft nur auf diesem iPhone' : 'Runs only on this iPhone')
                      : cfg.apiBase,
              style: F.cap.copyWith(color: p.ink3),
            ),
            const SizedBox(height: S.x4),
            if (cfg.supportsReasoningEffort) ...[
              Row(
                children: [
                  HealthIcon(LucideIcons.brain, size: 18, color: p.on(_accent)),
                  const SizedBox(width: S.x2),
                  Text(_de ? 'Denkzeit' : 'Thinking',
                      style: F.body.copyWith(color: p.ink, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    child: Text(_effortLabels[effortIndex],
                        key: ValueKey(effortIndex),
                        style: F.body.copyWith(
                            color: p.on(_accent), fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              SliderTheme(
                data: SliderTheme.of(c).copyWith(
                  activeTrackColor: p.on(_accent),
                  inactiveTrackColor: p.line,
                  thumbColor: p.on(_accent),
                  overlayColor: p.wash(_accent),
                  trackHeight: 6,
                  activeTickMarkColor: p.card,
                  inactiveTickMarkColor: p.ink3,
                  showValueIndicator: ShowValueIndicator.never,
                ),
                child: Slider(
                  value: _effort,
                  min: 0,
                  max: 3,
                  divisions: 3,
                  semanticFormatterCallback: (v) => _effortLabels[v.round()],
                  onChanged: (v) {
                    if (v.round() != _effort.round()) HapticFeedback.selectionClick();
                    setState(() => _effort = v);
                  },
                  onChangeEnd: _setEffort,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: S.x2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final (i, l) in _effortLabels.indexed)
                      Text(l,
                          style: F.cap.copyWith(
                              color: i == effortIndex ? p.ink : p.ink3,
                              fontWeight: i == effortIndex ? FontWeight.w700 : null)),
                  ],
                ),
              ),
              const SizedBox(height: S.x2),
              Text(_effortHints[effortIndex], style: F.cap.copyWith(color: p.ink2)),
              const SizedBox(height: S.x5),
            ],
            if (_models == null && _error == null)
              const Padding(
                padding: EdgeInsets.all(S.x5),
                child: Center(child: CircularProgressIndicator.adaptive()),
              )
            else if (_error != null && models.isEmpty)
              Text(
                _de
                    ? 'Modelle konnten nicht geladen werden. Aktuell: $current'
                    : 'Could not load models. Current: $current',
                style: F.cap.copyWith(color: p.ink2),
              )
            else ...[
              if (_families(models).length > 1) ...[
                _familySelector(c, p, _families(models), _family ?? coachModelFamily(current)?.family ?? _families(models).first),
                const SizedBox(height: S.x3),
              ],
              for (final id in _visible(models, current))
                _modelTile(c, p, cfg, id, current),
            ],
            if (widget.onMoreSettings != null) ...[
              const SizedBox(height: S.x2),
              Center(
                child: TextButton.icon(
                  icon: const Icon(LucideIcons.settings, size: 16),
                  label: Text(_de ? 'Anbieter & Zugang' : 'Provider & access'),
                  onPressed: () {
                    Navigator.of(c).pop();
                    widget.onMoreSettings!();
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
