// lib/services/gitlab_api.dart  🆕 NEU: GitLab API + Commit-Modell
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;

import 'request_limits.dart';

class GitlabCommit {
  GitlabCommit({
    required this.projectId,
    required this.id,
    required this.createdAt,
    required this.message,
    this.authorEmail,
    this.authorName,
    this.committerEmail,
    this.committerName,
  });

  final String projectId;
  final String id;
  final DateTime createdAt; // lokal konvertiert
  final String message;

  final String? authorEmail;
  final String? authorName;
  final String? committerEmail;
  final String? committerName;

  @override
  String toString() {
    return 'projectId: $projectId - id: $id - createdAt: $createdAt - message: $message - authorEmail: $authorEmail - authorName: $authorName - committerEmail: $committerEmail - committerName: $committerName';
  }
}

class GitlabProject {
  const GitlabProject({required this.id, required this.path, this.lastActivity, this.contributed = false});

  final String id;
  final String path; // gruppe/projekt
  final DateTime? lastActivity;

  /// Im letzten Jahr selbst daran gearbeitet
  final bool contributed;
}

/// GitLab hat eine Anfrage mit einem Fehlerstatus beantwortet.
class GitlabRequestException implements Exception {
  GitlabRequestException(this.statusCode);
  final int statusCode;

  @override
  String toString() => 'HTTP $statusCode';
}

class GitlabApi {
  GitlabApi({required this.baseUrl, required this.token});
  final String baseUrl;
  final String token;

  String get _base => baseUrl.replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _headers => {
        'PRIVATE-TOKEN': token,
        'Accept': 'application/json',
      };

  // Höchstens so viele Anfragen gleichzeitig
  var _freeSlots = 6;
  final _waiting = Queue<Completer<void>>();

  /// Fragt [uri] ab und wartet, falls GitLab gerade zu viele Anfragen bekommt.
  Future<http.Response> _get(Uri uri) async {
    if (_freeSlots > 0) {
      _freeSlots--;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      for (var attempt = 0;; attempt++) {
        final res = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 60));
        final wait = retryDelay(res.statusCode, res.headers['retry-after'], attempt);
        if (wait == null) return res;
        await Future<void>.delayed(wait);
      }
    } finally {
      _waiting.isEmpty ? _freeSlots++ : _waiting.removeFirst().complete();
    }
  }

  /// Holt die Commits aller Zweige eines Projekts von [since] bis [until].
  ///
  /// Mit `all=true` liefert GitLab auf jeder Seite dieselben neuesten Commits.
  /// Deshalb wird nicht geblättert, sondern der Zeitraum so lange geteilt, bis
  /// jeder Teil auf eine Seite passt.
  /// Wirft [GitlabRequestException], wenn GitLab einen Fehler meldet.
  Future<List<GitlabCommit>> fetchCommits({
    required String projectId,
    required DateTime since,
    required DateTime until,
    int perPage = 100,
  }) async {
    const parts = 4;
    final path = 'projects/${Uri.encodeComponent(projectId)}/repository/commits';
    final found = <String, Map<String, dynamic>>{};

    Future<void> load(DateTime from, DateTime to) async {
      final query = {'since': from.toIso8601String(), 'until': to.toIso8601String(), 'all': 'true'};
      final seconds = to.difference(from).inSeconds;
      final canSplit = seconds >= parts;
      final list = await _getAll(path, query, perPage: perPage, maxPages: canSplit ? 1 : null);
      for (final m in list.cast<Map<String, dynamic>>()) {
        found[m['id'].toString()] = m;
      }
      if (!canSplit || list.length < perPage) return;
      DateTime cut(int i) => i == parts ? to : from.add(Duration(seconds: seconds * i ~/ parts));
      await Future.wait([for (var i = 0; i < parts; i++) load(cut(i), cut(i + 1))]);
    }

    await load(since.toUtc(), until.toUtc());

    final out = <GitlabCommit>[];
    for (final m in found.values) {
      final msg = (m['message'] ?? '').toString();
      // bevorzugt committed_date → sonst created_at → sonst authored_date
      final tsRaw = (m['committed_date'] ?? m['created_at'] ?? m['authored_date'] ?? '').toString();
      if (tsRaw.isEmpty) continue;

      DateTime created;
      try {
        created = DateTime.parse(tsRaw).toLocal();
      } catch (_) {
        continue;
      }

      out.add(GitlabCommit(
        projectId: projectId,
        id: (m['id'] ?? '').toString(),
        createdAt: created,
        message: msg,
        authorEmail:
            (m['author_email'] ?? '').toString().trim().isEmpty ? null : (m['author_email'] as String).trim(),
        authorName: (m['author_name'] ?? '').toString().trim().isEmpty ? null : (m['author_name'] as String).trim(),
        committerEmail:
            (m['committer_email'] ?? '').toString().trim().isEmpty ? null : (m['committer_email'] as String).trim(),
        committerName:
            (m['committer_name'] ?? '').toString().trim().isEmpty ? null : (m['committer_name'] as String).trim(),
      ));
    }
    return out;
  }

  /// Alle Projekte, in denen man Mitglied ist oder im letzten Jahr gearbeitet hat.
  /// Selbst bearbeitete zuerst, sonst nach letzter Aktivität.
  /// Wirft [GitlabRequestException], wenn GitLab einen Fehler meldet.
  Future<List<GitlabProject>> fetchProjects() async {
    final pending = _fetchContributed(); // läuft nebenher, wirft nie
    final member =
        await _getAll('projects', const {'membership': 'true', 'simple': 'true', 'order_by': 'last_activity_at'});
    final contributed = await pending;

    final byId = <String, GitlabProject>{};
    void add(List<dynamic> list, {required bool contributed}) {
      for (final m in list.cast<Map<String, dynamic>>()) {
        final project = GitlabProject(
          id: m['id'].toString(),
          path: (m['path_with_namespace'] ?? m['name'] ?? '').toString(),
          lastActivity: DateTime.tryParse((m['last_activity_at'] ?? '').toString())?.toLocal(),
          contributed: contributed,
        );
        byId.putIfAbsent(project.id, () => project);
      }
    }

    add(contributed, contributed: true);
    add(member, contributed: false);
    return byId.values.toList();
  }

  /// Nur eine Hilfe beim Auswählen, deshalb bei Fehlern leer.
  Future<List<dynamic>> _fetchContributed() async {
    try {
      final res = await _get(Uri.parse('$_base/api/v4/user'));
      if (res.statusCode != 200) return const [];
      final id = (jsonDecode(res.body) as Map<String, dynamic>)['id'];
      return await _getAll('users/$id/contributed_projects', const {'simple': 'true', 'order_by': 'last_activity_at'});
    } catch (_) {
      return const [];
    }
  }

  /// Liest alle Seiten einer Liste, höchstens [maxPages].
  Future<List<dynamic>> _getAll(
    String path,
    Map<String, String> query, {
    int perPage = 100,
    int? maxPages,
  }) async {
    final out = <dynamic>[];
    final seen = <Object?>{};
    var page = 1;

    while (true) {
      final uri = Uri.parse('$_base/api/v4/$path')
          .replace(queryParameters: {...query, 'per_page': '$perPage', 'page': '$page'});
      final res = await _get(uri);
      if (res.statusCode != 200) throw GitlabRequestException(res.statusCode);

      final list = jsonDecode(res.body) as List<dynamic>;
      final fresh = [for (final m in list) if (seen.add((m as Map)['id'])) m];
      if (fresh.isEmpty) break; // zu Ende, oder GitLab wiederholt dieselbe Seite
      out.addAll(fresh);
      if (page == maxPages) break;

      // Case-insensitive, Link-Header-Fallback, und Fallback auf perPage
      String? nextPage = res.headers.entries
          .firstWhere((e) => e.key.toLowerCase() == 'x-next-page', orElse: () => const MapEntry('', ''))
          .value;
      if (nextPage.isEmpty) {
        // Link-Header z. B.: <...page=3>; rel="next", <...page=5>; rel="last"
        final link = res.headers.entries
            .firstWhere((e) => e.key.toLowerCase() == 'link', orElse: () => const MapEntry('', ''))
            .value;
        if (link.isNotEmpty) {
          final m = RegExp(r'<[^>]*[?&]page=(\d+)[^>]*>;\s*rel="next"').firstMatch(link);
          if (m != null) nextPage = m.group(1);
        }
      }
      // Wenn wir weder X-Next-Page noch Link finden, aber weniger als perPage Datensätze bekamen → Ende
      if (nextPage == null || nextPage.isEmpty) {
        if (list.length < perPage) break;
        // sonst zur Sicherheit dennoch inkrementieren (manche Instanzen senden keine Header)
        page += 1;
      } else {
        page = max(page + 1, int.tryParse(nextPage) ?? 0);
      }
    }

    return out;
  }
}

extension GitlabAuth on GitlabApi {
  Future<bool> checkAuth() async {
    if (_base.isEmpty || token.trim().isEmpty) return false;

    // 1) Primär: /user
    try {
      final u = Uri.parse('$_base/api/v4/user');
      final r = await http.get(u, headers: _headers).timeout(const Duration(seconds: 10));
      if (r.statusCode == 200) return true;
      if (r.statusCode == 401 || r.statusCode == 403) return false;
    } catch (_) {
      // weiter zu Fallback
    }

    // 2) Fallback: minimaler Projekte-Call
    try {
      final u =
          Uri.parse('$_base/api/v4/projects').replace(queryParameters: const {'per_page': '1', 'membership': 'true'});
      final r = await http.get(u, headers: _headers).timeout(const Duration(seconds: 10));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}
