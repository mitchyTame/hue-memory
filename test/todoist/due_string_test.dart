import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hue_memory/ocr/ocr_client.dart';
import 'package:hue_memory/todoist/daily_mindmap_parser.dart';
import 'package:hue_memory/todoist/daily_todoist_parser.dart';
import 'package:hue_memory/todoist/daily_todoist_plan.dart';
import 'package:hue_memory/todoist/daily_todoist_sync.dart';
import 'package:hue_memory/todoist/due_phrase.dart';
import 'package:hue_memory/todoist/todoist_client.dart';
import 'package:hue_memory/todoist/todoist_ledger.dart';
import 'package:hue_memory/todoist/unmatched_done_store.dart';
import 'package:hue_memory/writers/canvas_writer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_todoist_client.dart';

/// Dates go to Todoist as `due_string` (+ `due_lang: en`). A page date (3 Dec
/// 2026, a Thursday) is stated outright; with no page date the phrase goes as
/// written. `@` and `|` are never sent.
void main() {
  final pageDate = DateTime(2026, 12, 3);

  List<OcrRegion> nodes(Map<String, String> labels) => [
        for (final e in labels.entries)
          OcrRegion(
            id: e.key,
            text: e.value,
            confidence: 0.9,
            bbox: const [0.1, 0.1, 0.2, 0.08],
          ),
      ];

  /// One task line under "High" on a page whose hub reads 3 Dec 2026.
  DailyTodoistCreate onHubPage(String line) {
    final result = const DailyMindmapParser().parse(
      regions: nodes({'hub': "03 Dec '26", 'high': 'High', 't': line}),
      edges: const [
        CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'high'),
        CanvasEdge(id: 'e2', fromNode: 'high', toNode: 't'),
      ],
      referenceDate: DateTime(2026, 12, 20),
    );
    expect(result.hubDate, pageDate);
    return result.sync.creates.single;
  }

  /// The same line where the page has no date (page date = capture day).
  DailyTodoistCreate onUndatedPage(String line) => DailyTodoistParser.taskFromText(
        text: line,
        label: 'high',
        pageDate: pageDate,
      );

  group('page date stated (hub 3 Dec 2026)', () {
    final cases = <({
      String line,
      String content,
      String? sent,
      DateTime? resolved,
    })>[
      (
        line: 'Deshan walk Sunday @ 07:30',
        content: 'Deshan walk',
        sent: '6 Dec 2026 at 07:30',
        resolved: DateTime(2026, 12, 6, 7, 30),
      ),
      (
        line: 'bolt | 16:50',
        content: 'bolt',
        sent: '3 Dec 2026 at 16:50',
        resolved: DateTime(2026, 12, 3, 16, 50),
      ),
      (
        line: 'call mum tomorrow @ 4pm',
        content: 'call mum',
        sent: '4 Dec 2026 at 16:00',
        resolved: DateTime(2026, 12, 4, 16),
      ),
      (
        line: 'pay rent every 1st',
        content: 'pay rent',
        sent: 'every 1st starting 3 Dec 2026',
        resolved: null,
      ),
      (
        line: 'submit Fri',
        content: 'submit',
        sent: '4 Dec 2026',
        resolved: DateTime(2026, 12, 4),
      ),
      (line: 'Buy milk', content: 'Buy milk', sent: null, resolved: null),
    ];

    for (final c in cases) {
      test('"${c.line}" → ${c.sent == null ? 'no due' : '"${c.sent}"'}', () {
        final create = onHubPage(c.line);
        expect(create.content, c.content);
        expect(create.dueString, c.sent);
        expect(create.dueDate, c.resolved);
        expect(create.hasDue, c.sent != null);
        if (c.sent == null) {
          expect(
            TodoistClient.dueFields(
              create.dueDate,
              hasTime: create.dueHasTime,
              dueString: create.dueString,
            ),
            isEmpty,
          );
        } else {
          expect(
            TodoistClient.dueFields(
              create.dueDate,
              hasTime: create.dueHasTime,
              dueString: create.dueString,
            ),
            {'due_string': c.sent, 'due_lang': 'en'},
          );
          expect(create.dueString, isNot(contains('@')));
          expect(create.dueString, isNot(contains('|')));
        }
      });
    }
  });

  group('no page date (phrase sent as written)', () {
    final cases = <(String, String?)>[
      ('Deshan walk Sunday @ 07:30', 'Sunday 07:30'),
      ('bolt | 16:50', '16:50'),
      ('call mum tomorrow @ 4pm', 'tomorrow 4pm'),
      ('pay rent every 1st', 'every 1st'),
      ('submit Fri', 'Fri'),
      ('Buy milk', null),
    ];
    for (final (line, sent) in cases) {
      test('"$line" → ${sent == null ? 'no due' : '"$sent"'}', () {
        expect(onUndatedPage(line).dueString, sent);
      });
    }
  });

  test('the review shows what Todoist will read, and the resolved day', () {
    expect(
      onHubPage('pay rent every 1st').dueLabel,
      'Todoist will read: every 1st starting 3 Dec 2026',
    );
    expect(onHubPage('submit Fri').dueLabel, 'Fri 4 Dec');
    expect(onHubPage('bolt | 16:50').dueLabel, 'Thu 3 Dec 16:50');
    expect(onHubPage('Buy milk').dueLabel, isNull);
  });

  test('an edited due keeps the page date; an unreadable phrase goes as typed',
      () {
    final edited = DuePhrase.parsePhrase(
      'next Monday 9am',
      pageDate: pageDate,
      anchored: true,
    )!;
    expect(edited.dueString, '7 Dec 2026 at 09:00');

    final unknown = DuePhrase.parsePhrase(
      'the Tuesday after payday',
      pageDate: pageDate,
      anchored: true,
    )!;
    expect(unknown.date, isNull);
    expect(unknown.dueString, 'the Tuesday after payday');
    final create = onHubPage('Buy milk').withDue(unknown);
    expect(create.dueLabel, 'Todoist will read: the Tuesday after payday');
    expect(create.withDue(null).hasDue, isFalse);
  });

  test('create body carries due_string + due_lang and no due_date', () async {
    Map<String, dynamic>? body;
    final mock = MockClient((request) async {
      body = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({'id': 't1', 'content': 'x', 'labels': <String>[]}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final client = TodoistClient(apiToken: 'tok', httpClient: mock);
    final create = onHubPage('Deshan walk Sunday @ 07:30');

    await client.createInboxTask(
      content: create.content,
      dueDate: create.dueDate,
      dueHasTime: create.dueHasTime,
      dueString: create.dueString,
    );

    expect(body!['due_string'], '6 Dec 2026 at 07:30');
    expect(body!['due_lang'], 'en');
    expect(body!.containsKey('due_date'), isFalse);
    expect(body!.containsKey('due_datetime'), isFalse);
  });

  test('a stored absolute due (carry-over) still goes as a date', () {
    expect(
      TodoistClient.dueFields(DateTime(2026, 12, 4), hasTime: false),
      {'due_date': '2026-12-04'},
    );
    expect(TodoistClient.dueFields(null, hasTime: false), isEmpty);
  });

  group('sync', () {
    late ScriptedTodoistClient client;
    late DailyTodoistSync sync;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      client = ScriptedTodoistClient();
      sync = DailyTodoistSync(
        client: client,
        unmatchedStore: MemoryUnmatchedDoneStore(),
        ledgerStore: PrefsTodoistLedgerStore(),
        clock: () => DateTime(2026, 12, 3, 9),
      );
    });

    DailyTodoistPlan capture(String bolt) => sync.planner.plan(
          markdown: '',
          regions: nodes({'hub': "03 Dec '26", 'high': 'High', 'b': bolt}),
          edges: const [
            CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'high'),
            CanvasEdge(id: 'e2', fromNode: 'high', toNode: 'b'),
          ],
        );

    test('create sends the stated string; a re-capture with no date does not clear it',
        () async {
      await sync.execute(capture('bolt | 16:50'), pageId: '20261203-aaaa');
      expect(client.dueStrings['new-1'], '3 Dec 2026 at 16:50');

      client.dueStrings.clear();
      client.updatedDues.clear();
      final again = await sync.linkPlan(
        capture('bolt'),
        pageId: '20261203-bbbb',
      );
      expect(again.updateCount, 1);
      expect(again.creates.single.create.hasDue, isFalse);
      await sync.execute(again, pageId: '20261203-bbbb');

      expect(client.created, hasLength(1));
      expect(client.dueStrings, isEmpty);
      expect(client.updatedDues, isEmpty);
    });

    test('a changed time on a re-capture is sent as a new string', () async {
      await sync.execute(capture('bolt | 16:50'), pageId: '20261203-aaaa');
      client.dueStrings.clear();

      final again = await sync.linkPlan(
        capture('bolt | 17:30'),
        pageId: '20261203-bbbb',
      );
      await sync.execute(again, pageId: '20261203-bbbb');

      expect(client.dueStrings['new-1'], '3 Dec 2026 at 17:30');
    });

    test('Todoist rejecting the date fails the item with the words, no guess',
        () async {
      client.createErrors['Buy milk'] = TodoistApiException(
        'Todoist error 400: Invalid due string',
        statusCode: 400,
      );
      final plan = sync.planner.plan(
        markdown: '',
        regions: nodes({
          'hub': "03 Dec '26",
          'high': 'High',
          'b': 'Buy milk',
        }),
        edges: const [
          CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'high'),
          CanvasEdge(id: 'e2', fromNode: 'high', toNode: 'b'),
        ],
      );
      final dated = plan.setTaskDue(
        0,
        DuePhrase.parsePhrase(
          'the Tuesday after payday',
          pageDate: pageDate,
          anchored: true,
        ),
      );

      final result = await sync.execute(dated, pageId: '20261203-cccc');

      expect(result.createdCount, 0);
      expect(result.failed, hasLength(1));
      expect(
        result.failed.single.error,
        contains('did not accept the date "the Tuesday after payday"'),
      );
      expect(client.created, isEmpty);
    });
  });
}
