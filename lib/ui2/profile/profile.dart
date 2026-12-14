// Profile.
//
// Reached from the avatar in every tab's header, never a tab of its own — the
// shell has four destinations and the type system says so.
//
// The reference design had a Premium badge and a Following/Followers pair.
// Both are gone, and not for lack of screen space: there is no account and no
// social graph, so a follower count would have to be invented and a premium
// tier would have to be sold. What replaces them is what this app actually
// knows — how much it has measured, and from what.

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../l10n/decimal_text.dart';
import '../../state/app_state.dart';
import '../../state/locale_controller.dart';
import '../ui2.dart';
import '../guides/guide_catalogue.dart' show bandGenerationOf;
import '../guides/help_screen.dart' show HelpScreen;
import '../screens/coach.dart' show CoachScreen, CoachSetup, coachReadyNow;
import '../screens/home_screen.dart' show deviceBatteryOf;
import '../screens/long_term_rollups_screen.dart' show LongTermRollupsScreen;
import '../screens/metric_detail.dart' show detailScaffold;
import '../../l10n/display_text.dart';
import 'connected_apps.dart';
import 'garmin_connect_screen.dart';
import 'data.dart';
import 'devices.dart';
import 'settings.dart';

// ══════════════════ shared list furniture ══════════════════

/// One row in a settings list. Shared by all three profile screens.
class SetRow extends StatelessWidget {
  final IconData? icon;
  final Color color;
  final String title, sub, value;
  final bool danger, chevron;
  final VoidCallback? onTap;

  /// Replaces the value and chevron (e.g. a [Switch]).
  final Widget? trailing;

  /// A brand mark in place of [icon] — Lucide has no GitHub/Discord/Reddit
  /// logo, and a generic glyph standing in for one of those is worse than
  /// the extra param. Sized and tinted the same as the [Icon] it replaces.
  final Widget Function(Color tint)? glyph;

  const SetRow(IconData this.icon, this.color, this.title,
      {super.key,
      this.sub = '',
      this.value = '',
      this.danger = false,
      this.chevron = true,
      this.trailing,
      this.onTap})
      : glyph = null;

  const SetRow.brand(this.glyph, this.color, this.title,
      {super.key,
      this.sub = '',
      this.value = '',
      this.danger = false,
      this.chevron = true,
      this.onTap})
      : icon = null,
        trailing = null;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final glyphInk = danger ? p.on(C.red) : p.ink;
    final name = Text(title, style: F.body.copyWith(color: danger ? p.on(C.red) : p.ink));
    final largeText = bigText(c);
    final valueStyle = F.body.copyWith(color: p.ink2, fontWeight: FontWeight.w600);
    return Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: S.x3),
        child: Row(children: [
          if (!largeText || glyph != null) ...[
            RowGlyph(
              glyph?.call(glyphInk) ?? healthIcon(icon, size: 18, color: glyphInk),
              danger: danger,
            ),
            const SizedBox(width: S.x3),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (trailing == null && value.isNotEmpty && !largeText)
                  SizedBox(
                    width: double.infinity,
                    child: OverflowBar(
                      alignment: MainAxisAlignment.spaceBetween,
                      overflowAlignment: OverflowBarAlignment.start,
                      spacing: S.x2,
                      children: [name, Text(value, style: valueStyle)],
                    ),
                  )
                else
                  name,
                if (value.isNotEmpty && largeText)
                  Text(value, style: valueStyle),
                if (sub.isNotEmpty)
                  Text(sub, style: F.cap.copyWith(color: p.ink3)),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: S.x2),
            trailing!,
          ],
          if (trailing == null && chevron && !danger) ...[
            const SizedBox(width: S.x2),
            HealthIcon(CupertinoIcons.chevron_forward, size: 14, color: p.chevron),
          ],
        ]),
      ),
    );
  }
}

/// A titled card of [SetRow]s, hairline-separated.
Widget settingsGroup(BuildContext c, String title, List<Widget> rows) {
  final p = P.of(c);
  return Section(
    title,
    Surface(
      pad: const EdgeInsets.symmetric(horizontal: S.x4),
      child: Column(children: [
        for (var i = 0; i < rows.length; i++) ...[
          rows[i],
          if (i < rows.length - 1)
            Divider(color: p.line, height: 1, indent: bigText(c) ? 0 : 44),
        ],
      ]),
    ),
  );
}

/// Push a screen, keeping the enclosing domain accent. Returns when it pops,
/// so a caller whose own numbers the pushed screen can change is able to
/// re-read them.
Future<void> goto(BuildContext c, Widget w) =>
    Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w));

/// The one way into the profile stack. [ProfileAvatar] calls this — profile
/// is a pushed route, never a tab.
void openProfile(BuildContext c) => goto(c, const ProfileHome());

/// The way into Profile, in the top-right of every tab. It used to be a gear
/// on Home only, so four tabs out of five had no road to devices, battery,
/// export or settings.
class ProfileAvatar extends StatelessWidget {
  /// The tab's own accent, so the avatar reads as part of the header it sits
  /// in.
  final Color accent;
  final bool embedded;
  const ProfileAvatar({super.key, this.accent = C.domHome, this.embedded = false});

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    String? name;
    try {
      name = c.select<AppState, String?>((a) => a.user?['name'] as String?);
    } catch (_) {
      // No AppState above us (goldens): the plain glyph.
    }
    final initial = (name ?? '').trim();
    final l = AppLocalizations.of(c);
    final caption = l?.profileTitle ?? 'Profile';
    final label = l?.homeProfileSettings ?? 'Profile and settings';
    final parts = initial.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final initials = parts.isEmpty
        ? null
        : parts.length == 1
            ? parts.first.characters.first.toUpperCase()
            : '${parts.first.characters.first}${parts.last.characters.first}'.toUpperCase();
    final large = bigText(c);
    final content = large
        ? appleGlass(
            c,
            padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (initials == null)
                SystemSymbol('person.crop.circle.fill', Icons.account_circle, size: 18, color: p.on(accent))
              else
                Text(initials, style: F.cap.copyWith(color: p.on(accent), fontWeight: FontWeight.w700)),
              const SizedBox(width: S.x1),
              Flexible(child: Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: F.cap.copyWith(color: p.ink, fontWeight: FontWeight.w600))),
            ]),
          )
        : Container(
            width: S.tap, height: S.tap, alignment: Alignment.center,
            decoration: embedded ? null : BoxDecoration(color: p.inset, shape: BoxShape.circle,
              border: Border.all(color: p.cardEdge), boxShadow: p.el(1)),
            child: HealthIcon(LucideIcons.settings, size: 19, color: p.ink),
          );
    return Pressable(semanticLabel: label, onTap: () => openProfile(c),
        child: ExcludeSemantics(child: content));
  }
}

/// Display name for a language code, sourced from a small hardcoded table.
/// Add a row here when a contributor's `app_<code>.arb` lands — nothing else
/// to touch; the picker below only ever offers what [AppLocalizations]
/// actually has translations for.
const Map<String, String> _kLanguageNames = {
  'en': 'English',
  'es': 'Español',
  'fr': 'Français',
  'de': 'Deutsch',
  'zh': '中文',
  'hi': 'हिन्दी',
  'ru': 'Русский',
  'th': 'ไทย',
};

String _languageLabel(BuildContext c, String? code) => code == null
    ? (AppLocalizations.of(c)?.languageSystemDefault ?? 'System default')
    : (_kLanguageNames[code] ?? code);

Future<void> _pickLanguage(BuildContext c) async {
  final p = P.of(c);
  final ctrl = c.read<LocaleController>();
  final options = <String?>[null, ...AppLocalizations.supportedLocales.map((l) => l.languageCode)];
  await showHealthSheet<void>(
    context: c,
    backgroundColor: p.card,
    showDragHandle: true,
    // The default sheet is capped at 9/16 of the screen; with seven languages
    // the list overflowed it. Lift the cap and scroll if it still doesn't fit.
    isScrollControlled: true,
    useSafeArea: true, // a full-height sheet must not reach under the status bar
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final code in options)
              ListTile(
                title: Text(_languageLabel(sheet, code), style: F.body.copyWith(color: p.ink)),
                trailing: ctrl.code == code
                    ? HealthIcon(LucideIcons.check, size: 18, color: p.on(C.blue))
                    : null,
                onTap: () async {
                  await ctrl.setCode(code);
                  if (sheet.mounted) Navigator.of(sheet).pop();
                },
              ),
          ],
        ),
      ),
    ),
  );
}

/// Human-readable byte size. No dependency for four lines of arithmetic.
String formatBytes(int b) {
  if (b < 1024) return '$b B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${displayFixed(v, v < 10 ? 1 : 0)} ${units[i]}';
}

// ══════════════════ 1 · PROFILE HOME ══════════════════

/// What the profile screen still shows: who you are, how many sources are
/// live, and how much room the data takes.
///
/// The workouts / records / days / sessions counters are gone with the tile
/// that displayed them. They cost a `getRecords()` and a whole year-of-workouts
/// query on every open, so leaving the fields behind would have kept paying for
/// numbers nobody reads.
class ProfileStats {
  final String? name;
  final int sources;
  final int? storageBytes;

  const ProfileStats({this.name, this.sources = 0, this.storageBytes});
}

class ProfileHome extends StatefulWidget {
  const ProfileHome({super.key});

  @override
  State<ProfileHome> createState() => _ProfileHomeState();
}

class _ProfileHomeState extends State<ProfileHome> {
  /// Re-read after every screen this one pushes. It used to be a single
  /// `late final` Future, so pairing a band from My sources (which auto-pops
  /// straight back here) left the row reading "0 sources", and an import or a
  /// reset left Storage on the old size until the screen was left and
  /// re-entered.
  late Future<ProfileStats> _stats = _load();

  Future<ProfileStats> _load() async {
    final app = context.read<AppState>();
    final repo = app.repo;
    final sources = liveSources(app).length;
    if (repo == null) {
      return ProfileStats(
          name: app.user?['name'] as String?, sources: sources);
    }
    final bytes = await app.dataFileBytes();
    return ProfileStats(
      name: app.user?['name'] as String?,
      sources: sources,
      storageBytes: bytes,
    );
  }

  Future<void> _open(BuildContext c, Widget w) async {
    await goto(c, w);
    // A block body, not `=>`: the arrow form returns the assigned Future, which
    // setState asserts against (debug builds throw and skip the rebuild).
    if (!mounted) return;
    setState(() {
      _stats = _load();
    });
  }

  @override
  Widget build(BuildContext c) => FutureBuilder<ProfileStats>(
        future: _stats,
        builder: (c, snap) => ProfileHomeView(
          stats: snap.data,
          onDevices: () => _open(c, const MyDevices()),
          onSettings: () => _open(c, const MoreSettings()),
          onExport: () => _open(c, const DataScreen()),
          onEdit: () => _open(c, const EditProfile()),
          onCoach: () => _open(c, const ConnectedApps()),
          onAskCoach: () => _open(c,
              coachReadyNow(c) ? const CoachScreen() : const CoachSetup()),
          onHelp: () => _open(c, HelpScreen(band: bandGenerationOf(c.read<AppState>().paired))),
        ),
      );
}

class ProfileHomeView extends StatelessWidget {
  /// Null while the counts are still being read — the numbers are absent, not
  /// zero, and a zero rendered during a load is a wrong number on screen.
  final ProfileStats? stats;
  final VoidCallback? onDevices, onSettings, onExport, onEdit, onCoach, onHelp, onAskCoach;

  const ProfileHomeView(
      {super.key,
      this.stats,
      this.onDevices,
      this.onCoach,
      this.onAskCoach,
      this.onSettings,
      this.onExport,
      this.onEdit,
      this.onHelp,
      });

  @override
  Widget build(BuildContext c) {
    final l = AppLocalizations.of(c);
    final s = stats;
    return detailScaffold(
      c,
      l?.profileTitle ?? 'Profile',
      [
        Builder(builder: (c) {
          final battery = deviceBatteryOf(c);
          final status = [
            if (s != null)
              l?.profileSourcesCount(s.sources) ??
                  '${s.sources} source${s.sources == 1 ? '' : 's'}',
            if (battery != null)
              l?.profileBandBattery(battery.$1.round()) ??
                  'Band ${battery.$1.round()}%',
          ].join(' · ');
          return shortcutPair(c,
            actionShortcut(c, LucideIcons.watch, l?.profileMyDevices ?? 'My devices',
                onDevices, sub: status),
            actionShortcut(c, LucideIcons.settings, l?.profileSettingsRow ?? 'Settings', onSettings),
          );
        }),
        settingsGroup(c, l?.profileQuickAccessGroup ?? 'Quick access', [
          SetRow(LucideIcons.userPen, C.purple,
              l?.profileEditProfile ?? 'Edit profile',
              onTap: onEdit),
          if (onAskCoach != null)
            SetRow(LucideIcons.sparkles, C.purple,
                l?.profileAiCoach ?? 'AI coach', onTap: onAskCoach),
          SetRow(LucideIcons.watch, C.teal,
              'Garmin Connect',
              sub: 'Live-Sync (HR, HRV, Schlaf, Workouts) & Datenexport (ZIP)',
              onTap: () => goto(c, const GarminConnectScreen())),
          SetRow(LucideIcons.calendarRange, C.indigo,
              'Monate & Jahre (Langzeit-Verlauf)',
              sub: 'Monats- und Jahres-Rollups für Erholung, HRV, Ruhepuls, Strain & Schlaf',
              onTap: () => goto(c, const LongTermRollupsScreen())),
          SetRow(LucideIcons.plug, C.purple,
              uiText(c, 'Connected apps'),
              sub: uiText(c, 'AI coach, Garmin Connect, intervals.icu, weather, calendar, Hue'),
              onTap: onCoach),
          SetRow(LucideIcons.circleHelp, C.blue,
              l?.profileHelpRow ?? 'Help',
              onTap: onHelp),
          Builder(builder: (c) => SetRow(
              LucideIcons.languages, C.blue,
              AppLocalizations.of(c)?.profileLanguage ?? 'Language',
              sub: _languageLabel(c, c.watch<LocaleController>().code),
              onTap: () => _pickLanguage(c))),
        ]),
        settingsGroup(c, l?.profileYourDataGroup ?? 'Your data', [
          SetRow(LucideIcons.database, C.green,
              l?.profileStorage ?? 'Storage',
              value: s?.storageBytes == null
                  ? ''
                  : formatBytes(s!.storageBytes!),
              chevron: false),
          // Export straight from here: it used to be five taps deep,
          // behind a row named for its position ("More settings").
          SetRow(LucideIcons.download, C.green,
              l?.settingsExportBackupImportRowTitle ?? 'Export, backup, import',
              sub: l?.settingsExportBackupImportRowSub ??
                  'Spreadsheets, a full copy, and bringing history in',
              onTap: onExport),
        ]),
        settingsGroup(c, l?.profileCommunityGroup ?? 'Community', [
          SetRow.brand(brandGlyph('assets/icons/github.svg'), C.n500,
              l?.profileGithubTitle ?? 'GitHub',
              onTap: () => open3rdPartyLink(kGithubUrl)),
          SetRow.brand(brandGlyph('assets/icons/reddit.svg'), C.orange,
              l?.profileRedditTitle ?? 'Reddit',
              onTap: () => open3rdPartyLink(kRedditUrl)),
          SetRow.brand(brandGlyph('assets/icons/discord.svg'),
              C.indigo, l?.profileDiscordTitle ?? 'Discord',
              onTap: () => open3rdPartyLink(kDiscordUrl)),
          SetRow(LucideIcons.heartHandshake, C.pink,
              l?.profileSponsorTitle ?? 'Sponsor',
              onTap: () => open3rdPartyLink(kSponsorUrl)),
        ]),
      ],
    );
  }

}
