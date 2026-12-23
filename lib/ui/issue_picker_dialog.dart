import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/jira_api.dart';
import '../state/app_state.dart';

/// Jira-Ticket über Key oder Titel suchen. `null` = abgebrochen.
///
/// [suggestions] (Ticket → Titel) lassen sich ohne Suche direkt anklicken.
Future<String?> showIssuePicker(
  BuildContext context, {
  required String originalKey,
  String? currentKey,
  String title = 'Jira Ticket wählen',
  bool showOriginalHint = true,
  Map<String, String> suggestions = const {},
}) async {
  final txtCtl = TextEditingController(text: currentKey ?? originalKey);
  List<JiraIssueLight> results = [];
  bool loading = false;
  bool firedInitialSearch = false;
  Timer? deb;
  var closed = false;
  var latestSearch = 0;

  final s = context.read<AppState>().settings;
  final jira = JiraApi(baseUrl: s.jiraBaseUrl, email: s.jiraEmail, apiToken: s.jiraApiToken);

  Future<void> runSearch(String q, void Function(void Function()) setDlg) async {
    if (q.trim().isEmpty) {
      setDlg(() {});
      return;
    }
    final search = ++latestSearch;
    loading = true;
    setDlg(() {});
    final found = await jira.searchIssues(q.trim());
    if (closed || search != latestSearch) return; // überholt von einer neueren Suche
    results = found;
    loading = false;
    setDlg(() {});
  }

  final picked = await showDialog<String>(
    context: context,
    useSafeArea: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        // Beim ersten Build direkt einmal suchen, wenn Feld nicht leer ist.
        if (!firedInitialSearch) {
          firedInitialSearch = true;
          if (txtCtl.text.trim().isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              runSearch(txtCtl.text.trim(), setDlg);
            });
          }
        }

        return AlertDialog(
          title: Text(title),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 700, maxHeight: 520),
            child: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showOriginalHint && originalKey.isNotEmpty) // <— nur wenn erlaubt
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          const Icon(Icons.info_outline, size: 18),
                          const SizedBox(width: 6),
                          Flexible(child: Text('Original erkannt: $originalKey')),
                        ],
                      ),
                    ),
                  if (suggestions.isNotEmpty) ...[
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Um diesen Tag in Jira bearbeitet:'),
                    ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final MapEntry(key: ticket, value: summary) in suggestions.entries.take(8))
                            ActionChip(
                              label: Text('$ticket $summary'.trim(), overflow: TextOverflow.ellipsis),
                              onPressed: () => Navigator.of(ctx).pop(ticket),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: txtCtl,
                    decoration: const InputDecoration(
                      labelText: 'Suche nach Key (ABC-123) oder Titel',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (v) {
                      deb?.cancel();
                      deb = Timer(const Duration(milliseconds: 350), () => runSearch(v, setDlg));
                    },
                    onSubmitted: (v) => runSearch(v, setDlg),
                  ),
                  const SizedBox(height: 8),
                  if (loading) const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  Expanded(
                    child: Material(
                      child: results.isEmpty
                          ? const Center(child: Text('Keine Treffer'))
                          : ListView.separated(
                              itemCount: results.length,
                              separatorBuilder: (_, __) => const Divider(height: 1),
                              itemBuilder: (_, i) {
                                final it = results[i];
                                return ListTile(
                                  dense: true,
                                  leading: const Icon(Icons.bug_report),
                                  title: Text(it.key),
                                  subtitle: Text(it.summary, maxLines: 2, overflow: TextOverflow.ellipsis),
                                  onTap: () => Navigator.of(ctx).pop(it.key),
                                );
                              },
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(null), child: const Text('Abbrechen')),
            if (showOriginalHint)
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop(originalKey),
                  child: const Text('Original erkanntes Ticket nutzen')),
          ],
        );
      },
    ),
  );
  closed = true;
  deb?.cancel();
  return picked;
}
