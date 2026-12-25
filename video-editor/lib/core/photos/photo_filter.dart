import 'photo_library.dart';
import 'photo_scan.dart';

/// What to do with rejected photos in the grid.
enum RejectFilter { all, hide, only }

/// Which files a photo has.
enum PhotoFiles { rawAndJpeg, rawOnly, jpegOnly }

PhotoFiles filesOf(Photo photo) => photo.isPair
    ? PhotoFiles.rawAndJpeg
    : photo.raw != null
        ? PhotoFiles.rawOnly
        : PhotoFiles.jpegOnly;

/// The filter of the Photos page. Within one group any of the chosen is
/// enough (red OR green); the groups together must all fit.
class PhotoFilter {
  const PhotoFilter({
    this.minStars = 0,
    this.unrated = false,
    this.colors = const {},
    this.labels = const {},
    this.keywords = const {},
    this.albums = const {},
    this.people = const {},
    this.rejected = RejectFilter.all,
    this.files = const {},
  });

  /// This many stars or more.
  final int minStars;

  /// Only photos without stars (then [minStars] does not count).
  final bool unrated;
  final Set<PhotoColor> colors;
  final Set<String> labels, keywords, albums, people;
  final RejectFilter rejected;
  final Set<PhotoFiles> files;

  bool get isEmpty =>
      minStars == 0 &&
      !unrated &&
      colors.isEmpty &&
      labels.isEmpty &&
      keywords.isEmpty &&
      albums.isEmpty &&
      people.isEmpty &&
      rejected == RejectFilter.all &&
      files.isEmpty;

  PhotoFilter copyWith({
    int? minStars,
    bool? unrated,
    Set<PhotoColor>? colors,
    Set<String>? labels,
    Set<String>? keywords,
    Set<String>? albums,
    Set<String>? people,
    RejectFilter? rejected,
    Set<PhotoFiles>? files,
  }) =>
      PhotoFilter(
        minStars: minStars ?? this.minStars,
        unrated: unrated ?? this.unrated,
        colors: colors ?? this.colors,
        labels: labels ?? this.labels,
        keywords: keywords ?? this.keywords,
        albums: albums ?? this.albums,
        people: people ?? this.people,
        rejected: rejected ?? this.rejected,
        files: files ?? this.files,
      );

  bool matches(Photo photo, PhotoMarks m) {
    if (unrated ? m.stars != 0 : m.stars < minStars) return false;
    if (colors.isNotEmpty && !colors.contains(m.color)) return false;
    if (labels.isNotEmpty && !m.labels.any(labels.contains)) return false;
    if (keywords.isNotEmpty && !m.keywords.any(keywords.contains)) return false;
    if (albums.isNotEmpty && !m.albums.any(albums.contains)) return false;
    if (people.isNotEmpty && !m.people.any(people.contains)) return false;
    if (rejected == RejectFilter.hide && m.rejected) return false;
    if (rejected == RejectFilter.only && !m.rejected) return false;
    return files.isEmpty || files.contains(filesOf(photo));
  }
}
