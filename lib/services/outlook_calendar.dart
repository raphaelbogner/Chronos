// lib/services/outlook_calendar.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'ics_parser.dart';

/// Outlook konnte nicht abgefragt werden.
class OutlookException implements Exception {
  OutlookException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Liest die Termine von [from] bis [to] (inklusive) aus dem Standardkalender des
/// lokal installierten klassischen Outlook.
///
/// Outlook liefert Serien bereits als Einzeltermine und in lokaler Zeit. Gelesen
/// werden nur die Felder, die Chronos braucht, also keine Teilnehmer und keine
/// Inhalte. Das neue Outlook bietet diese Schnittstelle nicht.
Future<List<IcsEvent>> readOutlookCalendar(DateTime from, DateTime to) async {
  if (!Platform.isWindows) throw OutlookException('Nur unter Windows möglich.');

  final process = await startPowerShell(outlookScript(from, to));
  final output = process.stdout.transform(utf8.decoder).join();
  final errors = process.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();

  final timeout = Duration(minutes: 2 + to.difference(from).inDays ~/ 30);
  final exitCode = await process.exitCode.timeout(timeout, onTimeout: () {
    process.kill();
    throw OutlookException('Outlook antwortet nicht. Ist dort ein Dialog offen?');
  });

  if (exitCode == 3) {
    throw OutlookException('Das klassische Outlook ist nicht installiert oder lässt sich nicht starten.');
  }
  if (exitCode == 4) {
    throw OutlookException('Im klassischen Outlook ist noch kein Konto eingerichtet.\n\n'
        '1. Öffne im Startmenü „Outlook (classic)". Der Assistent kann sich „Outlook 2016" nennen, das ist richtig so.\n'
        '2. Melde dich mit deinem Firmenkonto an.\n'
        '3. Warte, bis unten „Alle Ordner sind auf dem neuesten Stand" steht.\n'
        '4. Klicke hier noch einmal auf „Aus Outlook laden".\n\n'
        'Das ist nur einmal nötig. Das neue Outlook kannst du danach weiter verwenden.');
  }
  if (exitCode == 5) {
    throw OutlookException('Der Kalender im klassischen Outlook ist noch leer. Wahrscheinlich hat Outlook ihn noch '
        'nicht vom Server geladen.\n\n'
        '1. Öffne im Startmenü „Outlook (classic)" und lass es offen. Von Chronos gestartet schließt es sich gleich '
        'wieder und lädt nicht weiter.\n'
        '2. Wechsle dort zum Kalender und warte, bis deine Termine da sind und unten „Alle Ordner sind auf dem '
        'neuesten Stand" steht.\n'
        '3. Klicke hier noch einmal auf „Aus Outlook laden".');
  }
  if (exitCode != 0) throw OutlookException('Outlook-Abfrage fehlgeschlagen: ${(await errors).trim()}');
  return parseOutlookEvents(await output);
}

@visibleForTesting
Future<Process> startPowerShell(String script) {
  // -EncodedCommand erwartet UTF-16LE und umgeht alle Quoting-Probleme
  final bytes = Uint8List(script.length * 2);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < script.length; i++) {
    view.setUint16(i * 2, script.codeUnitAt(i), Endian.little);
  }
  return Process.start('powershell.exe', [
    '-NoProfile',
    '-NonInteractive',
    '-WindowStyle',
    'Hidden',
    '-EncodedCommand',
    base64Encode(bytes),
  ]);
}

@visibleForTesting
String outlookScript(DateTime from, DateTime to) {
  String day(DateTime d) => '[datetime]::new(${d.year}, ${d.month}, ${d.day})';

  // Restrict erwartet Datumswerte im Format der Windows-Region, daher ToString('g').
  // Sort muss vor IncludeRecurrences stehen, sonst werden Serien nicht aufgelöst.
  return '''
\$ErrorActionPreference = 'Stop'
\$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding \$false
\$from = ${day(from)}
\$to = ${day(DateTime(to.year, to.month, to.day + 1))}
# Ohne eingerichtetes Konto würde sich nur der Einrichtungsassistent öffnen
\$profiles = 'HKCU:\\Software\\Microsoft\\Office\\*\\Outlook\\Profiles\\*',
  'HKCU:\\Software\\Microsoft\\Windows NT\\CurrentVersion\\Windows Messaging Subsystem\\Profiles\\*'
if ((Test-Path 'Registry::HKEY_CLASSES_ROOT\\Outlook.Application') -and -not (Test-Path \$profiles).Contains(\$true)) { exit 4 }
try { \$outlook = New-Object -ComObject Outlook.Application } catch { exit 3 }
\$items = \$outlook.GetNamespace('MAPI').GetDefaultFolder(9).Items
if (\$items.Count -eq 0) { exit 5 }
\$items.Sort('[Start]')
\$items.IncludeRecurrences = \$true
\$filter = "[Start] < '" + \$to.ToString('g') + "' AND [End] > '" + \$from.ToString('g') + "'"
\$events = @(foreach (\$item in \$items.Restrict(\$filter)) {
  [pscustomobject]@{
    subject = [string]\$item.Subject
    start = \$item.Start.ToString('yyyy-MM-ddTHH:mm:ss')
    end = \$item.End.ToString('yyyy-MM-ddTHH:mm:ss')
    allDay = [bool]\$item.AllDayEvent
    busy = [int]\$item.BusyStatus
    meeting = [int]\$item.MeetingStatus
    response = [int]\$item.ResponseStatus
  }
})
ConvertTo-Json -InputObject \$events -Compress
''';
}

@visibleForTesting
List<IcsEvent> parseOutlookEvents(String json) {
  const busyStatus = {0: 'FREE', 1: 'TENTATIVE', 2: 'BUSY', 3: 'OOF', 4: 'WORKINGELSEWHERE'};
  const partstat = {1: 'ACCEPTED', 2: 'TENTATIVE', 3: 'ACCEPTED', 4: 'DECLINED', 5: 'NEEDS-ACTION'};
  const cancelled = {5, 7}; // vom Organisator abgesagt

  final text = json.trim();
  if (text.isEmpty) return const [];

  return (jsonDecode(text) as List).cast<Map<String, dynamic>>().map((e) {
    final meeting = e['meeting'] as int;
    return IcsEvent(
      start: DateTime.parse(e['start'] as String),
      end: DateTime.parse(e['end'] as String),
      summary: e['subject'] as String,
      allDay: e['allDay'] as bool,
      status: cancelled.contains(meeting) ? 'CANCELLED' : null,
      busyStatus: busyStatus[e['busy']],
      selfPartstat: partstat[e['response']],
      // 0 = eigener Termin ohne Teilnehmer; die genaue Anzahl braucht niemand
      attendeeCount: meeting == 0 ? 0 : 1,
    );
  }).toList();
}
