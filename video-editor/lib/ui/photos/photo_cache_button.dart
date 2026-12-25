import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../media/photos/photo_cache.dart';
import 'photo_session.dart';

/// Settings > Photos: how much room the small pictures take, and a button
/// that empties them.
class PhotoCacheButton extends ConsumerStatefulWidget {
  const PhotoCacheButton({super.key});
  @override
  ConsumerState<PhotoCacheButton> createState() => _PhotoCacheButtonState();
}

class _PhotoCacheButtonState extends ConsumerState<PhotoCacheButton> {
  int? _bytes;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<PhotoCache> get _cache async =>
      PhotoCache(await ref.read(photoCacheDirProvider)());

  Future<void> _measure() async {
    try {
      final n = await (await _cache).size();
      if (mounted) setState(() => _bytes = n);
    } catch (_) {
      // Not known: the button stays off.
    }
  }

  Future<void> _empty() async {
    try {
      await (await _cache).empty();
    } catch (_) {}
    await _measure();
  }

  @override
  Widget build(BuildContext context) {
    final n = _bytes ?? 0;
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton(
        key: const ValueKey('settings-photo-cache'),
        onPressed: n == 0 ? null : _empty,
        child: Text(n == 0
            ? 'Empty the small pictures (none kept)'
            : 'Empty the small pictures '
                '(${(n / (1024 * 1024)).toStringAsFixed(1)} MB)'),
      ),
    );
  }
}
