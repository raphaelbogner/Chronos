// lib/logic/recurrence_rule.dart

const _weekdayCodes = <String, int>{
  'MO': DateTime.monday,
  'TU': DateTime.tuesday,
  'WE': DateTime.wednesday,
  'TH': DateTime.thursday,
  'FR': DateTime.friday,
  'SA': DateTime.saturday,
  'SU': DateTime.sunday,
};

/// Ein BYDAY-Eintrag: `MO` (jeder Montag), `2TU` (zweiter Dienstag),
/// `-1FR` (letzter Freitag).
class _ByDay {
  const _ByDay(this.ordinal, this.weekday);
  final int? ordinal;
  final int weekday;
}

/// Kalenderregel (RRULE) für tägliche, wöchentliche, monatliche und jährliche
/// Serien. Entscheidet nur, an welchen Tagen die Serie stattfindet; COUNT,
/// UNTIL und Ausnahmen wertet der Aufrufer aus.
class RecurrenceRule {
  RecurrenceRule._({
    required this.frequency,
    required this.interval,
    required this.count,
    required this.untilRaw,
    required DateTime start,
    required List<_ByDay> byDay,
    required List<int> byMonthDay,
    required List<int> byMonth,
    required List<int> bySetPos,
    required int weekStart,
  })  : _start = _dayNumber(start),
        _startDate = start,
        _byDay = byDay,
        _byMonthDay = byMonthDay,
        _byMonth = byMonth,
        _bySetPos = bySetPos,
        _weekStart = weekStart;

  /// Gibt `null` zurück, wenn die Regel nicht unterstützt wird.
  static RecurrenceRule? tryParse(String rule, DateTime start) {
    final parts = <String, String>{};
    for (final p in rule.split(';')) {
      final i = p.indexOf('=');
      if (i > 0) parts[p.substring(0, i).trim().toUpperCase()] = p.substring(i + 1).trim().toUpperCase();
    }

    final frequency = parts['FREQ'] ?? '';
    if (!const {'DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'}.contains(frequency)) return null;

    List<int> ints(String key) =>
        (parts[key] ?? '').split(',').map((s) => int.tryParse(s.trim())).whereType<int>().toList();

    final byDay = <_ByDay>[];
    for (final s in (parts['BYDAY'] ?? '').split(',')) {
      final m = RegExp(r'^([+-]?\d+)?(MO|TU|WE|TH|FR|SA|SU)$').firstMatch(s.trim());
      if (m == null) continue;
      byDay.add(_ByDay(m.group(1) == null ? null : int.parse(m.group(1)!), _weekdayCodes[m.group(2)]!));
    }

    final interval = int.tryParse(parts['INTERVAL'] ?? '') ?? 1;

    return RecurrenceRule._(
      frequency: frequency,
      interval: interval < 1 ? 1 : interval,
      count: int.tryParse(parts['COUNT'] ?? ''),
      untilRaw: parts['UNTIL'],
      start: start,
      byDay: byDay,
      byMonthDay: ints('BYMONTHDAY'),
      byMonth: ints('BYMONTH'),
      bySetPos: ints('BYSETPOS'),
      weekStart: _weekdayCodes[parts['WKST']] ?? DateTime.monday,
    );
  }

  final String frequency;
  final int interval;
  final int? count;
  final String? untilRaw;

  final int _start;
  final DateTime _startDate;
  final List<_ByDay> _byDay;
  final List<int> _byMonthDay;
  final List<int> _byMonth;
  final List<int> _bySetPos;
  final int _weekStart;

  /// Findet die Serie am Kalendertag [day] statt?
  bool occursOn(DateTime day) {
    final n = _dayNumber(day);
    if (n < _start) return false;
    if (_byMonth.isNotEmpty && !_byMonth.contains(day.month)) return false;

    switch (frequency) {
      case 'DAILY':
        return (n - _start) % interval == 0 && (_byDay.isEmpty || _byDay.any((b) => b.weekday == day.weekday));

      case 'WEEKLY':
        final weeks = (_startOfWeek(n, day.weekday) - _startOfWeek(_start, _startDate.weekday)) ~/ 7;
        if (weeks % interval != 0) return false;
        return _byDay.isEmpty ? day.weekday == _startDate.weekday : _byDay.any((b) => b.weekday == day.weekday);

      case 'MONTHLY':
        final months = (day.year - _startDate.year) * 12 + day.month - _startDate.month;
        return months % interval == 0 && _daysInMonth(day.year, day.month).contains(day.day);

      case 'YEARLY':
        if ((day.year - _startDate.year) % interval != 0) return false;
        if (_byMonth.isEmpty && day.month != _startDate.month) return false;
        return _daysInMonth(day.year, day.month).contains(day.day);
    }
    return false;
  }

  /// Alle Tage des Monats, die auf BYDAY/BYMONTHDAY/BYSETPOS passen.
  List<int> _daysInMonth(int year, int month) {
    final length = DateTime.utc(year, month + 1, 0).day;

    bool matchesMonthDay(int d) => _byMonthDay.any((m) => m > 0 ? d == m : d == length + 1 + m);

    bool matchesByDay(int d) {
      final weekday = DateTime.utc(year, month, d).weekday;
      return _byDay.any((b) {
        if (b.weekday != weekday) return false;
        final o = b.ordinal;
        if (o == null) return true;
        return o > 0 ? (d - 1) ~/ 7 + 1 == o : (length - d) ~/ 7 + 1 == -o;
      });
    }

    final days = <int>[
      for (var d = 1; d <= length; d++)
        if (_byDay.isEmpty && _byMonthDay.isEmpty
            ? d == _startDate.day
            : (_byMonthDay.isEmpty || matchesMonthDay(d)) && (_byDay.isEmpty || matchesByDay(d)))
          d,
    ];
    if (_bySetPos.isEmpty) return days;

    return [
      for (final p in _bySetPos)
        if (p > 0 && p <= days.length) days[p - 1] else if (p < 0 && -p <= days.length) days[days.length + p],
    ];
  }

  int _startOfWeek(int dayNumber, int weekday) => dayNumber - (weekday - _weekStart + 7) % 7;

  /// Fortlaufende Tagesnummer; über UTC, damit die Zeitumstellung nicht stört.
  static int _dayNumber(DateTime d) => DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ 86400000;
}
