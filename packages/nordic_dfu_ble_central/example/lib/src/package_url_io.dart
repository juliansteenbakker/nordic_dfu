import 'package:file_picker/file_picker.dart';

/// The path of [file].
Future<String?> packageUrl(PlatformFile file) async => file.path;

/// Releases what [packageUrl] made for [url]; nothing for a path.
void releasePackageUrl(String url) {}
