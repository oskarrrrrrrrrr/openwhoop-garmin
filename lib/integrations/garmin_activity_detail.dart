// Garmin Connect activity detail: the time series behind one workout (GPS,
// speed, elevation, cadence, heart rate) plus the activity-list fields the
// sessions row has no column for (name, climb, average speed, training
// effect, VO2max).
//
// PURE: no network, no DB, no Flutter. `garmin_connect.dart` fetches the
// payloads, `garmin_ingest.dart` persists the result, the workout summary
// reads it back via `LocalDb.garminActivityDetail`.
//
// Never fabricate (AGENTS.md §3.3): a field Garmin did not send stays null,
// a series Garmin did not send stays empty. Pace is not stored; it is read
// off speed and is null while standing still.

/// Points kept per series. Enough for a phone-width chart and a smooth route
/// line, small enough to sit in one JSON column.
const int kGarminDetailMaxPoints = 1000;

/// Below this speed (m/s) a pace is meaningless (standing at a light would
/// read as a 2-hour kilometre): [GarminActivitySample.paceSecPerKm] is null.
const double kGarminMinPaceSpeedMps = 0.5;

class GarminActivitySample {
  final int tsMs; // epoch milliseconds
  final double? lat;
  final double? lng;
  final double? speedMps;
  final double? elevationM;
  final double? cadence; // steps/min, both feet (run) or rpm (bike)
  final double? hr;
  final double? distanceM; // cumulative, when Garmin sends it

  const GarminActivitySample({
    required this.tsMs,
    this.lat,
    this.lng,
    this.speedMps,
    this.elevationM,
    this.cadence,
    this.hr,
    this.distanceM,
  });

  bool get hasPosition => lat != null && lng != null;

  /// Seconds per kilometre, or null when not moving / no speed.
  double? get paceSecPerKm {
    final s = speedMps;
    if (s == null || !s.isFinite || s < kGarminMinPaceSpeedMps) return null;
    return 1000.0 / s;
  }

  Map<String, dynamic> toJson() => {
    't': tsMs,
    'la': ?lat,
    'lo': ?lng,
    's': ?speedMps,
    'e': ?elevationM,
    'c': ?cadence,
    'h': ?hr,
    'd': ?distanceM,
  };

  static GarminActivitySample? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final t = _num(raw['t'])?.round();
    if (t == null || t <= 0) return null;
    return GarminActivitySample(
      tsMs: t,
      lat: _num(raw['la']),
      lng: _num(raw['lo']),
      speedMps: _num(raw['s']),
      elevationM: _num(raw['e']),
      cadence: _num(raw['c']),
      hr: _num(raw['h']),
      distanceM: _num(raw['d']),
    );
  }
}

class GarminActivityDetail {
  /// Garmin `activityId` (without the `garmin_` session prefix).
  final String activityId;
  final String? name;
  final double? elevationGainM;
  final double? avgSpeedMps;
  final double? aerobicTrainingEffect;
  final double? anaerobicTrainingEffect;
  final double? vo2max;

  /// Time-ordered, at most [kGarminDetailMaxPoints].
  final List<GarminActivitySample> samples;

  const GarminActivityDetail({
    required this.activityId,
    this.name,
    this.elevationGainM,
    this.avgSpeedMps,
    this.aerobicTrainingEffect,
    this.anaerobicTrainingEffect,
    this.vo2max,
    this.samples = const [],
  });

  /// True when at least two samples carry a position: an outdoor workout
  /// with a route. Indoor workouts get charts only.
  bool get hasGps => samples.where((s) => s.hasPosition).length >= 2;

  bool get hasPace => samples.any((s) => s.paceSecPerKm != null);
  bool get hasElevation => samples.any((s) => s.elevationM != null);
  bool get hasHr => samples.any((s) => s.hr != null);
  bool get hasCadence => samples.any((s) => s.cadence != null);

  /// Average pace (s/km) from the list's average speed, or null.
  double? get avgPaceSecPerKm {
    final s = avgSpeedMps;
    if (s == null || !s.isFinite || s < kGarminMinPaceSpeedMps) return null;
    return 1000.0 / s;
  }

  Map<String, dynamic> toJson() => {
    'id': activityId,
    'name': ?name,
    'gain': ?elevationGainM,
    'avg_speed': ?avgSpeedMps,
    'aero_te': ?aerobicTrainingEffect,
    'anaero_te': ?anaerobicTrainingEffect,
    'vo2max': ?vo2max,
    'samples': [for (final s in samples) s.toJson()],
  };

  static GarminActivityDetail? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString();
    if (id == null || id.isEmpty) return null;
    final rawSamples = raw['samples'];
    return GarminActivityDetail(
      activityId: id,
      name: _str(raw['name']),
      elevationGainM: _num(raw['gain']),
      avgSpeedMps: _num(raw['avg_speed']),
      aerobicTrainingEffect: _num(raw['aero_te']),
      anaerobicTrainingEffect: _num(raw['anaero_te']),
      vo2max: _num(raw['vo2max']),
      samples: rawSamples is List
          ? [
              for (final s in rawSamples)
                ?GarminActivitySample.fromJson(s),
            ]
          : const [],
    );
  }

  /// Build from one entry of `/activitylist-service/.../activities` ([listItem])
  /// and, when fetched, its `/activity-service/activity/{id}/details` payload
  /// ([details]). Either may be missing fields; nothing is invented.
  static GarminActivityDetail fromGarmin({
    required String activityId,
    Map<String, dynamic>? listItem,
    Map<String, dynamic>? details,
    int maxPoints = kGarminDetailMaxPoints,
  }) {
    final li = listItem ?? const <String, dynamic>{};
    var samples = details == null
        ? <GarminActivitySample>[]
        : parseGarminDetailSamples(details);
    if (samples.isEmpty && details != null) {
      samples = parseGarminPolyline(details);
    } else if (details != null && !samples.any((s) => s.hasPosition)) {
      samples = _mergePolylinePositions(samples, parseGarminPolyline(details));
    }
    return GarminActivityDetail(
      activityId: activityId,
      name: _str(li['activityName']),
      elevationGainM: _nonNeg(_num(li['elevationGain'])),
      avgSpeedMps: _nonNeg(_num(li['averageSpeed'])),
      aerobicTrainingEffect: _nonNeg(_num(li['aerobicTrainingEffect'])),
      anaerobicTrainingEffect: _nonNeg(_num(li['anaerobicTrainingEffect'])),
      vo2max: _positive(_num(li['vO2MaxValue'])),
      samples: downsample(samples, maxPoints),
    );
  }
}

/// `metricDescriptors` + `activityDetailMetrics` → time-ordered samples.
/// Rows without a timestamp are dropped; out-of-range values become null.
List<GarminActivitySample> parseGarminDetailSamples(
  Map<String, dynamic> details,
) {
  final descs = details['metricDescriptors'];
  final metrics = details['activityDetailMetrics'];
  if (descs is! List || metrics is! List) return const [];
  final idx = <String, int>{};
  for (final d in descs) {
    if (d is! Map) continue;
    final key = (d['key'] ?? '').toString().toLowerCase();
    final i = _num(d['metricsIndex'])?.toInt();
    if (key.isEmpty || i == null || i < 0) continue;
    idx[key] = i;
  }
  int? first(List<String> keys) {
    for (final k in keys) {
      final i = idx[k];
      if (i != null) return i;
    }
    return null;
  }

  final tsI = first(const ['directtimestamp', 'timestamp']);
  if (tsI == null) return const [];
  final latI = first(const ['directlatitude', 'latitude']);
  final lngI = first(const ['directlongitude', 'longitude']);
  final spdI = first(const ['directspeed', 'speed', 'directenhancedspeed']);
  final eleI = first(const [
    'directelevation',
    'elevation',
    'directenhancedelevation',
  ]);
  // Running cadence: Garmin Connect shows steps per minute for BOTH feet
  // (`directDoubleCadence`, ~170). `directRunCadence` is one foot (~85), so
  // it is only a fallback, doubled. Bike/swim cadence is taken as sent.
  final dblCadI = idx['directdoublecadence'];
  final runCadI = idx['directruncadence'];
  final otherCadI = first(const [
    'directbikecadence',
    'directswimcadence',
    'cadence',
  ]);
  final hrI = first(const ['directheartrate', 'heartrate']);
  final distI = first(const ['sumdistance', 'directdistance']);

  double? at(List vals, int? i) =>
      (i == null || i >= vals.length) ? null : _num(vals[i]);

  final out = <GarminActivitySample>[];
  for (final row in metrics) {
    if (row is! Map || row['metrics'] is! List) continue;
    final vals = row['metrics'] as List;
    final t = at(vals, tsI);
    if (t == null || t <= 0) continue;
    var lat = at(vals, latI);
    var lng = at(vals, lngI);
    if (!_validPosition(lat, lng)) {
      lat = null;
      lng = null;
    }
    final spd = at(vals, spdI);
    final ele = at(vals, eleI);
    final dbl = at(vals, dblCadI);
    final run = at(vals, runCadI);
    final cad = (dbl != null && dbl > 0)
        ? dbl
        : (run != null && run > 0)
        ? run * 2
        : at(vals, otherCadI);
    final hr = at(vals, hrI);
    final dist = at(vals, distI);
    out.add(
      GarminActivitySample(
        tsMs: t.round(),
        lat: lat,
        lng: lng,
        speedMps: (spd != null && spd >= 0 && spd < 100) ? spd : null,
        elevationM: (ele != null && ele > -500 && ele < 9000) ? ele : null,
        cadence: (cad != null && cad > 0 && cad < 400) ? cad : null,
        hr: (hr != null && hr > 0 && hr <= 250) ? hr : null,
        distanceM: (dist != null && dist >= 0) ? dist : null,
      ),
    );
  }
  out.sort((a, b) => a.tsMs.compareTo(b.tsMs));
  return out;
}

/// `geoPolylineDTO.polyline` → position samples (with altitude/speed when
/// present). Used when the detail metrics carry no coordinates.
List<GarminActivitySample> parseGarminPolyline(Map<String, dynamic> details) {
  final dto = details['geoPolylineDTO'];
  if (dto is! Map) return const [];
  final poly = dto['polyline'];
  if (poly is! List) return const [];
  final out = <GarminActivitySample>[];
  for (final p in poly) {
    if (p is! Map) continue;
    final t = _num(p['time']);
    final lat = _num(p['lat']);
    final lng = _num(p['lon']);
    if (t == null || t <= 0 || !_validPosition(lat, lng)) continue;
    final alt = _num(p['altitude']);
    final spd = _num(p['speed']);
    out.add(
      GarminActivitySample(
        tsMs: t.round(),
        lat: lat,
        lng: lng,
        elevationM: (alt != null && alt > -500 && alt < 9000) ? alt : null,
        speedMps: (spd != null && spd >= 0 && spd < 100) ? spd : null,
        distanceM: _nonNeg(_num(p['distanceInMeters'])),
      ),
    );
  }
  out.sort((a, b) => a.tsMs.compareTo(b.tsMs));
  return out;
}

/// Detail metrics without coordinates + a polyline: give each metric sample
/// the position of the polyline point nearest in time (within 10 s).
List<GarminActivitySample> _mergePolylinePositions(
  List<GarminActivitySample> samples,
  List<GarminActivitySample> poly,
) {
  if (poly.length < 2 || samples.isEmpty) return samples;
  var j = 0;
  return [
    for (final s in samples)
      () {
        while (j + 1 < poly.length &&
            (poly[j + 1].tsMs - s.tsMs).abs() <= (poly[j].tsMs - s.tsMs).abs()) {
          j++;
        }
        final near = poly[j];
        if ((near.tsMs - s.tsMs).abs() > 10000) return s;
        return GarminActivitySample(
          tsMs: s.tsMs,
          lat: near.lat,
          lng: near.lng,
          speedMps: s.speedMps,
          elevationM: s.elevationM ?? near.elevationM,
          cadence: s.cadence,
          hr: s.hr,
          distanceM: s.distanceM,
        );
      }(),
  ];
}

/// Evenly strided subset of at most [maxPoints], always keeping the first
/// and last sample so the time axis and the route ends are exact.
List<GarminActivitySample> downsample(
  List<GarminActivitySample> samples,
  int maxPoints,
) {
  if (maxPoints < 2 || samples.length <= maxPoints) return samples;
  final n = samples.length;
  final step = (n - 1) / (maxPoints - 1);
  return [for (var i = 0; i < maxPoints; i++) samples[(i * step).round()]];
}

bool _validPosition(double? lat, double? lng) =>
    lat != null &&
    lng != null &&
    lat.abs() <= 90 &&
    lng.abs() <= 180 &&
    !(lat == 0 && lng == 0);

double? _num(Object? raw) {
  if (raw == null) return null;
  final n = raw is num ? raw.toDouble() : double.tryParse(raw.toString());
  return n != null && n.isFinite ? n : null;
}

double? _nonNeg(double? v) => v != null && v >= 0 ? v : null;
double? _positive(double? v) => v != null && v > 0 ? v : null;

String? _str(Object? raw) {
  final s = raw?.toString().trim();
  return s == null || s.isEmpty ? null : s;
}
