import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../logic/date_utils.dart';
import '../state/app_state.dart';

/// Auswahl im Kalender: [range] im Zeitraum-Modus, sonst einzelne [days].
typedef DaySelection = ({DateTimeRange? range, Set<DateTime> days});

/// Lässt einen Zeitraum oder einzelne Tage auswählen. `null` = abgebrochen.
Future<DaySelection?> showDayPicker(BuildContext ctx, DateTime minDate, DateTime maxDate) async {
  final state = ctx.read<AppState>();
  
  // Mutable mode variable (can be toggled in dialog)
  var isRangeMode = state.dateSelectionRangeMode;
  
  // For range mode: track start and end
  DateTime? rangeStart = state.range?.start;
  DateTime? rangeEnd = state.range?.end;
  
  // For individual mode: copy current selection
  final tempSelection = Set<DateTime>.from(state.selectedDates);
  
  // Available dates from CSV/ICS
  final availableDates = {
    ...state.timetac.map((e) => DateTime(e.date.year, e.date.month, e.date.day)),
    ...state.icsEvents.map((e) => DateTime(e.start.year, e.start.month, e.start.day)),
  };
  
  final confirmed = await showDialog<bool>(
    context: ctx,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (context, setDialogState) {
        // Helper to get selected dates for display
        Set<DateTime> getDisplayDates() {
          if (isRangeMode) {
            if (rangeStart != null && rangeEnd != null) {
              return calendarDaysInRange(rangeStart!, rangeEnd!);
            } else if (rangeStart != null) {
              return {rangeStart!}; // Only start selected so far
            }
            return {}; // Range mode but nothing selected yet
          }
          return tempSelection; // Individual mode
        }
        
        final displayDates = getDisplayDates();
        final statusText = isRangeMode
            ? (rangeStart == null
                ? 'Start wählen...'
                : rangeEnd == null
                    ? '${DateFormat('dd.MM').format(rangeStart!)} → Ende wählen...'
                    : '${DateFormat('dd.MM').format(rangeStart!)} – ${DateFormat('dd.MM').format(rangeEnd!)}')
            : '${displayDates.length} ausgewählt';
        
        return AlertDialog(
          title: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Datum auswählen'),
              Text(
                statusText,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 500,
            height: 450,
            child: Column(
              children: [
                // Mode toggle inside dialog
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('Zeitraum'), icon: Icon(Icons.date_range, size: 16)),
                    ButtonSegment(value: false, label: Text('Einzeltage'), icon: Icon(Icons.touch_app, size: 16)),
                  ],
                  selected: {isRangeMode},
                  onSelectionChanged: (selected) {
                    setDialogState(() {
                      isRangeMode = selected.first;
                    });
                  },
                  style: ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    textStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(height: 12),
                // Scrollable calendar
                Expanded(
                  child: _buildScrollableMonthCalendar(
                    minDate: minDate,
                    maxDate: maxDate,
                    availableDates: availableDates,
                    selectedDates: displayDates,
              onDateTap: (date) {
                setDialogState(() {
                  if (isRangeMode) {
                    // Range mode: first click = start, second click = end
                    if (rangeStart == null || rangeEnd != null) {
                      // Starting fresh or resetting
                      rangeStart = date;
                      rangeEnd = null;
                    } else {
                      // Setting end
                      if (date.isBefore(rangeStart!)) {
                        // Clicked before start, swap
                        rangeEnd = rangeStart;
                        rangeStart = date;
                      } else {
                        rangeEnd = date;
                      }
                    }
                  } else {
                    // Individual mode: toggle
                    if (tempSelection.contains(date)) {
                      tempSelection.remove(date);
                    } else {
                      tempSelection.add(date);
                    }
                  }
                });
              },
            ),
          ),
        ],
      ),
    ),
          actions: [
            if (!isRangeMode) ...[
              TextButton(
                onPressed: () {
                  setDialogState(() => tempSelection.clear());
                },
                child: const Text('Alle abwählen'),
              ),
              TextButton(
                onPressed: () {
                  setDialogState(() {
                    tempSelection.addAll(availableDates);
                  });
                },
                child: const Text('Alle auswählen'),
              ),
            ] else ...[
              TextButton(
                onPressed: () {
                  setDialogState(() {
                    rangeStart = null;
                    rangeEnd = null;
                  });
                },
                child: const Text('Zurücksetzen'),
              ),
              // Placeholder for consistent button layout
              const SizedBox(width: 90),
            ],
            const SizedBox(width: 16),
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('Abbrechen'),
            ),
            FilledButton(
              onPressed: (isRangeMode && (rangeStart == null || rangeEnd == null)) ||
                         (!isRangeMode && tempSelection.isEmpty)
                  ? null
                  : () => Navigator.pop(dialogCtx, true),
              child: const Text('Übernehmen'),
            ),
          ],
        );
      },
    ),
  );
  
  if (confirmed != true) return null;
  return isRangeMode
      ? (range: DateTimeRange(start: rangeStart!, end: rangeEnd!), days: <DateTime>{})
      : (range: null, days: tempSelection);
}

/// Builds a scrollable calendar showing multiple months
Widget _buildScrollableMonthCalendar({
  required DateTime minDate,
  required DateTime maxDate,
  required Set<DateTime> availableDates,
  required Set<DateTime> selectedDates,
  required void Function(DateTime) onDateTap,
}) {
  // Generate list of months to display
  final months = <DateTime>[];
  var current = DateTime(minDate.year, minDate.month, 1);
  final lastMonth = DateTime(maxDate.year, maxDate.month, 1);
  while (!current.isAfter(lastMonth)) {
    months.add(current);
    current = DateTime(current.year, current.month + 1, 1);
  }
  
  return ListView.builder(
    itemCount: months.length,
    itemBuilder: (context, index) {
      final month = months[index];
      return _buildMonthGrid(
        context,
        month: month,
        availableDates: availableDates,
        selectedDates: selectedDates,
        onDateTap: onDateTap,
      );
    },
  );
}

/// Builds a single month grid
Widget _buildMonthGrid(
  BuildContext context, {
  required DateTime month,
  required Set<DateTime> availableDates,
  required Set<DateTime> selectedDates,
  required void Function(DateTime) onDateTap,
}) {
  final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  final firstWeekday = DateTime(month.year, month.month, 1).weekday; // 1=Mon, 7=Sun
  
  return Column(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Text(
          DateFormat('MMMM yyyy', 'de_DE').format(month),
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
      ),
      // Weekday header - use same cell width as day cells
      SizedBox(
        width: 308, // 7 days × (40px + 4px margin) = 308px
        child: Wrap(
          children: ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So']
              .map((d) => Container(
                    width: 40,
                    height: 24,
                    margin: const EdgeInsets.all(2),
                    child: Center(
                      child: Text(d, style: TextStyle(fontSize: 11, color: Colors.grey[600])),
                    ),
                  ))
              .toList(),
        ),
      ),
      const SizedBox(height: 4),
      // Days grid
      SizedBox(
        width: 308, // 7 days × (40px + 4px margin) = 308px
        child: Wrap(
          children: [
            // Empty cells for days before first of month
            for (var i = 1; i < firstWeekday; i++)
              Container(width: 40, height: 36, margin: const EdgeInsets.all(2)),
            // Actual days
            for (var day = 1; day <= daysInMonth; day++)
              _buildDayCell(
                context,
                date: DateTime(month.year, month.month, day),
                availableDates: availableDates,
                selectedDates: selectedDates,
                onDateTap: onDateTap,
              ),
          ],
        ),
      ),
      const Divider(),
    ],
  );
}

/// Builds a single day cell
Widget _buildDayCell(
  BuildContext context, {
  required DateTime date,
  required Set<DateTime> availableDates,
  required Set<DateTime> selectedDates,
  required void Function(DateTime) onDateTap,
}) {
  final normalizedDate = DateTime(date.year, date.month, date.day);
  final isAvailable = availableDates.contains(normalizedDate);
  final isSelected = selectedDates.contains(normalizedDate);
  final isWeekend = date.weekday == 6 || date.weekday == 7;
  
  return GestureDetector(
    onTap: isAvailable ? () => onDateTap(normalizedDate) : null,
    child: Container(
      width: 40,
      height: 36,
      margin: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: isSelected
            ? Theme.of(context).colorScheme.primary
            : isAvailable
                ? Theme.of(context).colorScheme.surfaceContainerHighest
                : null,
        borderRadius: BorderRadius.circular(6),
        border: isAvailable && !isSelected
            ? Border.all(color: Theme.of(context).colorScheme.outline.withOpacity(0.3))
            : null,
      ),
      child: Center(
        child: Text(
          '${date.day}',
          style: TextStyle(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected
                ? Theme.of(context).colorScheme.onPrimary
                : isAvailable
                    ? (isWeekend ? Colors.red[400] : null)
                    : Colors.grey[400],
          ),
        ),
      ),
    ),
  );
}
