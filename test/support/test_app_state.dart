import 'package:chronos/state/app_state.dart';

/// Speichern macht aus jeder Adresse https, der Testserver kann aber nur http.
class TestAppState extends AppState {
  TestAppState({super.draftStore});

  @override
  Future<void> savePrefs() {
    final url = settings.jiraBaseUrl;
    final saved = super.savePrefs();
    settings.jiraBaseUrl = url;
    return saved;
  }
}
