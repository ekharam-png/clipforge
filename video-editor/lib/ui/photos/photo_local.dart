import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_area.dart';
import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../editor/panel_sections.dart';
import '../theme.dart';
import 'photo_edit_panel.dart' show AdjustSlider, PanelScroll, adjustColors;
import 'photo_session.dart';

/// What is worked on beside the whole photo.
enum LocalPage { areas, spots }

/// Something the parts tool can start with one click: a brush or a subject
/// with its sliders already set.
enum AreaRecipe {
  skin('Softer skin', AreaKind.brush, {
    PhotoAdjust.texture: -45, PhotoAdjust.clarity: -20, //
  }, 'Paint over the skin. Leave out eyes, lips and hair.'),
  teeth('Whiter teeth', AreaKind.brush, {
    PhotoAdjust.saturation: -45, PhotoAdjust.exposure: .35, //
  }, 'Paint over the teeth.'),
  eyes('Brighter eyes', AreaKind.brush, {
    PhotoAdjust.exposure: .4, PhotoAdjust.clarity: 20, //
  }, 'Paint over the eyes.'),
  background('Blur the background', AreaKind.subject, {
    PhotoAdjust.blur: 45, //
  }, 'Drag a box around what stays sharp.');

  const AreaRecipe(this.label, this.kind, this.set, this.how);
  final String label;
  final AreaKind kind;
  final Map<PhotoAdjust, double> set;
  final String how;

  /// The one [a] was made with.
  static AreaRecipe? of(PhotoArea a) =>
      values.where((r) => r.label == a.name).firstOrNull;
}

/// The four ready-made ones, two in a row.
class RecipeButtons extends StatelessWidget {
  const RecipeButtons(
      {super.key, required this.keys, required this.onTap, this.has});
  final String keys;
  final ValueChanged<AreaRecipe>? onTap;

  /// The photo has it already.
  final bool Function(AreaRecipe)? has;

  @override
  Widget build(BuildContext context) => Column(children: [
        for (final row in const [
          [(AreaRecipe.skin, 1), (AreaRecipe.teeth, 1)],
          [(AreaRecipe.eyes, 5), (AreaRecipe.background, 7)],
        ])
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              for (final (i, (r, wide)) in row.indexed) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  flex: wide,
                  child: OutlinedButton(
                    key: ValueKey('$keys-${r.name}'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      side: has?.call(r) ?? false
                          ? const BorderSide(color: AppColors.accent)
                          : null,
                    ),
                    onPressed: onTap == null ? null : () => onTap!(r),
                    child: Text(r.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13)),
                  ),
                ),
              ],
            ]),
          ),
      ]);
}

/// What the tools for parts and spots are set to.
class LocalTool extends ChangeNotifier {
  LocalPage? page;

  /// The chosen part (PhotoArea.id).
  int? area;

  /// This is drawn next on the photo.
  AreaKind? making;
  AreaRecipe? recipe;

  /// The brush works on the chosen part.
  bool painting = false, erase = false;
  double size = .04, soft = 50;

  /// Paint the chosen part red; null: while nothing is done to it.
  bool? red;

  /// A slider is dragged: the photo itself matters now.
  bool sliding = false;

  int? spot;

  /// The choice of a new part is open beside a chosen one.
  bool adding = false;

  /// On the page for spots: things are put in once more, not removed.
  bool copying = false;
  double _coverSize = .01, _copySize = .04;
  double get spotSize => copying ? _copySize : _coverSize;
  set spotSize(double v) => copying ? _copySize = v : _coverSize = v;
  double get spotMost => copying ? .25 : .1;

  /// The engine is looking for something.
  bool busy = false;

  void set(void Function() change) {
    change();
    notifyListeners();
  }

  void open(LocalPage? to) => set(() {
        page = to;
        forget();
      });

  /// Nothing is chosen any more (another photo, another tool).
  void forget() {
    area = spot = making = recipe = red = null;
    painting = erase = sliding = adding = false;
  }

  void choose(PhotoArea? a) => set(() {
        forget();
        area = a?.id;
        painting = a?.kind == AreaKind.brush;
      });

  bool shownRed(PhotoEdit edit) {
    final a = edit.area(area);
    return page == LocalPage.areas &&
        a != null &&
        !sliding &&
        (red ?? a.values.isEmpty);
  }

  /// One step of the brush or spot size.
  void resize(bool larger) => set(() {
        final k = larger ? 1.2 : 1 / 1.2;
        if (page == LocalPage.spots) {
          spotSize = (spotSize * k).clamp(.0015, spotMost);
        } else {
          size = (size * k).clamp(.0025, .25);
        }
      });

  /// What the mouse does now, for the line at the top of the panel.
  String? get hint => switch (making) {
        _ when busy => 'Looking…',
        AreaKind.subject => recipe?.how ?? 'Drag a box around it.',
        AreaKind.linear => 'Drag from where it is full to where it ends.',
        AreaKind.radial => 'Drag from the middle outward.',
        _ when page == LocalPage.spots && copying =>
          'Paint over the thing you want twice, a little past its edge. Then '
              'drag the copy to its place.',
        _ when page == LocalPage.spots => 'Click a spot. Paint over a larger '
            'thing, a little past its edge.',
        _ when painting => recipe?.how ??
            (erase ? 'Paint what to take away.' : 'Paint what to add.'),
        _ => null,
      };
}

/// The changes both the panel and the photo make.
class LocalWork {
  const LocalWork(this.session, this.photo, this.tool, this.say);
  final PhotoSession session;
  final Photo photo;
  final LocalTool tool;
  final ValueChanged<String> say;

  PhotoEdit get edit => session.editsOf(photo);
  Future<void> change(String what, PhotoEdit Function(PhotoEdit) f) =>
      session.edit([photo], what, f);

  bool get _still => session.current?.id == photo.id;

  void start(AreaKind kind, [AreaRecipe? recipe]) {
    switch (kind) {
      case AreaKind.sky || AreaKind.grass || AreaKind.snow:
        unawaited(_find(kind, null, recipe));
      case AreaKind.brush:
        unawaited(_add(PhotoArea(
            id: edit.nextArea,
            kind: kind,
            name: recipe?.label ?? '',
            values: recipe?.set ?? const {}), recipe));
      default:
        tool.set(() {
          tool.forget();
          tool.making = kind;
          tool.recipe = recipe;
        });
    }
  }

  /// The one the photo has, or a new one.
  void startOrChoose(AreaRecipe r) {
    final there = edit.areas.where((a) => a.name == r.label).lastOrNull;
    there == null ? start(r.kind, r) : tool.choose(there);
  }

  Future<void> _add(PhotoArea a, [AreaRecipe? recipe]) async {
    await change(a.label, (e) => e.withArea(a));
    if (!_still) return;
    tool.choose(a);
    tool.set(() => tool.recipe = recipe);
  }

  /// A drag on the photo made this.
  Future<void> made(PhotoArea a) => _add(a);

  Future<void> box(CropBox around) => _find(AreaKind.subject, around, tool.recipe);

  Future<void> _find(AreaKind kind, CropBox? around, AreaRecipe? recipe) async {
    if (tool.busy) return;
    tool.set(() => tool.busy = true);
    String? found;
    try {
      found = await session.engine.select(session.fileOf(photo),
          what: kind, around: around);
    } on PhotoEngineError {
      // Said below.
    }
    tool.set(() => tool.busy = false);
    if (!_still || tool.page != LocalPage.areas) return;
    if (found == null) {
      say(kind != AreaKind.subject
          ? 'No ${kind.name} was found in this photo. Paint it with the '
              'brush, or use a gradient.'
          : 'Nothing stands out in this box. Try a box closer around it, or '
              'use the brush.');
      return;
    }
    await _add(PhotoArea(
        id: edit.nextArea,
        kind: kind,
        name: recipe?.label ?? '',
        found: found,
        inverted: recipe == AreaRecipe.background,
        values: recipe?.set ?? const {}));
  }

  static Future<void> _queue = Future.value();

  /// Covers [spot] from a good place; one spot after the other, however
  /// quickly they are clicked.
  Future<void> addSpot(PhotoSpot spot) => _queue = _queue.then((_) async {
        final n = edit.spots.length;
        final way = await _placeFor(edit.withSpots([...edit.spots, spot]), n);
        await change('Remove a spot',
            (e) => e.withSpots([...e.spots, spot.withFrom(way)]));
        if (_still) tool.set(() => tool.spot = n);
      });

  /// Puts what was painted over in once more, beside itself.
  Future<void> addCopy(PhotoSpot copy) => _queue = _queue.then((_) async {
        final n = edit.spots.length;
        await change('Duplicate', (e) => e.withSpots([...e.spots, copy]));
        if (_still) tool.set(() => tool.spot = n);
      });

  /// Covers the spot number [i] from the next best place.
  Future<void> otherPlace(int i) => _queue = _queue.then((_) async {
        if (i >= edit.spots.length) return;
        final way = await _placeFor(edit, i);
        await changeSpot(i, 'Another place', (s) => s.withFrom(way));
      });

  Future<(double, double)?> _placeFor(PhotoEdit e, int i) async {
    if (e.spots[i].fill) return null;
    try {
      return await session.engine.cover(session.fileOf(photo), e, i);
    } on PhotoEngineError {
      return null;
    }
  }

  Future<void> changeSpot(
          int i, String what, PhotoSpot Function(PhotoSpot) f) =>
      change(what, (e) => e.withSpots([
            for (final (n, s) in e.spots.indexed) n == i ? f(s) : s,
          ]));

  /// Takes the chosen part or spot away; false when none is chosen.
  bool remove() {
    if (tool.page == LocalPage.spots) {
      final i = tool.spot;
      if (i == null || i >= edit.spots.length) return false;
      unawaited(change(
          edit.spots[i].copy ? 'Take the copy away' : 'Keep a spot', (e) => e.withSpots([
            for (final (n, s) in e.spots.indexed) if (n != i) s,
          ])));
      tool.set(() => tool.spot = null);
      return true;
    }
    final a = edit.area(tool.area);
    if (a == null) return false;
    unawaited(change('Remove ${a.label}', (e) => e.withoutArea(a.id)));
    tool.choose(null);
    return true;
  }
}

/// Claims a press for itself when [take] says so, before the photo below
/// moves or zooms.
class _Claim extends EagerGestureRecognizer {
  _Claim(this.take);
  bool Function() take;
  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      take() && super.isPointerAllowed(event);
}

/// Where the parts and spots are drawn with the mouse; lies exactly on the
/// picture.
class LocalOverlay extends StatefulWidget {
  const LocalOverlay(
      {super.key, required this.work, required this.size, required this.edit});
  final LocalWork work;

  /// Of the photo as stored, the right way up.
  final PhotoFrame size;

  /// As it is on the screen.
  final PhotoEdit edit;
  @override
  State<LocalOverlay> createState() => _LocalOverlayState();
}

class _LocalOverlayState extends State<LocalOverlay> {
  LocalTool get _tool => widget.work.tool;
  final ValueNotifier<Offset?> _mouse = ValueNotifier(null);

  /// The box or line that is being dragged.
  Offset? _from, _to;
  List<double>? _path;

  /// The handle of a gradient, a circle or a cover that is dragged.
  int? _handle;
  int? _pointer;
  bool _mine = false;
  Size _box = Size.zero;

  PhotoMap get _map => PhotoMap(widget.edit, widget.size);

  /// The photo's long side in screen pixels.
  double get _long => _map.long * _box.width;

  (double, double) _photo(Offset o) =>
      _map.toPhoto(o.dx / _box.width, o.dy / _box.height);
  Offset _screen(double x, double y) {
    final (a, b) = _map.toShown(x, y);
    return Offset(a * _box.width, b * _box.height);
  }

  Offset _inside(Offset o) =>
      Offset(o.dx.clamp(0, _box.width), o.dy.clamp(0, _box.height));

  @override
  void dispose() {
    _mouse.dispose();
    super.dispose();
  }

  /// The points of [a] that can be dragged.
  List<Offset> _handles(PhotoArea a) {
    final s = a.shape;
    switch (a.kind) {
      case AreaKind.linear:
        return [_screen(s[0], s[1]), _screen(s[2], s[3])];
      case AreaKind.radial:
        final c = _screen(s[0], s[1]);
        final t = (s[4] + _map.degrees) * math.pi / 180;
        final along = Offset(math.cos(t), math.sin(t)), across = Offset(-along.dy, along.dx);
        return [c, c + along * s[2] * _long, c + across * s[3] * _long];
      default:
        return const [];
    }
  }

  PhotoArea _moved(PhotoArea a, int handle, Offset to) {
    final s = [...a.shape];
    final (x, y) = _photo(to);
    if (a.kind == AreaKind.linear) {
      s[handle * 2] = x;
      s[handle * 2 + 1] = y;
    } else if (handle == 0) {
      s[0] = x;
      s[1] = y;
    } else {
      final d = to - _screen(s[0], s[1]);
      s[handle + 1] = math.max(.005, d.distance / _long);
      final angle = d.direction * 180 / math.pi - _map.degrees;
      s[4] = (handle == 1 ? angle : angle - 90).remainder(360);
    }
    return a.withShape(s);
  }

  static int? _near(List<Offset> all, Offset at) {
    for (final (i, o) in all.indexed.toList().reversed) {
      if ((o - at).distance < 14) return i;
    }
    return null;
  }

  double _spotRadius(PhotoSpot s) => math.max(5, s.size * _long);

  /// Around the thing that was copied ([source]) or its copy.
  Rect _copyBox(PhotoSpot s, {bool source = false}) {
    final (dx, dy) = source ? s.from! : (0.0, 0.0);
    final all = [
      for (var k = 0; k < s.points.length; k += 2)
        _screen(s.points[k] + dx, s.points[k + 1] + dy),
    ];
    return all
        .map((o) => Rect.fromCircle(center: o, radius: _spotRadius(s)))
        .reduce((a, b) => a.expandToInclude(b));
  }

  /// The place that was pressed, when a copy is dragged.
  (double, double)? _grabbed;

  bool _begin(Offset at) {
    final tool = _tool, edit = widget.edit;
    if (tool.busy || HardwareKeyboard.instance.logicalKeysPressed
        .contains(LogicalKeyboardKey.space)) {
      return false;
    }
    _handle = null;
    if (tool.page == LocalPage.spots && tool.copying) {
      final all = [
        for (final (i, s) in edit.spots.indexed)
          if (s.copy && _copyBox(s).contains(at)) i,
      ];
      if (all.isNotEmpty) {
        // The chosen one, or the one on top.
        final i = all.contains(tool.spot) ? tool.spot! : all.last;
        tool.set(() => tool.spot = i);
        _handle = i;
        _grabbed = _photo(at);
        return true;
      }
      final (x, y) = _photo(at);
      _path = [x, y];
      setState(() {});
      return true;
    }
    if (tool.page == LocalPage.spots) {
      if (tool.spot case final i? when i < edit.spots.length) {
        final s = edit.spots[i];
        if (s.from case (final dx, final dy)) {
          final o = _screen(s.points[0] + dx, s.points[1] + dy);
          if ((o - at).distance <= _spotRadius(s)) {
            _handle = i;
            return true;
          }
        }
      }
      for (final (i, s) in edit.spots.indexed) {
        if (!s.copy && (_screen(s.points[0], s.points[1]) - at).distance <= _spotRadius(s)) {
          tool.set(() => tool.spot = i);
          return true;
        }
      }
      final (x, y) = _photo(at);
      _path = [x, y];
      setState(() {});
      return true;
    }
    if (tool.making != null) {
      setState(() => _from = _to = at);
      return true;
    }
    final a = edit.area(tool.area);
    if (a == null) return false;
    final h = tool.painting ? null : _near(_handles(a), at);
    if (h != null) {
      _handle = h;
      return true;
    }
    if (!tool.painting) return false;
    final (x, y) = _photo(at);
    _path = [x, y];
    _paint(a);
    return true;
  }

  void _paint(PhotoArea a) => _draft(_done.withArea(a.withStroke(BrushMark(
      _path!, size: _tool.size, soft: _tool.soft, erase: _tool.erase))));

  /// As it was before this drag.
  PhotoEdit get _done => widget.work.edit;
  void _draft(PhotoEdit e) =>
      widget.work.session.draft.value = e.withLook(PhotoEngine.look);

  void _move(Offset raw) {
    final at = _inside(raw);
    _mouse.value = at;
    final tool = _tool;
    if (_from != null) return setState(() => _to = at);
    if (tool.page == LocalPage.spots) {
      final h = _handle;
      if (h != null) {
        final s = _done.spots[h];
        final (x, y) = _photo(at);
        _draft(_done.withSpots([
          for (final (i, o) in _done.spots.indexed)
            i != h
                ? o
                : s.copy
                    ? s.movedBy(x - _grabbed!.$1, y - _grabbed!.$2)
                    : s.withFrom((x - s.points[0], y - s.points[1])),
        ]));
      } else if (_grow(at, tool.spotSize)) {
        setState(() {});
      }
      return;
    }
    final a = _done.area(tool.area);
    if (a == null) return;
    if (_handle case final h?) {
      _draft(_done.withArea(_moved(a, h, at)));
    } else if (_grow(at, tool.size)) {
      _paint(a);
    }
  }

  /// Adds [at] to the stroke when it is far enough from its end.
  bool _grow(Offset at, double size) {
    final path = _path;
    if (path == null) return false;
    final last = _screen(path[path.length - 2], path.last);
    final way = (at - last).distance;
    if (way < math.max(2, size * _long / 6)) return false;
    // The engine draws a dot at each point: a quick hand leaves no gaps.
    final steps = (way / math.max(2, size * _long / 3)).ceil();
    for (var i = 1; i <= steps; i++) {
      final (x, y) = _photo(Offset.lerp(last, at, i / steps)!);
      path.addAll([x, y]);
    }
    return true;
  }

  Future<void> _end({bool cancelled = false}) async {
    final work = widget.work, tool = _tool, session = work.session;
    final from = _from, to = _to, path = _path, handle = _handle;
    _from = _to = _path = _handle = null;
    if (mounted) setState(() {});
    if (cancelled) {
      session.draft.value = null;
      return;
    }
    if (from != null && to != null) return _made(from, to);
    if (tool.page == LocalPage.spots) {
      if (handle != null) {
        // (only pressed, not dragged: it is chosen)
        if (session.draft.value != null) {
          await session.commitDraft(work.photo,
              tool.copying ? 'Move the copy' : 'Move the cover');
        }
      } else if (path != null && tool.copying) {
        await work.addCopy(PhotoSpot(path,
            size: tool.spotSize, soft: 30, copy: true).beside(widget.size));
      } else if (path != null) {
        await work.addSpot(PhotoSpot(path,
            size: tool.spotSize, fill: path.length > 2));
      }
      return;
    }
    final a = _done.area(tool.area);
    await session.commitDraft(
        work.photo,
        handle != null
            ? 'Move ${a?.label}'
            : '${tool.erase ? 'Erase from' : 'Paint'} ${a?.label}');
  }

  Future<void> _made(Offset from, Offset to) async {
    final work = widget.work, tool = _tool;
    final kind = tool.making;
    final d = to - from;
    if (kind == null || d.distance < 8) return;
    final (x, y) = _photo(from);
    final (tx, ty) = _photo(to);
    switch (kind) {
      case AreaKind.linear:
        await work.made(PhotoArea(id: _done.nextArea, kind: kind)
            .withShape([x, y, tx, ty]));
      case AreaKind.radial:
        await work.made(PhotoArea(id: _done.nextArea, kind: kind).withShape([
          x, y, //
          math.max(d.dx.abs(), 6) / _long, math.max(d.dy.abs(), 6) / _long,
          (-_map.degrees).remainder(360),
        ]));
      default:
        final all = [
          for (final o in [from, to, Offset(from.dx, to.dy), Offset(to.dx, from.dy)])
            _photo(o),
        ];
        double of(double Function((double, double)) f,
                double Function(double, double) pick) =>
            all.map(f).reduce(pick).clamp(0.0, 1.0);
        await work.box(CropBox(
            of((p) => p.$1, math.min), of((p) => p.$2, math.min),
            of((p) => p.$1, math.max), of((p) => p.$2, math.max)));
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        _box = box.biggest;
        final tool = _tool, edit = widget.edit;
        final spots = tool.page == LocalPage.spots;
        final brush = tool.painting || spots;
        return RawGestureDetector(
          gestures: {
            _Claim: GestureRecognizerFactoryWithHandlers<_Claim>(
                () => _Claim(() => _mine), (_) {}),
          },
          behavior: HitTestBehavior.translucent,
          child: Listener(
            key: const ValueKey('photo-local'),
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) {
              _mine = _pointer == null &&
                  e.buttons == kPrimaryButton &&
                  _begin(e.localPosition);
              if (_mine) _pointer = e.pointer;
            },
            onPointerMove: (e) {
              if (e.pointer == _pointer) _move(e.localPosition);
            },
            onPointerUp: (e) {
              if (e.pointer != _pointer) return;
              _pointer = null;
              unawaited(_end());
            },
            onPointerCancel: (e) {
              if (e.pointer != _pointer) return;
              _pointer = null;
              unawaited(_end(cancelled: true));
            },
            child: MouseRegion(
              opaque: false,
              cursor: brush
                  ? SystemMouseCursors.none
                  : tool.making != null
                      ? SystemMouseCursors.precise
                      : MouseCursor.defer,
              onHover: (e) => _mouse.value = e.localPosition,
              onExit: (_) => _mouse.value = null,
              child: CustomPaint(
                size: Size.infinite,
                painter: _LocalPainter(
                  mouse: _mouse,
                  brush: brush
                      ? (spots ? tool.spotSize : tool.size) * _long
                      : null,
                  soft: spots ? 0 : tool.soft,
                  erase: tool.erase && !spots,
                  handles: spots || tool.painting || edit.area(tool.area) == null
                      ? const []
                      : _handles(edit.area(tool.area)!),
                  kind: tool.making ?? edit.area(tool.area)?.kind,
                  drag: _from == null ? null : (_from!, _to!),
                  copies: [
                    if (spots && tool.copying)
                      for (final (i, s) in edit.spots.indexed)
                        if (s.copy)
                          (_copyBox(s), i == tool.spot
                              ? _copyBox(s, source: true)
                              : null),
                  ],
                  spots: [
                    if (spots && !tool.copying)
                      for (final (i, s) in edit.spots.indexed)
                        if (!s.copy) (
                          false,
                          [
                            for (var k = 0; k < s.points.length; k += 2)
                              _screen(s.points[k], s.points[k + 1]),
                          ],
                          _spotRadius(s),
                          i == tool.spot,
                          i == tool.spot && s.from != null
                              ? _screen(s.points[0] + s.from!.$1,
                                  s.points[1] + s.from!.$2)
                              : null,
                        ),
                    if (spots && _path != null)
                      (
                        true,
                        [
                          for (var k = 0; k < _path!.length; k += 2)
                            _screen(_path![k], _path![k + 1]),
                        ],
                        tool.spotSize * _long,
                        true,
                        null,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      });
}

typedef _SpotMark = (bool now, List<Offset> way, double radius, bool chosen, Offset? from);

class _LocalPainter extends CustomPainter {
  _LocalPainter(
      {required this.mouse, required this.brush, required this.soft,
      required this.erase, required this.handles, required this.kind,
      required this.drag, required this.spots, required this.copies})
      : super(repaint: mouse);
  final ValueNotifier<Offset?> mouse;
  final double? brush;
  final double soft;
  final bool erase;
  final List<Offset> handles;
  final AreaKind? kind;
  final (Offset, Offset)? drag;
  final List<_SpotMark> spots;

  /// Around each copy; for the chosen one also around what it shows.
  final List<(Rect, Rect?)> copies;

  @override
  void paint(Canvas canvas, Size size) {
    // White on a dark line: seen on every photo.
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..color = Colors.white
      ..strokeWidth = 1.5;
    final under = Paint()
      ..style = PaintingStyle.stroke
      ..color = const Color(0x99000000)
      ..strokeWidth = 3.5;
    void both(void Function(Paint) draw) {
      draw(under);
      draw(line);
    }

    void across(Offset at, Offset way) {
      final d = way.distance;
      if (d < 1) return;
      final n = Offset(-way.dy, way.dx) / d * 5000;
      both((p) => canvas.drawLine(at - n, at + n, p));
    }

    if (drag case (final a, final b)) {
      switch (kind) {
        case AreaKind.linear:
          across(a, b - a);
          across(b, b - a);
          both((p) => canvas.drawLine(a, b, p));
        case AreaKind.radial:
          both((p) => canvas.drawOval(
              Rect.fromCenter(
                  center: a,
                  width: (b - a).dx.abs() * 2,
                  height: (b - a).dy.abs() * 2),
              p));
        default:
          both((p) => canvas.drawRect(Rect.fromPoints(a, b), p));
      }
    } else if (handles.length == 2) {
      final [a, b] = handles;
      across(a, b - a);
      across(b, b - a);
      both((p) => canvas.drawLine(a, b, p));
    } else if (handles.length == 3) {
      final [c, x, y] = handles;
      canvas
        ..save()
        ..translate(c.dx, c.dy)
        ..rotate((x - c).direction);
      final oval = Rect.fromCenter(
          center: Offset.zero,
          width: (x - c).distance * 2,
          height: (y - c).distance * 2);
      both((p) => canvas.drawOval(oval, p));
      canvas.restore();
    }
    for (final h in handles) {
      canvas
        ..drawCircle(h, 7, Paint()..color = const Color(0x99000000))
        ..drawCircle(h, 5.5, Paint()..color = Colors.white);
    }
    for (final (at, source) in copies) {
      RRect round(Rect r) => RRect.fromRectAndRadius(r, const Radius.circular(8));
      if (source != null) {
        both((p) => canvas
          ..drawLine(source.center, at.center, p)
          ..drawRRect(round(source), p));
        canvas.drawRRect(round(at), Paint()
          ..style = PaintingStyle.stroke
          ..color = AppColors.accent
          ..strokeWidth = 2.5);
      } else {
        both((p) => canvas.drawRRect(round(at), p));
      }
    }
    for (final (now, way, r, chosen, from) in spots) {
      if (way.length == 1) {
        both((p) => canvas.drawCircle(way.single, r, p));
      } else {
        final path = Path()..addPolygon(way, false);
        for (final (w, c) in [
          // (what is done stays free to be looked at)
          if (now) (r * 2, const Color(0x55FFFFFF)), (1.5, Colors.white),
        ]) {
          canvas.drawPath(
              path,
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeCap = StrokeCap.round
                ..strokeJoin = StrokeJoin.round
                ..strokeWidth = w
                ..color = c);
        }
      }
      if (chosen) {
        canvas.drawCircle(way.first, 3, Paint()..color = AppColors.accent);
      }
      if (from != null) {
        both((p) {
          canvas.drawLine(way.first, from, p);
          canvas.drawCircle(from, r, p);
        });
      }
    }
    if ((mouse.value, brush) case (final Offset m, final double r)) {
      both((p) => canvas.drawCircle(m, r, p));
      // Inside this it is full.
      if (soft > 5 && r > 12) {
        canvas.drawCircle(m, r * (1 - soft / 100),
            Paint()
              ..style = PaintingStyle.stroke
              ..color = const Color(0x88FFFFFF));
      }
      final sign = Paint()
        ..color = Colors.white
        ..strokeWidth = 1.5;
      canvas.drawLine(m - const Offset(4, 0), m + const Offset(4, 0), sign);
      if (!erase) {
        canvas.drawLine(m - const Offset(0, 4), m + const Offset(0, 4), sign);
      }
    }
  }

  @override
  bool shouldRepaint(_LocalPainter old) => true;
}

/// The panel at the right while parts or spots are worked on.
class LocalPanel extends StatelessWidget {
  const LocalPanel({super.key, required this.work, required this.edit, required this.onClose});
  final LocalWork work;
  final PhotoEdit edit;
  final VoidCallback onClose;

  LocalTool get tool => work.tool;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: tool,
        builder: (context, _) =>
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: PanelScroll(
              key: ValueKey('local-${tool.page?.name}'),
              top: 6,
              children: tool.page == LocalPage.spots
                  ? _spots(context)
                  : _areas(context),
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: FilledButton(
              key: const ValueKey('local-done'),
              onPressed: onClose,
              child: Text(tool.page == LocalPage.spots ? 'Done (H)' : 'Done (M)'),
            ),
          ),
        ]),
      );

  static const _side = EdgeInsets.symmetric(horizontal: 14);

  Widget _title(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall),
      );

  Widget _hint(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
        child: Text(tool.hint ?? '',
            key: const ValueKey('local-hint'),
            style: TextStyle(
                fontSize: 13,
                color: tool.making != null || tool.busy
                    ? AppColors.accent
                    : AppColors.textDim)),
      );

  List<Widget> _areas(BuildContext context) {
    final a = edit.area(tool.area);
    final choice = [
      _title(context, 'Choose a part'),
      Padding(
        padding: _side,
        child: Wrap(spacing: 6, runSpacing: 6, children: [
          for (final (kind, icon) in const [
            (AreaKind.sky, Icons.cloud_outlined),
            (AreaKind.grass, Icons.grass),
            (AreaKind.snow, Icons.ac_unit),
            (AreaKind.subject, Icons.person_outline),
            (AreaKind.brush, Icons.brush_outlined),
            (AreaKind.linear, Icons.gradient),
            (AreaKind.radial, Icons.circle_outlined),
          ])
            ActionChip(
              key: ValueKey('area-new-${kind.name}'),
              visualDensity: VisualDensity.compact,
              avatar: Icon(icon, size: 16),
              label: Text(kind.label),
              onPressed: tool.busy ? null : () => work.start(kind),
            ),
        ]),
      ),
      _title(context, 'Ready-made'),
      Padding(
        padding: _side,
        child: RecipeButtons(
            keys: 'recipe',
            onTap: tool.busy ? null : (r) => work.start(r.kind, r)),
      ),
    ];
    return [
      // With a part chosen its sliders matter, not the choice of another.
      if (a == null)
        ...choice
      else
        PanelSection(
          id: 'photo.part.add',
          title: 'Add another part',
          side: 14,
          remember: false,
          forceOpen: tool.adding,
          onToggle: (open) => tool.set(() => tool.adding = open),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: choice),
        ),
      if (tool.hint != null) _hint(context),
      for (final b in edit.areas) _row(b),
      if (a != null) ..._chosen(context, a),
    ];
  }

  Widget _row(PhotoArea a) => ListTile(
        key: ValueKey('area-${a.id}'),
        dense: true,
        visualDensity: VisualDensity.compact,
        contentPadding: const EdgeInsets.only(left: 14, right: 4),
        selected: a.id == tool.area,
        selectedTileColor: AppColors.panelHigh,
        title: Text('${a.label}${a.inverted && a.name.isEmpty ? ' (all but this)' : ''}',
            overflow: TextOverflow.ellipsis),
        onTap: () => tool.choose(a.id == tool.area ? null : a),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            key: ValueKey('area-eye-${a.id}'),
            tooltip: a.off ? 'Switch on' : 'Switch off',
            iconSize: 18,
            icon: Icon(a.off ? Icons.visibility_off : Icons.visibility),
            onPressed: () => work.change(
                '${a.label} ${a.off ? 'on' : 'off'}',
                (e) => e.withArea(a.toggled)),
          ),
          IconButton(
            key: ValueKey('area-remove-${a.id}'),
            tooltip: 'Remove this part',
            iconSize: 18,
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              if (tool.area == a.id) tool.choose(null);
              work.change('Remove ${a.label}', (e) => e.withoutArea(a.id));
            },
          ),
        ]),
      );

  List<Widget> _chosen(BuildContext context, PhotoArea a) {
    Widget brush(String key, String label, IconData icon, bool erase) {
      final on = tool.painting && tool.erase == erase;
      return ChoiceChip(
        key: ValueKey('brush-$key'),
        visualDensity: VisualDensity.compact,
        avatar: Icon(icon, size: 16),
        showCheckmark: false,
        label: Text(label),
        selected: on,
        onSelected: (_) => tool.set(() {
          tool.painting = !on;
          tool.erase = erase;
          tool.recipe = null;
        }),
      );
    }

    Widget check(String key, String label, bool value, VoidCallback run) =>
        CheckboxListTile(
          key: ValueKey(key),
          dense: true,
          visualDensity: VisualDensity.compact,
          contentPadding: const EdgeInsets.only(left: 14, right: 6),
          title: Text(label),
          value: value,
          onChanged: (_) => run(),
        );

    final s = work.session;
    final recipe = AreaRecipe.of(a);
    final first = [...?recipe?.set.keys];
    Widget slider(PhotoAdjust v) => AdjustSlider(
          key: ValueKey('area-adjust-${v.name}'),
          label: v.label,
          value: a.value(v),
          // To the left it would blur the rest: that is "All but this".
          from: v == PhotoAdjust.blur ? 0 : null,
          max: v == PhotoAdjust.exposure ? 4 : v.max,
          show: v.show,
          colors: adjustColors(v),
          onDrag: (to) {
            if (!tool.sliding) tool.set(() => tool.sliding = true);
            s.draft.value =
                edit.withArea(a.withValue(v, to)).withLook(PhotoEngine.look);
          },
          onDone: () {
            tool.set(() => tool.sliding = false);
            unawaited(s.commitDraft(
                work.photo, '${a.label}: ${v.label} ${v.show(a.value(v))}'));
          },
          onSet: (to) => work.change(
              '${a.label}: ${v.label} ${v.show(v.tidy(to))}',
              (e) => e.withArea((e.area(a.id) ?? a).withValue(v, to))),
        );
    return [
      // What this part is for comes first, and on the screen.
      if (recipe != null)
        _InSight(
          key: ValueKey('area-first-${a.id}'),
          child: Column(children: [for (final v in first) slider(v)]),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
        child: Wrap(spacing: 6, children: [
          brush('add', 'Paint more', Icons.add, false),
          brush('erase', 'Erase', Icons.remove, true),
        ]),
      ),
      if (tool.painting) ...[
        PlainSlider(
          key: const ValueKey('brush-size'),
          label: 'Brush size ([ and ])',
          value: math.sqrt(tool.size / .25),
          show: '${(tool.size * 200).toStringAsFixed(tool.size < .05 ? 1 : 0)} %',
          onChanged: (v) =>
              tool.set(() => tool.size = math.max(.0025, v * v * .25)),
        ),
        PlainSlider(
          key: const ValueKey('brush-soft'),
          label: 'Softness',
          value: tool.soft / 100,
          show: '${tool.soft.round()}',
          onChanged: (v) =>
              tool.set(() => tool.soft = (v * 100).roundToDouble()),
        ),
      ],
      check('area-red', 'Show it in red (O)', tool.red ?? a.values.isEmpty,
          () => tool.set(() => tool.red = !(tool.red ?? a.values.isEmpty))),
      check('area-invert', 'All but this part', a.inverted,
          () => work.change('Turn ${a.label} around', (e) => e.withArea(a.flipped))),
      if (a.kind == AreaKind.radial)
        PlainSlider(
          key: const ValueKey('area-soft'),
          label: 'Soft edge',
          value: a.soft / 100,
          show: '${a.soft.round()}',
          onChanged: (v) => s.draft.value =
              edit.withArea(a.withSoft(v * 100)).withLook(PhotoEngine.look),
          onDone: () => s.commitDraft(work.photo, 'Soft edge'),
        ),
      if (recipe != null)
        PanelSection(
          id: 'photo.part.more',
          title: 'More',
          side: 14,
          changed: a.values.keys.any((v) => !first.contains(v)),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (name, group) in kAreaGroups)
                  if (group.any((v) => !first.contains(v))) ...[
                    _title(context, name),
                    for (final v in group) if (!first.contains(v)) slider(v),
                  ],
              ]),
        )
      else
        for (final (name, group) in kAreaGroups)
          PanelSection(
            // Open or closed like the same group for the whole photo.
            id: 'photo.$name',
            title: name,
            side: 14,
            changed: group.any((v) => a.value(v) != 0),
            child: Column(children: [for (final v in group) slider(v)]),
          ),
    ];
  }

  List<Widget> _spots(BuildContext context) {
    final i = tool.spot;
    final spot = i == null || i >= edit.spots.length ? null : edit.spots[i];
    final gone = edit.spots.where((s) => !s.copy).length;
    return [
      _title(context, 'Remove or duplicate'),
      Padding(
        padding: _side,
        child: Wrap(spacing: 6, children: [
          for (final (key, label, icon, copying) in const [
            ('remove', 'Remove', Icons.healing_outlined, false),
            ('copy', 'Duplicate', Icons.copy_outlined, true),
          ])
            ChoiceChip(
              key: ValueKey('spots-$key'),
              visualDensity: VisualDensity.compact,
              avatar: Icon(icon, size: 16),
              showCheckmark: false,
              label: Text(label),
              selected: tool.copying == copying,
              onSelected: (_) => tool.set(() {
                tool.spot = null;
                tool.copying = copying;
              }),
            ),
        ]),
      ),
      _hint(context),
      PlainSlider(
        key: const ValueKey('spot-size'),
        label: 'Size ([ and ])',
        value: math.sqrt(tool.spotSize / tool.spotMost),
        show: '${(tool.spotSize * 200).toStringAsFixed(1)} %',
        onChanged: (v) =>
            tool.set(() =>
                tool.spotSize = math.max(.0015, v * v * tool.spotMost)),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
        child: Text(
            key: const ValueKey('spot-count'),
            switch (tool.copying ? edit.spots.length - gone : gone) {
              0 when tool.copying => 'No copy yet.',
              1 when tool.copying => '1 copy.',
              final n when tool.copying => '$n copies.',
              0 => 'Nothing removed yet.',
              1 => '1 spot removed.',
              final n => '$n spots removed.',
            },
            style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
      ),
      if (spot != null && spot.copy) ..._copy(context, i!, spot),
      if (spot != null && !spot.copy) ...[
        _title(context, 'The chosen spot'),
        Padding(
          padding: _side,
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final fill in [false, true])
              ChoiceChip(
                key: ValueKey(fill ? 'spot-fill' : 'spot-cover'),
                visualDensity: VisualDensity.compact,
                showCheckmark: false,
                label: Text(fill ? 'Rebuild it' : 'Cover it'),
                tooltip: fill
                    ? 'Made new from what is around it: for larger things'
                    : 'With a place nearby: for small spots and skin',
                selected: spot.fill == fill,
                onSelected: (_) => work.changeSpot(i!,
                    fill ? 'Rebuild it' : 'Cover it', (s) => s.withFill(fill)),
              ),
          ]),
        ),
        if (!spot.fill)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
            child: OutlinedButton(
              key: const ValueKey('spot-other'),
              onPressed: () => work.otherPlace(i!),
              child: const Text('Try another place'),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: OutlinedButton(
            key: const ValueKey('spot-remove'),
            onPressed: work.remove,
            child: const Text('Bring this spot back'),
          ),
        ),
      ],
    ];
  }

  List<Widget> _copy(BuildContext context, int i, PhotoSpot copy) {
    final s = work.session;
    PhotoEdit put(PhotoEdit e, PhotoSpot c) => e.withSpots(
        [for (final (n, o) in e.spots.indexed) n == i ? c : o]);
    Widget button(String key, String label, VoidCallback run) => Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: OutlinedButton(
              key: ValueKey(key), onPressed: run, child: Text(label)),
        );
    return [
      _title(context, 'The chosen copy'),
      Padding(
        padding: _side,
        child: Wrap(spacing: 6, runSpacing: 6, children: [
          for (final blend in [false, true])
            ChoiceChip(
              key: ValueKey(blend ? 'copy-blend' : 'copy-exact'),
              visualDensity: VisualDensity.compact,
              showCheckmark: false,
              label: Text(blend ? 'Blend in' : 'As it is'),
              tooltip: blend
                  ? 'Takes on the light and color of its new place'
                  : 'The same colors as the first one',
              selected: copy.blend == blend,
              onSelected: (_) => work.changeSpot(i,
                  blend ? 'Blend in' : 'As it is', (c) => c.withBlend(blend)),
            ),
        ]),
      ),
      PlainSlider(
        key: const ValueKey('copy-soft'),
        label: 'Soft edge',
        value: copy.soft / 100,
        show: '${copy.soft.round()}',
        onChanged: (v) => s.draft.value =
            put(edit, copy.withSoft(v * 100)).withLook(PhotoEngine.look),
        onDone: () => s.commitDraft(work.photo, 'Soft edge'),
      ),
      button('copy-again', 'One more copy', () async {
        final size = await s.frameOf(s.fileOf(work.photo));
        if (size != null) unawaited(work.addCopy(copy.beside(size)));
      }),
      button('copy-remove', 'Take this copy away', work.remove),
    ];
  }
}

/// Scrolls so that [child] is seen when it comes.
class _InSight extends StatefulWidget {
  const _InSight({super.key, required this.child});
  final Widget child;
  @override
  State<_InSight> createState() => _InSightState();
}

class _InSightState extends State<_InSight> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final p in [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        Scrollable.ensureVisible(context, alignmentPolicy: p);
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A slider from 0 to 1 for a tool, not for the photo.
class PlainSlider extends StatelessWidget {
  const PlainSlider(
      {super.key, required this.label, required this.value,
      required this.show, required this.onChanged, this.onDone});
  final String label, show;
  final double value;
  final ValueChanged<double> onChanged;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 8, 0),
        child: Column(children: [
          Row(children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(show,
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.textDim)),
            ),
          ]),
          SizedBox(
            height: 24,
            child: MergeSemantics(
              child: Semantics(
                label: label,
                child: ExcludeFocus(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 7),
                      overlayShape:
                          const RoundSliderOverlayShape(overlayRadius: 12),
                    ),
                    child: Slider(
                      value: value.clamp(0, 1),
                      semanticFormatterCallback: (_) => show,
                      onChanged: onChanged,
                      onChangeEnd: (_) => onDone?.call(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
      );
}
