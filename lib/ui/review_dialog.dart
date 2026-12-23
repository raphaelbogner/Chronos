import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../logic/period_filter.dart';
import '../logic/review_groups.dart';
import '../logic/worklog_builder.dart';
import '../logic/worklog_plan.dart';
import '../state/app_state.dart';
import 'issue_picker_dialog.dart';
import 'preview_utils.dart';

enum ReviewKind { meetings, work, skipped }

/// Fenster zum schnellen Durcharbeiten: gleichartige Einträge stehen zusammen
/// und lassen sich auf einmal ändern.
///
/// [period] ist der im Hauptfenster gewählte Ausschnitt. [onTicketUsed] lädt den
/// Titel eines neu gewählten Tickets.
Future<void> showReviewDialog(
  BuildContext context, {
  required WorklogPlan plan,
  required PeriodFilter period,
  required void Function(String ticket) onTicketUsed,
  ReviewKind start = ReviewKind.meetings,
}) =>
    showDialog<void>(
      context: context,
      builder: (_) => Dialog.fullscreen(
        child: _ReviewView(plan: plan, period: period, onTicketUsed: onTicketUsed, start: start),
      ),
    );

class _ReviewView extends StatefulWidget {
  const _ReviewView({required this.plan, required this.period, required this.onTicketUsed, required this.start});

  final WorklogPlan plan;
  final PeriodFilter period;
  final void Function(String ticket) onTicketUsed;
  final ReviewKind start;

  @override
  State<_ReviewView> createState() => _ReviewViewState();
}

class _ReviewViewState extends State<_ReviewView> {
  late ReviewKind _kind = widget.start;
  bool _onlyPeriod = false;
  bool _onlyToCheck = false;
  bool _remember = true;
  String _search = '';
  final _selected = <DraftLog>{};
  final _toggled = <String>{}; // auf- oder zugeklappt, abweichend vom Standard

  WorklogPlan get _plan => widget.plan;

  bool _needsCheck(DraftLog d) => d.question != null || d.hasOpenTitleSuggestion;

  List<ReviewGroup> _groupsOf(ReviewKind kind) {
    bool shown(DraftLog d) => !_onlyPeriod || widget.period.contains(d.start);
    return switch (kind) {
      ReviewKind.meetings => groupMeetings(_plan.drafts.where(shown)),
      ReviewKind.work => groupWork(_plan.drafts.where(shown)),
      ReviewKind.skipped => groupMeetings(_plan.openSkipped.where(shown)),
    };
  }

  /// Die Gruppen nach Suche und Filter. Geprüft wird je Eintrag, eine Gruppe
  /// kann dadurch kleiner werden.
  List<ReviewGroup> _visible(List<ReviewGroup> groups) {
    final search = _search.trim().toLowerCase();
    bool matches(ReviewGroup g) =>
        search.isEmpty ||
        g.key.toLowerCase().contains(search) ||
        g.tickets.any((t) => '$t ${_plan.summaries[t] ?? ''}'.toLowerCase().contains(search));
    return [
      for (final g in groups.where(matches))
        if (!_onlyToCheck || _kind == ReviewKind.skipped)
          g
        else if (g.entries.any(_needsCheck))
          ReviewGroup(g.key, g.entries.where(_needsCheck).toList()),
    ];
  }

  void _show(ReviewKind kind) => setState(() {
        _kind = kind;
        _selected.clear();
        _toggled.clear();
      });

  void _select(Iterable<DraftLog> entries, bool on) =>
      setState(() => on ? _selected.addAll(entries) : _selected.removeAll(entries));

  Future<void> _changeTicket(List<DraftLog> entries) async {
    final current = {for (final d in entries) d.issueKey};
    final suggestions = {for (final d in entries) ...d.ticketSuggestions};
    final ticket = await showIssuePicker(
      context,
      originalKey: current.length == 1 ? current.first : '',
      title: entries.length == 1 ? 'Ticket ändern' : 'Ticket für ${entries.length} Einträge ändern',
      showOriginalHint: false,
      suggestions: {for (final s in suggestions) s: _plan.summaries[s] ?? ''},
    );
    if (ticket != null && mounted) _setTicket(entries, ticket);
  }

  void _setTicket(List<DraftLog> entries, String ticket) {
    // Eine Regel nur, wenn alle offenen Termine mit diesem Titel gemeint sind
    final titles = _kind != ReviewKind.meetings || !_remember
        ? const <String>[]
        : [
            for (final g in groupMeetings(_plan.drafts))
              if (g.entries.every(entries.contains)) g.key,
          ];
    _plan.setTicket(entries, ticket);
    widget.onTicketUsed(ticket);
    if (titles.isNotEmpty) context.read<AppState>().rememberMeetingTickets({for (final t in titles) t: ticket});
    setState(_selected.clear);
  }

  void _confirm(List<DraftLog> entries) {
    _plan.confirm(entries);
    setState(_selected.clear);
  }

  void _countAsMeeting(List<DraftLog> entries) {
    final titles = {for (final d in entries) d.meetingTitle!};
    _plan.countAsMeeting(titles);
    context.read<AppState>().alwaysCountAsMeeting(titles);
    setState(_selected.clear);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _plan,
        builder: (context, _) {
          final all = {for (final kind in ReviewKind.values) kind: _groupsOf(kind)};
          final groups = _visible(all[_kind]!);
          final shown = {for (final g in groups) ...g.entries};
          _selected.retainAll(shown); // nur Sichtbares ändern
          final toCheck = _kind == ReviewKind.skipped
              ? 0
              : all[_kind]!.expand((g) => g.entries).where(_needsCheck).length;

          return Scaffold(
            appBar: AppBar(
              automaticallyImplyLeading: false,
              title: const Text('Durcharbeiten'),
              actions: [
                FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Fertig')),
                const SizedBox(width: 16),
              ],
            ),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 12,
                    children: [
                      _tabs(all),
                      Text(switch (_kind) {
                        ReviewKind.meetings =>
                          'Alle offenen Meetings nach Titel. Ein neues Ticket gilt für alle Termine der Gruppe.',
                        ReviewKind.work => 'Offene Arbeitszeit ohne Meetings, nach Ticket zusammengefasst.',
                        ReviewKind.skipped =>
                          'Diese Termine zählen wegen eines Keywords nicht als Meeting, ihre Zeit wird als Arbeit '
                              'gebucht. „Doch ein Meeting" gilt auch künftig für Termine mit genau diesem Titel.',
                      }),
                      _filters(shown, toCheck),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                const Divider(height: 1),
                Expanded(child: _list(groups)),
                if (_selected.isNotEmpty) _selectionBar(),
              ],
            ),
          );
        },
      );

  Widget _tabs(Map<ReviewKind, List<ReviewGroup>> all) => SegmentedButton<ReviewKind>(
        showSelectedIcon: false,
        segments: [
          for (final (kind, label, icon) in const [
            (ReviewKind.meetings, 'Meetings', Icons.groups),
            (ReviewKind.work, 'Arbeit', Icons.code),
            (ReviewKind.skipped, 'Kein Meeting?', Icons.event_busy),
          ])
            ButtonSegment(value: kind, label: Text('$label (${all[kind]!.length})'), icon: Icon(icon)),
        ],
        selected: {_kind},
        onSelectionChanged: (kinds) => _show(kinds.first),
      );

  Widget _filters(Set<DraftLog> shown, int toCheck) => Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 280,
            child: TextField(
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search),
                hintText: 'Titel oder Ticket',
                border: OutlineInputBorder(),
              ),
              onChanged: (text) => setState(() => _search = text),
            ),
          ),
          if (!widget.period.isEverything)
            FilterChip(
              label: Text('Nur ${widget.period.label}'),
              selected: _onlyPeriod,
              onSelected: (on) => setState(() => _onlyPeriod = on),
            ),
          if (_kind != ReviewKind.skipped)
            FilterChip(
              label: Text('Nur zu prüfende ($toCheck)'),
              selected: _onlyToCheck,
              onSelected: toCheck == 0 && !_onlyToCheck ? null : (on) => setState(() => _onlyToCheck = on),
            ),
          if (shown.isNotEmpty)
            TextButton(
              onPressed: () => _select(shown, _selected.length < shown.length),
              child: Text(_selected.length < shown.length ? 'Alle auswählen' : 'Auswahl aufheben'),
            ),
          if (_kind == ReviewKind.meetings)
            Tooltip(
              message: 'Speichert eine Meeting-Regel für genau diesen Titel (Einstellungen → Meeting-Regeln)',
              child: FilterChip(
                label: const Text('Neues Ticket als Regel merken'),
                selected: _remember,
                onSelected: (on) => setState(() => _remember = on),
              ),
            ),
        ],
      );

  Widget _list(List<ReviewGroup> groups) {
    if (groups.isEmpty) {
      return Center(
        child: Text(_search.isNotEmpty || _onlyToCheck ? 'Nichts gefunden.' : 'Hier gibt es nichts mehr zu tun.'),
      );
    }
    // Flache Liste, damit auch bei hunderten Terminen nur Sichtbares gezeichnet wird
    final rows = <(ReviewGroup, DraftLog?)>[
      for (final g in groups) ...[
        (g, null),
        if (_isOpen(g))
          for (final d in g.entries) (g, d),
      ],
    ];
    return ListView.builder(
      itemCount: rows.length,
      itemBuilder: (_, i) {
        final (group, entry) = rows[i];
        return entry == null ? _groupRow(group) : _entryRow(entry);
      },
    );
  }

  /// Offen sind zuerst nur Gruppen, in denen es je Tag eigene Vorschläge gibt.
  bool _isOpen(ReviewGroup g) =>
      g.entries.any((d) => d.question != null && d.ticketSuggestions.isNotEmpty) != _toggled.contains(g.key);

  Widget _groupRow(ReviewGroup g) {
    final selected = g.entries.where(_selected.contains).length;
    final first = g.entries.first;
    final fmt = DateFormat('dd.MM.');
    final from = fmt.format(first.start);
    final to = fmt.format(g.entries.last.start);
    final summary = g.tickets.length == 1 ? _plan.summaries[g.tickets.first] : null;
    final question = g.entries.map((d) => d.question).nonNulls.firstOrNull;
    final openTitle = g.entries.where((d) => d.titleSuggestions.isNotEmpty).firstOrNull;

    return InkWell(
      onTap: () => setState(() => _toggled.contains(g.key) ? _toggled.remove(g.key) : _toggled.add(g.key)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          spacing: 8,
          children: [
            Checkbox(
              tristate: true,
              value: selected == 0 ? false : (selected == g.entries.length ? true : null),
              onChanged: (_) => _select(g.entries, selected < g.entries.length),
            ),
            Icon(_isOpen(g) ? Icons.expand_less : Icons.expand_more),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _kind == ReviewKind.work && summary != null ? '${g.key} – $summary' : g.key,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    [
                      '${g.entries.length} ×',
                      formatDuration(g.duration),
                      from == to ? from : '$from – $to',
                      if (openTitle != null && openTitle.titleDecided) 'Titel: ${openTitle.note}',
                      if (_kind == ReviewKind.skipped) ?question,
                    ].join('  ·  '),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            if (_kind == ReviewKind.skipped)
              OutlinedButton(onPressed: () => _countAsMeeting(g.entries), child: const Text('Doch ein Meeting'))
            else ...[
              if (openTitle != null)
                PopupMenuButton<String>(
                  tooltip: openTitle.titleDecided ? 'Titel ändern' : 'Titelvorschlag auswählen',
                  icon: Icon(
                    Icons.auto_awesome,
                    size: 20,
                    color: openTitle.hasOpenTitleSuggestion ? Theme.of(context).colorScheme.primary : Colors.grey,
                  ),
                  onSelected: (title) => _plan.chooseTitle(openTitle, title),
                  itemBuilder: (_) => [
                    for (final title in openTitle.titleSuggestions) PopupMenuItem(value: title, child: Text(title)),
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      value: openTitle.originalNote!,
                      child: Text('Original behalten: ${openTitle.originalNote}'),
                    ),
                  ],
                ),
              if (question != null)
                TextButton.icon(
                  onPressed: () => _confirm(g.entries),
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('Ticket stimmt'),
                ),
              if (_kind == ReviewKind.meetings)
                Tooltip(
                  message: g.tickets.map((t) => '$t ${_plan.summaries[t] ?? ''}'.trim()).join('\n'),
                  child: Text(
                    g.tickets.length == 1 ? g.tickets.first : '${g.tickets.length} Tickets',
                    style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.bold),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: () => _changeTicket(g.entries),
                icon: const Icon(Icons.swap_horiz, size: 18),
                label: const Text('Ticket ändern'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _entryRow(DraftLog d) {
    final hhmm = DateFormat('HH:mm');
    return Padding(
      padding: const EdgeInsets.fromLTRB(56, 0, 8, 4),
      child: Row(
        spacing: 8,
        children: [
          if (_kind != ReviewKind.skipped)
            Checkbox(value: _selected.contains(d), onChanged: (on) => _select([d], on!))
          else
            const SizedBox(width: 40),
          SizedBox(
            width: 220,
            child: Text(
              '${DateFormat('E, dd.MM.', 'de_DE').format(d.start)}  ${hhmm.format(d.start)}–${hhmm.format(d.end)}',
              style: const TextStyle(fontFamily: 'monospace'),
            ),
          ),
          if (_kind != ReviewKind.skipped) ...[
            if (_kind == ReviewKind.meetings) Text(d.issueKey, style: const TextStyle(fontFamily: 'monospace')),
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (d.question != null && d.ticketSuggestions.isEmpty)
                    Text(d.question!, style: Theme.of(context).textTheme.bodySmall),
                  if (d.ticketSuggestions.isNotEmpty)
                    Text('Um diesen Tag in Jira bearbeitet:', style: Theme.of(context).textTheme.bodySmall),
                  for (final ticket in d.ticketSuggestions)
                    Tooltip(
                      message: _plan.summaries[ticket] ?? ticket,
                      child: ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 260),
                          child: Text(
                            '$ticket ${_plan.summaries[ticket] ?? ''}'.trim(),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        onPressed: ticket == d.issueKey ? () => _confirm([d]) : () => _setTicket([d], ticket),
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Nur diesen Eintrag ändern',
              onPressed: () => _changeTicket([d]),
              icon: const Icon(Icons.swap_horiz, size: 18),
            ),
          ],
        ],
      ),
    );
  }

  Widget _selectionBar() {
    final entries = _selected.toList();
    final duration = entries.fold(Duration.zero, (sum, d) => sum + d.duration);
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          spacing: 12,
          children: [
            Expanded(child: Text('${entries.length} ausgewählt (${formatDuration(duration)})')),
            if (_kind == ReviewKind.skipped)
              FilledButton(onPressed: () => _countAsMeeting(entries), child: const Text('Alle doch Meetings'))
            else ...[
              if (entries.any((d) => d.question != null))
                FilledButton.tonal(onPressed: () => _confirm(entries), child: const Text('Tickets stimmen')),
              FilledButton(
                onPressed: () => _changeTicket(entries),
                child: const Text('Ticket für Auswahl ändern'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
