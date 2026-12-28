// How big an export will be, and whether a disk has room for it.
// Pure Dart (no Flutter).

import 'dart:io';

import '../core/model/project.dart';
import 'ffmpeg_command.dart' show exportSize;
import 'media_api.dart';
import 'video_encoder.dart';

/// Expected size of an export, in bytes.
class ExportSizeEstimate {
  const ExportSizeEstimate({required this.typicalBytes, required this.maxBytes});

  /// What it usually comes to (phone footage at the export's quality).
  final int typicalBytes;

  /// What busy, detailed footage can come to (the encoder's rate cap).
  final int maxBytes;
}

/// The size [project] exported with [options] will have: the video at
/// about 0.12 bits per pixel (what x264 at the export's quality gives for
/// typical phone footage, the same rate the graphics card encoders are
/// given; small files at their rate cap) plus the sound. Less for a photo
/// (it hardly moves) and for a clip whose own file is small for its length
/// ([bytesOf]): calm pictures stay small when they are saved again.
ExportSizeEstimate estimateExportSize(Project project, ExportOptions options,
    {int? Function(String path) bytesOf = mediaBytes}) {
  if (options.format.audioOnly) {
    // 192 kbit/s of sound and nothing else.
    final bytes = (192 * 1000 / 8 * project.durationMs / 1000).round();
    return ExportSizeEstimate(typicalBytes: bytes, maxBytes: bytes);
  }
  final size = exportSize(project, options.quality);
  final small = options.quality == ExportQuality.small;
  final videoKbps = small
      ? kSmallMaxRateKbps * 4 ~/ 5
      : hardwareBitrateKbps(
          width: size.width,
          height: size.height,
          fps: options.fps,
          quality: options.quality);
  final maxVideoKbps = small ? kSmallMaxRateKbps : videoKbps * 2;
  final audioKbps = small ? 128 : 192;
  final seconds = project.durationMs / 1000;
  int bytes(num kbps) => (kbps * 1000 / 8 * seconds).round();
  var share = 0.0, length = 0;
  for (final c in project.clips) {
    share += c.durationMs * _busy(c, videoKbps, bytesOf);
    length += c.durationMs;
  }
  if (length > 0) share /= length;
  return ExportSizeEstimate(
    typicalBytes: bytes(videoKbps * (length > 0 ? share : 1) + audioKbps),
    maxBytes: bytes(maxVideoKbps + audioKbps),
  );
}

/// How much of the usual rate [c] needs, 0.05 to 1.
double _busy(Clip c, int videoKbps, int? Function(String path) bytesOf) {
  if (c.type == ClipType.photo) return 0.15;
  final size = bytesOf(c.path);
  if (size == null || size <= 0 || c.sourceDurationMs <= 0) return 1;
  // (1.5: many files are packed tighter than an export is)
  final own = size * 8 / c.sourceDurationMs * c.speed * 1.5;
  return (own / videoKbps).clamp(0.05, 1.0).toDouble();
}

final Map<String, int> _sizes = {};

/// The size of the file at [path]; null when it cannot be told. Asked for
/// once: the windows that show an estimate ask again and again.
int? mediaBytes(String path) {
  final known = _sizes[path];
  if (known != null) return known;
  try {
    final size = File(path).lengthSync();
    if (_sizes.length > 2000) _sizes.clear();
    return _sizes[path] = size;
  } on FileSystemException {
    return null;
  }
}

/// What the free space of the target disk means for an export.
enum DiskRoom {
  /// Room for even the largest likely size, with some to spare.
  enough,

  /// It may run out of space with detailed footage.
  tight,

  /// Not even half of the usual size fits: it would surely fail.
  notEnough,
}

/// Space kept free beyond the export (the system and other apps need some).
const int kDiskReserveBytes = 200 * 1000 * 1000;

DiskRoom diskRoomFor(ExportSizeEstimate estimate, int freeBytes) {
  if (freeBytes < estimate.typicalBytes ~/ 2 + kDiskReserveBytes ~/ 4) {
    return DiskRoom.notEnough;
  }
  if (freeBytes < estimate.maxBytes + kDiskReserveBytes) return DiskRoom.tight;
  return DiskRoom.enough;
}

/// "About 1.2 GB", "About 45 MB" (decimal units, as phones and computers
/// show free space).
String formatBytes(int bytes) {
  if (bytes >= 1000 * 1000 * 1000) {
    final gb = bytes / 1e9;
    return '${gb >= 10 ? gb.round() : gb.toStringAsFixed(1)} GB';
  }
  final mb = (bytes / 1e6).round();
  return '${mb < 1 ? 1 : mb} MB';
}
