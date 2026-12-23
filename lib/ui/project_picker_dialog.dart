import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/gitlab_api.dart';

/// Zeigt die gewählten Projekte mit Namen und den Knopf zum Auswählen.
class ProjectSelection extends StatelessWidget {
  const ProjectSelection({
    super.key,
    required this.ids,
    required this.names,
    required this.onRemove,
    required this.onPick,
  });

  final List<String> ids;
  final Map<String, String> names;
  final ValueChanged<String> onRemove;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text('GitLab-Projekte (${ids.length})', style: Theme.of(context).textTheme.titleSmall),
          if (ids.isEmpty) const Text('Noch kein Projekt ausgewählt.'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final id in ids)
                InputChip(
                  label: Text(names[id] ?? 'Projekt $id'),
                  tooltip: 'Projekt-ID $id',
                  deleteButtonTooltipMessage: 'Entfernen',
                  onDeleted: () => onRemove(id),
                ),
            ],
          ),
          OutlinedButton.icon(
            onPressed: onPick,
            icon: const Icon(Icons.checklist),
            label: const Text('Projekte auswählen'),
          ),
        ],
      ),
    );
  }
}

/// Projekte aus GitLab auswählen. Liefert ID → Name, `null` = abgebrochen.
Future<Map<String, String>?> showProjectPicker(
  BuildContext context, {
  required GitlabApi api,
  required List<String> selected,
  Map<String, String> names = const {},
}) =>
    showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _ProjectPicker(api: api, selected: selected, names: names),
    );

class _ProjectPicker extends StatefulWidget {
  const _ProjectPicker({required this.api, required this.selected, required this.names});

  final GitlabApi api;
  final List<String> selected;
  final Map<String, String> names;

  @override
  State<_ProjectPicker> createState() => _ProjectPickerState();
}

class _ProjectPickerState extends State<_ProjectPicker> {
  final _search = TextEditingController();

  /// Steht oben, auch wenn man den Haken wieder entfernt. So springt beim Klicken nichts.
  late final List<String> _pinned = [...widget.selected];
  late final Set<String> _selected = {...widget.selected};
  Map<String, GitlabProject> _projects = {};
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final projects = await widget.api.fetchProjects();
      if (!mounted) return;
      _projects = {for (final p in projects) p.id: p};
      // Als Pfad eingetragene Projekte sind dieselben wie die mit der ID aus der Liste
      for (final p in projects) {
        final at = _pinned.indexOf(p.path);
        if (at < 0) continue;
        _pinned[at] = p.id;
        if (_selected.remove(p.path)) _selected.add(p.id);
      }
    } on GitlabRequestException catch (e) {
      _error = e.statusCode == 401 || e.statusCode == 403
          ? 'GitLab hat den Token abgelehnt. Er braucht das Recht „read_api" und darf nicht abgelaufen sein.'
          : 'GitLab konnte die Projekte nicht liefern ($e).';
    } catch (e) {
      _error = 'GitLab ist nicht erreichbar. Prüfe die URL und deine Verbindung.\n$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  String? _name(String id) => _projects[id]?.path ?? widget.names[id];

  void _toggle(String id, bool on) => setState(() => on ? _selected.add(id) : _selected.remove(id));

  void _addTyped(String id) => setState(() {
        if (!_pinned.contains(id)) _pinned.add(id);
        _selected.add(id);
        _search.clear();
      });

  Widget _tile(String id) {
    final last = _projects[id]?.lastActivity;
    return CheckboxListTile(
      key: ValueKey(id),
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      value: _selected.contains(id),
      onChanged: (on) => _toggle(id, on ?? false),
      title: Text(_name(id) ?? 'Projekt $id'),
      subtitle: Text([
        'ID $id',
        if (last != null) 'zuletzt aktiv am ${DateFormat('dd.MM.yyyy').format(last)}',
        if (!_loading && _error == null && !_projects.containsKey(id)) 'nicht in deiner Projektliste',
      ].join(' · ')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final words = query.split(RegExp(r'\s+'));
    bool matches(String id) {
      final text = '${_name(id) ?? ''} $id'.toLowerCase();
      return words.every(text.contains);
    }

    final others = _projects.values.where((p) => !_pinned.contains(p.id) && matches(p.id));
    final pinned = _pinned.where(matches).toList();
    final contributed = [for (final p in others) if (p.contributed) p.id];
    final rest = [for (final p in others) if (!p.contributed) p.id];

    final typed = _search.text.trim();
    final canAddTyped = !_loading &&
        RegExp(r'^(\d+|[^\s,/]+(/[^\s,/]+)+)$').hasMatch(typed) &&
        !_pinned.contains(typed) &&
        !_projects.containsKey(typed) &&
        !_projects.values.any((p) => p.path.toLowerCase() == query);

    Widget header(String text, [Widget? action]) => Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
          child: Row(children: [
            Expanded(child: Text(text, style: Theme.of(context).textTheme.titleSmall)),
            ?action,
          ]),
        );

    final rows = <Widget Function()>[
      if (pinned.isNotEmpty) () => header('Ausgewählt'),
      for (final id in pinned) () => _tile(id),
      if (contributed.isNotEmpty)
        () => header(
              'Von dir im letzten Jahr bearbeitet',
              TextButton(
                onPressed: () => setState(() => _selected.addAll(contributed)),
                child: const Text('Alle auswählen'),
              ),
            ),
      for (final id in contributed) () => _tile(id),
      if (rest.isNotEmpty) () => header('Weitere Projekte'),
      for (final id in rest) () => _tile(id),
      if (canAddTyped)
        () => ListTile(
              leading: const Icon(Icons.add),
              title: Text('Projekt „$typed" hinzufügen'),
              subtitle: const Text('Steht nicht in deiner Projektliste'),
              onTap: () => _addTyped(typed),
            ),
    ];

    return AlertDialog(
      title: const Text('GitLab-Projekte auswählen'),
      content: SizedBox(
        width: 700,
        height: 560,
        child: Column(
          children: [
            TextField(
              controller: _search,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Suche nach Name, Gruppe oder ID',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            if (_loading) const LinearProgressIndicator(),
            if (_error != null)
              ListTile(
                leading: const Icon(Icons.error_outline, color: Colors.red),
                title: Text(_error!),
                trailing: TextButton(onPressed: _load, child: const Text('Nochmal')),
              ),
            Expanded(
              child: Material(
                type: MaterialType.transparency,
                child: rows.isEmpty
                    ? Center(child: Text(_loading ? 'Lade deine Projekte…' : 'Keine Treffer'))
                    : ListView.builder(itemCount: rows.length, itemBuilder: (_, i) => rows[i]()),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Abbrechen')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop({for (final id in _selected) id: _name(id) ?? 'Projekt $id'}),
          child: Text('Übernehmen (${_selected.length})'),
        ),
      ],
    );
  }
}
