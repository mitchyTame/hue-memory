import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hue_memory/gemini/capture_coordinator.dart';
import 'package:hue_memory/gemini/gemini_client.dart';
import 'package:hue_memory/gemini/gemini_settings.dart';
import 'package:hue_memory/ocr/mock_ocr_client.dart';
import 'package:hue_memory/todoist/daily_todoist_plan.dart';
import 'package:hue_memory/todoist/daily_todoist_sync.dart';
import 'package:hue_memory/todoist/task_text.dart';
import 'package:hue_memory/todoist/todoist_client.dart';
import 'package:hue_memory/todoist/todoist_ledger.dart';
import 'package:hue_memory/todoist/todoist_retry.dart';
import 'package:hue_memory/todoist/unmatched_done_store.dart';

import 'fake_todoist_client.dart';

class _CannedGemini extends GeminiClient {
  _CannedGemini(this.reply) : super(apiKey: 'k');

  final String reply;

  @override
  Future<String> diagramCanvasJson({
    required Uint8List imageBytes,
    required String mimeType,
    bool dailyTasks = false,
  }) async =>
      reply;
}

void main() {
  group('"+" marker parsing', () {
    test('"Dog walk +" is new, with the "+" stripped', () {
      final m = TaskText.splitNewMarker('Dog walk +');
      expect(m.isNew, isTrue);
      expect(m.text, 'Dog walk');
    });

    test('plain "Dog walk" is not new', () {
      final m = TaskText.splitNewMarker('Dog walk');
      expect(m.isNew, isFalse);
      expect(m.text, 'Dog walk');
    });

    test('"Dog walk +  | 07:00" keeps the time and drops the "+"', () {
      final m = TaskText.splitNewMarker('Dog walk +  | 07:00');
      expect(m.isNew, isTrue);
      expect(m.text, 'Dog walk | 07:00');
      expect(TaskText.core('Dog walk +  | 07:00'), 'dog walk');
    });

    test('"+" after the date words and before a date phrase', () {
      expect(TaskText.splitNewMarker('Dog walk | 07:00 +').text,
          'Dog walk | 07:00');
      expect(TaskText.splitNewMarker('Dog walk + tomorrow').isNew, isTrue);
      expect(TaskText.splitNewMarker('Dog walk + @friday').text,
          'Dog walk @friday');
    });

    test('a "+" inside a word or a sum is not the marker', () {
      for (final line in ['C++ course', 'Vitamin B+', 'a+b', '1 + 1', 'Dog+walk']) {
        final m = TaskText.splitNewMarker(line);
        expect(m.isNew, isFalse, reason: line);
        expect(m.text, line, reason: line);
      }
      // A leading bullet "+" is a list marker, not a new occurrence.
      expect(TaskText.splitNewMarker('+ Dog walk').isNew, isFalse);
    });

    test('works with the "!" priority and a tick', () {
      expect(TaskText.splitNewMarker('Dog walk + !').isNew, isTrue);
      expect(TaskText.core('✓ Dog walk +'), 'dog walk');
      expect(TaskText.core('Dog walk +'), TaskText.core('Dog walk'));
    });
  });

  test('a mind-map leaf "Dog walk +" is a new task, ticked one closes',
      () async {
    const raw = '{"nodes":['
        '{"id":"hub","type":"text","text":"27 Nov 2026","x":0,"y":0},'
        '{"id":"a","type":"text","text":"Home","x":200,"y":0},'
        '{"id":"a1","type":"text","text":"Dog walk +","x":400,"y":0},'
        '{"id":"a2","type":"text","text":"Cat feed +","x":400,"y":80,"done":true}'
        '],"edges":['
        '{"id":"e1","fromNode":"hub","toNode":"a"},'
        '{"id":"e2","fromNode":"a","toNode":"a1"},'
        '{"id":"e3","fromNode":"a","toNode":"a2"}]}';
    final coord = CaptureCoordinator(
      geminiSettings: MemoryGeminiSettingsStore(
        const GeminiSettings(apiKey: 'k', consentGiven: true, useLive: true),
      ),
      ocr: MockOcrClient(),
      geminiFactory: (_) => _CannedGemini(raw),
      prepareImage: (bytes, {imageMimeType, extensionHint, maxSide = 0}) async =>
          (bytes: bytes, mime: 'image/png'),
    );
    final captured = await coord.run(
      imageBytes: Uint8List.fromList([1, 2, 3]),
      forceDiagram: true,
      dailyTasks: true,
    );
    final plan = DailyTodoistPlanner(clock: () => DateTime(2026, 11, 27, 9))
        .planFromMeaning(
      meaning: captured.meaning,
      regions: captured.meaning.regions,
      markdown: '',
    );
    expect(plan.creates.map((t) => t.content), ['Dog walk']);
    expect(plan.creates.single.create.forceNew, isTrue);
    expect(plan.done.map((d) => d.content), ['Cat feed']);
  });

  group('"+" in the Todoist plan', () {
    late ScriptedTodoistClient client;
    late MemoryTodoistLedgerStore ledger;
    late DailyTodoistSync sync;

    setUp(() {
      client = ScriptedTodoistClient();
      ledger = MemoryTodoistLedgerStore();
      sync = DailyTodoistSync(
        client: client,
        unmatchedStore: MemoryUnmatchedDoneStore(),
        retryStore: MemoryTodoistRetryStore(),
        ledgerStore: ledger,
        clock: () => DateTime(2026, 11, 27, 9),
      );
    });

    DailyTodoistPlan page(String body) =>
        sync.planner.plan(markdown: 'errands:\n$body');

    Future<DailyTodoistPlan> review(String body, String pageId) =>
        sync.linkPlan(page(body), pageId: pageId, includeLive: true);

    test('the parser sets forceNew and the content has no "+"', () {
      final plan = page('- Dog walk +\n- Cat feed\n- Dog walk +  | 07:00\n');
      expect(plan.creates.map((t) => t.content),
          ['Dog walk', 'Cat feed', 'Dog walk']);
      expect(plan.creates.map((t) => t.create.forceNew), [true, false, true]);
      expect(plan.creates[2].create.dueLabel, isNotNull);
    });

    test('"Dog walk +" creates a new task every time', () async {
      client.open.add(const TodoistTask(id: 'live-1', content: 'Dog walk'));
      for (final p in ['p1', 'p2']) {
        final plan = await review('- Dog walk +\n', p);
        final t = plan.creates.single;
        expect(t.match, isNotNull, reason: 'offered');
        expect(t.useMatch, isFalse);
        expect(t.isUpdate, isFalse);
        expect(plan.hasLinks, isFalse);
        expect(plan.effectiveCreates.single.updateTodoistId, isNull);
        await sync.execute(plan, pageId: p);
      }
      expect(client.created.map((t) => t.content), ['Dog walk', 'Dog walk']);
    });

    test('plain "Dog walk" links to the open task, "+" can switch to it',
        () async {
      client.open.add(const TodoistTask(id: 'live-1', content: 'Dog walk'));
      final plain = await review('- Dog walk\n', 'p1');
      expect(plain.creates.single.useMatch, isTrue);
      expect(plain.creates.single.isUpdate, isTrue);
      expect(plain.effectiveCreates.single.updateTodoistId, 'live-1');

      final plus = await review('- Dog walk +\n', 'p1');
      final linked = plus.setTaskUpdate(0, true);
      expect(linked.effectiveCreates.single.updateTodoistId, 'live-1');
      final back = plain.setTaskUpdate(0, false);
      expect(back.effectiveCreates.single.updateTodoistId, isNull);
    });

    test('"+" lines do not steal a match from a plain line', () async {
      client.open.add(const TodoistTask(id: 'live-1', content: 'Dog walk'));
      final plan = await review('- Dog walk +\n- Dog walk\n', 'p1');
      expect(plan.creates[0].create.forceNew, isTrue);
      expect(plan.creates[0].isUpdate, isFalse);
      expect(plan.creates[1].isUpdate, isTrue);
      expect(plan.creates[1].match?.todoistId, 'live-1');
    });

    test('a retry of the same page does not create the "+" task twice',
        () async {
      await sync.execute(page('- Dog walk +\n'), pageId: 'p1');
      expect(client.created, hasLength(1));
      final again = await review('- Dog walk +\n', 'p1');
      expect(again.creates.single.isUpdate, isTrue);
      await sync.execute(again, pageId: 'p1');
      expect(client.created, hasLength(1));
    });

    test('a ticked "Dog walk +" still closes the task', () async {
      await sync.execute(page('- Dog walk\n'), pageId: 'p1');
      final plan = await review('- ✓ Dog walk +\n', 'p2');
      expect(plan.done.single.content, 'Dog walk');
      expect(plan.done.single.match?.todoistId, 'new-1');
    });
  });
}
