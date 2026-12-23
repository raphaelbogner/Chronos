// lib/logic/ticket_parser.dart

final _ticket = RegExp(r'(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]+)-\d+');

/// Das Jira-Ticket einer Commit-Nachricht: das erste in der ersten Zeile.
///
/// Mit [projectKeys] zählen nur Tickets existierender Jira-Projekte. Sonst
/// würden auch Begriffe wie `UTF-8` oder `SHA-256` als Ticket gelten.
String? ticketFromCommit(String message, {Set<String>? projectKeys}) {
  if (message.toLowerCase().startsWith('merge')) return null;
  for (final m in _ticket.allMatches(message.split('\n').first)) {
    if (_isKnown(m, projectKeys)) return m.group(0)!.toUpperCase();
  }
  return null;
}

/// Das Ticket am Anfang eines Meeting-Titels, z.B. `[ABC-12] Review`.
String? ticketFromMeetingTitle(String title, {Set<String>? projectKeys}) {
  final trimmed = title.trim();
  final m = _ticket.matchAsPrefix(trimmed, trimmed.startsWith('[') ? 1 : 0);
  return m != null && _isKnown(m, projectKeys) ? m.group(0)!.toUpperCase() : null;
}

bool _isKnown(Match m, Set<String>? projectKeys) =>
    projectKeys == null || projectKeys.isEmpty || projectKeys.contains(m.group(1)!.toUpperCase());
