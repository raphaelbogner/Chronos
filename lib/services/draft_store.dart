// lib/services/draft_store.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'windows_native.dart';

/// Der noch nicht gebuchte Zwischenstand in einer Datei.
///
/// Darin stehen Meeting-Titel, deshalb ist sie unter Windows für das angemeldete
/// Benutzerkonto verschlüsselt.
class DraftStore {
  DraftStore(this.file);

  final File file;

  /// Im Datenordner des Benutzers, `null` wenn es keinen gibt.
  static DraftStore? forCurrentUser() {
    final env = Platform.environment;
    final home = env['HOME'];
    final folder = Platform.isWindows
        ? env['APPDATA']
        : Platform.isMacOS
            ? (home == null ? null : '$home/Library/Application Support')
            : env['XDG_DATA_HOME'] ?? (home == null ? null : '$home/.local/share');
    return folder == null ? null : DraftStore(File('$folder/Chronos/zwischenstand.dat'));
  }

  /// `null`, wenn nichts oder nichts Lesbares gespeichert ist.
  Map<String, dynamic>? read() {
    try {
      if (!file.existsSync()) return null;
      final stored = file.readAsBytesSync();
      final bytes = Platform.isWindows ? WindowsNative.unprotect(stored) : stored;
      return bytes == null ? null : jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } on Exception {
      return null;
    }
  }

  void write(Map<String, dynamic> data) {
    final plain = utf8.encode(jsonEncode(data));
    final Uint8List? bytes = Platform.isWindows ? WindowsNative.protect(plain) : plain;
    if (bytes == null) throw FileSystemException('Zwischenstand konnte nicht verschlüsselt werden', file.path);

    // Erst daneben schreiben: Bei einem Absturz bleibt der alte Stand erhalten
    file.parent.createSync(recursive: true);
    File('${file.path}.neu')
      ..writeAsBytesSync(bytes, flush: true)
      ..renameSync(file.path);
  }

  void delete() {
    if (file.existsSync()) file.deleteSync();
  }
}
