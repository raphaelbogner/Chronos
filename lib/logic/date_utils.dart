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

/// Der Montag der Woche von [day].
DateTime mondayOf(DateTime day) => DateTime(day.year, day.month, day.day - day.weekday + 1);

/// Kalenderwoche nach ISO 8601: Sie gehört zu dem Jahr, in dem ihr Donnerstag liegt.
int isoWeekNumber(DateTime day) {
  final thursday = DateTime.utc(day.year, day.month, day.day - day.weekday + 4);
  return thursday.difference(DateTime.utc(thursday.year)).inDays ~/ 7 + 1;
}
