// lib/services/windows_native.dart
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Direkte Aufrufe der Windows-API. Nur unter Windows verwenden.
///
/// Bewusst ohne natives Plugin: So braucht der Build keine zusätzlichen
/// C++-Bibliotheken.
class WindowsNative {
  static final _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final _shell32 = DynamicLibrary.open('shell32.dll');
  static final _ole32 = DynamicLibrary.open('ole32.dll');

  static final _protect = _crypt32.lookupFunction<_CryptNative, _CryptDart>('CryptProtectData');
  static final _unprotect = _crypt32.lookupFunction<_CryptNative, _CryptDart>('CryptUnprotectData');
  static final _localFree =
      _kernel32.lookupFunction<Pointer Function(Pointer), Pointer Function(Pointer)>('LocalFree');
  static final _getKnownFolderPath = _shell32.lookupFunction<
      Int32 Function(Pointer<Uint8>, Uint32, IntPtr, Pointer<Pointer<Utf16>>),
      int Function(Pointer<Uint8>, int, int, Pointer<Pointer<Utf16>>)>('SHGetKnownFolderPath');
  static final _coTaskMemFree =
      _ole32.lookupFunction<Void Function(Pointer), void Function(Pointer)>('CoTaskMemFree');

  /// Verschlüsselt Daten für das angemeldete Windows-Konto (DPAPI).
  static Uint8List? protect(Uint8List data) => _crypt(_protect, data);

  /// Entschlüsselt Daten von [protect]. `null`, wenn sie von einem anderen
  /// Konto oder Rechner stammen oder beschädigt sind.
  static Uint8List? unprotect(Uint8List data) => _crypt(_unprotect, data);

  static Uint8List? _crypt(_CryptDart function, Uint8List data) {
    // Ohne diese Option könnte Windows einen Dialog anzeigen
    const uiForbidden = 0x1;

    return using((arena) {
      final bytes = arena<Uint8>(data.isEmpty ? 1 : data.length);
      bytes.asTypedList(data.length).setAll(0, data);
      final input = arena<_DataBlob>();
      input.ref
        ..size = data.length
        ..data = bytes;
      final output = arena<_DataBlob>();

      if (function(input, nullptr, nullptr, nullptr, nullptr, uiForbidden, output) == 0) return null;
      try {
        return Uint8List.fromList(output.ref.data.asTypedList(output.ref.size));
      } finally {
        _localFree(output.ref.data);
      }
    });
  }

  /// Der Download-Ordner, auch wenn er verschoben wurde.
  static String? downloadsFolder() {
    // FOLDERID_Downloads {374DE290-123F-4565-9164-39C4925E467B} im Speicherformat
    const folderId = [
      0x90, 0xE2, 0x4D, 0x37, 0x3F, 0x12, 0x65, 0x45, //
      0x91, 0x64, 0x39, 0xC4, 0x92, 0x5E, 0x46, 0x7B,
    ];

    return using((arena) {
      final id = arena<Uint8>(folderId.length);
      id.asTypedList(folderId.length).setAll(0, folderId);
      final path = arena<Pointer<Utf16>>();
      final result = _getKnownFolderPath(id, 0, 0, path);
      try {
        return result == 0 ? path.value.toDartString() : null;
      } finally {
        _coTaskMemFree(path.value);
      }
    });
  }
}

final class _DataBlob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}

typedef _CryptNative = Int32 Function(
    Pointer<_DataBlob>, Pointer, Pointer, Pointer, Pointer, Uint32, Pointer<_DataBlob>);
typedef _CryptDart = int Function(Pointer<_DataBlob>, Pointer, Pointer, Pointer, Pointer, int, Pointer<_DataBlob>);
