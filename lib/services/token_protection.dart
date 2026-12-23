// lib/services/token_protection.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'windows_native.dart';

const _prefix = 'dpapi:';
const _tokenFields = ['jiraApiToken', 'gitlabToken'];

/// Verschlüsselt die Tokens in den Einstellungen vor dem Speichern.
///
/// Unter Windows an das angemeldete Benutzerkonto gebunden. Auf macOS und Linux
/// bleiben die Werte unverändert.
Map<String, dynamic> protectTokens(Map<String, dynamic> settings) {
  if (!Platform.isWindows) return settings;
  return {
    ...settings,
    for (final field in _tokenFields) field: _protect((settings[field] ?? '').toString()),
  };
}

/// Gegenstück zu [protectTokens]. Unverschlüsselte Tokens älterer Versionen
/// werden unverändert übernommen, nicht lesbare als leer.
Map<String, dynamic> unprotectTokens(Map<String, dynamic> settings) => {
      ...settings,
      for (final field in _tokenFields) field: _unprotect((settings[field] ?? '').toString()),
    };

/// Liegen Tokens noch im Klartext vor, obwohl sie verschlüsselt sein könnten?
bool hasUnprotectedTokens(Map<String, dynamic> settings) =>
    Platform.isWindows &&
    _tokenFields.map((f) => (settings[f] ?? '').toString()).any((v) => v.isNotEmpty && !v.startsWith(_prefix));

String _protect(String token) {
  if (token.isEmpty) return token;
  final encrypted = WindowsNative.protect(utf8.encode(token));
  if (encrypted == null) throw const FileSystemException('Token konnte nicht verschlüsselt werden');
  return '$_prefix${base64Encode(encrypted)}';
}

String _unprotect(String stored) {
  if (!stored.startsWith(_prefix)) return stored;
  if (!Platform.isWindows) return '';
  try {
    final Uint8List? decrypted = WindowsNative.unprotect(base64Decode(stored.substring(_prefix.length)));
    return decrypted == null ? '' : utf8.decode(decrypted);
  } on FormatException {
    return '';
  }
}
