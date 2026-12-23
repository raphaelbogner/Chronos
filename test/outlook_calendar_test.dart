import 'dart:convert';
import 'dart:io';

import 'package:chronos/services/ics_parser.dart';
import 'package:chronos/services/outlook_calendar.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ersetzt Outlook in PowerShell durch ein Objekt mit derselben Schnittstelle.
String withFakeOutlook(String script, String items, {bool hasAccount = true, int stored = 1}) => '''
function Test-Path {
  param(\$path)
  if (\$path -is [array]) { \$false, \$${hasAccount ? 'true' : 'false'} } else { \$true }
}
function New-Object {
  param([string]\$ComObject, [Parameter(Position = 0)]\$TypeName, [Parameter(Position = 1)]\$ArgumentList)
  if (-not \$ComObject) { return Microsoft.PowerShell.Utility\\New-Object \$TypeName \$ArgumentList }
  \$items = [pscustomobject]@{ IncludeRecurrences = \$false; Count = $stored }
  \$items | Add-Member ScriptMethod Sort { param(\$by) }
  \$items | Add-Member ScriptMethod Restrict { param(\$filter) [Console]::Error.Write(\$filter); $items }
  \$folder = [pscustomobject]@{ Items = \$items }
  \$ns = [pscustomobject]@{ Folder = \$folder }
  \$ns | Add-Member ScriptMethod GetDefaultFolder { param(\$id) \$this.Folder }
  \$app = [pscustomobject]@{ Ns = \$ns }
  \$app | Add-Member ScriptMethod GetNamespace { param(\$name) \$this.Ns }
  \$app
}
$script''';

const item = r"[pscustomobject]@{ Subject = 'Größe & „Review“'; Start = [datetime]'2026-05-04T09:00:00'; "
    r"End = [datetime]'2026-05-04T10:00:00'; AllDayEvent = $false; BusyStatus = 2; MeetingStatus = 3; ResponseStatus = 3 }";

Future<({int exitCode, String stdout, String stderr})> runScript(String script) async {
  final process = await startPowerShell(script);
  final out = process.stdout.transform(utf8.decoder).join();
  final err = process.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
  return (exitCode: await process.exitCode, stdout: await out, stderr: await err);
}

Map<String, Object> event({int busy = 2, int meeting = 3, int response = 3}) => {
      'subject': 'Review',
      'start': '2026-05-04T09:00:00',
      'end': '2026-05-04T10:00:00',
      'allDay': false,
      'busy': busy,
      'meeting': meeting,
      'response': response,
    };

int meetings(Map<String, Object> e) {
  clearIcsDayCache();
  final events = parseOutlookEvents(jsonEncode([e]));
  return buildDayCalendarCached(allEvents: events, day: DateTime(2026, 5, 4)).meetings.length;
}

void main() {
  group('PowerShell script', () {
    final script = outlookScript(DateTime(2026, 5, 1), DateTime(2026, 5, 31));

    test('stops before the setup assistant when Outlook has no account', () async {
      final result = await runScript(withFakeOutlook(script, item, hasAccount: false));
      expect(result.exitCode, 4, reason: result.stderr);
      expect(result.stdout, isEmpty);
    });

    test('reports a calendar that Outlook has not downloaded yet', () async {
      final result = await runScript(withFakeOutlook(script, item, stored: 0));
      expect(result.exitCode, 5, reason: result.stderr);
      expect(result.stdout, isEmpty);
    });

    test('returns the events and includes the last day', () async {
      final result = await runScript(withFakeOutlook(script, item));
      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stderr, allOf(contains('[Start] <'), contains('2026')));

      final events = parseOutlookEvents(result.stdout);
      expect(events.single.summary, 'Größe & „Review“');
      expect(events.single.start, DateTime(2026, 5, 4, 9));
      expect(script, contains('[datetime]::new(2026, 6, 1)'));
    });

    test('handles an empty calendar', () async {
      final result = await runScript(withFakeOutlook(script, ''));
      expect(result.exitCode, 0, reason: result.stderr);
      expect(parseOutlookEvents(result.stdout), isEmpty);
    });
  }, skip: Platform.isWindows ? false : 'nur unter Windows');

  group('parseOutlookEvents', () {
    test('accepted, organized and unanswered meetings count', () {
      expect(meetings(event()), 1);
      expect(meetings(event(meeting: 1, response: 1)), 1);
      expect(meetings(event(response: 5)), 1);
    });

    test('declined, cancelled, free and private entries do not', () {
      expect(meetings(event(response: 4)), 0);
      expect(meetings(event(meeting: 7)), 0);
      expect(meetings(event(busy: 0)), 0);
      expect(meetings(event(meeting: 0, response: 0)), 0);
    });
  });
}
