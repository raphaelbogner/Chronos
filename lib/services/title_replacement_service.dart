// lib/services/title_replacement_service.dart

import '../models/models.dart';

/// Vorschläge für aussagekräftigere Meeting-Titel (für Förderung).
///
/// Es wird nie automatisch ersetzt, die Auswahl trifft immer der Benutzer.
class TitleReplacementService {
  /// Alle Titel, die sich aus den [rules] für [title] ergeben.
  static List<String> suggestionsFor(String title, List<TitleReplacementRule> rules) {
    final lowerTitle = title.toLowerCase();
    final suggestions = <String>{};

    for (final rule in rules) {
      final trigger = rule.triggerWord.trim();
      if (trigger.isEmpty || !lowerTitle.contains(trigger.toLowerCase())) continue;

      for (final replacement in rule.replacements) {
        // „Technische Abstimmung" nicht zu „Technische Technische Abstimmung" machen
        if (replacement.trim().isEmpty || lowerTitle.contains(replacement.trim().toLowerCase())) continue;
        suggestions.add(title.replaceAllMapped(
          RegExp(RegExp.escape(trigger), caseSensitive: false),
          (_) => replacement.trim(),
        ));
      }
    }
    return suggestions.toList();
  }

  /// Typische Trigger-Wörter die oft ersetzt werden (als Vorschläge)
  static const List<String> suggestedTriggerWords = [
    'Abstimmung',
    'Meeting',
    'Besprechung',
    'Jour Fixe',
    'Call',
    'Sync',
  ];

  /// Typische Ersetzungs-Beispiele für häufige Trigger-Wörter
  static const Map<String, List<String>> suggestedReplacements = {
    'Abstimmung': [
      'Technische Abstimmung',
      'Technische Analyse',
      'Fachliche Abstimmung',
      'Konzeptabstimmung',
    ],
    'Meeting': [
      'Technisches Meeting',
      'Projektmeeting',
      'Arbeitsmeeting',
    ],
    'Besprechung': [
      'Technische Besprechung',
      'Projektbesprechung',
      'Fachliche Besprechung',
    ],
  };
}
