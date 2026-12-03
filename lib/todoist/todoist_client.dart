import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

/// Lightweight Todoist API v1 client (Inbox tasks + personal labels).
///
/// Uses `https://api.todoist.com/api/v1` — REST v2 (`/rest/v2`) was shut down
/// (HTTP 410) in February 2026.
class TodoistClient {
  TodoistClient({
    required this.apiToken,
    http.Client? httpClient,
    this.baseUrl = 'https://api.todoist.com/api/v1',
  }) : _http = httpClient ?? http.Client(),
       _ownsHttp = httpClient == null;

  final String apiToken;
  final String baseUrl;
  final http.Client _http;
  final bool _ownsHttp;

  Map<String, String> get _headers => {
        'Authorization': 'Bearer ${apiToken.trim()}',
        'Content-Type': 'application/json',
      };

  void close() {
    if (_ownsHttp) _http.close();
  }

  Future<TodoistConnectionResult> verifyConnection() async {
    final token = apiToken.trim();
    if (token.isEmpty) {
      return const TodoistConnectionResult(
        ok: false,
        message: 'API token is empty',
      );
    }
    try {
      final res = await _http.get(
        Uri.parse('$baseUrl/labels').replace(queryParameters: {'limit': '1'}),
        headers: _headers,
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return const TodoistConnectionResult(
          ok: true,
          message: 'Todoist connected',
        );
      }
      return TodoistConnectionResult(
        ok: false,
        message: _errorMessage(res.statusCode, res.body),
      );
    } catch (e) {
      return TodoistConnectionResult(ok: false, message: '$e');
    }
  }

  Future<List<TodoistLabel>> listLabels() async {
    final rows = await _paginateResults('$baseUrl/labels');
    return rows
        .map((e) => TodoistLabel.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<TodoistLabel> createLabel(String name) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/labels'),
      headers: _headers,
      body: jsonEncode({'name': name}),
    );
    _ensureOk(res);
    return TodoistLabel.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  /// Todoist rejects label names longer than this.
  static const int maxLabelLength = 128;

  /// Ensure each [names] label exists (case-insensitive match against the
  /// user's personal labels); returns requested name → the label as stored
  /// in Todoist, so tasks reference the existing spelling (`Deshan`, not
  /// `deshan`).
  Future<Map<String, TodoistLabel>> ensureLabels(Iterable<String> names) async {
    final existing = await listLabels();
    final byKey = <String, TodoistLabel>{
      for (final l in existing) labelKey(l.name): l,
    };
    final out = <String, TodoistLabel>{};
    for (final raw in names) {
      final name = clipLabelName(raw);
      if (name.isEmpty) continue;
      final key = labelKey(name);
      var label = byKey[key];
      if (label == null) {
        label = await createLabel(name);
        byKey[key] = label;
      }
      out[raw] = label;
    }
    return out;
  }

  static String clipLabelName(String raw) {
    final t = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (t.length <= maxLabelLength) return t;
    return t.substring(0, maxLabelLength).trimRight();
  }

  static String labelKey(String name) => clipLabelName(name).toLowerCase();

  Future<List<TodoistTask>> listOpenTasks() async {
    final rows = await _paginateResults('$baseUrl/tasks');
    return rows
        .map((e) => TodoistTask.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<TodoistTask> createInboxTask({
    required String content,
    List<String> labels = const [],
    int? priority,
    String? parentId,
    DateTime? dueDate,
    bool dueHasTime = false,
    String? dueString,
    String? description,
    String? requestId,
  }) async {
    final desc = description?.trim();
    final body = <String, dynamic>{
      'content': content,
      if (labels.isNotEmpty) 'labels': labels,
      'priority': ?priority,
      'parent_id': ?parentId,
      'description': ?(desc == null || desc.isEmpty ? null : desc),
      ...dueFields(dueDate, hasTime: dueHasTime, dueString: dueString),
    };
    final res = await _http.post(
      Uri.parse('$baseUrl/tasks'),
      headers: {
        ..._headers,
        if (requestId != null && requestId.isNotEmpty)
          'X-Request-Id': requestId,
      },
      body: jsonEncode(body),
    );
    _ensureOk(res);
    return TodoistTask.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  /// Patch task fields: description (extra mindmap parent links), or the
  /// text / priority of a task created by an earlier capture.
  Future<TodoistTask> updateTask(
    String taskId, {
    String? content,
    int? priority,
    String? description,
    DateTime? dueDate,
    bool dueHasTime = false,
    String? dueString,
  }) async {
    final body = <String, dynamic>{
      'content': ?content,
      'priority': ?priority,
      'description': ?description,
      ...dueFields(dueDate, hasTime: dueHasTime, dueString: dueString),
    };
    final res = await _http.post(
      Uri.parse('$baseUrl/tasks/$taskId'),
      headers: _headers,
      body: jsonEncode(body),
    );
    _ensureOk(res);
    return TodoistTask.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  Future<void> closeTask(String taskId) => _postAction(taskId, 'close');

  /// Reopen a completed task (only when the user chose to in review).
  Future<void> reopenTask(String taskId) => _postAction(taskId, 'reopen');

  /// One task by id, open or completed. Null when Todoist no longer has it
  /// (404, or flagged deleted).
  Future<TodoistTask?> getTask(String taskId) async {
    final res = await _http.get(
      Uri.parse('$baseUrl/tasks/$taskId'),
      headers: _headers,
    );
    if (res.statusCode == 404) return null;
    _ensureOk(res);
    final task = TodoistTask.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
    return task.deleted ? null : task;
  }

  Future<void> _postAction(String taskId, String action) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/tasks/$taskId/$action'),
      headers: _headers,
    );
    if (res.statusCode != 204 &&
        (res.statusCode < 200 || res.statusCode >= 300)) {
      throw TodoistApiException(
        _errorMessage(res.statusCode, res.body),
        statusCode: res.statusCode,
      );
    }
  }

  /// Todoist due fields: `due_string` (+ `due_lang: en`) when Todoist should
  /// read the phrase itself (recurrence), else `due_date` for a day or
  /// `due_datetime` (UTC) when a time of day was written. `@` is never sent.
  /// Nothing when there is no due.
  static Map<String, String> dueFields(
    DateTime? due, {
    required bool hasTime,
    String? dueString,
  }) {
    final phrase = dueString?.replaceAll(RegExp(r'\s*@\s*'), ' ').trim();
    if (phrase != null && phrase.isNotEmpty) {
      return {'due_string': phrase, 'due_lang': 'en'};
    }
    if (due == null) return const {};
    if (hasTime) {
      final u = due.toUtc();
      String two(int v) => v.toString().padLeft(2, '0');
      return {
        'due_datetime': '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-'
            '${two(u.day)}T${two(u.hour)}:${two(u.minute)}:00Z',
      };
    }
    return {
      'due_date': '${due.year.toString().padLeft(4, '0')}-'
          '${due.month.toString().padLeft(2, '0')}-'
          '${due.day.toString().padLeft(2, '0')}',
    };
  }

  /// Random UUID v4 for Todoist's `X-Request-Id` idempotency header: a repeat
  /// of the same create (e.g. after a timeout) returns the original task.
  static String newRequestId([Random? random]) {
    final rng = random ?? Random.secure();
    final b = List<int>.generate(16, (_) => rng.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String hex(int from, int to) => [
          for (var i = from; i < to; i++) b[i].toRadixString(16).padLeft(2, '0'),
        ].join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  /// Fetch every page of a cursor-paginated list endpoint (`results` + `next_cursor`).
  Future<List<dynamic>> _paginateResults(String endpoint) async {
    final out = <dynamic>[];
    String? cursor;
    do {
      final uri = Uri.parse(endpoint).replace(
        queryParameters: {
          'limit': '200',
          'cursor': ?cursor,
        },
      );
      final res = await _http.get(uri, headers: _headers);
      _ensureOk(res);
      final decoded = jsonDecode(res.body);
      if (decoded is List) {
        // Defensive: older list shapes (should not happen on api/v1).
        out.addAll(decoded);
        break;
      }
      final map = decoded as Map<String, dynamic>;
      final page = map['results'];
      if (page is List) out.addAll(page);
      final next = map['next_cursor'];
      cursor = (next is String && next.isNotEmpty) ? next : null;
    } while (cursor != null);
    return out;
  }

  void _ensureOk(http.Response res) {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw TodoistApiException(
        _errorMessage(res.statusCode, res.body),
        statusCode: res.statusCode,
      );
    }
  }

  static String _errorMessage(int status, String body) {
    if (status == 401 || status == 403) {
      return 'Todoist rejected your token. Re-enter it in Settings';
    }
    if (status == 410) {
      return 'Todoist API endpoint retired (410). Update the app.';
    }
    final trimmed = body.trim();
    if (trimmed.isEmpty) return 'Todoist error $status';
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map && decoded['error'] != null) {
        return 'Todoist error $status: ${decoded['error']}';
      }
    } catch (_) {
      // fall through to raw body
    }
    if (trimmed.length > 180) {
      return 'Todoist error $status: ${trimmed.substring(0, 180)}…';
    }
    return 'Todoist error $status: $trimmed';
  }
}

class TodoistConnectionResult {
  const TodoistConnectionResult({required this.ok, required this.message});

  final bool ok;
  final String message;
}

class TodoistLabel {
  const TodoistLabel({required this.id, required this.name});

  final String id;
  final String name;

  factory TodoistLabel.fromJson(Map<String, dynamic> json) {
    return TodoistLabel(
      id: '${json['id']}',
      name: '${json['name'] ?? ''}',
    );
  }
}

class TodoistTask {
  const TodoistTask({
    required this.id,
    required this.content,
    this.labels = const [],
    this.priority,
    this.completed = false,
    this.deleted = false,
  });

  final String id;
  final String content;
  final List<String> labels;

  /// Todoist API priority (1 = none … 4 = urgent); null when not reported.
  final int? priority;

  /// Todoist `checked` — the task is completed.
  final bool completed;

  /// Todoist `is_deleted`.
  final bool deleted;

  factory TodoistTask.fromJson(Map<String, dynamic> json) {
    final rawLabels = json['labels'];
    final labels = <String>[];
    if (rawLabels is List) {
      for (final e in rawLabels) {
        labels.add('$e');
      }
    }
    return TodoistTask(
      id: '${json['id']}',
      content: '${json['content'] ?? ''}',
      labels: labels,
      priority: switch (json['priority']) {
        final int p when p > 1 => p,
        _ => null,
      },
      completed: json['checked'] == true || json['is_completed'] == true,
      deleted: json['is_deleted'] == true,
    );
  }
}

class TodoistApiException implements Exception {
  TodoistApiException(this.message, {this.statusCode});

  final String message;

  /// HTTP status when the failure came from a Todoist response.
  final int? statusCode;

  /// The task (or endpoint) no longer exists — deleted or completed remotely.
  bool get isNotFound => statusCode == 404;

  @override
  String toString() => message;
}
