import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../logic/date_utils.dart';
import '../logic/period_filter.dart';
import '../logic/worklog_builder.dart';
import '../ui/preview_utils.dart';

/// Übersicht vom Jahr bis zum Tag: was ist gebucht, offen oder zu prüfen. Ein
/// Klick wählt den Ausschnitt, der darunter gezeigt und gebucht wird.
class PeriodOverview extends StatelessWidget {
  const PeriodOverview({super.key, required this.drafts, required this.period, required this.onChanged});

  final List<DraftLog> drafts;
  final PeriodFilter period;
  final ValueChanged<PeriodFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    final months = PeriodFilter.monthsOf(drafts);
    final month = period.month;
    final inMonth = drafts.where((d) => PeriodFilter(month: month).contains(d.start)).toList();
    final weeks = {for (final d in inMonth) mondayOf(d.start)}.toList()..sort();
    final inWeek = inMonth.where((d) => PeriodFilter(week: period.week).contains(d.start)).toList();
    final days = {for (final d in inWeek) DateTime(d.start.year, d.start.month, d.start.day)}.toList()..sort();
    final showDetails = months.length == 1 || month != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        if (months.length > 1)
          _cards([
            _SummaryCard(
              title: 'Gesamt',
              drafts: drafts,
              selected: period.isEverything,
              onTap: () => onChanged(const PeriodFilter()),
            ),
            for (final m in months)
              _SummaryCard(
                title: DateFormat('MMMM yyyy', 'de_DE').format(m),
                drafts: drafts.where((d) => PeriodFilter(month: m).contains(d.start)),
                selected: m == month,
                onTap: () => onChanged(PeriodFilter(month: m)),
              ),
          ]),
        if (showDetails && weeks.length > 1)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Alle Wochen'),
                selected: period.week == null,
                onSelected: (_) => onChanged(PeriodFilter(month: month)),
              ),
              for (final w in weeks)
                ChoiceChip(
                  label: Text('KW ${isoWeekNumber(w)}'),
                  selected: w == period.week,
                  onSelected: (_) => onChanged(PeriodFilter(month: month, week: w)),
                ),
            ],
          ),
        if (showDetails)
          _cards([
            for (final day in days)
              _SummaryCard(
                title: DateFormat('E, dd.MM.', 'de_DE').format(day),
                drafts: inWeek.where((d) => PeriodFilter(day: day).contains(d.start)),
                selected: day == period.day,
                onTap: () => onChanged(
                  PeriodFilter(month: month, week: period.week, day: day == period.day ? null : day),
                ),
              ),
          ]),
      ],
    );
  }

  Widget _cards(List<Widget> cards) => Wrap(spacing: 8, runSpacing: 8, children: cards);
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.title, required this.drafts, required this.selected, required this.onTap});

  final String title;
  final Iterable<DraftLog> drafts;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final summary = DraftSummary.of(drafts);
    final (icon, color, status) = switch (summary) {
      DraftSummary(count: 0) => (Icons.remove, Colors.grey, 'nichts zu buchen'),
      DraftSummary(toCheck: > 0) => (Icons.help_outline, Colors.orange, '${summary.toCheck} prüfen'),
      DraftSummary(openCount: 0) => (Icons.check_circle, Colors.grey, 'gebucht'),
      _ => (Icons.fiber_new, Colors.green, 'bereit'),
    };

    return SizedBox(
      width: 140,
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        color: selected ? Theme.of(context).colorScheme.primaryContainer : null,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                Text('${formatDuration(summary.open)} offen', style: const TextStyle(fontSize: 12)),
                Row(
                  spacing: 4,
                  children: [
                    Icon(icon, size: 16, color: color),
                    Expanded(child: Text(status, style: const TextStyle(fontSize: 12))),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
