import 'dart:io';

import 'package:flutter/widgets.dart';

/// Native (Android/iOS/Desktop) implementation for displaying a local image
/// path using [Image.file] rather than crashing in [Image.network].
Widget chattyBuildLocalImage(
  String path, {
  double? width,
  double? height,
  BoxFit? fit,
  ImageErrorWidgetBuilder? errorBuilder,
}) {
  return Image.file(
    File(path),
    width: width,
    height: height,
    fit: fit,
    errorBuilder: errorBuilder,
  );
}

/// Native temporary file path for voice-note recording.
String chattyTempVoiceRecordingPath() =>
    '${Directory.systemTemp.path}/chatty_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
