import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/jira_adjustment_service.dart';
import '../services/time_comparison_service.dart';

/// Zeigt die Unterschiede. `true` = der Benutzer möchte Jira anpassen.
Future<bool> showComparisonDialog(BuildContext context, List<DayComparisonResult> results) async {
  final hasIssues = results.any((r) => r.hasIssues);
  final jiraOnlyDays = results.where((r) => r.jiraOnlyDay).toList();
  final timetacOnlyDays = results.where((r) => r.timetacOnlyDay).toList();
  final withDifferences = results.where((r) => r.differences.isNotEmpty).toList();

  final adjust = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          Icon(
            hasIssues
                ? Icons.warning_amber_rounded
                : Icons.check_circle_outline,
            color: hasIssues ? Colors.orange : Colors.green,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              hasIssues ? 'Unstimmigkeiten gefunden' : 'Alle Zeiten stimmen überein',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!hasIssues && results.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16.0),
                  child: Text('✓ Alle verglichenen Tage stimmen zwischen Timetac und Jira überein.'),
                ),
              
              if (results.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16.0),
                  child: Text('Keine Tage mit Buchungen im gewählten Zeitraum gefunden.'),
                ),
              
              // Warnung: Jira hat Buchungen aber Timetac nicht
              if (jiraOnlyDays.isNotEmpty) ...[
                const Text('⚠ Jira-Buchungen ohne Timetac-Eintrag:', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: jiraOnlyDays.map((r) => Chip(
                    label: Text(DateFormat('dd.MM.').format(r.date)),
                    backgroundColor: Colors.red.shade100,
                  )).toList(),
                ),
                const SizedBox(height: 12),
              ],
              
              // Info: Timetac hat Daten, Jira nicht (noch nicht gebucht)
              if (timetacOnlyDays.isNotEmpty) ...[
                const Text('ℹ Noch keine Jira-Buchungen:', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.blue)),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: timetacOnlyDays.map((r) => Chip(
                    label: Text(DateFormat('dd.MM.').format(r.date)),
                    backgroundColor: Colors.blue.shade50,
                  )).toList(),
                ),
                const SizedBox(height: 12),
              ],

              // Zeitunterschiede anzeigen
              if (withDifferences.isNotEmpty) ...[
                const Text('Zeitunterschiede:', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                ...withDifferences.map((dayResult) => _buildDayDifferenceCard(dayResult)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (withDifferences.isNotEmpty)
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx, true);
            },
            icon: const Icon(Icons.auto_fix_high),
            label: const Text('Anpassen (Vorschau)'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Schließen'),
        ),
      ],
    ),
  );
  return adjust ?? false;
}

/// Zeigt die geplanten Änderungen. `true` = anwenden.
Future<bool> showAdjustmentPreview(BuildContext context, List<DayAdjustmentPlan> allPlans) async {
    final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.preview, color: Colors.blue),
          SizedBox(width: 8),
          Text('Anpassungs-Vorschau'),
        ],
      ),
      content: SizedBox(
        width: 600,
        height: 400,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${allPlans.fold<int>(0, (sum, p) => sum + p.adjustments.length)} Änderungen an ${allPlans.length} Tagen:',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              ...allPlans.map((plan) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        DateFormat('EEEE, dd.MM.yyyy', 'de_DE').format(plan.date),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const Divider(),
                      ...plan.groupedAdjustments.entries.map((group) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(group.key, style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
                            ...group.value.map((adj) => Padding(
                              padding: const EdgeInsets.only(left: 8, top: 2),
                              child: Text(adj.description, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                            )),
                          ],
                        ),
                      )),
                    ],
                  ),
                ),
              )),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Abbrechen'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(ctx, true),
          icon: const Icon(Icons.check),
          label: const Text('Anwenden'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

Widget _buildDayDifferenceCard(DayComparisonResult dayResult) {
  // Helper für Dauer-Formatierung
  String fmtDur(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    if (h > 0) return '${h}h ${m}m';
    return '${m}m';
  }
  
  // Prüfe ob es Pausen- oder Dauerunterschiede gibt (um Details anzuzeigen)
  final hasPauseDiff = dayResult.differences.any((d) => 
    d.type == TimeDifferenceType.pauseTime || 
    d.type == TimeDifferenceType.duration
  );
  
  return Card(
    margin: const EdgeInsets.only(bottom: 8),
    child: Padding(
      padding: const EdgeInsets.all(12.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            DateFormat('EEEE, dd.MM.yyyy', 'de_DE').format(dayResult.date),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const Divider(),
          ...dayResult.differences.map((diff) {
            // Outlier-Typen anders anzeigen (mit Ticket und Details)
            final isOutlier = diff.type == TimeDifferenceType.jiraBeforeWork ||
                              diff.type == TimeDifferenceType.jiraAfterWork ||
                              diff.type == TimeDifferenceType.jiraDuringBreak;
            
            if (isOutlier) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4.0),
                child: Row(
                  children: [
                    SizedBox(
                      width: 100,
                      child: Text(diff.typeLabel, style: const TextStyle(fontWeight: FontWeight.w500)),
                    ),
                    const SizedBox(width: 8),
                    if (diff.issueKey != null) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.cyan.shade700,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(diff.issueKey!, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white)),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Text(
                      diff.jiraTime != null 
                          ? '${diff.jiraTime!.hour.toString().padLeft(2, '0')}:${diff.jiraTime!.minute.toString().padLeft(2, '0')}'
                          : '',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    if (diff.details != null) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          diff.details!,
                          style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }
            
            // Standard-Anzeige für normale Differenzen
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4.0),
              child: Row(
                children: [
                  SizedBox(
                    width: 100,
                    child: Text(diff.typeLabel, style: const TextStyle(fontWeight: FontWeight.w500)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Row(
                      children: [
                        Text('Timetac: ', style: TextStyle(color: Colors.grey.shade600)),
                        Text(diff.timetacValueString, style: const TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(width: 16),
                        Text('Jira: ', style: TextStyle(color: Colors.grey.shade600)),
                        Text(diff.jiraValueString, style: const TextStyle(fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }),
          
          // Pausen-Aufschlüsselung anzeigen wenn es Pausenunterschiede gibt
          if (hasPauseDiff && (dayResult.timetacPause > Duration.zero || dayResult.timetacPaidNonWork > Duration.zero)) ...[
            const SizedBox(height: 8),
            const Divider(),
            Text('Timetac Pausen-Aufschlüsselung:', style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(Icons.pause_circle_outline, size: 14, color: Colors.grey),
                const SizedBox(width: 4),
                Text('Pause: ${fmtDur(dayResult.timetacPause)}', style: const TextStyle(fontSize: 12)),
                const SizedBox(width: 16),
                const Icon(Icons.schedule, size: 14, color: Colors.amber),
                const SizedBox(width: 4),
                Text('Bez. Nichtarbeitszeit: ${fmtDur(dayResult.timetacPaidNonWork)}', style: const TextStyle(fontSize: 12)),
              ],
            ),
          ],
        ],
      ),
    ),
  );
}
