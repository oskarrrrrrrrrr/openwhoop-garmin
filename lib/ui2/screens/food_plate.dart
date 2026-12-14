part of 'log_food.dart';

// Keep the estimate identifiable after reopening the saved entry. No
// coordinates, reference weight or image data go into the diary.
const _plateNoteDe = 'Portion per Flächenvergleich geschätzt.';
const _plateNoteEn = 'Portion estimated by area comparison.';

bool _plateEstimate(FoodEntry entry) =>
    entry.source == FoodSource.photo &&
    entry.unit == 'g' &&
    (entry.note == _plateNoteDe || entry.note == _plateNoteEn);

enum _Mark { reference, eaten, pieces }

/// Local editor for one camera preview. Returns a [FoodPortion] for review
/// in the quantity form. No diary write, image provider or shared image cache.
class FoodPlatePortionPage extends StatefulWidget {
  const FoodPlatePortionPage({
    super.key,
    required this.name,
    required this.preview,
  });
  final String name;
  final Uint8List preview;

  @override
  State<FoodPlatePortionPage> createState() => _FoodPlatePortionPageState();
}

class _FoodPlatePortionPageState extends State<FoodPlatePortionPage> {
  final _grams = TextEditingController();
  final _points = {for (final mark in _Mark.values) mark: <PlatePoint>[]};
  _Mark _active = _Mark.reference;
  bool _comparable = false, _failed = false;
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(widget.preview);
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => _image = frame.image);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      codec?.dispose();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    _grams.dispose();
    super.dispose();
  }

  bool get _count => _active == _Mark.pieces;

  void _mark(Offset offset, Size size) {
    final points = _points[_active]!;
    if (points.length >= maxPlatePoints) return;
    final p = (
      x: (1000 * offset.dx / size.width).round(),
      y: (1000 * offset.dy / size.height).round(),
    );
    if (points.contains(p)) return;
    setState(() => points.add(p));
  }

  Widget _canvas(ui.Image image, String instruction) {
    // Match the exact bitmap rect. A letterboxed region must never count.
    final ratio = image.width / image.height;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 420 * ratio, maxHeight: 420),
        child: AspectRatio(
          aspectRatio: ratio,
          child: LayoutBuilder(
            builder: (context, box) {
              return Pressable.imageMap(
                key: const ValueKey('food-plate-image'),
                label:
                    '${widget.name} · $instruction · ${_points[_active]!.length}',
                mark: (offset) => _mark(offset, box.biggest),
                child: ClipRRect(
                  borderRadius: R.rMd,
                  child: CustomPaint(
                    foregroundPainter: _PlatePainter(_points, _active),
                    child: RawImage(image: image, fit: BoxFit.fill),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext c) {
    final de = _german(c);
    final image = _image;
    final title = de ? 'Tellerfoto' : 'Plate photo';
    if (image == null) {
      return _FoodPage(title, [
        if (_failed)
          _caption(
            c,
            de
                ? 'Bild nicht lesbar. Gehe zurück und gib die Menge direkt ein.'
                : 'Could not read the image. Go back to enter an amount directly.',
          )
        else
          const Center(child: CircularProgressIndicator.adaptive()),
      ]);
    }
    final current = _points[_active]!;
    final reference = _points[_Mark.reference]!;
    final eaten = _points[_Mark.eaten]!;
    final instruction = switch (_active) {
      _Mark.reference =>
        de
            ? 'Tippe der Reihe nach am Rand der gewogenen Portion entlang. Ab drei Punkten schließt sich die Fläche.'
            : 'Tap around the weighed portion in order. The outline closes after three points.',
      _Mark.eaten =>
        de
            ? 'Umrande jetzt den gegessenen Teil. Nur diese Fläche zählt.'
            : 'Outline the part you ate. Only this area counts.',
      _Mark.pieces =>
        de
            ? 'Tippe jedes gegessene Stück einmal an. Die Anzahl bleibt in Stück.'
            : 'Tap each piece you ate once. The count stays in pieces.',
    };
    return _FoodPage(title, [
      Text(widget.name, style: F.t2.copyWith(color: P.of(c).ink)),
      Wrap(
        spacing: S.x2,
        runSpacing: S.x1,
        children: [
          for (final (mark, label) in [
            (_Mark.reference, de ? '1 · Referenz' : '1 · Reference'),
            (_Mark.eaten, de ? '2 · Gegessen' : '2 · Eaten'),
            (_Mark.pieces, de ? 'Stück zählen' : 'Count pieces'),
          ])
            HealthChoice(
              key: ValueKey('food-plate-${mark.name}'),
              selected: _active == mark,
              label: Text(label),
              onSelected: (_) => setState(() => _active = mark),
            ),
        ],
      ),
      _caption(c, instruction),
      _canvas(image, instruction),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        children: [
          TextButton.icon(
            key: const ValueKey('food-plate-undo'),
            onPressed: current.isEmpty
                ? null
                : () => setState(() {
                    current.removeLast();
                  }),
            icon: const HealthIcon(LucideIcons.undo2, size: 18),
            label: Text(de ? 'Rückgängig' : 'Undo point'),
          ),
          TextButton(
            onPressed: current.isEmpty ? null : () => setState(current.clear),
            child: Text(de ? 'Markierung löschen' : 'Clear selection'),
          ),
        ],
      ),
      if (current.length >= maxPlatePoints)
        _caption(
          c,
          de
              ? 'Maximal $maxPlatePoints Punkte.'
              : 'Up to $maxPlatePoints points.',
        ),
      if (!_count) ...[
        if (_active == _Mark.reference &&
            plateArea(reference) != null &&
            eaten.isEmpty)
          TextButton(
            onPressed: () => setState(() => _active = _Mark.eaten),
            child: Text(
              de ? 'Weiter zur gegessenen Fläche' : 'Next, mark what you ate',
            ),
          ),
        _caption(
          c,
          de
              ? 'Blau · Referenz (${reference.length})     Gelb · Gegessen (${eaten.length})'
              : 'Blue · Reference (${reference.length})     Yellow · Eaten (${eaten.length})',
        ),
        if ([
          reference,
          eaten,
        ].any((p) => p.length >= 3 && plateArea(p) == null))
          _caption(
            c,
            de
                ? 'Fläche zu klein oder Linien überkreuzt. Korrigiere die Punkte.'
                : 'Area too small or edges crossed. Adjust the points.',
          ),
        _number(
          _grams,
          de ? 'Gewicht der Referenz (g)' : 'Reference weight (g)',
        ),
        _caption(
          c,
          de
              ? 'Nur für flache, gleichmäßige Stücke, etwa zwei Scheiben desselben Brotes. Bei Haufen oder gemischten Speisen die Menge direkt eingeben.'
              : 'Use flat, uniform portions such as slices of the same bread. Enter amounts directly for piles or mixed dishes.',
        ),
        HealthChoice(
          key: const ValueKey('food-plate-comparable'),
          label: Text(
            de
                ? 'Gleiches Lebensmittel, gleich dick, von oben fotografiert'
                : 'Same food and thickness, photographed from above',
          ),
          selected: _comparable,
          onSelected: (v) => setState(() => _comparable = v),
        ),
      ],
      ValueListenableBuilder(
        valueListenable: _grams,
        builder: (context, input, _) {
          final known = Typed.of(input.text).value;
          final value = _count
              ? (current.isEmpty ? null : current.length.toDouble())
              : estimatePlateGrams(
                  knownGrams: known,
                  comparable: _comparable,
                  reference: reference,
                  eaten: eaten,
                );
          final unit = _count ? 'piece' : 'g';
          final String summary;
          if (_count) {
            summary = value == null
                ? (de ? 'Noch kein Stück markiert' : 'No pieces marked')
                : _foodAmount(c, value, unit);
          } else if (value != null) {
            final format = NumberFormat.decimalPattern(de ? 'de' : 'en')
              ..maximumFractionDigits = 3;
            final factor = format.format(
              plateArea(eaten)! / plateArea(reference)!,
            );
            summary =
                '${de ? 'Schätzung' : 'Estimate'} · '
                '${_foodAmount(c, known!, 'g')} × $factor ≈ ${_foodAmount(c, value, unit)}';
          } else if (input.text.isNotEmpty && (known == null || known <= 0)) {
            summary = de
                ? 'Gib ein positives Gewicht ein.'
                : 'Enter a positive weight.';
          } else if (_comparable &&
              known != null &&
              plateArea(reference) != null &&
              plateArea(eaten) != null) {
            summary = de
                ? 'Außerhalb des darstellbaren Bereichs. Prüfe Gewicht und Flächen.'
                : 'Out of range. Check weight and areas.';
          } else {
            summary = de
                ? 'Beide Flächen markieren, Gewicht eingeben und Vergleich bestätigen.'
                : 'Mark both areas, enter the weight and confirm the comparison.';
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: S.x3,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  summary,
                  style: F.head.copyWith(color: P.of(c).ink),
                ),
              ),
              BigButton(
                de ? 'Menge prüfen' : 'Review amount',
                key: const ValueKey('food-plate-review'),
                onTap: value == null
                    ? null
                    : () => Navigator.pop<FoodPortion>(c, (
                        name: widget.name,
                        unit: unit,
                        amount: value,
                      )),
              ),
            ],
          );
        },
      ),
    ]);
  }
}

// The user's own marks over the photo: positions, not a plot. A placeholder hides them.
class _PlatePainter extends CustomPainter implements GuidePlotOverlay {
  const _PlatePainter(this.points, this.active);
  final Map<_Mark, List<PlatePoint>> points;
  final _Mark active;

  @override
  void paint(Canvas canvas, Size size) {
    for (final mark in _Mark.values) {
      if ((mark == _Mark.pieces) != (active == _Mark.pieces)) continue;
      final vertices = [
        for (final p in points[mark]!)
          Offset(p.x * size.width / 1000, p.y * size.height / 1000),
      ];
      if (vertices.isEmpty) continue;
      final color = mark == _Mark.reference ? C.sky : C.yellow;
      if (mark != _Mark.pieces) {
        final path = Path()..addPolygon(vertices, vertices.length >= 3);
        if (vertices.length >= 3) {
          canvas.drawPath(path, Paint()..color = color.withValues(alpha: .24));
        }
        final stroke = Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round;
        canvas.drawPath(
          path,
          stroke
            ..strokeWidth = 5
            ..color = Colors.black87,
        );
        canvas.drawPath(
          path,
          stroke
            ..strokeWidth = 2.5
            ..color = color,
        );
      }
      for (final point in vertices) {
        final radius = mark == _Mark.pieces
            ? 9.0
            : (mark == active ? 5.0 : 3.0);
        canvas.drawCircle(point, radius + 1.5, Paint()..color = Colors.black87);
        canvas.drawCircle(point, radius, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(_PlatePainter oldDelegate) => true;
}
