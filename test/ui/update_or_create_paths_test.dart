import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hue_memory/capture/pending_capture.dart';
import 'package:hue_memory/ocr/ocr_client.dart';
import 'package:hue_memory/theme/app_theme.dart';
import 'package:hue_memory/todoist/daily_todoist_sync.dart';
import 'package:hue_memory/todoist/todoist_client.dart';
import 'package:hue_memory/todoist/todoist_ledger.dart';
import 'package:hue_memory/todoist/todoist_retry.dart';
import 'package:hue_memory/todoist/unmatched_done_store.dart';
import 'package:hue_memory/ui/confirm_shell.dart';
import 'package:material_ui/material_ui.dart';

import '../todoist/fake_todoist_client.dart';

/// Every line that matches an existing task — on any path — shows both
/// "Update existing" and "Create new", and what is chosen is what is sent.
void main() {
  const updateKey = ValueKey('plan-choice-update');
  const newKey = ValueKey('plan-choice-new');

  late ScriptedTodoistClient client;
  late MemoryTodoistLedgerStore ledger;

  PendingCapture capture(String pageId, List<String> lines) {
    return PendingCapture(
      pageId: pageId,
      imageBytes: Uint8List.fromList(
        File('test/fixtures/pixel.png').readAsBytesSync(),
      ),
      capturedAt: DateTime.utc(2026, 11, 27, 8),
      meaning: MeaningResult(
        detectedGlyph: '·',
        regions: [
          for (final (i, line) in lines.indexed)
            OcrRegion(
              id: 'n$i',
              text: line,
              confidence: 0.9,
              bbox: [0.1, 0.1 + i * 0.05, 0.5, 0.04],
            ),
        ],
        pageGenre: 'task_list',
      ),
      symbolId: 'daily-tasks',
    );
  }

  DailyTodoistSync makeSync({bool withLedger = true}) => DailyTodoistSync(
    client: client,
    unmatchedStore: MemoryUnmatchedDoneStore(),
    retryStore: MemoryTodoistRetryStore(),
    ledgerStore: withLedger ? ledger : null,
    clock: () => DateTime(2026, 11, 27, 9),
  );

  setUp(() {
    client = ScriptedTodoistClient();
    ledger = MemoryTodoistLedgerStore();
  });

  /// Opens review for [lines] on [pageId], lets [choose] tap chips, sends,
  /// and returns the sync result.
  Future<DailyTodoistSyncResult?> reviewAndSend(
    WidgetTester tester, {
    required DailyTodoistSync sync,
    required String pageId,
    required List<String> lines,
    required int expectChoices,
    Future<void> Function()? choose,
  }) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    DailyTodoistSyncResult? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ConfirmShell(
          capture: capture(pageId, lines),
          todoistPlanner: sync.planner,
          todoistLinker: (plan, id) =>
              sync.linkPlan(plan, pageId: id, includeLive: true),
          onSendTodoist:
              ({
                required title,
                required noteBody,
                required regions,
                required plan,
              }) async {
                result = await sync.execute(plan, pageId: pageId);
              },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    expect(find.byKey(updateKey), findsNWidgets(expectChoices));
    expect(find.byKey(newKey), findsNWidgets(expectChoices));
    expect(find.text('Update existing'), findsNWidgets(expectChoices));
    expect(find.text('Create new'), findsNWidgets(expectChoices));

    if (choose != null) await choose();
    final send = find.textContaining('to Todoist');
    await tester.ensureVisible(send.last);
    await tester.pumpAndSettle();
    await tester.tap(send.last);
    await tester.pumpAndSettle();
    return result;
  }

  Future<void> tap(WidgetTester tester, Key key, [int index = 0]) async {
    final f = find.byKey(key).at(index);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  bool isSelected(WidgetTester tester, Key key, [int index = 0]) =>
      tester.widget<ChoiceChip>(find.byKey(key).at(index)).selected;

  Future<void> firstSend(String pageId, List<String> body) async {
    final r = await makeSync().execute(
      makeSync().planner.plan(markdown: body.join('\n')),
      pageId: pageId,
    );
    expect(r.createdCount, greaterThan(0));
  }

  group('re-capture of the same page', () {
    testWidgets('Update existing is the default and sends an update', (
      tester,
    ) async {
      await firstSend('page-1', ['errands:', '- Dog walk']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-1',
        lines: ['errands:', '- Dog walk | 07:00'],
        expectChoices: 1,
      );
      expect(r!.createdCount, 0);
      expect(r.updatedCount, 1);
      expect(client.updates.single.id, 'new-1');
      expect(client.created, hasLength(1));
    });

    testWidgets('flipping to Create new sends a create', (tester) async {
      await firstSend('page-1', ['errands:', '- Dog walk']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-1',
        lines: ['errands:', '- Dog walk'],
        expectChoices: 1,
        choose: () async {
          expect(isSelected(tester, updateKey), isTrue);
          await tap(tester, newKey);
          expect(isSelected(tester, newKey), isTrue);
        },
      );
      expect(r!.createdCount, 1);
      expect(r.updatedCount + r.unchangedCount, 0);
      expect(client.created.map((t) => t.content), ['Dog walk', 'Dog walk']);
    });

    testWidgets('a "+" line on a retry also offers both', (tester) async {
      await firstSend('page-1', ['errands:', '- Dog walk +']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-1',
        lines: ['errands:', '- Dog walk +'],
        expectChoices: 1,
        choose: () => tap(tester, newKey),
      );
      expect(r!.createdCount, 1);
    });
  });

  group('a different page matching a remembered (ledger) task', () {
    testWidgets('plain line: Update existing by default, sends an update', (
      tester,
    ) async {
      await firstSend('page-1', ['errands:', '- Dog walk']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-2',
        lines: ['errands:', '- Dog walk | 07:00'],
        expectChoices: 1,
      );
      expect(r!.createdCount, 0);
      expect(r.updatedCount, 1);
      expect(client.updates.single.id, 'new-1');
    });

    testWidgets('plain line: Create new sends a create', (tester) async {
      await firstSend('page-1', ['errands:', '- Dog walk']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-2',
        lines: ['errands:', '- Dog walk'],
        expectChoices: 1,
        choose: () => tap(tester, newKey),
      );
      expect(r!.createdCount, 1);
      expect(client.updates, isEmpty);
    });

    testWidgets('"+" line: Create new by default, Update existing on tap', (
      tester,
    ) async {
      await firstSend('page-1', ['errands:', '- Dog walk']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-2',
        lines: ['errands:', '- Dog walk +  | 07:00'],
        expectChoices: 1,
        choose: () async {
          expect(isSelected(tester, newKey), isTrue);
          await tap(tester, updateKey);
          expect(isSelected(tester, updateKey), isTrue);
        },
      );
      expect(r!.createdCount, 0);
      expect(r.updatedCount, 1);
      expect(client.updates.single.id, 'new-1');
    });

    testWidgets('"+" line left on Create new sends a create', (tester) async {
      await firstSend('page-1', ['errands:', '- Dog walk']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-2',
        lines: ['errands:', '- Dog walk +'],
        expectChoices: 1,
      );
      expect(r!.createdCount, 1);
      expect(client.created, hasLength(2));
    });

    testWidgets('a task completed in Todoist still offers both', (
      tester,
    ) async {
      await firstSend('page-1', ['errands:', '- Dog walk']);
      client.open.clear();
      client.completed['new-1'] = const TodoistTask(
        id: 'new-1',
        content: 'Dog walk',
        completed: true,
      );
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'page-2',
        lines: ['errands:', '- Dog walk', '- Buy milk'],
        expectChoices: 1,
        choose: () => tap(tester, newKey),
      );
      expect(r!.createdCount, 2);
      expect(client.reopenedIds, isEmpty);
    });
  });

  group('matched through the open Todoist tasks (not in the ledger)', () {
    for (final mode in ['empty ledger', 'no ledger']) {
      testWidgets('$mode: Update existing sends an update', (tester) async {
        client.open.add(const TodoistTask(id: 'live-1', content: 'Dog walk'));
        final r = await reviewAndSend(
          tester,
          sync: makeSync(withLedger: mode == 'empty ledger'),
          pageId: 'page-2',
          lines: ['errands:', '- Dog walk | 07:00'],
          expectChoices: 1,
        );
        expect(r!.createdCount, 0);
        expect(r.updatedCount, 1);
        expect(client.updates.single.id, 'live-1');
      });

      testWidgets('$mode: Create new sends a create', (tester) async {
        client.open.add(const TodoistTask(id: 'live-1', content: 'Dog walk'));
        final r = await reviewAndSend(
          tester,
          sync: makeSync(withLedger: mode == 'empty ledger'),
          pageId: 'page-2',
          lines: ['errands:', '- Dog walk'],
          expectChoices: 1,
          choose: () => tap(tester, newKey),
        );
        expect(r!.createdCount, 1);
        expect(client.updates, isEmpty);
        expect(client.created.single.content, 'Dog walk');
      });
    }
  });

  group('carry-over', () {
    testWidgets('kept with Update existing re-links, no create', (
      tester,
    ) async {
      await firstSend('yesterday', ['errands:', '- Pharmacy']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'today',
        lines: ['errands:', '- Buy milk'],
        expectChoices: 1,
        choose: () async {
          expect(isSelected(tester, updateKey), isTrue);
          await tap(tester, const ValueKey('plan-carry-include'));
        },
      );
      expect(r!.createdCount, 1, reason: 'Buy milk only');
      expect(client.created.map((t) => t.content), ['Pharmacy', 'Buy milk']);
      final entry = (await ledger.read()).firstWhere(
        (e) => e.todoistId == 'new-1',
      );
      expect(entry.pageId, 'today');
    });

    testWidgets('Create new adds a second copy (and keeps it)', (tester) async {
      await firstSend('yesterday', ['errands:', '- Pharmacy']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'today',
        lines: ['errands:', '- Buy milk'],
        expectChoices: 1,
        choose: () => tap(tester, newKey),
      );
      expect(r!.createdCount, 2);
      expect(client.created.map((t) => t.content), [
        'Pharmacy',
        'Buy milk',
        'Pharmacy',
      ]);
    });

    testWidgets('left unticked sends nothing for it', (tester) async {
      await firstSend('yesterday', ['errands:', '- Pharmacy']);
      final r = await reviewAndSend(
        tester,
        sync: makeSync(),
        pageId: 'today',
        lines: ['errands:', '- Buy milk'],
        expectChoices: 1,
      );
      expect(r!.createdCount, 1);
      expect(r.updatedCount + r.unchangedCount, 0);
    });
  });

  testWidgets('a first page with nothing to match shows no choice', (
    tester,
  ) async {
    final r = await reviewAndSend(
      tester,
      sync: makeSync(),
      pageId: 'page-1',
      lines: ['errands:', '- Dog walk'],
      expectChoices: 0,
    );
    expect(r!.createdCount, 1);
  });
}
