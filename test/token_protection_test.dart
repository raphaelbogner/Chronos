import 'dart:convert';
import 'dart:io';

import 'package:chronos/state/app_state.dart';
import 'package:chronos/services/token_protection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Windows', () {
    test('tokens are stored encrypted and can be read back', () {
      final stored = protectTokens({'jiraApiToken': 'geheim-äöü', 'gitlabToken': '', 'jiraEmail': 'a@example.com'});
      expect(stored['jiraApiToken'], startsWith('dpapi:'));
      expect(jsonEncode(stored), isNot(contains('geheim')));
      expect(stored['gitlabToken'], '');
      expect(stored['jiraEmail'], 'a@example.com');
      expect(unprotectTokens(stored)['jiraApiToken'], 'geheim-äöü');
    });

    test('damaged values become empty instead of failing', () {
      final result = unprotectTokens({'jiraApiToken': 'dpapi:AAAA', 'gitlabToken': 'dpapi:%%'});
      expect(result, {'jiraApiToken': '', 'gitlabToken': ''});
    });

    test('plain tokens of older versions are encrypted on start', () async {
      SharedPreferences.setMockInitialValues({
        'settings': jsonEncode({'jiraApiToken': 'alt-1', 'gitlabToken': 'alt-2'}),
      });
      final state = AppState();
      await state.loadPrefs();
      expect(state.settings.jiraApiToken, 'alt-1');

      final raw = (await SharedPreferences.getInstance()).getString('settings')!;
      expect(raw, isNot(contains('alt-')));

      final restarted = AppState();
      await restarted.loadPrefs();
      expect(restarted.settings.jiraApiToken, 'alt-1');
      expect(restarted.settings.gitlabToken, 'alt-2');
    });
  }, skip: Platform.isWindows ? false : 'nur unter Windows');
}
