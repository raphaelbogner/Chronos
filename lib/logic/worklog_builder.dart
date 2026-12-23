// lib/logic/worklog_builder.dart

class WorkWindow {
  DateTime start;
  DateTime end;
  Duration get duration => end.difference(start);

  WorkWindow(this.start, this.end);
}

enum DeltaState {
  newEntry,
  duplicate,
  overlap,
}

class DraftLog {
  DateTime start;
  DateTime end;
  String issueKey;
  String note;
  
  /// Titel aus dem Kalender, nur gesetzt wenn es [titleSuggestions] gibt
  String? originalNote;

  /// Alternative Titel zur Auswahl
  List<String> titleSuggestions;

  /// Ob der Titel ausgewählt oder von Hand geändert wurde
  bool titleDecided;

  /// Warum das Ticket geprüft werden sollte, null = eindeutig oder bestätigt
  String? question;

  DeltaState deltaState;

  /// Die ganze Zeit ist in Jira schon gebucht, evtl. auf ein anderes Ticket
  bool fullyBooked = false;

  bool isManuallyModified;
  bool isPause; // Markiert Pausen-Einträge (werden nicht gebucht)
  bool isDoctorAppointment; // Markiert Arzttermine (werden nicht gebucht, zählen als Pause)

  Duration get duration => end.difference(start);
  bool get isDuplicate => deltaState == DeltaState.duplicate;
  bool get isOverlap => deltaState == DeltaState.overlap;
  bool get isNew => deltaState == DeltaState.newEntry;
  bool get needsCheck => !shouldSkipBooking && ((isOverlap && !fullyBooked) || (isNew && (question != null || hasOpenTitleSuggestion)));
  bool get hasOpenTitleSuggestion => titleSuggestions.isNotEmpty && !titleDecided && isNew;
  
  /// Ob dieser Eintrag beim Buchen übersprungen werden soll
  bool get shouldSkipBooking => isPause || isDoctorAppointment;

  DraftLog({
    required this.start,
    required this.end,
    required this.issueKey,
    required this.note,
    this.originalNote,
    this.titleSuggestions = const [],
    this.titleDecided = false,
    this.question,
    this.deltaState = DeltaState.newEntry,
    this.isManuallyModified = false,
    this.isPause = false,
    this.isDoctorAppointment = false,
  });

  DraftLog copy() => DraftLog(
        start: start,
        end: end,
        issueKey: issueKey,
        note: note,
        originalNote: originalNote,
        titleSuggestions: titleSuggestions,
        titleDecided: titleDecided,
        question: question,
        deltaState: deltaState,
        isManuallyModified: isManuallyModified,
        isPause: isPause,
        isDoctorAppointment: isDoctorAppointment,
      );
}

List<WorkWindow> subtractIntervals(WorkWindow base, List<WorkWindow> cutters) {
  var pieces = <WorkWindow>[base];
  for (final c in cutters) {
    final next = <WorkWindow>[];
    for (final p in pieces) {
      final latestStart = p.start.isAfter(c.start) ? p.start : c.start;
      final earliestEnd = p.end.isBefore(c.end) ? p.end : c.end;
      final overlap = earliestEnd.isAfter(latestStart);
      if (!overlap) {
        next.add(p);
      } else {
        if (c.start.isAfter(p.start)) {
          next.add(WorkWindow(p.start, c.start));
        }
        if (c.end.isBefore(p.end)) {
          next.add(WorkWindow(c.end, p.end));
        }
      }
    }
    pieces = next;
  }
  return pieces.where((w) => w.duration.inSeconds >= 60).toList();
}
