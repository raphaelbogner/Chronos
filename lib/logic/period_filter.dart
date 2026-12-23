// lib/logic/period_filter.dart

import 'package:intl/intl.dart';

import 'date_utils.dart';
import 'draft_editing.dart';
import 'worklog_builder.dart';

/// Ausschnitt der geplanten Einträge, der gezeigt und gebucht wird. Ohne Angaben
/// ist es der ganze berechnete Zeitraum.
class PeriodFilter {
  const PeriodFilter({this.month, this.week, this.day});

  /// Erster Tag des Monats
  final DateTime? month;

  /// Montag der Woche. Mit [month] zählen nur die Tage in diesem Monat.
  final DateTime? week;
  final DateTime? day;

  bool get isEverything => month == null && week == null && day == null;

  bool contains(DateTime t) =>
      (month == null || (t.year == month!.year && t.month == month!.month)) &&
      (week == null || mondayOf(t) == week) &&
      (day == null || isSameDay(t, day!));

  String get label {
    if (day != null) return DateFormat('E, dd.MM.', 'de_DE').format(day!);
    return [
      if (week != null) 'KW ${isoWeekNumber(week!)}',
      if (month != null) DateFormat('MMMM yyyy', 'de_DE').format(month!),
    ].join(', ');
  }

  /// Nach dem Berechnen: bei mehreren Monaten der erste, in dem noch etwas zu
  /// tun ist, sonst alles.
  static PeriodFilter startFor(List<DraftLog> drafts) {
    final months = monthsOf(drafts);
    if (months.length < 2) return const PeriodFilter();
    return months.map((m) => PeriodFilter(month: m)).firstWhere(
          (p) => !DraftSummary.of(drafts.where((d) => p.contains(d.start))).isDone,
          orElse: () => PeriodFilter(month: months.last),
        );
  }

  static List<DateTime> monthsOf(Iterable<DraftLog> drafts) =>
      {for (final d in drafts) DateTime(d.start.year, d.start.month)}.toList()..sort();
}

/// Was in einer Menge von Einträgen noch zu tun ist.
class DraftSummary {
  DraftSummary._(this.count, this.openCount, this.open, this.toCheck);

  factory DraftSummary.of(Iterable<DraftLog> drafts) {
    var count = 0, openCount = 0, toCheck = 0;
    var open = Duration.zero;
    for (final d in drafts) {
      if (d.shouldSkipBooking) continue;
      count++;
      if (d.needsCheck) toCheck++;
      if (d.isNew) {
        openCount++;
        open += d.duration;
      }
    }
    return DraftSummary._(count, openCount, open, toCheck);
  }

  /// Alle buchbaren Einträge, auch schon gebuchte
  final int count;

  /// Einträge, die beim Buchen gesendet werden, und ihre Dauer
  final int openCount;
  final Duration open;
  final int toCheck;

  bool get isDone => openCount == 0 && toCheck == 0;
}
