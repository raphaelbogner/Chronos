// lib/services/timetac_downloads.dart
import 'dart:io';

import '../models/models.dart';
import 'csv_parser.dart';
import 'windows_native.dart';

/// Der Download-Ordner des Benutzers, sofern vorhanden.
Directory? downloadsDirectory() {
  final path = Platform.isWindows
      ? WindowsNative.downloadsFolder()
      : Platform.environment['HOME'] == null
          ? null
          : '${Platform.environment['HOME']}/Downloads';
  if (path == null) return null;
  final dir = Directory(path);
  return dir.existsSync() ? dir : null;
}

/// Sucht den neuesten Timetac-Export in [directory].
///
/// Erkannt wird er an den Spalten, nicht am Dateinamen. Andere CSV-Dateien
/// werden übersprungen.
Future<File?> findLatestTimetacCsv(Directory directory, SettingsModel settings) async {
  const maxCandidates = 30;
  const maxBytes = 10 * 1024 * 1024;

  final candidates = <(File, DateTime)>[];
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is! File || !entry.path.toLowerCase().endsWith('.csv')) continue;
    final stat = await entry.stat();
    if (stat.size > 0 && stat.size <= maxBytes) candidates.add((entry, stat.modified));
  }
  candidates.sort((a, b) => b.$2.compareTo(a.$2));

  for (final (file, _) in candidates.take(maxCandidates)) {
    try {
      if (TimetacCsvParser.isTimetacExport(await file.readAsBytes(), settings)) return file;
    } on FileSystemException {
      continue; // z.B. gerade in Excel geöffnet
    }
  }
  return null;
}
