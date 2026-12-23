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
  /// Titel des Kalendertermins, null = kein Meeting
  final String? meetingTitle;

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

  /// Tickets, die um diesen Tag in Jira bearbeitet wurden
  List<String> ticketSuggestions;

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

  bool get isMeeting => meetingTitle != null;
  bool get isWork => !isMeeting && !shouldSkipBooking;

  /// Kommentar für Jira. Der automatische Text „Arbeit – Tickettitel" steht
  /// dort schon am Ticket und wird weggelassen.
  String get jiraComment {
    bool isAutomatic(String text) => text == 'Arbeit' || text.startsWith('Arbeit – ');
    if (!titleDecided && isAutomatic(note)) return '';
    return note.split(' | ').map((part) => part.trim()).where((part) => !isAutomatic(part)).join(' | ');
  }

  DraftLog({
    required this.start,
    required this.end,
    required this.issueKey,
    required this.note,
    this.meetingTitle,
    this.originalNote,
    this.titleSuggestions = const [],
    this.titleDecided = false,
    this.question,
    this.ticketSuggestions = const [],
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
        meetingTitle: meetingTitle,
        originalNote: originalNote,
        titleSuggestions: titleSuggestions,
        titleDecided: titleDecided,
        question: question,
        ticketSuggestions: ticketSuggestions,
        deltaState: deltaState,
        isManuallyModified: isManuallyModified,
        isPause: isPause,
        isDoctorAppointment: isDoctorAppointment,
      );

  Map<String, dynamic> toJson() => {
        'start': start.toIso8601String(),
        'end': end.toIso8601String(),
        'issueKey': issueKey,
        'note': note,
        if (meetingTitle != null) 'meetingTitle': meetingTitle,
        if (originalNote != null) 'originalNote': originalNote,
        if (titleSuggestions.isNotEmpty) 'titleSuggestions': titleSuggestions,
        if (titleDecided) 'titleDecided': true,
        if (question != null) 'question': question,
        if (ticketSuggestions.isNotEmpty) 'ticketSuggestions': ticketSuggestions,
        if (isManuallyModified) 'isManuallyModified': true,
        if (isPause) 'isPause': true,
        if (isDoctorAppointment) 'isDoctorAppointment': true,
      };

  factory DraftLog.fromJson(Map<String, dynamic> m) => DraftLog(
        start: DateTime.parse(m['start'] as String),
        end: DateTime.parse(m['end'] as String),
        issueKey: m['issueKey'] as String,
        note: m['note'] as String,
        meetingTitle: m['meetingTitle'] as String?,
        originalNote: m['originalNote'] as String?,
        titleSuggestions: [...?(m['titleSuggestions'] as List?)?.cast<String>()],
        titleDecided: m['titleDecided'] == true,
        question: m['question'] as String?,
        ticketSuggestions: [...?(m['ticketSuggestions'] as List?)?.cast<String>()],
        isManuallyModified: m['isManuallyModified'] == true,
        isPause: m['isPause'] == true,
        isDoctorAppointment: m['isDoctorAppointment'] == true,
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
