import 'package:flutter_test/flutter_test.dart';
import 'package:chronos/models/models.dart';
import 'package:chronos/services/title_replacement_service.dart';

void main() {
  group('TitleReplacementService', () {
    List<String> suggest(String title, Map<String, List<String>> rules) => TitleReplacementService.suggestionsFor(
        title, [for (final r in rules.entries) TitleReplacementRule(triggerWord: r.key, replacements: r.value)]);

    test('suggests every replacement, ignoring case', () {
      expect(suggest('Abstimmung Backend', {'ABSTIMMUNG': ['Technische Abstimmung', 'Konzeptabstimmung']}),
          ['Technische Abstimmung Backend', 'Konzeptabstimmung Backend']);
    });

    test('collects suggestions from all matching rules without repeats', () {
      expect(suggest('Weekly Call', {'Call': ['Review'], 'Weekly': ['Team'], 'call': ['Review']}),
          ['Weekly Review', 'Team Call']);
    });

    test('does not suggest what the title already says', () {
      expect(suggest('Technische Abstimmung', {'Abstimmung': ['Technische Abstimmung', 'Analyse']}),
          ['Technische Analyse']);
    });

    test('suggests nothing without a match or with incomplete rules', () {
      expect(suggest('Daily', {'Abstimmung': ['X']}), isEmpty);
      expect(suggest('Test', {'': ['X'], 'Test': []}), isEmpty);
      expect(suggest('Test', {}), isEmpty);
    });
  });

  group('TitleReplacementRule', () {
    test('serializes to JSON correctly', () {
      final rule = TitleReplacementRule(
        triggerWord: 'Test',
        replacements: ['A', 'B', 'C'],
      );
      
      final json = rule.toJson();
      
      expect(json['triggerWord'], 'Test');
      expect(json['replacements'], ['A', 'B', 'C']);
    });

    test('deserializes from JSON correctly', () {
      final json = {
        'triggerWord': 'Meeting',
        'replacements': ['Tech Meeting', 'Project Meeting'],
      };
      
      final rule = TitleReplacementRule.fromJson(json);
      
      expect(rule.triggerWord, 'Meeting');
      expect(rule.replacements, ['Tech Meeting', 'Project Meeting']);
    });

    test('handles missing JSON fields gracefully', () {
      final rule = TitleReplacementRule.fromJson({});
      
      expect(rule.triggerWord, '');
      expect(rule.replacements, isEmpty);
    });
  });
}
