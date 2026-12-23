// lib/logic/draft_builder.dart

import 'package:intl/intl.dart';

import '../services/ics_parser.dart';
import '../services/title_replacement_service.dart';
import '../state/app_state.dart';
import '../ui/preview_utils.dart';
import 'commit_assignment.dart';
import 'worklog_builder.dart';

/// Baut aus Timetac, Kalender und Commits die geplanten Einträge eines Tages.
class DraftBuilder {
  DraftBuilder({required this.state, required this.commits, required this.titleChoices, required this.log});

  final AppState state;

  /// Nach Zeit sortiert
  final List<TicketCommit> commits;

  /// Bestätigte Meeting-Titel (Original → Auswahl)
  final Map<String, String> titleChoices;
  final void Function(String) log;

  /// Termine während der Arbeitszeit, die wegen eines Keywords nicht als Meeting
  /// zählen. [DraftLog.question] nennt das Keyword.
  final List<DraftLog> skipped = [];

  List<DraftLog> buildDay(DateTime day) {
    if (commits.isNotEmpty) _logCommits(day);

    // Arbeitsfenster
    final workWindows = state.workWindowsForDay(day);
    final productiveDur = workWindows.fold<Duration>(Duration.zero, (p, w) => p + w.duration);

    // CSV-Zeilen des Tages
    final rowsForDay = state.timetac
        .where((r) => r.date.year == day.year && r.date.month == day.month && r.date.day == day.day)
        .toList();

    final ignoreOutlook =
        productiveDur == Duration.zero ||
        rowsForDay.any((r) {
          final d = r.description.toLowerCase();
          return d.contains('urlaub') || d.contains('feiertag') || d.contains('krank') || d.contains('abwesen');
        });

    // Meetings schneiden und als Drafts
    final meetingCutters = <WorkWindow>[];
    final meetingDrafts = <DraftLog>[];
    if (!ignoreOutlook) {
      final eventsRaw = meetingsForUserOnDayFast(day: day, userEmail: state.settings.jiraEmail);

      // Zusätzlicher Schutz: offensichtliche Absagen/Ablehnungen raus
      final events = eventsRaw.where((e) => !e.isLikelyCancelledOrDeclined).toList();

      final calendar = buildDayCalendarCached(allEvents: state.icsEvents, day: day);
      for (final (:event, :keyword) in calendar.skippedByKeyword) {
        log(
          '  (Info) ${DateFormat('dd.MM.').format(day)}: „${event.summary.trim()}" zählt nicht als Meeting '
          '(Keyword „$keyword").\n',
        );
        skipped.addAll(_meetingDrafts(event, workWindows).map((d) => d..question = 'Keyword „$keyword"'));
      }

      // Optionales Logging – hilft beim Debuggen
      final ignored = eventsRaw.length - events.length;
      if (ignored > 0) {
        log('  (Info) $ignored Meeting(s) wegen Absage/Ablehnung ignoriert.\n');
      }

      for (final e in events) {
        meetingCutters.add(WorkWindow(e.start, e.end));
        meetingDrafts.addAll(_meetingDrafts(e, workWindows));
      }

      // Überlappungen innerhalb der Meetings auflösen
      try {
        final resolved = _resolveMeetingOverlaps(meetingDrafts);
        meetingDrafts.clear();
        meetingDrafts.addAll(resolved);
      } catch (e) {
        log('FEHLER beim Auflösen von Meeting-Überlappungen: $e\n');
      }
    }

    // Arzttermine als Pause behandeln, nur wenn keine KT/FT/UT/ZA vorliegen
    final ktDays = rowsForDay.fold<double>(0.0, (p, r) => p + r.sickDays);
    final ftDays = rowsForDay.fold<double>(0.0, (p, r) => p + r.holidayDays);
    final utHours = rowsForDay.fold<Duration>(Duration.zero, (p, r) => p + r.vacationHours);
    final zaHours = rowsForDay.fold<Duration>(Duration.zero, (p, r) => p + r.timeCompensationHours);
    final doctor = (ktDays == 0.0 && ftDays == 0.0 && utHours == Duration.zero && zaHours == Duration.zero)
        ? rowsForDay.fold<Duration>(Duration.zero, (p, r) => p + r.absenceTotal)
        : Duration.zero;

    // Rest = Arbeitsfenster minus Meetings
    final restPieces = <WorkWindow>[];
    for (final w in workWindows) {
      restPieces.addAll(subtractIntervals(w, meetingCutters));
    }

    // Arztbesuch nicht vom Rest abziehen:
    // Timetac "Ende" ist oft der Zeitpunkt des Gehens. Die "Bezahlte Nichtarbeitszeit" kommt OBENDRAUF
    // (verlängert den Tag). Wenn wir sie abziehen, kürzen wir die echte Anwesenheit weg.
    // Daher: trimmedRest = restPieces (ungekürzt).
    final trimmedRest = restPieces;

    // Rest auf Tickets verteilen
    final restDrafts = <DraftLog>[];

    if (trimmedRest.isEmpty) {
      // nichts mehr übrig
    } else if (!state.settings.noGitlabAccount && commits.isNotEmpty) {
      // GitLab aktiv und Commits vorhanden → wie bisher über Commits routen
      restDrafts.addAll(_assignRest(trimmedRest));
    } else {
      // KEIN GitLab (noGitlabAccount == true) ODER keine Commits → alles aufs Fallback-Ticket buchen
      final fallbackKey = state.settings.fallbackIssueKey;

      for (final piece in trimmedRest) {
        restDrafts.add(
          DraftLog(
            start: piece.start,
            end: piece.end,
            issueKey: fallbackKey,
            note: 'Arbeit',
            question: state.settings.noGitlabAccount ? null : 'Keine Commits gefunden, deshalb das Fallback-Ticket',
          ),
        );
      }

      log(
        'Restarbeit ohne GitLab-Commits: '
        '${restDrafts.length} Worklog(s) auf $fallbackKey.\n',
      );
    }

    // Pausen als DraftLogs für die Anzeige (werden nicht gebucht)
    final pauseDrafts = <DraftLog>[];
    for (final row in rowsForDay) {
      for (final pr in row.pauses) {
        pauseDrafts.add(DraftLog(start: pr.start, end: pr.end, issueKey: '', note: 'Pause', isPause: true));
      }
    }

    // Arzttermine aus Timetac erkennen (absenceTotal > 0)
    // ABER: Nur wenn es kein voller Krankenstand/Feiertag/Urlaubstag ist
    // UND: Nur wenn die bezahlte Nichtarbeitszeit nicht den ganzen Tag ausmacht
    final doctorDrafts = <DraftLog>[];
    final isFullSickDay = rowsForDay.any((r) => r.sickDays > 0);
    final isFullHoliday = rowsForDay.any((r) => r.holidayDays > 0);
    final isFullVacation = rowsForDay.any((r) => r.vacationHours.inHours >= 8);
    final isFullDayPaidNonWork = doctor >= productiveDur && productiveDur > Duration.zero;
    final noWorkWindow = productiveDur == Duration.zero;

    if (!isFullSickDay && !isFullHoliday && !isFullVacation && !isFullDayPaidNonWork && !noWorkWindow) {
      for (final r in rowsForDay) {
        if (r.absenceTotal > Duration.zero) {
          final doctorDuration = r.absenceTotal;

          // Sammle alle bisherigen Drafts (ohne Pausen) sortiert
          final existingDrafts = [...meetingDrafts, ...restDrafts]..sort((a, b) => a.start.compareTo(b.start));

          DateTime? gapStart;
          DateTime? gapEnd;

          // Suche nach einer Lücke, die groß genug ist
          if (existingDrafts.length >= 2) {
            for (int i = 0; i < existingDrafts.length - 1; i++) {
              final currentEnd = existingDrafts[i].end;
              final nextStart = existingDrafts[i + 1].start;
              final gapDuration = nextStart.difference(currentEnd);

              // Prüfe ob Lücke groß genug ist (mit etwas Puffer)
              if (gapDuration >= doctorDuration) {
                gapStart = currentEnd;
                gapEnd = currentEnd.add(doctorDuration);
                break;
              }
            }
          }

          // Wenn keine passende Lücke gefunden: Am Ende des Arbeitstages
          if (gapStart == null) {
            final endOfWork =
                r.end ??
                (existingDrafts.isNotEmpty ? existingDrafts.last.end : DateTime(day.year, day.month, day.day, 17, 0));
            gapStart = endOfWork;
            gapEnd = endOfWork.add(doctorDuration);
          }

          // Korrektur: Arzttermin darf nicht mit Pause überlappen (sollte danach starten)
          for (final p in r.pauses) {
            // Prüfe auf Überlappung
            if (gapStart!.isBefore(p.end) && gapEnd!.isAfter(p.start)) {
              // Wenn Start in oder vor Pause liegt -> Verschiebe auf Pausenende
              if (p.end.isAfter(gapStart)) {
                gapStart = p.end;
                gapEnd = gapStart.add(doctorDuration);
              }
            }
          }

          doctorDrafts.add(
            DraftLog(
              start: gapStart!,
              end: gapEnd!,
              issueKey: '',
              note: 'Bezahlte Nichtarbeitszeit',
              isDoctorAppointment: true,
            ),
          );
        }
      }
    }

    // Drafts des Tages zusammenführen
    final dayDrafts = <DraftLog>[...meetingDrafts, ...restDrafts, ...pauseDrafts, ...doctorDrafts]
      ..sort((a, b) => a.start.compareTo(b.start));

    // Logging Tageszusammenfassung
    final meetingDur = meetingDrafts.fold<Duration>(Duration.zero, (p, d) => p + d.duration);
    final dayTicketCount = commits
        .where((c) => c.at.year == day.year && c.at.month == day.month && c.at.day == day.day)
        .length;

    log(
      'Tag ${DateFormat('dd.MM.yyyy').format(day)}: '
      'Timetac=${formatDuration(productiveDur)}, '
      'Meetings=${formatDuration(meetingDur)}, '
      '${ignoreOutlook ? 'Outlook ignoriert' : 'Outlook berücksichtigt'}, '
      '${commits.isNotEmpty ? 'GitLab aktiv ($dayTicketCount/${commits.length})' : 'GitLab aus'}\n',
    );

    return dayDrafts;
  }

  /// Der Termin, geschnitten auf die Arbeitszeit.
  List<DraftLog> _meetingDrafts(IcsEvent event, List<WorkWindow> workWindows) {
    final title = event.summary.trim();
    String noteFor(String title) => 'Meeting ${title.isEmpty ? '' : '– $title'}';
    final note = noteFor(title);
    final suggestions = TitleReplacementService.suggestionsFor(title, state.settings.titleReplacementRules);
    final chosen = suggestions.isEmpty ? null : titleChoices[note];
    final issueKey = state.resolveMeetingIssueKeyForTitle(title);

    return [
      for (final w in workWindows)
        if (event.start.isBefore(w.end) && event.end.isAfter(w.start))
          DraftLog(
            start: event.start.isAfter(w.start) ? event.start : w.start,
            end: event.end.isBefore(w.end) ? event.end : w.end,
            issueKey: issueKey,
            note: chosen ?? note,
            meetingTitle: title,
            originalNote: suggestions.isEmpty ? null : note,
            titleSuggestions: suggestions.map(noteFor).toList(),
            titleDecided: chosen != null,
          ),
    ];
  }

  List<DraftLog> _assignRest(List<WorkWindow> pieces) {
    final hhmm = DateFormat('HH:mm');
    final drafts = <DraftLog>[];
    for (final (:start, :end, :ticket, :fromOtherDay) in assignWorkToCommits(pieces, commits)) {
      if (ticket == null) continue;
      drafts.add(
        DraftLog(
          start: start,
          end: end,
          issueKey: ticket,
          note: 'Arbeit',
          question: fromOtherDay
              ? 'An diesem Tag gibt es keine Commits, das Ticket stammt von einem anderen Tag'
              : null,
        ),
      );
      log('    Arbeit ${hhmm.format(start)}–${hhmm.format(end)} → [$ticket]\n');
    }
    return drafts;
  }

  void _logCommits(DateTime day) {
    final ds = DateTime(day.year, day.month, day.day);
    final de = ds.add(const Duration(days: 1));
    final list = commits.where((c) => !c.at.isBefore(ds) && c.at.isBefore(de)).toList();
    if (list.isEmpty) {
      log('  Commits: —\n');
      return;
    }
    log('  Commits:\n');
    for (final c in list) {
      log('    ${DateFormat('HH:mm').format(c.at)}  [${c.ticket}]  (Proj ${c.projectId})  ${c.title}\n');
    }
  }

  /// Resolve Overlaps by "Punch Hole": Later (or more specific) meetings overwrite earlier ones.
  List<DraftLog> _resolveMeetingOverlaps(List<DraftLog> inputs) {
    if (inputs.isEmpty) return [];

    // 1. Sort: Start ASC, then Duration DESC (Longer first -> processed earlier -> overwritten by shorter)
    final sorted = inputs.toList()
      ..sort((a, b) {
        final cmp = a.start.compareTo(b.start);
        if (cmp != 0) return cmp;
        return b.duration.compareTo(a.duration); // Descending duration
      });

    final result = <DraftLog>[];

    for (final candidate in sorted) {
      final newResult = <DraftLog>[];

      for (final existing in result) {
        final parts = _subtractDraft(existing, candidate);
        newResult.addAll(parts);
      }

      newResult.add(candidate);
      result.clear();
      result.addAll(newResult);
    }

    result.sort((a, b) => a.start.compareTo(b.start));
    return result;
  }

  List<DraftLog> _subtractDraft(DraftLog source, DraftLog hole) {
    final overlapStart = source.start.isAfter(hole.start) ? source.start : hole.start;
    final overlapEnd = source.end.isBefore(hole.end) ? source.end : hole.end;

    if (overlapEnd.isAfter(overlapStart)) {
      final parts = <DraftLog>[];
      if (source.start.isBefore(overlapStart)) {
        parts.add(source.copy()..end = overlapStart);
      }
      if (source.end.isAfter(overlapEnd)) {
        parts.add(source.copy()..start = overlapEnd);
      }
      return parts;
    }
    return [source];
  }
}
