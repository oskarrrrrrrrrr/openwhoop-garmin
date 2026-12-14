import 'dart:typed_data';
import '../skeleton/guide_plot.dart';
import 'dart:ui' as ui;

import '../../l10n/display_text.dart';
// Logging an eating occasion.
//
// An occasion can be saved on its own. A food name and nutrients can also be
// entered directly, repeated from history, or filled from a barcode.

// The camera can suggest a name and a printed reference. A plate comparison
// needs the user's own weight and outlines. No nutrients come from the image.
//
// A SCAN PART-FILLS. That is the normal case, not a failure: only about 12% of
// products carry all seven core fields, and everything Open Food Facts hands
// over goes through `gateNutrients` first, which drops a physically impossible
// value rather than round it into range. Every box the lookup could not stand
// behind is left EMPTY for the user to type. None of it is a measurement —
// see `FoodSource.barcode`.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/db.dart';
import '../../data/day_label.dart';
import '../../data/food_history.dart';
import '../../data/food_templates.dart';
import '../../data/journal_fields.dart' show formatMinuteOfDay;
import '../../data/nutrition_store.dart';
import '../../data/off_lookup.dart';
import '../../l10n/app_localizations.dart';
import '../ui2.dart';
import 'journal_compose.dart' show OsTextField;
import 'log_workout.dart' show dayLabel;
import 'scan_barcode.dart';
import 'food_capture.dart';
import 'food_plate_estimate.dart';

part 'food_library.dart';
part 'food_quantity.dart';
part 'food_plate.dart';
part 'food_smart_search.dart';
part 'food_barcode_issue.dart';

enum FoodStart { camera, dictate, search }

class LogFoodSheet extends StatefulWidget {
  const LogFoodSheet({super.key, this.date, this.meal = 'snack', this.start, this.entry, this.energyOnly = false})
      : assert(!energyOnly || entry != null);

  final FoodStart? start;
  final String? date;
  final String meal;

  /// An existing entry to EDIT instead of logging a new one. Same id on save,
  /// and the sheet can remove it.
  final FoodEntry? entry;
  final bool energyOnly;

  /// Show as a bottom sheet. Resolves true when something was logged, edited
  /// or removed.
  static Future<bool?> show(
    BuildContext c, {
    String? date,
    String meal = 'snack',
    FoodStart? start,
    FoodEntry? entry,
    bool energyOnly = false,
  }) => showHealthSheet<bool>(
    context: c,
    isScrollControlled: true,
    sheetAnimationStyle: sheetMotion(c),
    backgroundColor: P.of(c).card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(R.xxl)),
    ),
    builder: (_) => SystemControls(
      allowPlatformViews: false,
      child: LogFoodSheet(date: date, meal: meal, start: start, entry: entry, energyOnly: energyOnly),
    ),
  );

  @override
  State<LogFoodSheet> createState() => _LogFoodSheetState();
}

class _LogFoodSheetState extends State<LogFoodSheet> {
  FoodEntry? get _editing => widget.entry?.sanitised;
  late String _date = _editing?.date ?? widget.date ?? todayLabel();
  late String _meal = _editing?.meal ?? widget.meal;

  /// When it was eaten, on [_date]. Defaults to now so the one-tap path is
  /// unchanged; picking one is how a meal gets logged after the fact. Null
  /// only for an edited entry that never had a time — it stays unrecorded
  /// rather than gaining one nobody chose.
  late TimeOfDay? _time = switch (widget.entry) {
    null => TimeOfDay.now(),
    FoodEntry(atTs: final ts?) =>
      TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(ts * 1000)),
    _ => null,
  };

  /// Search over everything ever logged, not just the last five.
  final _query = TextEditingController();
  final _scroll = ScrollController();
  bool _hasHistory = false;

  final _label = TextEditingController();
  final _labelFocus = FocusNode();
  bool _hasFoodName = false;
  bool _capturing = false;
  bool _dictationRequested = false;
  String? _photoName;
  Uint8List? _photoPreview;
  bool _estimated = false;
  List<FoodLabelAmount> _photoReferences = const [];
  FoodPortion? _quantity;
  bool _correctingBarcode = false;

  Future<void> _editQuantity() async {
    if (_looking || _writing || _scanned != null) return;
    final name = _label.text.trim();
    if (name.isEmpty) return;
    FocusScope.of(context).unfocus();
    final edit = await _foodPage<_QuantityEdit>(
      context,
      _FoodQuantityPage(name, _quantity, name == _photoName, _photoReferences, _date, _atTs,
          preview: _photoPreview, estimated: _estimated),
    );
    if (!mounted || edit == null || _writing || _scanned != null ||
        _label.text.trim() != name || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _quantity = edit.portion;
      _estimated = edit.estimated;
    });
  }

  Future<void> _reportBarcode() async {
    final scan = _scanned;
    if (scan == null || _looking || _writing) return;
    FocusScope.of(context).unfocus();
    final correct = await _foodPage<bool>(context, _BarcodeIssuePage(scan.barcode));
    if (!mounted || correct != true || _scanned != scan || _writing ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _correctingBarcode = true;
      _outcome = null;
      _scanned = null;
      _quantity = null;
      for (final field in [_portion, _kcal, _protein, _carbs, _fat, _fibre]) {
        field.clear();
      }
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _labelFocus.requestFocus();
  }

  Future<void> _suggestName() async {
    if (_capturing || _looking || _writing || _scanned != null || _hasFoodName) return;
    _capturing = true;
    FocusScope.of(context).unfocus();
    try {
      final result = await chooseFoodName(context);
      if (!mounted || result == null || _writing || _looking || _scanned != null ||
          _hasFoodName || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      _photoName = result.name;
      _photoPreview = result.preview;
      _photoReferences = result.references;
      _label.value = TextEditingValue(
        text: result.name, selection: TextSelection.collapsed(offset: result.name.length),
      );
      if (_showRecent) _toggleHistory();
      if (_scroll.hasClients) _scroll.jumpTo(0);
      if (_photoReferences.isNotEmpty || _photoPreview != null) await _editQuantity();
    } finally {
      _capturing = false;
    }
  }

  bool _listMode = false;

  void _switchListMode() {
    if (_looking || _writing || _reviewing || _hasNumbers ||
        _scanned != null || _quantity != null || _editing != null) {
      return;
    }
    setState(() {
      _listMode = !_listMode;
      if (!_listMode) _label.text = _label.text.replaceAll('\n', ';');
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        _labelFocus.requestFocus();
      }
    });
  }

  List<Widget> _listFields(BuildContext c) => [
    const SizedBox(height: S.x3),
    _caption(c, _de
        ? 'Eine Zutat pro Zeile oder mit „und“ trennen. Gib für jede Zutat eine Menge an.'
        : 'Enter one ingredient per line or separate with “and”. Include an amount for each.'),
    const SizedBox(height: S.x3),
    OsTextField(
      controller: _label,
      focusNode: _labelFocus,
      lines: 5,
      keyboard: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      label: _de ? 'Zutatenliste' : 'Ingredient list',
      hint: _de ? '2 Eier und 1 Scheibe Brot' : '2 eggs and 1 slice bread',
    ),
    const SizedBox(height: S.x3),
    ValueListenableBuilder<TextEditingValue>(
      valueListenable: _label,
      builder: (_, input, _) {
        final parts = parseFoodPortions(input.text);
        if (parts.isEmpty) {
          if (input.text.trim().isEmpty) return const SizedBox.shrink();
          return _caption(c, input.text.length > 500
              ? (_de ? 'Bitte auf 500 Zeichen kürzen.' : 'Shorten to 500 characters.')
              : (_de ? 'Prüfe alle Mengen und Einheiten, z. B. ½ EL Öl oder 100 g Reis.'
                  : 'Check all amounts and units, e.g. ½ tbsp oil or 100 g rice.'));
        }
        return _group(c, [
          for (final part in parts)
            Text('${part.name} · ${_foodAmount(c, part.amount, part.unit)}',
                style: F.body.copyWith(color: P.of(c).ink)),
        ]);
      },
    ),
    TextButton(onPressed: _switchListMode,
        child: Text(_de ? 'Zurück zum Formular' : 'Back to form')),
  ];

  bool _reviewing = false;
  bool get _hasNumbers => [_kcal, _protein, _carbs, _fat, _fibre]
      .any((f) => f.text.trim().isNotEmpty);

  Future<void> _reviewPortions() async {
    if (_photoName != null || _reviewing || _writing || _looking || _hasNumbers || _editing != null ||
        _scanned != null || _quantity != null) {
      return;
    }
    final input = _label.text;
    final portions = parseFoodPortions(input);
    if (portions.isEmpty) return;
    final date = _date, meal = _meal, at = _atTs;
    bool valid() => mounted && ModalRoute.isCurrentOf(context) == true &&
        !_writing && !_looking && _scanned == null && _quantity == null && !_hasNumbers &&
        _label.text == input && _date == date && _meal == meal && _atTs == at;
    _reviewing = true;
    _labelFocus.unfocus();
    try {
      final templates = await FoodLibrary.load();
      if (!mounted || !valid()) return;
      final rows = <FoodEntry>[];
      final details = <String>[];
      final id = NutritionDb.newId();
      for (final (i, part) in portions.indexed) {
        final matches = templates.where((t) => t.unit == part.unit &&
            t.label.trim().toLowerCase() == part.name.toLowerCase());
        final match = matches.singleOrNull;
        final row = match?.forMeal(amount: part.amount, date: date, meal: meal, atTs: at) ??
            FoodEntry(id: '${id}_$i', date: date, meal: meal, atTs: at,
              label: part.name, quantity: part.amount, unit: part.unit, confirmed: true);
        rows.add(row);
        details.add('${row.label} · ${_ingredientValues(context, row)}');
      }
      final confirmed = await confirmFoodPortions(context,
          '${foodMealLabel(context, meal)} · $date', details);
      if (!confirmed || !valid()) return;
      _writing = true;
      final db = await LocalDb.instance;
      final batch = db.batch();
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final (i, row) in rows.indexed) {
        batch.insert('food_entry', {...row.sanitised.toRow(now), 'id': '${id}_$i'});
      }
      // A failure rolls the entire list back, even for a repeated ingredient.
      await batch.commit(noResult: true);
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop(true);
      }
    } catch (_) {
      _writing = false;
      _sayFailed((l) => l?.nutritionSaveFailed ?? 'Not saved. Try again.');
    } finally {
      _reviewing = false;
    }
  }

  void _nameChanged() {
    final name = _label.text.trim();
    final clearPhoto = _photoName != null && _photoName != name;
    final clearAmount = _quantity != null && _quantity!.name != name;
    if (name.isNotEmpty != _hasFoodName || clearPhoto || clearAmount) {
      setState(() {
        _hasFoodName = name.isNotEmpty;
        if (clearPhoto) {
          _photoName = null;
          _photoPreview = null;
          _photoReferences = const [];
        }
        if (clearAmount) {
          _quantity = null;
          _estimated = false;
        }
      });
    }
  }

  final _kcal = TextEditingController();
  final _kcalFocus = FocusNode();
  final _protein = TextEditingController();
  final _proteinFocus = FocusNode();
  final _carbs = TextEditingController();
  final _fat = TextEditingController();
  final _fibre = TextEditingController();

  /// Grams. Only on screen once a scan has landed — the numbers arrive per
  /// 100 g and somebody who ate one 33 g packet should not have to do the
  /// arithmetic themselves.
  final _portion = TextEditingController();

  List<FoodHistoryItem> _recent = const [];
  FoodHistoryFilter _filter = FoodHistoryFilter.recent;
  String _search = '';
  int _request = 0;
  int _limit = 5;
  bool _more = false;
  bool _loadingHistory = false;
  bool _historyFailed = false;
  bool _changingFavorite = false;
  bool _showRecent = false;

  /// The last scan's product, when it produced one. Holds the per-100 g
  /// figures the portion field rescales from, and its barcode becomes the
  /// entry's `foodKey`.
  OffProduct? _scanned;
  bool _rescaledScan = false;
  String _lastPortionText = '';

  /// What the last lookup did, for the card that says so. Null before the
  /// first scan of this sheet.
  OffOutcome? _outcome;
  bool _looking = false;

  @override
  void initState() {
    super.initState();
    final e = _editing;
    if (e == null) {
      _label.addListener(_nameChanged);
      _loadRecent();
      _query.addListener(_searchChanged);
      if (widget.start != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
          switch (widget.start!) {
            case FoodStart.camera: _suggestName();
            case FoodStart.dictate: _startEntry(dictate:true);
            case FoodStart.search: if(!_showRecent) _toggleHistory();
          }
        });
      }
    } else {
      _label.text = e.label;
      if (e.quantity case final amount? when amount.isFinite && amount > 0) {
        _quantity = (name: e.label, amount: amount, unit: e.unit);
        _estimated = _plateEstimate(e);
      }
      // Reopening a fractional serving must not round its nutrients on save.
      final template = e.foodKey?.startsWith('recipe:v1:') == true ||
          e.foodKey?.startsWith('personal:v1:') == true;
      String initial(double? v) => template && v != null ? _input(v) : _plain(v);
      _kcal.text = initial(e.kcal);
      _protein.text = initial(e.proteinG);
      _carbs.text = initial(e.carbsG);
      _fat.text = initial(e.fatG);
      _fibre.text = initial(e.fibreG);
      if (!widget.energyOnly) _loadScanned(e);
    }
    _portion.addListener(_rescale);
  }

  /// A scanned entry reopens with its product attached, so changing the
  /// portion rescales the numbers the same way it did when it was logged.
  /// The portion is set BEFORE the product, so the listener does not
  /// overwrite numbers the user may have typed over since.
  Future<void> _loadScanned(FoodEntry e) async {
    final key = e.foodKey;
    if (e.source != FoodSource.barcode || key == null) return;
    final row = await NutritionDb.foodDef(await LocalDb.instance, key);
    if (row == null || row['source'] != 'barcode' || !mounted) return;
    setState(() {
      _portion.text = e.quantity == null ? '' : _input(e.quantity!);
      _scanned = OffProduct.fromDefRow(row);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _labelFocus.dispose();
    _kcalFocus.dispose();
    _proteinFocus.dispose();
    _portion.removeListener(_rescale);
    for (final t in [
      _query,
      _label,
      _kcal,
      _protein,
      _carbs,
      _fat,
      _fibre,
      _portion,
    ]) {
      t.dispose();
    }
    super.dispose();
  }

  void _searchChanged() {
    final search = _query.text.trim();
    if (_search == search) return;
    _search = search;
    _resetHistory();
  }

  void _resetHistory() {
    _limit = _filter == FoodHistoryFilter.recent && _search.isEmpty ? 5 : 10;
    _loadRecent();
  }

  Future<void> _loadRecent({bool keepRows = false}) async {
    final request = ++_request;
    setState(() {
      _loadingHistory = !keepRows;
      _historyFailed = false;
    });
    try {
      final db = await LocalDb.instance;
      if (!mounted || request != _request) return;
      final rows = await foodHistory(
        db,
        filter: _filter,
        query: _search,
        limit: _limit + 1,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _recent = rows.take(_limit).toList();
        _more = rows.length > _limit;
        if (rows.isNotEmpty) _hasHistory = true;
        _loadingHistory = false;
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _loadingHistory = false;
        _historyFailed = true;
      });
    }
  }

  Future<void> _toggleFavorite(FoodHistoryItem item) async {
    if (_changingFavorite || _writing) return;
    setState(() => _changingFavorite = true);
    try {
      await item.setFavorite(await LocalDb.instance, !item.favorite);
      if (mounted) await _loadRecent(keepRows: !_loadingHistory);
    } catch (_) {
      if (!mounted) return;
      _sayFailed(
        (_) => _de
            ? 'Favorit konnte nicht geändert werden. Bitte erneut versuchen.'
            : 'Could not change favorite. Try again.',
      );
    } finally {
      if (mounted) setState(() => _changingFavorite = false);
    }
  }

  bool get _de => Localizations.localeOf(context).languageCode == 'de';

  Future<void> _openLibrary() async {
    if (_writing || _looking) return;
    FocusScope.of(context).unfocus();
    final entry = await _foodPage<FoodEntry>(
      context,
      _FoodLibraryPage(date: _date, meal: _meal, atTs: _atTs),
    );
    if (mounted && entry != null) await _write(entry);
  }

  void _toggleHistory() {
    if (_looking || _writing || _reviewing) return;
    FocusScope.of(context).unfocus();
    setState(() => _showRecent = !_showRecent);
  }

  void _startEntry({String? input, bool dictate = false}) {
    if (_looking || _writing) return;
    if (_showRecent) _toggleHistory();
    if (input != null && !_hasFoodName) {
      _label.value = TextEditingValue(
        text: input, selection: TextSelection.collapsed(offset: input.length),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _labelFocus.requestFocus();
      if (_dictationRequested != dictate) {
        setState(() => _dictationRequested = dictate);
      }
    });
  }

  Future<void> _createFood() async {
    if (_looking || _writing) return;
    FocusScope.of(context).unfocus();
    final action = await _createOptions(context);
    if (!mounted || action == null || ModalRoute.isCurrentOf(context) != true) return;
    if (action == _CreateFood.quick) {
      _startEntry(input: !_showRecent || _search.isEmpty ? null : _search);
      return;
    }
    try {
      final all = await FoodLibrary.load();
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final saved = await _foodPage<bool>(
        context, _FoodEditor(action == _CreateFood.recipe, all),
      );
      if (mounted && saved == true && ModalRoute.isCurrentOf(context) == true) {
        await _openLibrary();
      }
    } catch (_) {
      if (mounted) {
        _sayFailed((_) => _de
            ? 'Vorlagen konnten nicht geladen werden.'
            : 'Could not load your foods.');
      }
    }
  }

  Widget _searchTools(BuildContext c) {
    final p = P.of(c);
    return Row(children: [
      Expanded(
        child: Pressable(
          key: const ValueKey('food-smart-search'),
          onTap: _toggleHistory,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: S.x3, vertical: S.x2),
            decoration: BoxDecoration(color: p.card2, borderRadius: R.rPill),
            child: Row(children: [
              HealthIcon(LucideIcons.search, size: 19, color: p.on(C.domFood)),
              const SizedBox(width: S.x2),
              Expanded(child: Text('Smart Search', style: F.subhead.copyWith(color: p.ink))),
            ]),
          ),
        ),
      ),
      if (!_hasFoodName && Theme.of(c).platform == TargetPlatform.iOS)
        _foodTool(c, _de ? 'Foto oder Etikett' : 'Photo or label', LucideIcons.camera,
            _suggestName, key: const ValueKey('food-camera')),
      _foodTool(c, _de ? 'Per Tastatur diktieren' : 'Dictate with keyboard',
          LucideIcons.mic, () => _startEntry(dictate: true)),
      _foodTool(c, _de ? 'Erstellen' : 'Create', LucideIcons.ellipsis,
          _createFood, key: const ValueKey('food-create')),
    ]);
  }

  Widget _retryHistory() => TextButton.icon(
    icon: const HealthIcon(LucideIcons.refreshCw, size: 18),
    label: Text(_de ? 'Verlauf erneut laden' : 'Retry loading history'),
    onPressed: _loadRecent,
  );

  Widget _history(BuildContext c) {
    final l = AppLocalizations.of(c);
    final p = P.of(c);
    final de = _de;
    final empty = _search.isNotEmpty
        ? (_filter == FoodHistoryFilter.recent
              ? l?.logFoodSearchNoMatch ??
                    'Nothing you have logged matches that.'
              : de
              ? 'Keine Treffer in dieser Auswahl.'
              : 'No matches in this list.')
        : switch (_filter) {
            FoodHistoryFilter.favorites =>
              de
                  ? 'Tippe bei einem Lebensmittel auf den Stern, um es hier zu speichern.'
                  : 'Tap the star next to a food to save it here.',
            FoodHistoryFilter.frequent =>
              de
                  ? 'Hier erscheinen Lebensmittel ab dem zweiten Eintrag.'
                  : 'Foods appear here once you log them twice.',
            FoodHistoryFilter.recent =>
              de ? 'Noch keine Einträge.' : 'No entries yet.',
          };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_historyFailed)
          _retryHistory()
        else if (_loadingHistory)
          Text(
            de ? 'Verlauf wird geladen …' : 'Loading history…',
            style: F.cap.copyWith(color: p.ink2),
          )
        else if (_recent.isEmpty)
          Semantics(
            liveRegion: true,
            child: Text(empty, style: F.cap.copyWith(color: p.ink2)),
          )
        else ...[
          Text(
            de
                ? 'Tippe auf ein Lebensmittel, um die letzte Portion direkt einzutragen.'
                : 'Tap a food to log its last portion immediately.',
            style: F.cap.copyWith(color: p.ink2),
          ),
          for (final (index, item) in _recent.indexed) ...[
            if (index > 0) Divider(color: p.line, height: 1),
            if (_filter == FoodHistoryFilter.recent &&
                (index == 0 || _recent[index - 1].entry.date != item.entry.date))
              Padding(
                padding: const EdgeInsets.only(top: S.x3),
                child: _caption(c, item.entry.date),
              ),
            _historyRow(c, item),
          ],
          if (_more)
            TextButton(
              onPressed: () {
                _limit += 10;
                _loadRecent(keepRows: true);
              },
              child: Text(de ? 'Mehr anzeigen' : 'Show more'),
            ),
        ],
      ],
    );
  }

  Widget _historyRow(BuildContext c, FoodHistoryItem item) {
    final p = P.of(c);
    final de = _de;
    final entry = item.entry;
    final detail = _portionDetail(
      c,
      item,
      frequent: _filter == FoodHistoryFilter.frequent,
    );
    final favoriteLabel = item.favorite
        ? (de
              ? '${entry.label} aus Favoriten entfernen'
              : 'Remove ${entry.label} from favorites')
        : (de
              ? '${entry.label} zu Favoriten hinzufügen'
              : 'Add ${entry.label} to favorites');
    return Row(
      key: ValueKey(entry.id),
      children: [
        Expanded(
          child: FoodRow(
            entry: entry,
            detail: detail,
            trailing: LucideIcons.plus,
            actionLabel: de ? 'Eintragen' : 'Log',
            onTap: _looking
                ? null
                : () => _write(
                    item.forMeal(date: _date, meal: _meal, atTs: _atTs),
                  ),
          ),
        ),
        Tooltip(
          message: favoriteLabel,
          excludeFromSemantics: true,
          child: Semantics(
            toggled: item.favorite,
            child: Pressable(
              semanticLabel: favoriteLabel,
              onTap: _changingFavorite ? null : () => _toggleFavorite(item),
              child: HealthIcon(
                item.favorite ? Icons.star_rounded : Icons.star_border_rounded,
                color: item.favorite ? p.on(C.domFood) : p.ink2,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Set while a write is in flight and kept through the pop that follows:
  /// a second tap before the sheet closes would otherwise insert the same
  /// meal twice under a fresh id.
  bool _writing = false;

  Future<void> _write(FoodEntry e) async {
    if (_writing) return;
    _writing = true;
    final energy = widget.energyOnly ? _num(_kcal) : null;
    try {
      final db = await LocalDb.instance;
      if (widget.energyOnly) {
        e = await NutritionDb.addMissingEnergy(db, e.id, energy!);
      } else if (_editing != null) {
        await NutritionDb.update(db, e);
      } else {
        await NutritionDb.put(db, e);
      }
    } catch (err) {
      // Every caller is a fire-and-forget onTap, so a rethrow only reached
      // the global error log: the sheet sat there unchanged and a locked or
      // full database looked exactly like a save that worked.
      debugPrint('log food: save failed: $err');
      _writing = false;
      _sayFailed((l) => l?.nutritionSaveFailed ??
          'Not saved — the meal is still here. Try again.');
      return;
    }
    if (!mounted) return;
    if (_editing != null) {
      final l = AppLocalizations.of(context);
      final saved = l?.mealEditSaved(e.label) ?? 'Saved · ${e.label}';
      final nutrients = _foodNutrients(context, e);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('$saved · $nutrients')),
      );
    }
    Navigator.of(context).pop(true);
  }

  void _sayFailed(String Function(AppLocalizations?) text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(text(AppLocalizations.of(context)))));
  }

  /// Removing is destructive and there is no undo, so the entry is named back
  /// before it goes.
  Future<void> _remove(FoodEntry e) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmRemove(
      context,
      title: l?.nutritionRemoveTitle(e.label) ?? 'Remove ${e.label}?',
      body: l?.nutritionRemoveBody ??
          'It leaves the day and every average that counted it. There is no '
              'undo.',
    );
    if (!ok) return;
    try {
      await NutritionDb.delete(await LocalDb.instance, e.id);
    } catch (err) {
      debugPrint('log food: remove failed: $err');
      _sayFailed((l) => l?.nutritionRemoveFailed ??
          'Not removed — the meal is still there. Try again.');
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  /// Epoch seconds for [_time] on [_date], or null when no time is set.
  int? get _atTs {
    final t = _time;
    final d = DateTime.tryParse(_date);
    if (t == null || d == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute)
            .millisecondsSinceEpoch ~/
        1000;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await pickDate(
      context: context,
      initialDate: DateTime.tryParse(_date) ?? now,
      firstDate: DateTime(2000),
      lastDate: now,
    );
    if (picked != null && mounted) setState(() => _date = dayLabelOf(picked));
  }

  Future<void> _pickTime() async {
    final picked = await pickTime(
      context: context,
      initialTime: _time ?? TimeOfDay.now(),
    );
    if (picked != null && mounted) setState(() => _time = picked);
  }

  FoodEntry _base({
    required String label,
    FoodSource source = FoodSource.manual,
  }) => FoodEntry(
    id: NutritionDb.newId(),
    date: _date,
    meal: _meal,
    label: label,
    atTs: _atTs,
    source: source,
  );

  /// Blank is unknown, never zero — and a typo is NEITHER. "1,200" or
  /// "850 kcal" used to arrive here as the same null as an empty field and the
  /// meal was written with the energy silently dropped.
  double? _num(TextEditingController t) => Typed.of(t.text).value;

  // ── the barcode path ──────────────────────────────────────────────────────

  /// Scan, then look the code up.
  ///
  /// Lookup is on by default, so this normally goes straight to the camera.
  /// The prompt below is for the person who turned it OFF and then tapped
  /// Scan: refusing silently there reads as a broken scanner. It is asked
  /// BEFORE the camera opens, not after — someone who would decline should not
  /// have pointed their phone at a packet first.
  Future<void> _scan() async {
    if (!offLookupAllowed) {
      final agreed = await _askLookupConsent(context);
      if (agreed != true || !mounted) return;
      // Awaited so the consent is on disk before the camera opens. A write
      // that fails only means being asked again next launch — the direction
      // that cannot hurt anyone.
      await setOffLookupAllowed(true);
      if (!mounted) return;
    }
    final code = await scanBarcode(context);
    if (code == null || !mounted) return;
    setState(() {
      _looking = true;
      _outcome = null;
    });
    try {
      final result = await _lookup(code);
      if (!mounted) return;
      setState(() {
        _outcome = result.outcome;
        if (result.product case final product?) {
          _apply(product);
        } else {
          // A failed scan keeps typed data but removes the previous barcode.
          _scanned = null;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _scanned = null);
      _sayFailed((l) => l?.wellnessLoadFailedTitle ?? 'This could not be read');
    } finally {
      if (mounted) setState(() => _looking = false);
    }
  }

  /// Cache first. `food_def` is keyed by barcode, so the second scan of the
  /// same packet is a local read and openfoodfacts.org hears nothing.
  Future<OffResult> _lookup(String code) async {
    final db = await LocalDb.instance;
    final cached = await NutritionDb.foodDef(db, code);
    // Only a row this path wrote. Crediting Open Food Facts for a dictionary
    // entry that came from somewhere else would be an attribution in the
    // wrong direction, which is its own kind of licence problem.
    if (cached != null && cached['source'] == 'barcode') {
      return OffResult(OffOutcome.ok, OffProduct.fromDefRow(cached));
    }
    final res = await fetchOffProduct(code);
    final p = res.product;
    if (p != null) await NutritionDb.putFoodDef(db, p.toDefRow());
    return res;
  }

  /// Fill the form from a product. Every box the gates could not stand behind
  /// is CLEARED rather than left holding the previous scan's number.
  void _apply(OffProduct p) {
    _correctingBarcode = false;
    _quantity = null;
    _photoName = null;
    _photoPreview = null;
    _estimated = false;
    _photoReferences = const [];
    _scanned = p;
    _label.text = _productLabel(p);
    _portion.text = _input(p.defaultPortionG);
    _fillFrom(p, p.defaultPortionG);
  }

  /// The portion field changed, so the five numbers change with it. Only when
  /// a scan is what put them there — a typed number is the user's and is never
  /// overwritten.
  void _rescale() {
    // The controller also announces focus and selection changes. Those must
    // not undo a manual nutrient correction or reset a saved portion.
    if (_portion.text == _lastPortionText) return;
    _lastPortionText = _portion.text;
    final p = _scanned;
    final g = Typed.of(_portion.text).value;
    if (p == null) return;
    if (g == null || g <= 0) {
      // Do not carry the previous portion's numbers into an empty portion.
      _rescaledScan = true;
      for (final field in [_kcal, _protein, _carbs, _fat, _fibre]) {
        field.clear();
      }
      return;
    }
    _fillFrom(p, g);
  }

  /// What to say about the last lookup, or null when there is nothing to say
  /// — which is the case when it worked.
  ///
  /// Every branch ends in the same place on purpose: type the numbers off the
  /// pack. That is the fallback, it always was, and none of these are errors
  /// the user did anything to cause.
  StatusCard? _lookupProblem(BuildContext c) {
    final o = _outcome;
    if (o == null) return null;
    // A product whose numbers all survived needs no card; the filled boxes
    // are the answer.
    if (o == OffOutcome.ok && _scanned?.isBare != true) return null;
    final l = AppLocalizations.of(c);
    return switch (o) {
      OffOutcome.ok => StatusCard(
          l?.logFoodNoNumbersTitle ?? 'No numbers for this one',
          l?.logFoodNoNumbersBody ??
              'Open Food Facts has the product but nothing usable on its '
                  'nutrition — or what it had did not survive a sanity check.',
          icon: LucideIcons.scanBarcode,
        ),
      OffOutcome.notFound => StatusCard(
          l?.logFoodNotFoundTitle ?? 'Not in Open Food Facts',
          l?.logFoodNotFoundBody ?? 'Nobody has added this barcode yet.',
          icon: LucideIcons.scanBarcode,
        ),
      OffOutcome.flagged => StatusCard(
          l?.logFoodFlaggedTitle ?? 'This record is flagged as wrong',
          l?.logFoodFlaggedBody ??
              'Open Food Facts marks this product as containing errors, so none '
                  'of its numbers were filled in.',
          icon: LucideIcons.triangleAlert,
        ),
      OffOutcome.unreachable => StatusCard(
          l?.logFoodUnreachableTitle ?? 'No answer from Open Food Facts',
          l?.logFoodUnreachableBody ??
              'The lookup could not reach openfoodfacts.org.',
          icon: LucideIcons.cloudOff,
        ),
      OffOutcome.refused => StatusCard(
          l?.logFoodRefusedTitle ?? 'Barcode lookup is off',
          l?.logFoodRefusedBody ??
              'Nothing was sent. You can turn it on in Settings › Privacy.',
          icon: LucideIcons.scanBarcode,
        ),
    };
  }

  /// What basis the boxes are on. The pack's own serving is named when the
  /// record states one, because "33 g" beside a 400 g jar is the difference
  /// between a spoonful and a fortnight.
  String _portionNote(BuildContext c, OffProduct p) {
    final l = AppLocalizations.of(c);
    final base = l?.logFoodPortionNoteBase ??
        'Open Food Facts lists this per 100 g. Change the portion and '
            'the numbers follow.';
    if (p.servingLabel.isEmpty && p.servingG == null) return base;
    final serving =
        p.servingLabel.isNotEmpty ? p.servingLabel : '${_plain(p.servingG)} g';
    return l?.logFoodPortionNoteServing(serving) ?? '$base The pack’s own serving is $serving.';
  }

  void _fillFrom(OffProduct p, double grams) {
    _rescaledScan = true;
    final v = p.forPortion(grams);
    _kcal.text = _plain(v.kcal);
    _protein.text = _plain(v.proteinG);
    _carbs.text = _plain(v.carbsG);
    _fat.text = _plain(v.fatG);
    _fibre.text = _plain(v.fibreG);
  }

  /// The number fields that were typed into and cannot be read.
  List<String> _unreadable(BuildContext c) {
    final l = AppLocalizations.of(c);
    return [
      for (final (name, ctl) in [
        (l?.logFoodEnergyLabel ?? 'Energy', _kcal),
        (l?.logFoodProteinLabel ?? 'Protein', _protein),
        (l?.logFoodCarbsLabel ?? 'Carbs', _carbs),
        (l?.logFoodFatLabel ?? 'Fat', _fat),
        (l?.logFoodFibreLabel ?? 'Fibre', _fibre),
        if (_scanned != null) (l?.logFoodPortionLabel ?? 'Portion', _portion),
      ])
        if (Typed.of(ctl.text).bad) name,
    ];
  }

  void _saveMeal() {
    final c = context;
    final l = AppLocalizations.of(c);
    final label = _label.text.trim();
    if (_editing == null &&
        label.isEmpty &&
        _scanned == null &&
        [
          _kcal,
          _protein,
          _carbs,
          _fat,
          _fibre,
        ].every((field) => field.text.trim().isEmpty)) {
      _write(_base(label: foodMealLabel(c, _meal)));
      return;
    }
    // Both used to be a bare return under an enabled-looking
    // button: nothing happened, nothing was said, and the typed
    // numbers were thrown away by the only control that reacted.
    if (label.isEmpty) {
      ScaffoldMessenger.of(c).showSnackBar(
        SnackBar(
          content: Text(
            l?.logFoodSayWhatFirst ??
                'Say what it was first.',
          ),
        ),
      );
      return;
    }
    final bad = _unreadable(c);
    if (bad.isNotEmpty) {
      sayUnreadable(c, bad);
      return;
    }
    final scan = _scanned;
    if (_editing == null && scan == null && _photoName == null && _quantity == null &&
        !_hasNumbers && parseFoodPortions(label).isNotEmpty) {
      _reviewPortions();
      return;
    }
    final b = _base(label: label);
    // An edit keeps its id and everything this form does not
    // show — the nutrients only the coach writes, the note —
    // rather than dropping them as a side effect.
    final o = _editing;
    final original = _correctingBarcode ? null : o;
    final grams = scan == null ? null : _num(_portion);
    if (grams != null && grams <= 0) {
      sayUnreadable(c, [l?.logFoodPortionLabel ?? 'Portion']);
      return;
    }
    final changed = scan != null && _rescaledScan;
    final scaled = changed && grams != null ? scan.forPortion(grams) : null;
    // Keep unrounded label values only while the corresponding box still
    // matches the preview. Manual edits, including clearing a field, win.
    double? nutrient(TextEditingController field, double? value, double? old) {
      final exact = changed ? value : old;
      if (scan != null && field.text == _plain(exact)) return exact;
      return _num(field);
    }
    // Nutrients typed without a portion are manual input. An unconfirmed
    // photo by itself must remain a name only, even when reopened.
    final photo = (_photoName == label || original?.source == FoodSource.photo) &&
        (_quantity != null || !_hasNumbers);
    _write(
      FoodEntry(
        id: o?.id ?? b.id,
        date: b.date,
        meal: b.meal,
        label: label,
        atTs: b.atTs,
        // The barcode, so a repeat of this food is a local
        // read — and so the row can say where its numbers came
        // from. NOT `verified`: see FoodSource.barcode.
        foodKey: scan?.barcode ?? original?.foodKey,
        quantity: scan == null ? _quantity?.amount : grams,
        unit: scan == null ? (_quantity?.unit ?? original?.unit ?? 'g') : 'g',
        sugarG: changed ? scaled?.sugarG : original?.sugarG,
        satFatG: changed ? scaled?.satFatG : original?.satFatG,
        sodiumMg: changed ? scaled?.sodiumMg : original?.sodiumMg,
        ironMg: changed ? null : original?.ironMg,
        calciumMg: changed ? null : original?.calciumMg,
        note: o == null && _estimated && photo
            ? (_de ? _plateNoteDe : _plateNoteEn)
            : o != null && _plateEstimate(o) && !_estimated ? '' : o?.note ?? '',
        source: scan != null
            ? FoodSource.barcode
            : photo
            ? FoodSource.photo
            : FoodSource.manual,
        kcal: nutrient(_kcal, scaled?.kcal, original?.kcal),
        proteinG: nutrient(_protein, scaled?.proteinG, original?.proteinG),
        carbsG: nutrient(_carbs, scaled?.carbsG, original?.carbsG),
        fatG: nutrient(_fat, scaled?.fatG, original?.fatG),
        fibreG: nutrient(_fibre, scaled?.fibreG, original?.fibreG),
        confirmed: !photo || _quantity != null,
      ),
    );
  }

  Widget _timeOrDate(
    BuildContext c,
    IconData icon,
    String title,
    String value,
    VoidCallback onTap,
  ) {
    final p = P.of(c);
    return Pressable(
      semanticLabel: '$title, $value',
      onTap: onTap,
      child: Wrap(
        spacing: S.x1,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          HealthIcon(icon, size: 16, color: p.ink2),
          Text(title, style: F.cap.copyWith(color: p.ink2)),
          Text(value, style: F.cap.copyWith(color: p.on(C.blue))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    if (_showRecent) {
      return _SmartSearch(
        meal: foodMealLabel(c, _meal),
        filter: _filter,
        choose: (value) {
          if (_filter == value) return;
          _filter = value;
          _resetHistory();
        },
        query: _query,
        back: _toggleHistory,
        create: _createFood,
        library: _openLibrary,
        useText: _hasFoodName ? null : (text) => _startEntry(input: text),
        camera: !_hasFoodName && _scanned == null && Theme.of(c).platform == TargetPlatform.iOS
            ? _suggestName : null,
        scan: () {
          _toggleHistory();
          _scan();
        },
        dictate: () => _startEntry(dictate: true),
        suggestions: _historyFailed || _loadingHistory
            ? const [] : _recent.map((item) => item.entry.label),
        results: _history(c),
      );
    }
    final keyboardInset = MediaQuery.viewInsetsOf(c).bottom;
    final showLookup =
        _editing == null &&
        (keyboardInset == 0 || !_hasFoodName);
    final typingMeal = keyboardInset > 0 && !widget.energyOnly;
    final title = Row(
      children: [
        Expanded(
          child: typingMeal
              ? Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextFieldTapRegion(
                    child: TextButton.icon(
                      onPressed: () {
                        FocusScope.of(c).unfocus();
                        if (_scroll.hasClients) _scroll.jumpTo(0);
                      },
                      icon: const HealthIcon(LucideIcons.chevronDown, size: 18),
                      label: Text(foodMealLabel(c, _meal)),
                    ),
                  ),
                )
              : Text(
                  widget.energyOnly
                      ? _editing!.label
                      : _editing != null
                      ? (l?.logFoodEditTitle ?? 'Edit this entry')
                      : (l?.logFoodTitle ?? 'Log an eating occasion'),
                  style: F.t2.copyWith(color: p.ink),
                ),
        ),
        toolbarButton(
          c,
          label: l?.logFoodClose ?? 'Close',
          symbol: 'xmark',
          onTap: () => Navigator.of(c).pop(),
          fallback: HealthIcon(LucideIcons.x, size: 20, color: p.ink3),
        ),
      ],
    );
    final header = <Widget>[
      if (_editing == null && !typingMeal && !_listMode && !_looking && _scanned == null)
        _searchTools(c),
      if (!typingMeal) const SizedBox(height: S.x4),
      if (!widget.energyOnly && !typingMeal)
        Wrap(
          spacing: S.x1,
          runSpacing: S.x1,
          children: [
            for (final m in kMeals)
              HealthChoice(
                label: Text(foodMealLabel(c, m)),
                selected: _meal == m,
                onSelected: (_) => setState(() => _meal = m),
              ),
          ],
        ),
      if (_editing == null && !typingMeal && !_listMode)
        Text(
          l?.nutritionQuickMealHint ?? 'Food and nutrients are optional.',
          style: F.cap.copyWith(color: p.ink2),
        ),
    ];
    final form = _listMode ? _listFields(c) : widget.energyOnly ? <Widget>[
      _NumberRow(fields: [(l?.logFoodEnergyLabel ?? 'Energy', 'kcal', _kcal)],
          hint: l?.logFoodUnknownHint ?? 'unknown'),
    ] : <Widget>[
      const SizedBox(height: S.x3),
      if (_dictationRequested)
        ListenableBuilder(
          listenable: _labelFocus,
          builder: (_, _) => !_labelFocus.hasFocus ? const SizedBox.shrink()
              : _caption(c, _de
                  ? 'Tippe zum Diktieren auf das Mikrofon deiner Tastatur.'
                  : 'Tap the microphone on your keyboard to dictate.'),
        ),
      OsTextField(
        controller: _label,
        focusNode: _labelFocus,
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => _kcalFocus.requestFocus(),
        label: l?.nutritionFoodName ?? 'Food',
        hint: Theme.of(c).platform == TargetPlatform.iOS
            ? (_de ? 'Tippen oder per Tastatur diktieren' : 'Type or use keyboard dictation')
            : l?.logFoodWhatHint ?? 'Chicken and rice',
      ),
      if (_editing == null && _scanned == null)
        ListenableBuilder(
          listenable: Listenable.merge([_label, _kcal, _protein, _carbs, _fat, _fibre]),
          builder: (_, _) {
            if (_photoName != null || _quantity != null || _hasNumbers || parseFoodPortions(_label.text).isEmpty) {
              return const SizedBox.shrink();
            }
            return Pressable(
              key: const ValueKey('review-portions'),
              onTap: _reviewPortions,
              child: Text(_de ? 'Mengen prüfen' : 'Review portions',
                  style: F.head.copyWith(color: p.on(C.blue))),
            );
          },
        ),
      const SizedBox(height: S.x4),
      _NumberRow(
        fields: [
          (l?.logFoodEnergyLabel ?? 'Energy', 'kcal', _kcal),
          (l?.logFoodProteinLabel ?? 'Protein', 'g', _protein),
        ],
        focusNodes: [_kcalFocus, _proteinFocus],
        textInputActions: const [TextInputAction.next, TextInputAction.done],
        onSubmitted: [
          (_) => _proteinFocus.requestFocus(),
          (_) => _saveMeal(),
        ],
        hint: l?.logFoodUnknownHint ?? 'unknown',
      ),
      if (_scanned == null && (_hasFoodName ||
          (_editing != null && (_editing!.source != FoodSource.barcode || _correctingBarcode))))
        ListenableBuilder(
          listenable: Listenable.merge([_label, _kcal, _protein, _carbs, _fat, _fibre]),
          builder: (_, _) {
            if (_editing == null && _photoName == null && _quantity == null && !_hasNumbers &&
                parseFoodPortions(_label.text).isNotEmpty) {
              return const SizedBox.shrink();
            }
            final q = _quantity;
            return TextButton(
              key: const ValueKey('food-quantity'),
              onPressed: _looking || _label.text.trim().isEmpty ? null : _editQuantity,
              child: Text(q != null
                  ? '${_estimated ? '≈ ' : ''}${_foodAmount(c, q.amount, q.unit)} · ${_de ? 'Ändern' : 'Edit'}'
                  : _photoName != null
                  ? (_photoPreview != null
                      ? (_de ? 'Tellerfoto oder Menge prüfen' : 'Review plate photo or amount')
                      : _photoReferences.isEmpty
                      ? (_de ? 'Fotomenge prüfen · Verlauf oder Bezugsmaß' : 'Review photo amount · History or reference')
                      : (_de ? 'Etikett prüfen · Menge wählen' : 'Review label · Choose amount'))
                  : (_de ? 'Menge und Einheit' : 'Amount and unit')),
            );
          },
        ),
      if (showLookup) TextButtonTheme(
        data: TextButtonThemeData(style: TextButton.styleFrom(
          foregroundColor: p.ink, textStyle: F.subhead,
          minimumSize: const Size(0, S.tap), alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsets.symmetric(horizontal: S.x2),
        )),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_hasHistory && MediaQuery.textScalerOf(c).scale(16) >= 20)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: MenuAnchor(
                consumeOutsideTap: true,
                menuChildren: [
                  MenuItemButton(
                    leadingIcon: const HealthIcon(LucideIcons.scanBarcode, size: 18),
                    onPressed: _scan,
                    child: Text(l?.logFoodScanBarcode ?? 'Scan a barcode'),
                  ),
                  MenuItemButton(
                    leadingIcon: const HealthIcon(LucideIcons.history, size: 18),
                    onPressed: _toggleHistory,
                    child: Text(l?.logFoodAgain ?? 'Again'),
                  ),
                ],
                builder: (context, controller, _) => TextButton.icon(
                  onPressed: _looking ? null : () {
                    if (controller.isOpen) {
                      controller.close();
                    } else {
                      controller.open();
                    }
                  },
                  icon: const HealthIcon(LucideIcons.search, size: 18),
                  label: Text(l?.nutritionBarcodeOrHistory ?? 'Barcode or history'),
                ),
              ),
            )
          else
            Wrap(
              spacing: S.x3,
              children: [
                Tooltip(
                  message: offLookupAllowed
                      ? l?.logFoodScanSubOn ??
                            'Looks up the barcode at openfoodfacts.org'
                      : l?.logFoodScanSubOff ??
                            'Looks the pack up online. Asks first',
                  child: TextButton.icon(
                    icon: const HealthIcon(LucideIcons.scanBarcode, size: 18),
                    label: Text(l?.logFoodScanBarcode ?? 'Scan a barcode'),
                    onPressed: _looking ? null : _scan,
                  ),
                ),
                if (_hasHistory)
                  TextButton.icon(
                    icon: const HealthIcon(LucideIcons.history, size: 18),
                    label: Text(l?.logFoodAgain ?? 'Again'),
                    onPressed: _toggleHistory,
                  ),
              ],
            ),
          if (_scanned == null && _quantity == null && _photoName == null)
            ListenableBuilder(
              listenable: Listenable.merge([_kcal, _protein, _carbs, _fat, _fibre]),
              builder: (_, _) => _hasNumbers ? const SizedBox.shrink() : Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('food-list'),
                  onPressed: _looking ? null : _switchListMode,
                  icon: const HealthIcon(LucideIcons.listChecks, size: 18),
                  label: Text(_de ? 'Zutatenliste' : 'Ingredient list'),
                ),
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _looking ? null : _openLibrary,
              icon: const HealthIcon(LucideIcons.bookOpen, size: 18),
              label: Text(_de ? 'Rezepte & eigene Lebensmittel' : 'Recipes & my foods'),
            ),
          ),
        ]),
      ),
      if (_historyFailed && !_hasHistory)
        _retryHistory(),
      if (_looking) ...[
        const SizedBox(height: S.x3),
        StatusCard(
          l?.logFoodLookingUpTitle ?? 'Looking it up',
          l?.logFoodLookingUpBody ??
              'The boxes fill as soon as the answer is here.',
          icon: LucideIcons.scanBarcode,
        ),
      ] else if (_lookupProblem(c) != null) ...[
        const SizedBox(height: S.x3),
        _lookupProblem(c)!,
      ],
      if (_scanned != null) ...[
        TextButton(
          key: const ValueKey('food-report-barcode'),
          onPressed: _looking ? null : _reportBarcode,
          child: Text(_de ? 'Fehler melden' : 'Report an error'),
        ),
        const SizedBox(height: S.x4),
        _NumberRow(
          fields: [(l?.logFoodPortionLabel ?? 'Portion', 'g', _portion)],
          hint: '100',
        ),
        const SizedBox(height: S.x2),
        Text(
          _portionNote(c, _scanned!),
          style: F.cap.copyWith(color: p.ink3, height: 1.45),
        ),
      ],
      if (typingMeal && bigText(c)) const SizedBox(height: S.x16),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        key: ValueKey(_scanned?.barcode),
        initiallyExpanded: _scanned != null ||
            _editing?.carbsG != null ||
            _editing?.fatG != null ||
            _editing?.fibreG != null,
        title: Text(
          [
            l?.logFoodCarbsLabel ?? 'Carbs',
            l?.logFoodFatLabel ?? 'Fat',
            l?.logFoodFibreLabel ?? 'Fibre',
          ].join(' · '),
          style: F.cap.copyWith(color: p.ink2),
        ),
        children: [
          const SizedBox(height: S.x4),
          _NumberRow(
            fields: [
              (l?.logFoodCarbsLabel ?? 'Carbs', 'g', _carbs),
              (l?.logFoodFatLabel ?? 'Fat', 'g', _fat),
            ],
            hint: l?.logFoodUnknownHint ?? 'unknown',
          ),
          const SizedBox(height: S.x4),
          // The week card has always averaged fibre; nothing could enter
          // it, so the row read "Not recorded" forever.
          _NumberRow(
            fields: [(l?.logFoodFibreLabel ?? 'Fibre', 'g', _fibre)],
            hint: l?.logFoodUnknownHint ?? 'unknown',
          ),
        ],
      ),
    ];
    final fields = widget.energyOnly ? form : <Widget>[
      ...form,
      Wrap(
        spacing: S.x4,
        children: [
          _timeOrDate(
            c,
            LucideIcons.calendar,
            l?.logFoodDateLabel ?? 'Date',
            dayLabel(DateTime.tryParse(_date) ?? DateTime.now(), l: l),
            _pickDate,
          ),
          _timeOrDate(
            c,
            LucideIcons.clock,
            l?.logFoodTimeLabel ?? 'Time',
            _time == null
                ? l?.nutritionNotRecorded ?? 'Not recorded'
                : formatMinuteOfDay(_time!.hour * 60 + _time!.minute),
            _pickTime,
          ),
        ],
      ),
      // ODbL asks for attribution "reasonably calculated" to make a
      // viewer aware. It goes HERE, on the screen where the numbers
      // are, and not only in the licences page.
      if (_scanned != null) ...[
        const SizedBox(height: S.x3),
        const _OffCredit(),
      ],
      if (_editing != null) ...[
        const SizedBox(height: S.x3),
        BigButton(
          l?.logFoodRemoveEntry ?? 'Remove this entry',
          icon: LucideIcons.trash2,
          color: C.red,
          soft: true,
          onTap: () => _remove(_editing!),
        ),
      ],
    ];
    final Widget saveButton;
    if (_listMode) {
      saveButton = ValueListenableBuilder<TextEditingValue>(
        valueListenable: _label,
        builder: (_, input, _) => BigButton(
          _de ? 'Mengen prüfen' : 'Review portions',
          color: C.domFood,
          onTap: parseFoodPortions(input.text).isEmpty ? null : _reviewPortions,
        ),
      );
    } else if (widget.energyOnly) {
      saveButton = ValueListenableBuilder<TextEditingValue>(
        valueListenable: _kcal,
        builder: (_, input, _) {
          final value = Typed.of(input.text).value;
          return BigButton(l?.actionSave ?? 'Save', color: C.domFood,
              onTap: value != null && value.isFinite && value >= 0
                  ? () => _write(_editing!) : null);
        },
      );
    } else {
      saveButton = BigButton(
        _editing == null ? l?.nutritionSaveMeal ?? 'Save meal' : l?.actionSave ?? 'Save',
        color: C.domFood,
        onTap: _looking ? null : _saveMeal,
      );
    }
    final save = ColoredBox(
      color: p.card,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: typingMeal && bigText(c) ? S.x2 : S.x5,
          vertical: S.x2,
        ),
        // Keep the keyboard in place from pointer-down through the save tap.
        child: TextFieldTapRegion(child: saveButton),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: S.x4),
              child: title,
            ),
            Flexible(
              child: CustomScrollView(
                controller: _scroll,
                shrinkWrap: true,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: S.x5),
                    sliver: SliverList.list(children: header),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(S.x5, 0, S.x5, S.x4),
                    // Keep the short editable form mounted across keyboard
                    // and text size changes, including barcode and history.
                    sliver: SliverToBoxAdapter(child:Column(
                      crossAxisAlignment:CrossAxisAlignment.stretch, children:fields)),
                  ),
                ],
              ),
            ),
            save,
          ],
        ),
      ),
    );
  }
}

/// A number in a text box. Trailing zeros trimmed, because "33" is what the
/// pack says and "33.0" is what a float says.
String _plain(double? v) {
  if (v == null) return '';
  final r = (v * 10).round() / 10;
  return r == r.roundToDouble()
      ? r.round().toString()
      : r.toStringAsFixed(1);
}

/// Brand in front of the product name, unless the name already carries it —
/// "Parle Parle-G" is how that goes wrong.
String _productLabel(OffProduct p) {
  final name = p.label;
  if (p.brand.isEmpty) return name;
  return name.toLowerCase().contains(p.brand.toLowerCase())
      ? name
      : '${p.brand} $name';
}

/// The disclosure, before the first lookup ever happens.
///
/// Asked once, then remembered; revocable from Settings › Privacy. It states
/// what leaves the phone — the barcode, and nothing else — because this app's
/// whole claim is that nothing does unless you said so.
Future<bool?> _askLookupConsent(BuildContext c) => showHealthSheet<bool>(
      context: c,
      isScrollControlled: true,
      sheetAnimationStyle: sheetMotion(c),
      backgroundColor: P.of(c).card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(R.xxl)),
      ),
      builder: (s) {
        final p = P.of(s);
        final l = AppLocalizations.of(s);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(S.x5, S.x5, S.x5, S.x6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l?.logFoodConsentTitle ?? 'Look barcodes up online?',
                    style: F.t2.copyWith(color: p.ink)),
                const SizedBox(height: S.x4),
                Text(
                  l?.logFoodConsentBody1 ??
                      'A scan sends the barcode to openfoodfacts.org, a free, '
                          'open food database. They see the barcode and your IP '
                          'address. Nothing about you, your meals or your health '
                          'leaves this phone, and a barcode you have scanned before '
                          'is answered from your own copy without asking them again.',
                  style: F.body.copyWith(color: p.ink2, height: 1.5),
                ),
                const SizedBox(height: S.x3),
                Text(
                  l?.logFoodConsentBody2 ??
                      'Their numbers are typed in by the public and a fair few of '
                          'them are wrong, so anything that fails a sanity check is '
                          'left blank rather than filled in. Everything it does fill '
                          'in is yours to edit before you save.',
                  style: F.body.copyWith(color: p.ink2, height: 1.5),
                ),
                const SizedBox(height: S.x3),
                Text(
                  l?.logFoodConsentBody3 ??
                      'You can turn this back off in Settings › Privacy. Typing '
                          'the numbers off the pack works either way.',
                  style: F.cap.copyWith(color: p.ink3, height: 1.45),
                ),
                const SizedBox(height: S.x5),
                BigButton(l?.logFoodAllowLookups ?? 'Allow lookups',
                    color: C.domFood, onTap: () => Navigator.of(s).pop(true)),
                const SizedBox(height: S.x3),
                BigButton(l?.logFoodNotNow ?? 'Not now',
                    color: C.domFood,
                    soft: true,
                    onTap: () => Navigator.of(s).pop(false)),
              ],
            ),
          ),
        );
      },
    );

/// The ODbL credit, wherever Open Food Facts numbers are shown. Both links
/// are the licence's, not decoration — the notice names the source and the
/// terms, and a user has to be able to reach both.
class _OffCredit extends StatelessWidget {
  const _OffCredit();

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(kOffAttribution,
            style: F.cap.copyWith(color: p.ink3, height: 1.45)),
        const SizedBox(height: S.x1),
        // Wrap, not Row: "Open Database License" beside a URL runs off the
        // right of the sheet at accessibility text sizes, and a link that has
        // overflowed is a link nobody can follow.
        const Wrap(
          spacing: S.x3,
          runSpacing: S.x1,
          children: [
            _Link('openfoodfacts.org', kOffSite),
            _Link('Open Database License', kOffLicence),
          ],
        ),
      ],
    );
  }
}

class _Link extends StatelessWidget {
  const _Link(this.label, this.url);
  final String label, url;

  @override
  Widget build(BuildContext c) => Pressable(
        semanticLabel: AppLocalizations.of(c)?.logFoodOpensInBrowser(label) ??
            '$label, opens in your browser',
        onTap: () => launchUrl(Uri.parse(url),
            mode: LaunchMode.externalApplication),
        child: Text(
          label,
          style: F.cap.copyWith(
            color: P.of(c).on(C.domFood),
            decoration: TextDecoration.underline,
          ),
        ),
      );
}

String foodMealLabel(BuildContext c, String m) {
  final l = AppLocalizations.of(c);
  return switch (m) {
    'breakfast' => l?.logFoodBreakfast ?? 'Breakfast',
    'lunch' => l?.logFoodLunch ?? 'Lunch',
    'dinner' => l?.logFoodDinner ?? 'Dinner',
    _ => l?.logFoodSnack ?? 'Snack',
  };
}

String _foodNutrients(BuildContext c, FoodEntry entry) {
  final l = AppLocalizations.of(c);
  return [
    if (entry.proteinG case final protein?)
      '${l?.logFoodProteinLabel ?? 'Protein'} ${NumberFormat.decimalPattern(l?.localeName ?? 'en').format(protein)} ${uiText(c, 'g')}',
    if (entry.kcal case final kcal?)
      '${NumberFormat.decimalPattern(l?.localeName ?? 'en').format(kcal.round())} ${uiText(c, 'kcal')}',
    if (entry.kcal == null && entry.proteinG == null)
      l?.logFoodBareOccasion ?? 'LOGGED · ENERGY NOT RECORDED',
  ].join(' · ');
}

String _portionDetail(
  BuildContext c,
  FoodHistoryItem item, {
  required bool frequent,
}) {
  final entry = item.entry;
  final l = AppLocalizations.of(c);
  final de = Localizations.localeOf(c).languageCode == 'de';
  final number = NumberFormat.decimalPattern(de ? 'de' : 'en')
    ..maximumFractionDigits = 8;
  return [
    if (frequent) de ? '${item.count}× erfasst' : 'Logged ${item.count}×',
    if (entry.quantity case final quantity?)
      _foodAmount(c, quantity, entry.unit)
    else
      de ? 'Menge unbekannt' : 'Amount unknown',
    if (entry.kcal case final kcal?)
      '${number.format(kcal)} ${uiText(c, 'kcal')}'
    else
      '${l?.logFoodEnergyLabel ?? 'Energy'} —',
    if (entry.proteinG case final protein?)
      '${l?.logFoodProteinLabel ?? 'Protein'} ${number.format(protein)} ${uiText(c, 'g')}'
    else
      '${l?.logFoodProteinLabel ?? 'Protein'} —',
  ].join(' · ');
}

/// One logged entry. The provenance line is not decoration: a manufacturer
/// panel and a typed guess are different claims, and the row says which it is.
class FoodRow extends StatelessWidget {
  const FoodRow({
    super.key,
    required this.entry,
    this.trailing,
    this.actionLabel,
    this.detail,
    this.onTap,
  });

  final FoodEntry entry;
  final IconData? trailing;
  final String? actionLabel;
  final String? detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext c) {
    final p = P.of(c);
    final l = AppLocalizations.of(c);
    final de = Localizations.localeOf(c).languageCode == 'de';
    final source = switch (entry.source) {
      FoodSource.manual when entry.foodKey?.startsWith('recipe:v1:') == true =>
        de ? 'Eigenes Rezept' : 'My recipe',
      FoodSource.manual when entry.foodKey?.startsWith('personal:v1:') == true =>
        de ? 'Eigenes Lebensmittel' : 'My food',
      FoodSource.barcode => l?.logFoodPillOpenFoodFacts ?? 'Open Food Facts',
      FoodSource.repeat => de ? 'Aus dem Verlauf' : 'From history',
      FoodSource.photo when _plateEstimate(entry) => de ? 'Foto · geschätzt' : 'Photo · estimated',
      FoodSource.photo => de ? 'Foto' : 'Photo',
      FoodSource.verified => de ? 'Etikett oder USDA' : 'Label or USDA',
      FoodSource.manual => l?.logFoodPillYours ?? 'Yours',
    };
    final detail = this.detail ?? [
      if (_plateEstimate(entry) && entry.quantity != null)
        '≈ ${_foodAmount(c, entry.quantity!, entry.unit)}',
      _foodNutrients(c, entry),
    ].join(' · ');
    final spokenDetail = this.detail == null
        ? detail
        : detail.replaceAll(' —', ' ${l?.logFoodUnknownHint ?? 'unknown'}');
    final large = bigText(c);
    final actionChip = trailing == LucideIcons.plus && this.detail != null
        ? DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle, border: Border.all(color: p.line),
            ),
            child: SizedBox.square(
              dimension: S.tap,
              child: Center(child: HealthIcon(LucideIcons.plus, size: 18, color: p.ink)),
            ),
          )
        : trailing != null || actionLabel != null
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (trailing != null)
                HealthIcon(trailing!, size: 16, color: p.on(C.domFood)),
              if (trailing != null && actionLabel != null)
                const SizedBox(width: S.x1),
              if (actionLabel != null)
                Flexible(
                  child: Text(
                    actionLabel!,
                    style: F.cap.copyWith(
                      color: p.on(C.domFood),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          )
        : null;
    return Pressable(
      onTap: onTap,
      semanticLabel: [
        entry.label,
        spokenDetail,
        source,
        ?actionLabel,
      ].join(', '),
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: large ? S.x2 : S.x3),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (trailing == LucideIcons.plus && this.detail != null) ...[
                  Row(children: [
                    Expanded(child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(entry.label, style: F.head.copyWith(color: p.ink)),
                        Text(detail, style: F.cap.copyWith(color: p.ink2)),
                        Text(source, style: F.over.copyWith(color: p.ink3)),
                      ],
                    )),
                    ?actionChip,
                  ]),
                ] else if (large) ...[
                  Text(entry.label, style: F.body.copyWith(color: p.ink)),
                  Text(detail, style: F.cap.copyWith(color: p.ink2)),
                  Text(source, style: F.over.copyWith(color: p.ink3)),
                  if (actionChip != null) ...[
                    const SizedBox(height: S.x1),
                    actionChip,
                  ],
                ] else ...[
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: S.x2,
                    runSpacing: S.x1,
                    children: [
                      Text(entry.label, style: F.body.copyWith(color: p.ink)),
                      ?actionChip,
                    ],
                  ),
                  Text(detail, style: F.cap.copyWith(color: p.ink2)),
                  Text(source, style: F.over.copyWith(color: p.ink3)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NumberRow extends StatelessWidget {
  const _NumberRow({
    required this.fields,
    this.hint = 'unknown',
    this.focusNodes,
    this.textInputActions,
    this.onSubmitted,
  });
  final List<(String, String, TextEditingController)> fields;
  final String hint;
  final List<FocusNode?>? focusNodes;
  final List<TextInputAction?>? textInputActions;
  final List<ValueChanged<String>?>? onSubmitted;

  @override
  Widget build(BuildContext c) {
    final placeholder = uiText(c, hint);
    final textWidth = TextPainter.computeWidth(
      text: TextSpan(text: placeholder, style: F.body),
      textDirection: Directionality.of(c),
      textScaler: MediaQuery.textScalerOf(c),
      locale: Localizations.maybeLocaleOf(c),
    );
    // Allow room for the native field's horizontal content padding.
    final minWidth = textWidth.ceilToDouble() + 28;
    return LayoutBuilder(builder: (context, constraints) {
      final columnWidth =
          (constraints.maxWidth - S.x3 * (fields.length - 1)) / fields.length;
      final width = columnWidth >= minWidth ? columnWidth : constraints.maxWidth;
      // In one column, keep the caption beside its number when both fit.
      final inlineSpace = width - minWidth - S.x2;
      final inlineLabelWidth = fields.length > 1 && columnWidth < minWidth &&
              inlineSpace >= width * .32
          ? inlineSpace.clamp(0.0, width * .44).toDouble()
          : null;
      return Wrap(
        spacing: S.x3,
        runSpacing: S.x3,
        crossAxisAlignment: WrapCrossAlignment.end,
        children: [
          for (var i = 0; i < fields.length; i++)
            SizedBox(
              width: width,
              child: OsTextField(
                controller: fields[i].$3,
                focusNode: focusNodes != null && i < focusNodes!.length
                    ? focusNodes![i]
                    : null,
                textInputAction:
                    textInputActions != null && i < textInputActions!.length
                    ? textInputActions![i]
                    : null,
                onSubmitted: onSubmitted != null && i < onSubmitted!.length
                    ? onSubmitted![i]
                    : null,
                inlineLabelWidth: inlineLabelWidth,
                label: '${fields[i].$1} (${uiText(c, fields[i].$2)})',
                hint: placeholder,
                keyboard: const TextInputType.numberWithOptions(decimal: true),
              ),
            ),
        ],
      );
    });
  }
}
