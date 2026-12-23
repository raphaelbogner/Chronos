// lib/services/request_limits.dart

/// Wartezeit vor dem nächsten Versuch, wenn der Server wegen zu vieler Anfragen
/// ablehnt (429). `null` = nicht wiederholen.
///
/// Bei 429 wurde die Anfrage nicht ausgeführt, deshalb ist das auch beim Buchen
/// sicher. Andere Fehler werden nicht wiederholt, sonst drohen Doppelbuchungen.
Duration? retryDelay(int statusCode, String? retryAfter, int attempt) {
  if (statusCode != 429 || attempt >= 6) return null;
  final seconds = int.tryParse(retryAfter ?? '') ?? (2 << attempt);
  return Duration(seconds: seconds.clamp(0, 120));
}

/// Wendet [task] auf alle [items] an, höchstens [parallel] gleichzeitig. Nach
/// dem ersten Fehler wird nichts Neues mehr begonnen und der Fehler geworfen.
Future<List<R>> mapParallel<T, R>(List<T> items, int parallel, Future<R> Function(T item) task) async {
  final results = List<R?>.filled(items.length, null);
  var next = 0;
  var failed = false;

  Future<void> work() async {
    while (!failed && next < items.length) {
      final i = next++;
      try {
        results[i] = await task(items[i]);
      } catch (_) {
        failed = true;
        rethrow;
      }
    }
  }

  await Future.wait([for (var i = 0; i < parallel; i++) work()]);
  return results.cast<R>();
}
