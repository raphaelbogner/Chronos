// lib/logic/date_utils.dart

/// Alle Kalendertage von [start] bis einschließlich [end] (jeweils 00:00 lokal).
///
/// Zählt bewusst Kalendertage statt 24-Stunden-Schritte: Mit
/// `add(Duration(days: 1))` verschiebt sich die Uhrzeit bei der Zeitumstellung
/// und der letzte Tag des Zeitraums geht verloren.
Set<DateTime> calendarDaysInRange(DateTime start, DateTime end) {
  final last = DateTime(end.year, end.month, end.day);
  final days = <DateTime>{};
  for (var i = 0;; i++) {
    final day = DateTime(start.year, start.month, start.day + i);
    if (day.isAfter(last)) return days;
    days.add(day);
  }
}
