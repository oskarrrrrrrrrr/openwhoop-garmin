import '../skeleton/guide_plot.dart' show GuideDecoration;
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';

import '../theme.dart';
import 'lift_pose.dart';

/// Presentation only. All trainers use the same joint locations and grip.
enum LiftTrainer {
  alex,
  sam,
  kim;

  String label(bool de) => switch (this) {
    alex => 'Alex',
    sam => 'Sam',
    kim => de ? 'Kim · Gelenke' : 'Kim · Joints',
  };
}

enum LiftView {
  oblique(.67, .23),
  side(0, .06),
  front(math.pi / 2, .12),
  above(0, math.pi / 2);

  static List<LiftView> forLift(LiftMotion lift) => switch (lift) {
    LiftMotion.plank ||
    LiftMotion.pushUp ||
    LiftMotion.bench ||
    LiftMotion.incline ||
    LiftMotion.thrust ||
    LiftMotion.legPress => const [oblique, side, above],
    _ => const [oblique, side, front],
  };

  const LiftView(this.yaw, this.elevation);
  final double yaw, elevation;
}

extension on Point3 {
  Point3 cross(Point3 b) =>
      Point3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x);
}

/// Orthographic projection with one fixed frame for the whole repetition.
/// In particular the camera must not follow the body up a pull-up bar.
class _Camera {
  final Point3 right, up, eye;
  final LiftView view;
  _Camera(this.view)
    : right = Point3(math.cos(view.yaw), 0, -math.sin(view.yaw)),
      up = Point3(
        -math.sin(view.yaw) * math.sin(view.elevation),
        math.cos(view.elevation),
        -math.cos(view.yaw) * math.sin(view.elevation),
      ),
      eye = Point3(
        math.sin(view.yaw) * math.cos(view.elevation),
        math.sin(view.elevation),
        math.cos(view.yaw) * math.cos(view.elevation),
      );

  Offset project(Point3 p) => Offset(right.dot(p), -up.dot(p));

  Rect frame(LiftMotion lift) {
    Rect? bounds;
    void include(Point3 point, double radius) {
      final r = Rect.fromCircle(center: project(point), radius: radius);
      bounds = bounds?.expandToInclude(r) ?? r;
    }

    for (var i = 0; i <= 8; i++) {
      final pose = LiftPose(lift, i / 8);
      include(pose.head, .13);
      include(pose.chest, .23);
      include(pose.pelvis, .17);
      for (final a in pose.arms) {
        include(a.hand, .06);
        include(a.elbow, .06);
      }
      for (final l in pose.legs) {
        include(l.ankle, .08);
        include(l.toe, .05);
        include(l.knee, .07);
      }
      for (final prop in pose.props) {
        final r = prop.kind == LiftProp.platform ? .24 : prop.radius;
        include(prop.a, r);
        include(prop.b, r);
      }
    }
    return bounds!.inflate(.055);
  }
}

typedef _Face = ({int a, int b, int c, double depth});

/// A small articulated mesh. Each solid is a stack of elliptical sections
/// perpendicular to its axis. Sort individual triangles (including equipment)
/// to handle a bar passing in front of one arm and behind the other.
class _Mesh {
  _Mesh(this.camera);
  final _Camera camera;
  final points = <Offset>[];
  final depths = <double>[];
  final colors = <Color>[];
  final faces = <_Face>[];
  static final _circle = [
    for (var i = 0; i < 12; i++)
      (math.cos(i * math.pi / 6), math.sin(i * math.pi / 6)),
  ];

  void _face(int a, int b, int c) {
    final u = points[b] - points[a], v = points[c] - points[a];
    if (u.dx * v.dy - u.dy * v.dx >= 0) return;
    faces.add((a: a, b: b, c: c, depth: depths[a] + depths[b] + depths[c]));
  }

  void solid(
    Point3 a,
    Point3 b,
    double radius,
    Color color, {
    double? end,
    double width = 1,
    bool flat = false,
    double opacity = 1,
  }) {
    final delta = b - a;
    final axis = delta.unit;
    final across = axis.z.abs() < .96
        ? const Point3(0, 0, 1)
        : const Point3(1, 0);
    final u = (across - axis * axis.dot(across)).unit;
    final v = axis.cross(u);
    final light =
        (camera.eye * .56 + camera.up * .74 - camera.right * .38).unit;
    final dark = Color.lerp(color, C.n900, .43)!;
    final bright = Color.lerp(color, C.white, .18)!;
    final n = _circle.length;
    final start = points.length;
    void ring(Point3 centre, double r, double cap) {
      final first = points.length;
      for (final (x, y) in _circle) {
        final p = centre + (u * (x * width) + v * y) * r;
        final normal = (u * (x / width) + v * y + axis * cap).unit;
        colors.add(
          Color.lerp(
            dark,
            bright,
            .30 + .70 * math.max(0, normal.dot(light)),
          )!.withValues(alpha: opacity),
        );
        points.add(camera.project(p));
        depths.add(camera.eye.dot(p));
      }
      if (first == start) return;
      for (var i = 0; i < n; i++) {
        final j = first + i, k = first + (i + 1) % n;
        _face(j - n, k - n, j);
        _face(k - n, k, j);
      }
    }

    final r2 = end ?? radius;
    ring(a - axis * (flat ? 0 : radius * .85), 0, -4);
    if (!flat) ring(a - axis * (radius * .58), radius * .76, -1);
    final count = (delta.length / .18).ceil();
    for (var i = 0; i <= count; i++) {
      final f = i / count;
      ring(a + delta * f, radius + (r2 - radius) * f, 0);
    }
    if (!flat) ring(b + axis * (r2 * .58), r2 * .76, 1);
    ring(b + axis * (flat ? 0 : r2 * .85), 0, 4);
  }

  void build(LiftPose pose, P p, LiftTrainer trainer) {
    final suit = p.dark ? C.n300 : C.n500;
    final slim = trainer == LiftTrainer.sam;
    final joints = trainer == LiftTrainer.kim;
    final shirt = joints
        ? p.ink2
        : slim
        ? p.tile(C.teal)
        : p.tile(C.indigo);
    final thickness = joints
        ? .78
        : slim
        ? .87
        : 1.0;
    final kit = p.dark ? C.n400 : C.n600;
    final accent = p.tile(C.blue);
    for (final prop in pose.props) {
      final color = switch (prop.kind) {
        LiftProp.bar || LiftProp.cable => p.ink,
        LiftProp.pad || LiftProp.platform => kit,
        LiftProp.frame => p.ink2,
        LiftProp.plate => accent,
      };
      // Looking down the bar, the outer plate would hide the wrist
      // and the path past the knee. Keep its silhouette translucent.
      final nearPlate =
          prop.kind == LiftProp.plate &&
          camera.view == LiftView.side &&
          prop.a.z > 0;
      final width = switch (prop.kind) {
        LiftProp.platform => 6.0,
        LiftProp.pad when prop.a.z == prop.b.z => 2.35,
        _ => 1.0,
      };
      solid(
        prop.a,
        prop.b,
        prop.radius,
        color,
        flat: true,
        width: width,
        opacity: nearPlate ? .22 : 1,
      );
    }
    final hip = pose.pelvis, back = pose.spine, chest = pose.chest;
    solid(hip, hip + back * .11, .10, kit, width: 1.65);
    solid(
      hip + back * .12,
      chest - back * .06,
      .092 * thickness,
      shirt,
      end: slim ? .105 : .12,
      width: slim ? 1.48 : 1.56,
    );
    solid(chest, pose.head, .055, suit);
    solid(pose.head - back * .045, pose.head + back * .03, .09, suit);
    solid(
      pose.head + pose.facing * .074,
      pose.head + pose.facing * .10,
      .024,
      suit,
    );
    for (final a in pose.arms) {
      solid(chest - back * .037, a.shoulder, .088, shirt, end: .069);
      solid(
        a.shoulder,
        a.elbow,
        .061 * thickness,
        slim ? shirt : suit,
        end: .044 * thickness,
      );
      solid(
        a.shoulder,
        a.shoulder + (a.elbow - a.shoulder) * .28,
        .068 * thickness,
        shirt,
        end: .062 * thickness,
      );
      solid(a.elbow, a.hand, .047 * thickness, slim ? shirt : suit, end: .031);
      if (joints) {
        solid(a.elbow, a.elbow + (a.hand - a.elbow) * .04, .050, accent);
        solid(
          a.shoulder,
          a.shoulder + (a.elbow - a.shoulder) * .06,
          .076,
          accent,
        );
      }
      solid(a.hand, a.hand + (a.hand - a.elbow) * .05, .045, suit);
    }
    for (final l in pose.legs) {
      final thigh = l.knee - l.hip;
      solid(
        l.hip,
        l.knee,
        .087 * thickness,
        slim ? kit : suit,
        end: .056 * thickness,
      );
      solid(
        l.hip,
        l.hip + thigh * .57,
        .091 * thickness,
        kit,
        end: .077 * thickness,
      );
      solid(l.knee, l.ankle, .056 * thickness, slim ? kit : suit, end: .035);
      if (joints) {
        solid(l.knee, l.knee + (l.ankle - l.knee) * .04, .063, accent);
        solid(l.hip, l.hip + thigh * .04, .091, accent);
      }
      solid(l.ankle, l.toe, .057, shirt, end: .042);
    }
  }

  void draw(Canvas canvas) {
    faces.sort((a, b) => a.depth.compareTo(b.depth));
    final vertices = ui.Vertices(
      ui.VertexMode.triangles,
      points,
      colors: colors,
      indices: [
        for (final f in faces) ...[f.a, f.b, f.c],
      ],
    );
    canvas.drawVertices(vertices, BlendMode.dst, Paint());
    vertices.dispose();
  }
}

class LiftModelPainter extends CustomPainter implements GuideDecoration {
  LiftModelPainter(
    this.lift,
    this.view,
    this.clock,
    this.palette, {
    this.trainer = LiftTrainer.alex,
  }) : _camera = _Camera(view),
       super(repaint: clock);

  final LiftMotion lift;
  final LiftTrainer trainer;
  final LiftView view;
  final Animation<double> clock;
  final P palette;
  final _Camera _camera;
  late final _frame = _camera.frame(lift);

  double get phase => (1 - math.cos(clock.value * 2 * math.pi)) / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(
      size.width / _frame.width,
      size.height / _frame.height,
    );
    final pose = LiftPose(lift, phase);
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.translate(-_frame.center.dx, -_frame.center.dy);
    final shadow = Paint()..color = palette.ink.withValues(alpha: .10);
    for (final leg in pose.legs) {
      if (leg.ankle.y > .14) continue;
      final floor = Point3((leg.ankle.x + leg.toe.x) / 2, 0, leg.ankle.z);
      canvas.drawOval(
        Rect.fromCenter(
          center: _camera.project(floor),
          width: .32,
          height: .045,
        ),
        shadow,
      );
    }
    (_Mesh(_camera)..build(pose, palette, trainer)).draw(canvas);
    canvas.restore();
  }

  @override
  bool shouldRepaint(LiftModelPainter old) =>
      trainer != old.trainer ||
      lift != old.lift ||
      view != old.view ||
      clock != old.clock ||
      palette.dark != old.palette.dark ||
      palette.highContrast != old.palette.highContrast;
}
