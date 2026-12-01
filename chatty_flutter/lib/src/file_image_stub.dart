import 'package:flutter/widgets.dart';

/// Web/non-IO implementation for displaying a locally picked image (on web,
/// picked XFile paths are blob: or data: URLs that [Image.network] loads).
Widget chattyBuildLocalImage(
  String path, {
  double? width,
  double? height,
  BoxFit? fit,
  ImageErrorWidgetBuilder? errorBuilder,
}) {
  return Image.network(
    path,
    width: width,
    height: height,
    fit: fit,
    errorBuilder: errorBuilder,
  );
}

/// Web/non-IO temporary filename for voice-note recording.
String chattyTempVoiceRecordingPath() =>
    'chatty_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
