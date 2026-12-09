import 'dart:typed_data';

import '../../dal/remote/api_adapter.dart';
import '../models/local_note.dart';
import 'editor_files.dart';
import 'local_note_store.dart';

/// The store of a public reader: reading never saves (annotations#40), so
/// every write fails loudly instead of keeping anything. With [media], the
/// files of the published note come from the public media route
/// (annotations#71). With [local], they come from this device's store, for a
/// read-only view of an own note (annotations#73). Without both the reader
/// has no files.
final class ReadOnlyNoteStore implements LocalNoteStore {
  const ReadOnlyNoteStore({this.media, this.local});

  final NoteMedia? media;

  /// Only its two read methods are used.
  final EditorFiles? local;

  @override
  Future<LocalAttachment?> attachment(String id) async =>
      local != null ? local!.attachment(id) : (await media?.file(id))?.info;

  @override
  Future<Uint8List?> readAttachment(String id) async => local != null
      ? local!.readAttachment(id)
      : (await media?.file(id))?.bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('The public reader does not save notes.');
}

/// The files of a note that a reader shows: each file once, or null when the
/// API does not serve it.
abstract interface class NoteMedia {
  Future<({LocalAttachment info, Uint8List bytes})?> file(String id);
}

/// The files of one published note, from
/// `GET /media/{file_id}?note_id=&view=` (Hippo H4). The API serves only the
/// files that the published representation references, to anyone.
final class PublishedNoteMedia implements NoteMedia {
  PublishedNoteMedia(this.api, {required this.noteId, required this.view});

  final ApiAdapter api;
  final String noteId;

  /// `original` or `typed`.
  final String view;

  final _files = <String, Future<({LocalAttachment info, Uint8List bytes})?>>{};

  /// The file [id] of the note, or null when the API does not serve it.
  @override
  Future<({LocalAttachment info, Uint8List bytes})?> file(String id) =>
      _files[id] ??= _fetch(id);

  Future<({LocalAttachment info, Uint8List bytes})?> _fetch(String id) async {
    try {
      final response = await api.client.get(
        Uri.parse(
          '${api.base}/media/${Uri.encodeComponent(id)}',
        ).replace(queryParameters: {'note_id': noteId, 'view': view}),
      );
      if (response.statusCode != 200) return null;
      final type = (response.headers['content-type'] ?? '')
          .split(';')
          .first
          .trim()
          .toLowerCase();
      final bytes = response.bodyBytes;
      return (
        info: LocalAttachment(
          id: id,
          name: id,
          type: type.isEmpty ? 'application/octet-stream' : type,
          size: bytes.length,
          path: '',
        ),
        bytes: bytes,
      );
    } on Object {
      // A reader without the file shows the card placeholder.
      return null;
    }
  }
}
