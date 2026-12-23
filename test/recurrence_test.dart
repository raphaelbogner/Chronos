import 'package:chronos/logic/date_utils.dart';
import 'package:chronos/logic/recurrence_rule.dart';
import 'package:chronos/state/app_state.dart';
import 'package:chronos/services/ics_parser.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter_test/flutter_test.dart';

/// Alle Tage, an denen die Regel im Zeitraum greift, als `MM-dd`.
List<String> days(String rule, DateTime start, DateTime until) {
  final r = RecurrenceRule.tryParse(rule, start)!;
  return [
    for (final d in calendarDaysInRange(start, until))
      if (r.occursOn(d)) d.toString().substring(5, 10),
  ];
}

String event(String uid, String start, String end, {String extra = ''}) => 'BEGIN:VEVENT\n'
    'UID:$uid\n'
    'SUMMARY:Review\n'
    'DTSTART:$start\n'
    'DTEND:$end\n'
    '$extra'
    'ATTENDEE;PARTSTAT=ACCEPTED:mailto:me@example.com\n'
    'END:VEVENT\n';

List<DateTime> meetingsOn(String ics, DateTime day) {
  clearIcsDayCache();
  return buildDayCalendarCached(allEvents: parseIcs(ics).events, day: day).meetings.map((m) => m.start).toList();
}

void main() {
  group('RecurrenceRule', () {
    final wed = DateTime(2026, 1, 7, 10); // Mittwoch

    test('monthly by weekday', () {
      expect(days('FREQ=MONTHLY;BYDAY=1WE', wed, DateTime(2026, 4, 30)), ['01-07', '02-04', '03-04', '04-01']);
      expect(days('FREQ=MONTHLY;BYDAY=-1FR', wed, DateTime(2026, 3, 31)), ['01-30', '02-27', '03-27']);
      expect(days('FREQ=MONTHLY;BYDAY=TH;BYSETPOS=2', wed, DateTime(2026, 3, 31)), ['01-08', '02-12', '03-12']);
      expect(days('FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1', wed, DateTime(2026, 2, 28)), ['01-30', '02-27']);
    });

    test('monthly by date skips months without that day', () {
      expect(days('FREQ=MONTHLY', DateTime(2026, 1, 31), DateTime(2026, 5, 31)), ['01-31', '03-31', '05-31']);
      expect(days('FREQ=MONTHLY;INTERVAL=2;BYMONTHDAY=-1', wed, DateTime(2026, 5, 31)), ['01-31', '03-31', '05-31']);
    });

    test('every second week counts calendar weeks', () {
      expect(days('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;WKST=MO', wed, DateTime(2026, 2, 6)),
          ['01-07', '01-19', '01-21', '02-02', '02-04']);
    });

    test('every second week stays in step across the clock change', () {
      expect(days('FREQ=WEEKLY;INTERVAL=2', DateTime(2026, 3, 23, 0, 30), DateTime(2026, 4, 20)),
          ['03-23', '04-06', '04-20']);
    });

    test('yearly', () {
      final r = RecurrenceRule.tryParse('FREQ=YEARLY;BYMONTH=3;BYDAY=2TU', DateTime(2025, 3, 11))!;
      expect(r.occursOn(DateTime(2026, 3, 10)), isTrue);
      expect(r.occursOn(DateTime(2026, 3, 17)), isFalse);
      expect(r.occursOn(DateTime(2026, 4, 14)), isFalse);
    });

    test('unsupported rules are reported as such', () {
      expect(RecurrenceRule.tryParse('FREQ=HOURLY', wed), isNull);
    });
  });

  group('series in the calendar', () {
    test('a moved occurrence only counts at its new time', () {
      final ics = event('s', '20260105T090000', '20260105T100000', extra: 'RRULE:FREQ=WEEKLY;BYDAY=MO\n') +
          event('s', '20260113T140000', '20260113T150000', extra: 'RECURRENCE-ID:20260112T090000\n');
      expect(meetingsOn(ics, DateTime(2026, 1, 5)), [DateTime(2026, 1, 5, 9)]);
      expect(meetingsOn(ics, DateTime(2026, 1, 12)), isEmpty);
      expect(meetingsOn(ics, DateTime(2026, 1, 13)), [DateTime(2026, 1, 13, 14)]);
      expect(meetingsOn(ics, DateTime(2026, 1, 19)), [DateTime(2026, 1, 19, 9)]);
    });

    test('monthly meetings appear in later months', () {
      final ics = event('m', '20260107T100000', '20260107T110000', extra: 'RRULE:FREQ=MONTHLY;BYDAY=1WE\n');
      expect(meetingsOn(ics, DateTime(2026, 2, 4)), [DateTime(2026, 2, 4, 10)]);
      expect(meetingsOn(ics, DateTime(2026, 2, 7)), isEmpty);
    });

    test('COUNT includes excluded occurrences', () {
      final ics = event('c', '20260105T090000', '20260105T100000',
          extra: 'RRULE:FREQ=WEEKLY;COUNT=3\nEXDATE:20260112T090000\n');
      expect(meetingsOn(ics, DateTime(2026, 1, 19)), hasLength(1));
      expect(meetingsOn(ics, DateTime(2026, 1, 26)), isEmpty);
    });

    test('UNTIL given as a date includes that day', () {
      final ics = event('u', '20260105T090000', '20260105T100000', extra: 'RRULE:FREQ=DAILY;UNTIL=20260107\n');
      expect(meetingsOn(ics, DateTime(2026, 1, 7)), hasLength(1));
      expect(meetingsOn(ics, DateTime(2026, 1, 8)), isEmpty);
    });
  });

  group('date range', () {
    for (final month in [3, 5, 10]) {
      test('includes the last day of month $month', () {
        final state = AppState()..range = DateTimeRange(start: DateTime(2026, month, 1), end: DateTime(2026, month, 31));
        expect(state.effectiveSelectedDates, hasLength(31));
        expect(state.effectiveSelectedDates, contains(DateTime(2026, month, 31)));
      });
    }
  });

  test('a year with many old series is calculated quickly', () {
    clearIcsDayCache();
    IcsEvent series(int i, String rule) => IcsEvent(
          start: DateTime(2019, 1, 1 + i, 9),
          end: DateTime(2019, 1, 1 + i, 10),
          summary: 'Serie $i',
          allDay: false,
          attendeeCount: 2,
          uid: '$i',
          rrule: rule,
        );
    final events = [
      for (var i = 0; i < 100; i++) series(i, i.isEven ? 'FREQ=WEEKLY' : 'FREQ=DAILY'),
      for (var i = 0; i < 20; i++) series(200 + i, 'FREQ=WEEKLY;COUNT=400'),
    ];

    final watch = Stopwatch()..start();
    final perDay = [
      for (var i = 0; i < 365; i++) buildDayCalendarCached(allEvents: events, day: DateTime(2026, 1, 1 + i)).meetings.length
    ];
    // 50 tägliche Serien plus die wöchentlichen des Wochentags
    expect(perDay.every((n) => n >= 57 && n <= 62), isTrue, reason: '$perDay');
    expect(watch.elapsed, lessThan(const Duration(seconds: 15)));
    clearIcsDayCache();
  }, timeout: const Timeout(Duration(seconds: 60)));
}
