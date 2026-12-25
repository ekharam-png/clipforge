// Parts of a photo with sliders of their own, and removed spots (Photos,
// phases 3 and 4). Only numbers, like the other edits. Pure Dart.
//
// Places are fractions (0 to 1) of the photo before it is turned, straightened
// or cropped, so they stay on the same thing whatever happens to the frame.
// Sizes are fractions of the photo's long side.

import 'dart:math' as math;

import 'photo_edit.dart';

/// How a part of the photo is chosen.
enum AreaKind {
  sky('Sky'),
  subject('Subject'),
  brush('Brush'),
  linear('Gradient'),
  radial('Circle');

  const AreaKind(this.label);
  final String label;
}

/// The sliders of a part, in groups.
const List<(String, List<PhotoAdjust>)> kAreaGroups = [
  ('Light', [
    PhotoAdjust.exposure, PhotoAdjust.contrast, PhotoAdjust.highlights, //
    PhotoAdjust.shadows, PhotoAdjust.whites, PhotoAdjust.blacks,
  ]),
  ('Color', [
    PhotoAdjust.temperature, PhotoAdjust.tint, PhotoAdjust.saturation, //
  ]),
  ('Detail', [
    PhotoAdjust.clarity, PhotoAdjust.texture, PhotoAdjust.dehaze, //
    PhotoAdjust.sharpness, PhotoAdjust.blur,
  ]),
];

double _digits(double v, int n) => double.parse(v.toStringAsFixed(n)) + 0.0;

double _number(Object? v, double low, double high, [double or = 0]) =>
    v is num && v.isFinite ? v.toDouble().clamp(low, high) : or;

/// x, y, x, y … of [j], without what makes no sense.
List<double> _points(Object? j) {
  if (j is! List || j.length.isOdd) return const [];
  if (j.any((v) => v is! num || !v.isFinite)) return const [];
  return [for (final v in j) (v as num).toDouble().clamp(-1.0, 2.0)];
}

bool sameList<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// One stroke of the brush.
class BrushMark {
  BrushMark(Iterable<double> points,
      {required this.size, this.soft = 50, this.erase = false})
      : points = List.unmodifiable([for (final v in points) _digits(v, 5)]);

  /// x, y, x, y …
  final List<double> points;

  /// Across.
  final double size;

  /// 0 (a hard edge) to 100.
  final double soft;
  final bool erase;

  Map<String, Object?> toJson() => {
        if (erase) 'erase': true,
        'size': size,
        'soft': soft,
        'points': points,
      };

  static BrushMark? fromJson(Object? j) {
    if (j is! Map) return null;
    final points = _points(j['points']);
    if (points.isEmpty) return null;
    return BrushMark(points,
        size: _number(j['size'], .0005, 1, .05),
        soft: _number(j['soft'], 0, 100, 50),
        erase: j['erase'] == true);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BrushMark &&
          other.size == size &&
          other.soft == soft &&
          other.erase == erase &&
          sameList(other.points, points);
  @override
  int get hashCode => Object.hash(size, soft, erase, points.length);
}

/// One part of the photo and what is done to it. Immutable.
class PhotoArea {
  const PhotoArea({
    required this.id,
    required this.kind,
    this.name = '',
    this.shape = const [],
    this.soft = 50,
    this.found,
    this.strokes = const [],
    this.off = false,
    this.inverted = false,
    this.values = const {},
  });

  /// Its own number in this photo, from 1.
  final int id;
  final AreaKind kind;

  /// Of its own ("Teeth"); empty: named after the kind.
  final String name;

  /// linear: x, y where it is full, then x, y where it ends. radial: the
  /// middle, the two radii, and the angle in degrees.
  final List<double> shape;

  /// How soft the edge of a circle is, 0 to 100.
  final double soft;

  /// sky and subject: what the engine found, as the engine wrote it.
  final String? found;

  /// Painted by hand; also corrects what was found.
  final List<BrushMark> strokes;
  final bool off;

  /// Everything but this part.
  final bool inverted;

  /// Only the sliders that are not at 0.
  final Map<PhotoAdjust, double> values;

  double value(PhotoAdjust a) => values[a] ?? 0;
  String get label => name.isEmpty ? kind.label : name;

  PhotoArea _with(
          {List<double>? shape, double? soft, List<BrushMark>? strokes,
          bool? off, bool? inverted, Map<PhotoAdjust, double>? values}) =>
      PhotoArea(
          id: id,
          kind: kind,
          name: name,
          found: found,
          shape: shape ?? this.shape,
          soft: soft ?? this.soft,
          strokes: strokes ?? this.strokes,
          off: off ?? this.off,
          inverted: inverted ?? this.inverted,
          values: values ?? this.values);

  PhotoArea withValue(PhotoAdjust a, double v) {
    final next = {...values}..remove(a);
    final tidy = a.tidy(v);
    if (tidy != 0) next[a] = tidy;
    return _with(values: next);
  }

  PhotoArea withStroke(BrushMark s) => _with(strokes: [...strokes, s]);
  PhotoArea withShape(List<double> s) =>
      _with(shape: [for (final v in s) _digits(v, 5)]);
  PhotoArea withSoft(double v) => _with(soft: _digits(v.clamp(0, 100), 0));
  PhotoArea get toggled => _with(off: !off);
  PhotoArea get flipped => _with(inverted: !inverted);

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        if (name.isNotEmpty) 'name': name,
        if (off) 'off': true,
        if (inverted) 'invert': true,
        if (shape.isNotEmpty) 'shape': shape,
        if (kind == AreaKind.radial) 'soft': soft,
        'found': ?found,
        if (strokes.isNotEmpty)
          'strokes': [for (final s in strokes) s.toJson()],
        for (final a in PhotoAdjust.values) a.name: ?values[a],
      };

  static PhotoArea? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = AreaKind.values.asNameMap()[j['kind']];
    final id = j['id'];
    if (kind == null || id is! int || id < 1 || id > 60000) return null;
    final shape = _points(j['shape'] is List && (j['shape'] as List).length == 5
        ? [...j['shape'] as List, 0]
        : j['shape']);
    final found = j['found'], name = j['name'];
    final List<double> ok;
    switch (kind) {
      case AreaKind.linear when shape.length == 4:
        ok = shape;
      case AreaKind.radial when shape.length == 6 && shape[2] > 0 && shape[3] > 0:
        // (the angle is no place)
        ok = [...shape.take(4), _number((j['shape'] as List)[4], -360, 360)];
      case AreaKind.linear || AreaKind.radial:
        return null;
      case AreaKind.sky || AreaKind.subject when found is! String:
        return null;
      default:
        ok = const [];
    }
    return PhotoArea(
      id: id,
      kind: kind,
      name: name is String ? name : '',
      shape: ok,
      soft: _number(j['soft'], 0, 100, 50),
      found: found is String ? found : null,
      strokes: [
        if (j['strokes'] case final List all)
          for (final s in all) ?BrushMark.fromJson(s),
      ],
      off: j['off'] == true,
      inverted: j['invert'] == true,
      values: {
        for (final a in PhotoAdjust.values)
          if (a.tidy(_number(j[a.name], -a.max, a.max)) case final v when v != 0)
            a: v,
      },
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoArea &&
          other.id == id &&
          other.kind == kind &&
          other.name == name &&
          other.soft == soft &&
          other.off == off &&
          other.inverted == inverted &&
          other.found == found &&
          sameList(other.shape, shape) &&
          sameList(other.strokes, strokes) &&
          other.values.length == values.length &&
          values.entries.every((e) => other.values[e.key] == e.value);
  @override
  int get hashCode => Object.hash(id, kind, off, inverted, strokes.length,
      Object.hashAll(shape),
      Object.hashAllUnordered([for (final e in values.entries) (e.key, e.value)]));
}

/// A spot that is covered with what is around it. Immutable.
class PhotoSpot {
  PhotoSpot(Iterable<double> points,
      {required this.size, this.soft = 40, this.from, this.fill = false})
      : points = List.unmodifiable([for (final v in points) _digits(v, 5)]);

  /// One place, or the way of the brush: x, y, x, y …
  final List<double> points;

  /// Across.
  final double size;
  final double soft;

  /// Built from the surroundings, for larger things, instead of covered
  /// with one other place.
  final bool fill;

  /// Where the cover comes from, as a way from the spot; null: the engine
  /// looks for a good place.
  final (double, double)? from;

  PhotoSpot withFrom((double, double)? way) =>
      PhotoSpot(points, size: size, soft: soft, from: way, fill: fill);
  PhotoSpot withFill(bool v) =>
      PhotoSpot(points, size: size, soft: soft, from: from, fill: v);

  Map<String, Object?> toJson() => {
        'size': size,
        'soft': soft,
        'points': points,
        if (fill) 'fill': true,
        if (from case (final x, final y)) 'from': [x, y],
      };

  static PhotoSpot? fromJson(Object? j) {
    if (j is! Map) return null;
    final points = _points(j['points']), from = _points(j['from']);
    if (points.isEmpty) return null;
    return PhotoSpot(points,
        size: _number(j['size'], .0005, .5, .02),
        soft: _number(j['soft'], 0, 100, 40),
        fill: j['fill'] == true,
        from: from.length == 2 ? (from[0], from[1]) : null);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoSpot &&
          other.size == size &&
          other.soft == soft &&
          other.from == from &&
          other.fill == fill &&
          sameList(other.points, points);
  @override
  int get hashCode => Object.hash(size, soft, from, fill, Object.hashAll(points));
}

/// From the picture on the screen (turned, straightened, cropped) to the
/// photo below it and back.
class PhotoMap {
  PhotoMap(PhotoEdit edit, PhotoFrame size)
      : _turns = edit.turns,
        _frame = size.turnedBy(edit.turns),
        _crop = edit.fitted(size).crop ?? CropBox.all,
        _angle = edit.angle;
  final int _turns;
  final PhotoFrame _frame;
  final CropBox _crop;
  final double _angle;

  /// How far the photo is turned on the screen, in degrees to the right.
  double get degrees => _angle + _turns * 90;

  /// The photo's long side when the whole picture is 1 wide.
  double get long =>
      math.max(_frame.width, _frame.height) / (_crop.width * _frame.width);

  (double, double) _rotated(double x, double y, double degrees) {
    final a = degrees * math.pi / 180;
    final dx = (x - .5) * _frame.width, dy = (y - .5) * _frame.height;
    return (
      (dx * math.cos(a) - dy * math.sin(a)) / _frame.width + .5,
      (dx * math.sin(a) + dy * math.cos(a)) / _frame.height + .5,
    );
  }

  /// [x], [y]: fractions of the picture on the screen.
  (double, double) toPhoto(double x, double y) {
    var (px, py) = _rotated(_crop.left + x * _crop.width,
        _crop.top + y * _crop.height, -_angle);
    for (var i = 0; i < _turns; i++) {
      (px, py) = (py, 1 - px);
    }
    return (px, py);
  }

  (double, double) toShown(double x, double y) {
    var (px, py) = (x, y);
    for (var i = 0; i < _turns; i++) {
      (px, py) = (1 - py, px);
    }
    (px, py) = _rotated(px, py, _angle);
    return (
      (px - _crop.left) / _crop.width,
      (py - _crop.top) / _crop.height,
    );
  }
}
