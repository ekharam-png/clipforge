// Which faces are of the same person. Pure Dart.

import 'dart:math' as math;
import 'dart:typed_data';

/// A face in a photo.
class FoundFace {
  FoundFace(this.at, this.who);

  /// Left, top, right, bottom: 0..1 of the photo the right way up.
  final List<double> at;

  /// A row of numbers from -127 to 127, alike for photos of one person.
  final Int8List who;

  static Int8List pack(List<double> v) {
    final most = v.fold(1e-9, (m, x) => x.abs() > m ? x.abs() : m);
    return Int8List.fromList([for (final x in v) (x / most * 127).round()]);
  }

  late final double _length =
      math.sqrt(who.fold<double>(0, (sum, x) => sum + x * x));

  /// How much they look like the same person: 1 the same photo, 0 or less
  /// nothing alike.
  double like(FoundFace other) {
    if (other.who.length != who.length) return 0;
    var sum = 0;
    for (var i = 0; i < who.length; i++) {
      sum += who[i] * other.who[i];
    }
    return sum / math.max(1e-9, _length * other._length);
  }
}

/// From here on a face is offered as somebody's ("Is this Anna?"). On 300
/// pairs of public test photos strangers came to 0.37 at most, the same
/// person to 0.58 at least.
const double kFaceOffer = 0.45;

/// The best person must be this much ahead of the next one.
const double kFaceAhead = 0.05;

/// Faces without a name this much alike are shown as one group.
const double kFaceGroup = 0.5;

/// What [sortFaces] found, by place in its list.
typedef SortedFaces = ({
  /// Who a face may be.
  Map<int, String> offers,

  /// The others, those alike together; the largest group first.
  List<List<int>> groups,
});

/// Sorts faces without a name. [known]: some faces of each person, by id.
/// [not]: who each face is not, as the user said.
SortedFaces sortFaces(List<FoundFace> faces, Map<String, List<FoundFace>> known,
    [List<Set<String>> not = const []]) {
  final offers = <int, String>{};
  final groups = <List<int>>[];
  for (final (i, face) in faces.indexed) {
    String? best;
    var top = -1.0, next = -1.0;
    for (final MapEntry(key: person, value: theirs) in known.entries) {
      if (theirs.isEmpty) continue;
      final like = _alike(face, theirs);
      if (like > top) {
        next = top;
        top = like;
        best = person;
      } else if (like > next) {
        next = like;
      }
    }
    if (best != null &&
        top >= kFaceOffer &&
        top - next >= kFaceAhead &&
        !(i < not.length && not[i].contains(best))) {
      offers[i] = best;
      continue;
    }
    List<int>? group;
    var most = kFaceGroup;
    for (final g in groups) {
      final like = _alike(face, [for (final j in g.take(5)) faces[j]]);
      if (like >= most) {
        most = like;
        group = g;
      }
    }
    group == null ? groups.add([i]) : group.add(i);
  }
  // (sort() may swap groups of the same size)
  final order = [for (final (i, g) in groups.indexed) (i, g)]
    ..sort((a, b) => a.$2.length != b.$2.length
        ? b.$2.length.compareTo(a.$2.length)
        : a.$1.compareTo(b.$1));
  return (offers: offers, groups: [for (final (_, g) in order) g]);
}

/// The two closest of [theirs] together: one face with a wrong name does
/// not speak for a person.
double _alike(FoundFace face, List<FoundFace> theirs) {
  var a = -1.0, b = -1.0;
  for (final f in theirs) {
    final like = face.like(f);
    if (like > a) {
      b = a;
      a = like;
    } else if (like > b) {
      b = like;
    }
  }
  return theirs.length == 1 ? a : (a + b) / 2;
}
