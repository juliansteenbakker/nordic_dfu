import 'dart:js_interop';

import 'package:file_picker/file_picker.dart';
import 'package:web/web.dart';

/// A blob URL for the bytes of [file], which the web implementation fetches.
Future<String?> packageUrl(PlatformFile file) async {
  final bytes = await file.readAsBytes();
  return URL.createObjectURL(Blob([bytes.toJS].toJS));
}

/// Releases the bytes behind a URL from [packageUrl].
void releasePackageUrl(String url) => URL.revokeObjectURL(url);
