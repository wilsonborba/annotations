import 'dart:convert';

import 'package:flutter/material.dart';
import '../../dal/local/preferences_adapter.dart';
import '../models/toolbar_placement.dart';
import 'draw_tools.dart';
import 'note_sync_service.dart' show SyncConflictPolicy;
import 'paper_page.dart';

class Preferences extends ChangeNotifier {
  final PreferencesAdapter storage;
  String locale = 'en';
  ThemeMode theme = ThemeMode.system;

  /// False after Don't show this message again on the text space limit
  /// message (B2.3). Kept on this device; the red border and the shake stay.
  bool spaceLimitMessage = true;

  /// Finger drawing in Draw mode (B8): off at first, kept on this device.
  bool fingerDrawing = false;

  /// Moving and zooming the page with fingers (B8): on at first, kept on
  /// this device. Off leaves toolbar taps, the pen and the mouse as they are.
  bool fingerNavigation = true;

  /// The active drawing tool and the settings that each tool remembers
  /// (B6.2), kept on this device. Never note data.
  DrawTools drawTools = DrawTools.initial();

  /// Where the editor toolbar sits (B7 rule 7), kept on this device.
  ToolbarPlacement toolbar = const ToolbarPlacement();

  /// Normal-mode lock position, as a fraction of the available canvas bounds.
  Offset? pageLockPosition;
  bool lockEditingControls = true;
  bool myNotesGridView = false;
  PaperPageMode defaultPaperPageMode = PaperPageMode.infinite;
  final Map<String, PaperPageMode> _notePaperModes = {};
  final Set<String> autoSyncNoteIds = {};
  SyncConflictPolicy syncConflictPolicy = SyncConflictPolicy.mostRecent;

  Preferences({PreferencesAdapter? storage})
    : storage = storage ?? PreferencesAdapter();
  Future<void> load() async {
    final language = await storage.read('locale');
    if (['en', 'pt-BR', 'th'].contains(language)) locale = language!;
    final mode = await storage.read('theme');
    theme = mode == 'dark'
        ? ThemeMode.dark
        : mode == 'light'
        ? ThemeMode.light
        : ThemeMode.system;
    spaceLimitMessage = await storage.read('spaceLimitMessage') != 'off';
    fingerDrawing = await storage.read('fingerDrawing') == 'on';
    fingerNavigation = await storage.read('fingerNavigation') != 'off';
    lockEditingControls = await storage.read('lockEditingControls') != 'off';
    myNotesGridView = await storage.read('myNotesGridView') == 'on';
    defaultPaperPageMode = PaperPageMode.fromStorage(
      await storage.read('paperPageMode'),
    );
    syncConflictPolicy = SyncConflictPolicy.fromStorage(
      await storage.read('syncConflictPolicy'),
    );
    _notePaperModes.clear();
    final rawModes = await storage.read('notePaperPageModes');
    if (rawModes != null) {
      try {
        final decoded = jsonDecode(rawModes);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            if (entry.key is String && entry.value is String) {
              _notePaperModes[entry.key as String] = PaperPageMode.fromStorage(
                entry.value as String,
              );
            }
          }
        }
      } on FormatException {
        _notePaperModes.clear();
      }
    }
    autoSyncNoteIds.clear();
    final rawAutoSync = await storage.read('autoSyncNoteIds');
    if (rawAutoSync != null) {
      try {
        final decoded = jsonDecode(rawAutoSync);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is String && item.isNotEmpty) {
              autoSyncNoteIds.add(item);
            }
          }
        }
      } on FormatException {
        autoSyncNoteIds.clear();
      }
    }
    final lockPosition = await storage.read('pageLockPosition');
    if (lockPosition != null) {
      try {
        final value = jsonDecode(lockPosition);
        if (value is List &&
            value.length == 2 &&
            value.every((v) => v is num && v.isFinite && v >= 0 && v <= 1)) {
          pageLockPosition = Offset(
            (value[0] as num).toDouble(),
            (value[1] as num).toDouble(),
          );
        }
      } on FormatException {
        pageLockPosition = null;
      }
    }
    final toolbarValue = await storage.read('toolbar');
    if (toolbarValue != null) {
      try {
        toolbar = ToolbarPlacement.fromJson(jsonDecode(toolbarValue));
      } on FormatException {
        toolbar = const ToolbarPlacement();
      }
    }
    final tools = await storage.read('drawTools');
    if (tools != null) {
      try {
        drawTools = DrawTools.fromJson(jsonDecode(tools));
      } on FormatException {
        drawTools = DrawTools.initial();
      }
    }
    notifyListeners();
  }

  Future<void> language(String value) async {
    locale = value;
    notifyListeners();
    await storage.write('locale', value);
  }

  Future<void> toggle(bool currentlyDark) async {
    theme = currentlyDark ? ThemeMode.light : ThemeMode.dark;
    notifyListeners();
    await storage.write('theme', currentlyDark ? 'light' : 'dark');
  }

  Future<void> hideSpaceLimitMessage() async {
    spaceLimitMessage = false;
    notifyListeners();
    await storage.write('spaceLimitMessage', 'off');
  }

  Future<void> setFingerDrawing(bool on) async {
    fingerDrawing = on;
    notifyListeners();
    await storage.write('fingerDrawing', on ? 'on' : 'off');
  }

  Future<void> setFingerNavigation(bool on) async {
    fingerNavigation = on;
    notifyListeners();
    await storage.write('fingerNavigation', on ? 'on' : 'off');
  }

  Future<void> savePageLockPosition(Offset value) async {
    pageLockPosition = value;
    await storage.write('pageLockPosition', jsonEncode([value.dx, value.dy]));
  }

  Future<void> setLockEditingControls(bool value) async {
    lockEditingControls = value;
    notifyListeners();
    await storage.write('lockEditingControls', value ? 'on' : 'off');
  }

  Future<void> setMyNotesGridView(bool value) async {
    myNotesGridView = value;
    notifyListeners();
    await storage.write('myNotesGridView', value ? 'on' : 'off');
  }

  /// Active paper page mode for [noteId], falling back to the last chosen default.
  PaperPageMode paperPageModeFor(String noteId) =>
      _notePaperModes[noteId] ?? defaultPaperPageMode;

  /// Persists the paper page mode for [noteId] and updates the device default.
  Future<void> setPaperPageMode(String noteId, PaperPageMode mode) async {
    final sameDefault = defaultPaperPageMode == mode;
    final sameNote = _notePaperModes[noteId] == mode;
    if (sameDefault && sameNote) return;
    defaultPaperPageMode = mode;
    _notePaperModes[noteId] = mode;
    notifyListeners();
    await storage.write('paperPageMode', mode.storageKey);
    await storage.write(
      'notePaperPageModes',
      jsonEncode({
        for (final entry in _notePaperModes.entries)
          entry.key: entry.value.storageKey,
      }),
    );
  }

  /// Whether opt-in automatic cloud sync is enabled on this device for [noteId].
  bool isAutoSyncEnabled(String noteId) => autoSyncNoteIds.contains(noteId);

  /// Enables or disables opt-in automatic cloud sync for [noteId] (off by default).
  Future<void> setAutoSyncEnabled(String noteId, bool enabled) async {
    final changed = enabled
        ? autoSyncNoteIds.add(noteId)
        : autoSyncNoteIds.remove(noteId);
    if (!changed) return;
    notifyListeners();
    await storage.write(
      'autoSyncNoteIds',
      jsonEncode(autoSyncNoteIds.toList()..sort()),
    );
  }

  /// Clears stored auto-sync opt-in for [noteId] (for example when removed).
  Future<void> clearAutoSyncForNote(String noteId) =>
      setAutoSyncEnabled(noteId, false);

  /// Updates how sync conflicts are handled across devices.
  Future<void> setSyncConflictPolicy(SyncConflictPolicy policy) async {
    if (syncConflictPolicy == policy) return;
    syncConflictPolicy = policy;
    notifyListeners();
    await storage.write('syncConflictPolicy', policy.storageKey);
  }

  Future<void> saveToolbar(ToolbarPlacement value) async {
    toolbar = value;
    await storage.write('toolbar', jsonEncode(value.toJson()));
  }

  Future<void> _drawWrites = Future.value();

  /// Keeps the drawing tools. The draw handler owns the live value and
  /// tells its own listeners, so the app does not rebuild for a tool change.
  /// Writes run one after another and each writes the newest value, so a
  /// quick series of changes keeps the last one.
  Future<void> saveDrawTools(DrawTools tools) {
    drawTools = tools;
    return _drawWrites = _drawWrites.then(
      (_) => storage.write('drawTools', jsonEncode(drawTools.toJson())),
    );
  }
}
