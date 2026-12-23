import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../logic/draft_editing.dart';
import '../logic/worklog_builder.dart';
import '../ui/preview_utils.dart';

/// Eine Karte je Tag: was ist gebucht, was ist offen, was muss geprüft werden.
class WeekOverview extends StatelessWidget {
  const WeekOverview({super.key, required this.drafts, required this.selectedDay, required this.onDaySelected});

  final List<DraftLog> drafts;

  /// Nur dieser Tag wird in der Liste gezeigt, null = alle
  final DateTime? selectedDay;
  final ValueChanged<DateTime?> onDaySelected;

  @override
  Widget build(BuildContext context) {
    final days = {for (final d in drafts) DateTime(d.start.year, d.start.month, d.start.day)}.toList()..sort();
    return Wrap(spacing: 8, runSpacing: 8, children: [for (final day in days) _dayCard(context, day)]);
  }

  Widget _dayCard(BuildContext context, DateTime day) {
    final colors = Theme.of(context).colorScheme;
    final selected = day == selectedDay;
    final logs = drafts.where((d) => isSameDay(d.start, day) && !d.shouldSkipBooking);
    Duration sum(Iterable<DraftLog> logs) => logs.fold(Duration.zero, (total, d) => total + d.duration);
    final open = sum(logs.where((d) => d.isNew));
    final toCheck = logs.where((d) => d.needsCheck).length;

    final (icon, color, status) = switch ((logs.isEmpty, toCheck, open)) {
      (true, _, _) => (Icons.remove, Colors.grey, 'nichts zu buchen'),
      (_, > 0, _) => (Icons.help_outline, Colors.orange, '$toCheck prüfen'),
      (_, _, Duration.zero) => (Icons.check_circle, Colors.grey, 'gebucht'),
      _ => (Icons.fiber_new, Colors.green, 'bereit'),
    };

    return SizedBox(
      width: 140,
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        color: selected ? colors.primaryContainer : null,
        child: InkWell(
          onTap: () => onDaySelected(selected ? null : day),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(DateFormat('E, dd.MM.', 'de_DE').format(day), style: Theme.of(context).textTheme.titleSmall),
                Text('${formatDuration(open)} offen', style: const TextStyle(fontSize: 12)),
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
