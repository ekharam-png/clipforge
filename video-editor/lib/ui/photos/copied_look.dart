import 'package:flutter/foundation.dart';

import '../../core/photos/look_match.dart';

/// The look of the photo whose edits were copied last, for "Like …" in the
/// Look settings of a video clip. Kept until ClipForge closes.
class CopiedLook {
  const CopiedLook(this.photo, this.look);

  /// "DSC_0001".
  final String photo;
  final ClipLook look;
}

final ValueNotifier<CopiedLook?> copiedLook = ValueNotifier(null);
