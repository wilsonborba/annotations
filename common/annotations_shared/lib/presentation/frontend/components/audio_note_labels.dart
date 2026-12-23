import 'package:flutter/widgets.dart';

String audioLabel(BuildContext context, String en, String pt, String th) =>
    switch (Localizations.localeOf(context).languageCode) {
      'pt' => pt,
      'th' => th,
      _ => en,
    };

String audioTime(Duration duration) {
  final seconds = duration.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}
