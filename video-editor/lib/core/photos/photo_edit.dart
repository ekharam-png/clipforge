// How a photo is edited (Photos): light, color, crop and straighten, parts
// of the photo and removed spots. Only numbers; the photo itself never changes. Pure Dart.
//
// The engine (native/photo_engine) draws a photo with these numbers, for
// the screen and for a new JPEG alike. Room for later phases: a new kind of
// edit is a new field here, left out of the file while it does nothing.

import 'dart:convert';
import 'dart:math' as math;

import 'photo_area.dart';

/// One slider of the edit view.
enum PhotoAdjust {
  // The owner's three first.
  shadows('Shadows'),
  saturation('Saturation'),
  clarity('Clarity'),
  exposure('Exposure', max: 5, decimals: 2),
  contrast('Contrast'),
  highlights('Highlights'),
  whites('Whites'),
  blacks('Blacks'),
  temperature('Temperature'),
  tint('Tint'),
  vibrance('Vibrance'),
  texture('Texture'),
  dehaze('Dehaze'),
  // Only for a part of the photo.
  sharpness('Sharpness'),
  blur('Blur');

  const PhotoAdjust(this.label, {this.max = 100, this.decimals = 0});
  final String label;

  bool get onlyInAreas => this == sharpness || this == blur;

  /// Goes from -max to max; 0 does nothing.
  final double max;
  final int decimals;

  /// [v] as it is kept: inside the range, without more digits than shown.
  double tidy(double v) => v.isFinite
      ? double.parse(v.clamp(-max, max).toStringAsFixed(decimals)) + 0.0
      : 0;

  /// "+30", "0", "-1.25".
  String show(double v) =>
      '${v > 0 ? '+' : ''}${v.toStringAsFixed(v == 0 ? 0 : decimals)}';
}

/// The sliders in groups, in the order they are shown everywhere.
const List<(String, List<PhotoAdjust>)> kAdjustGroups = [
  ('Used most', [
    PhotoAdjust.shadows, PhotoAdjust.saturation, PhotoAdjust.clarity, //
  ]),
  ('Light', [
    PhotoAdjust.exposure, PhotoAdjust.contrast, PhotoAdjust.highlights, //
    PhotoAdjust.whites, PhotoAdjust.blacks,
  ]),
  ('Color', [
    PhotoAdjust.temperature, PhotoAdjust.tint, PhotoAdjust.vibrance, //
  ]),
  ('Detail', [PhotoAdjust.texture, PhotoAdjust.dehaze]),
];

/// The part of the photo that stays: fractions, 0 to 1 from the left and
/// the top of the turned photo.
class CropBox {
  const CropBox(this.left, this.top, this.right, this.bottom);
  static const CropBox all = CropBox(0, 0, 1, 1);
  final double left, top, right, bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;

  CropBox.centered(double x, double y, double w, double h)
      : this(x - w / 2, y - h / 2, x + w / 2, y + h / 2);

  CropBox shifted(double dx, double dy) =>
      CropBox(left + dx, top + dy, right + dx, bottom + dy);

  /// The way from this box to [to], [t] = 0..1.
  CropBox toward(CropBox to, double t) => CropBox(
      left + (to.left - left) * t,
      top + (to.top - top) * t,
      right + (to.right - right) * t,
      bottom + (to.bottom - bottom) * t);

  bool isNear(CropBox o, [double by = 1e-6]) =>
      (left - o.left).abs() < by &&
      (top - o.top).abs() < by &&
      (right - o.right).abs() < by &&
      (bottom - o.bottom).abs() < by;

  /// The same part after a quarter turn to the right.
  CropBox get turned => CropBox(1 - bottom, left, 1 - top, right);

  /// With as many digits as are kept (far less than a pixel).
  CropBox get _tidy {
    double t(double v) => double.parse(v.toStringAsFixed(8)) + 0.0;
    return CropBox(t(left), t(top), t(right), t(bottom));
  }

  List<double> toJson() => [left, top, right, bottom];

  static CropBox? fromJson(Object? j) {
    if (j is! List || j.length != 4 || j.any((v) => v is! num)) return null;
    final [l, t, r, b] = [for (final v in j) (v as num).toDouble()];
    return [l, t, r, b].every((v) => v.isFinite) && l < r && t < b
        ? CropBox(l, t, r, b)
        : null;
  }

  @override
  bool operator ==(Object other) =>
      other is CropBox &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;
  @override
  int get hashCode => Object.hash(left, top, right, bottom);
  @override
  String toString() => 'CropBox${toJson()}';
}

/// Every edit of one photo. Immutable.
class PhotoEdit {
  const PhotoEdit._(this._values, this.look, this.turns, this.angle, this.crop,
      [this.areas = const [], this.spots = const []]);

  /// Nothing edited.
  static const PhotoEdit none = PhotoEdit._({}, 0, 0, 0, null);

  /// The most a photo can be straightened, in degrees.
  static const double maxAngle = 45;

  /// Only the sliders that are not at 0.
  final Map<PhotoAdjust, double> _values;

  /// The version of the engine's drawing this edit was made with, so that a
  /// newer engine shows an old edit as it was. 0: not edited yet.
  final int look;

  /// Quarter turns to the right, 0 to 3.
  final int turns;

  /// Degrees the photo is turned to the right under the crop.
  final double angle;

  /// Null: the whole photo. A straightened photo always has one.
  final CropBox? crop;

  /// Parts of the photo with sliders of their own, in the order they work.
  final List<PhotoArea> areas;

  /// Removed spots.
  final List<PhotoSpot> spots;

  double value(PhotoAdjust a) => _values[a] ?? 0;
  bool get hasLight => _values.isNotEmpty;
  bool get hasFrame => turns != 0 || angle != 0 || crop != null;
  bool get isNone =>
      !hasLight && !hasFrame && areas.isEmpty && spots.isEmpty;

  PhotoEdit _made(
      {Map<PhotoAdjust, double>? values, int? look, int? turns,
      double? angle, CropBox? Function()? crop,
      List<PhotoArea>? areas, List<PhotoSpot>? spots}) {
    final e = PhotoEdit._(
        values ?? _values,
        look ?? this.look,
        turns ?? this.turns,
        angle ?? this.angle,
        crop == null ? this.crop : crop()?._tidy,
        areas ?? this.areas,
        spots ?? this.spots);
    return e.isNone ? none : e;
  }

  PhotoEdit withValue(PhotoAdjust a, double v) {
    final next = {..._values}..remove(a);
    final tidy = a.tidy(v);
    if (tidy != 0) next[a] = tidy;
    return _made(values: next);
  }

  PhotoArea? area(int? id) => 
      areas.where((a) => a.id == id).firstOrNull;

  /// The number of the next new part.
  int get nextArea => areas.fold(0, (n, a) => math.max(n, a.id)) + 1;

  /// [a] in the place of the one with its number, or as a new one.
  PhotoEdit withArea(PhotoArea a) => _made(
      areas: area(a.id) == null
          ? [...areas, a]
          : [for (final b in areas) b.id == a.id ? a : b]);
  PhotoEdit withoutArea(int id) =>
      _made(areas: [for (final a in areas) if (a.id != id) a]);
  PhotoEdit withSpots(List<PhotoSpot> spots) => _made(spots: spots);

  /// Marks a first edit with the engine's [now]; an older edit keeps its own.
  PhotoEdit withLook(int now) => isNone || look != 0 ? this : _made(look: now);

  /// An angle as it is kept. A crop that has to fit is worked out for this.
  static double tidyAngle(double angle) =>
      double.parse(angle.clamp(-maxAngle, maxAngle).toStringAsFixed(2)) + 0.0;

  PhotoEdit withFrame({required double angle, CropBox? crop}) {
    final a = tidyAngle(angle);
    final c = crop == null || (a == 0 && crop.isNear(CropBox.all, 1e-4))
        ? null
        : crop;
    return _made(angle: a, crop: () => a != 0 && c == null ? CropBox.all : c);
  }

  PhotoEdit get turnedRight =>
      _made(turns: (turns + 1) % 4, crop: () => crop?.turned);
  PhotoEdit get turnedLeft => turnedRight.turnedRight.turnedRight;

  PhotoEdit get withoutFrame => _made(turns: 0, angle: 0, crop: () => null);

  /// Light and color of [from]; this photo's own crop, parts and spots,
  /// which belong to what is on this photo.
  PhotoEdit withLightOf(PhotoEdit from) => _made(
      values: from._values, look: from.hasLight ? from.look : look);

  /// The crop of [from] (whose photo is [was] in size) on this photo ([to]).
  /// A photo of another shape gets the largest part with the same shape.
  PhotoEdit withFrameOf(PhotoEdit from, {required PhotoFrame was, required PhotoFrame to}) {
    final a = was.turnedBy(from.turns), b = to.turnedBy(from.turns);
    final c = from.crop;
    final same = (a.shape / b.shape - 1).abs() < .01;
    return _made(
        turns: from.turns,
        angle: from.angle,
        crop: () => c == null || same
            ? c
            : b.largest(shape: a.shapeOf(c), angle: from.angle));
  }

  /// As drawn on a photo of [size] (as stored, the right way up): the crop
  /// always stays on the photo, whatever the file with the edits says.
  PhotoEdit fitted(PhotoFrame size) {
    final c = crop;
    if (c == null) return this;
    final f = size.turnedBy(turns);
    final ok = f.fits(c, angle) ? c : f.shrunk(c, angle);
    return identical(ok, c) ? this : _made(crop: () => ok);
  }

  /// Width and height of the edited photo, from its [size].
  (double, double) sizeOf(PhotoFrame size) {
    final e = fitted(size);
    final f = size.turnedBy(turns);
    final c = e.crop ?? CropBox.all;
    return (f.width * c.width, f.height * c.height);
  }

  Map<String, Object?> toJson() => {
        if (look != 0) 'look': look,
        for (final a in PhotoAdjust.values)
          a.name: ?_values[a],
        if (turns != 0) 'turns': turns,
        if (angle != 0) 'angle': angle,
        if (crop != null) 'crop': crop!.toJson(),
        if (areas.isNotEmpty) 'areas': [for (final a in areas) a.toJson()],
        if (spots.isNotEmpty) 'spots': [for (final s in spots) s.toJson()],
      };

  /// Never throws: what makes no sense is left out.
  static PhotoEdit fromJson(Object? j) {
    if (j is! Map) return none;
    double number(Object? v) => v is num && v.isFinite ? v.toDouble() : 0;
    final values = {
      for (final a in PhotoAdjust.values)
        if (a.tidy(number(j[a.name])) case final v when v != 0) a: v,
    };
    final angle = number(j['angle']).clamp(-maxAngle, maxAngle);
    final crop = CropBox.fromJson(j['crop']);
    final areas = <PhotoArea>[];
    if (j['areas'] case final List all) {
      for (final a in all) {
        final area = PhotoArea.fromJson(a);
        if (area != null && areas.every((b) => b.id != area.id)) areas.add(area);
      }
    }
    final e = PhotoEdit._(values, number(j['look']).toInt(),
        number(j['turns']).toInt() % 4, angle,
        angle != 0 && crop == null ? CropBox.all : crop, areas, [
      if (j['spots'] case final List all)
        for (final s in all) ?PhotoSpot.fromJson(s),
    ]);
    return e.isNone ? none : e;
  }

  /// Different for every different look; part of the name of pictures made
  /// from it.
  String get key => isNone ? '' : jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is PhotoEdit &&
      other.look == look &&
      other.turns == turns &&
      other.angle == angle &&
      other.crop == crop &&
      sameList(other.areas, areas) &&
      sameList(other.spots, spots) &&
      other._values.length == _values.length &&
      _values.entries.every((e) => other._values[e.key] == e.value);

  @override
  int get hashCode => Object.hash(look, turns, angle, crop,
      Object.hashAll(areas), Object.hashAll(spots),
      Object.hashAllUnordered([for (final e in _values.entries) (e.key, e.value)]));

  @override
  String toString() => 'PhotoEdit${toJson()}';
}

/// The size of a photo, and what fits on it when it is straightened. A crop
/// is a box in the frame of the screen; the photo lies under it, turned by
/// an angle to the right around its middle.
class PhotoFrame {
  const PhotoFrame(this.width, this.height);
  final double width, height;

  double get shape => width / height;
  PhotoFrame turnedBy(int turns) =>
      turns.isOdd ? PhotoFrame(height, width) : this;

  /// Width by height of [c] in pixels.
  double shapeOf(CropBox c) => shape * c.width / c.height;

  /// All four corners of [c] are on the photo.
  bool fits(CropBox c, double angle) {
    final a = -angle * math.pi / 180;
    final cos = math.cos(a), sin = math.sin(a);
    const slack = 1e-6;
    for (final x in [c.left, c.right]) {
      for (final y in [c.top, c.bottom]) {
        final dx = (x - .5) * width, dy = (y - .5) * height;
        final px = dx * cos - dy * sin, py = dx * sin + dy * cos;
        if (px.abs() > width * (.5 + slack) ||
            py.abs() > height * (.5 + slack)) {
          return false;
        }
      }
    }
    return true;
  }

  /// The largest box of [shape] (null: the photo's own) in the middle.
  CropBox largest({double? shape, double angle = 0}) {
    final s = shape ?? this.shape;
    final a = (angle * math.pi / 180).abs();
    final cos = math.cos(a), sin = math.sin(a);
    // Half of a box s wide and 1 high, turned back, against half the photo.
    final k = math.min(width / (s * cos + sin), height / (s * sin + cos));
    return CropBox.centered(.5, .5, s * k / width, k / height);
  }

  /// [c] made smaller around its own middle until it fits; a box whose
  /// middle is off the photo goes to the middle of the photo.
  CropBox shrunk(CropBox c, double angle) {
    var x = c.centerX, y = c.centerY;
    if (!fits(CropBox(x, y, x, y), angle)) x = y = .5;
    return farthest(CropBox(x, y, x, y),
        CropBox.centered(x, y, c.width, c.height), angle);
  }

  /// As far from [from] (which fits) to [to] as the photo reaches.
  CropBox farthest(CropBox from, CropBox to, double angle) {
    if (fits(to, angle)) return to;
    var good = 0.0, bad = 1.0;
    for (var i = 0; i < 40; i++) {
      final mid = (good + bad) / 2;
      fits(from.toward(to, mid), angle) ? good = mid : bad = mid;
    }
    return from.toward(to, good);
  }

  /// The crop when the photo is straightened from [was] to [angle]: kept
  /// while it fits, else made smaller. The largest one (nothing was cut off
  /// by hand) stays the largest, so it grows back on the way back.
  CropBox straightened(CropBox c, double was, double angle) {
    final s = shapeOf(c);
    if (c.isNear(largest(shape: s, angle: was), 1e-4)) {
      return largest(shape: s, angle: angle);
    }
    return fits(c, angle) ? c : shrunk(c, angle);
  }
}
