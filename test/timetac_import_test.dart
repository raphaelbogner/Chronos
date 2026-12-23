import 'dart:convert';
import 'dart:io';

import 'package:chronos/logic/ticket_parser.dart';
import 'package:chronos/models/models.dart';
import 'package:chronos/services/csv_parser.dart';
import 'package:chronos/services/ics_parser.dart';
import 'package:chronos/services/timetac_downloads.dart';
import 'package:flutter_test/flutter_test.dart';

const header = 'Datum;K;G;P;Pausen;GIBA;BNA;ZA;UT;FT;KT;Kommentar';

void main() {
  group('findLatestTimetacCsv', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('chronos_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    void write(String name, String content, int day) =>
        File('${dir.path}/$name')..writeAsStringSync(content)..setLastModifiedSync(DateTime(2026, 5, day));

    test('picks the newest export and ignores other files', () async {
      write('alt.csv', '$header\n', 1);
      write('neu.CSV', '$header\n', 5);
      write('bank.csv', 'Datum;Betrag\n', 9);
      write('notiz.txt', '$header\n', 10);
      final file = await findLatestTimetacCsv(dir, SettingsModel());
      expect(file!.uri.pathSegments.last, 'neu.CSV');
    });

    test('returns null when there is none', () async {
      write('bank.csv', 'Datum;Betrag\n', 9);
      expect(await findLatestTimetacCsv(dir, SettingsModel()), isNull);
    });

    test('the Windows download folder can be determined', () {
      expect(downloadsDirectory()?.path, isNotEmpty);
    }, skip: Platform.isWindows ? false : 'nur unter Windows');
  });

  group('missingColumns', () {
    test('names renamed columns', () {
      final s = SettingsModel();
      expect(TimetacCsvParser.missingColumns(utf8.encode('$header\n'), s), isEmpty);
      expect(TimetacCsvParser.missingColumns(utf8.encode(header.replaceFirst('Pausen', 'Breaks')), s), ['Pausen']);
    });
  });

  group('tickets', () {
    const projects = {'ABC', 'WEB2'};

    test('only existing projects count as tickets', () {
      expect(ticketFromCommit('Fix UTF-8 encoding', projectKeys: projects), isNull);
      expect(ticketFromCommit('UTF-8 fix for abc-12', projectKeys: projects), 'ABC-12');
      expect(ticketFromCommit('[WEB2-7] Login', projectKeys: projects), 'WEB2-7');
      expect(ticketFromCommit("Merge branch 'ABC-1'", projectKeys: projects), isNull);
      expect(ticketFromMeetingTitle('COVID-19 Update', projectKeys: projects), isNull);
      expect(ticketFromMeetingTitle('[ABC-3] Review', projectKeys: projects), 'ABC-3');
    });

    test('without known projects everything ticket-like counts', () {
      expect(ticketFromCommit('XYZ-9: Test'), 'XYZ-9');
    });
  });

  test('meetings hidden by a keyword are reported', () {
    setNonMeetingHints(['reise']);
    final day = buildDayCalendarCached(
      allEvents: [
        IcsEvent(
          start: DateTime(2026, 5, 4, 9),
          end: DateTime(2026, 5, 4, 10),
          summary: 'Neue Preise',
          allDay: false,
          attendeeCount: 2,
        ),
      ],
      day: DateTime(2026, 5, 4),
    );
    expect(day.meetings, isEmpty);
    final skipped = day.skippedByKeyword.single;
    expect((skipped.event.summary, skipped.keyword), ('Neue Preise', 'reise'));

    setNonMeetingHints(['reise', '!neue preise']);
    expect(getNonMeetingHints(), ['reise']);
  });
}
