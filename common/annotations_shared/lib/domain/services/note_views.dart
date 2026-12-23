/// Which editor a note opens in on a device (annotations#35, A2/F1 platform
/// roles, closure answer on Android tablets).
///
/// - Full writers (macOS, Linux, iPad, Android tablets) and signed-in browsers
///   edit paper notes with every tool.
/// - Phones (Android phones, iPhone) write simple typed notes: headings,
///   paragraphs and lists with the text formatting. Everything else opens
///   read-only: content is never flattened, converted or removed.
/// A typed note with tables, figures, handwriting or cards opens read-only
/// everywhere until a full typed editor exists.
library;

import '../../core/platform_profile.dart';
import '../models/note_document.dart';

enum NoteView {
  /// The paper editor with every tool.
  paper,

  /// The simple typed editor.
  typed,

  /// Reading only; nothing is saved.
  readOnly,
}

/// Block kinds of a simple typed note.
const simpleTypedBlockKinds = {'heading', 'paragraph', 'list'};

/// Whether [document] is a simple typed note.
bool isSimpleTyped(NoteDocument document) {
  if (document is! TypedDocument) return false;
  var inRecordings = false;
  for (final block in document.blocks) {
    final item = block.toJson();
    if (isVoiceCard(item)) {
      inRecordings = true;
    } else if (inRecordings || !simpleTypedBlockKinds.contains(item['kind'])) {
      return false;
    }
  }
  return true;
}

/// These trailing file cards stay outside the editable Quill delta.
bool isVoiceCard(Map<String, Object?> item) =>
    item['kind'] == 'file_card' &&
    item['restricted'] != true &&
    item['voice_cues'] is List &&
    item['file_id'] is String;

/// The view of [document] on a device of [profile].
NoteView noteViewFor(PlatformProfile profile, NoteDocument document) {
  if (document is TypedDocument) {
    return isSimpleTyped(document) ? NoteView.typed : NoteView.readOnly;
  }
  if (document is PaperDocument) {
    return NoteView.paper;
  }
  return NoteView.readOnly;
}
