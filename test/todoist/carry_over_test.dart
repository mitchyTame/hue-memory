import 'package:flutter_test/flutter_test.dart';
import 'package:hue_memory/todoist/daily_todoist_plan.dart';
import 'package:hue_memory/todoist/daily_todoist_sync.dart';
import 'package:hue_memory/todoist/ledger_linker.dart';
import 'package:hue_memory/todoist/todoist_client.dart';
import 'package:hue_memory/todoist/todoist_ledger.dart';
import 'package:hue_memory/todoist/todoist_retry.dart';
import 'package:hue_memory/todoist/unmatched_done_store.dart';

import 'fake_todoist_client.dart';

void main() {
  late ScriptedTodoistClient client;
  late MemoryTodoistLedgerStore ledger;
  late DailyTodoistSync sync;
  var now = DateTime(2026, 11, 26, 9);

  setUp(() {
    now = DateTime(2026, 11, 26, 9);
    client = ScriptedTodoistClient();
    ledger = MemoryTodoistLedgerStore();
    sync = DailyTodoistSync(
      client: client,
      unmatchedStore: MemoryUnmatchedDoneStore(),
      retryStore: MemoryTodoistRetryStore(),
      ledgerStore: ledger,
      clock: () => now,
    );
  });

  DailyTodoistPlan page(String body) =>
      sync.planner.plan(markdown: 'errands:\n$body');

  Future<DailyTodoistPlan> review(String body, String pageId) =>
      sync.linkPlan(page(body), pageId: pageId, includeLive: true);

  Future<void> yesterday() async {
    await sync.execute(
      page('- Pharmacy\n- Post office\n'),
      pageId: 'yesterday',
    );
  }

  test('open tasks of the last page are offered, unchecked', () async {
    await yesterday();
    now = DateTime(2026, 11, 27, 9);
    final plan = await review('- Buy milk\n', 'today');
    expect(plan.carry.map((c) => c.content), ['Pharmacy', 'Post office']);
    expect(plan.carry.every((c) => !c.included), isTrue);
    expect(plan.includedCount, 1);
    expect(plan.effectiveCreates.map((c) => c.content), ['Buy milk']);
  });

  test('a kept carry-over links to the existing task, nothing is created',
      () async {
    await yesterday();
    final before = client.created.length;
    now = DateTime(2026, 11, 27, 9);
    final plan = (await review('- Buy milk\n', 'today')).setCarryIncluded(0, true);
    expect(plan.keptCarryCount, 1);
    final sent = plan.effectiveCreates;
    expect(sent.map((c) => c.updateTodoistId), [null, 'new-1']);

    final r = await sync.execute(plan, pageId: 'today');
    expect(client.created.length, before + 1);
    expect(client.created.last.content, 'Buy milk');
    expect(r.createdCount, 1);
    expect(client.updates, isEmpty, reason: 'unchanged task is not re-sent');

    // Pinned to today's page: the next page carries it from there, and the
    // dropped one stays with yesterday's.
    final entries = await ledger.read();
    expect(entries.firstWhere((e) => e.todoistId == 'new-1').pageId, 'today');
    expect(entries.firstWhere((e) => e.todoistId == 'new-2').pageId, 'yesterday');
  });

  test('a dropped carry-over is never sent', () async {
    await yesterday();
    now = DateTime(2026, 11, 27, 9);
    final plan = await review('- Buy milk\n', 'today');
    await sync.execute(plan, pageId: 'today');
    expect(client.created.map((t) => t.content), [
      'Pharmacy',
      'Post office',
      'Buy milk',
    ]);
  });

  test('a carry-over written again on today\'s page is that item, not two',
      () async {
    await yesterday();
    now = DateTime(2026, 11, 27, 9);
    final plan = await review('- Pharmacy\n- Buy milk\n', 'today');
    expect(plan.carry.map((c) => c.content), ['Post office']);
    expect(plan.creates.first.isUpdate, isTrue);
  });

  test('a ticked carry-over closes the task and is not offered', () async {
    await yesterday();
    now = DateTime(2026, 11, 27, 9);
    final plan = await review('- ✓ Pharmacy\n- Buy milk\n', 'today');
    expect(plan.carry.map((c) => c.content), ['Post office']);
    expect(plan.done.single.match?.todoistId, 'new-1');
    await sync.execute(plan, pageId: 'today');
    expect(client.closedIds, ['new-1']);
  });

  test('carry-overs completed or deleted in Todoist are dropped', () async {
    await yesterday();
    client.completed['new-1'] =
        const TodoistTask(id: 'new-1', content: 'Pharmacy', completed: true);
    client.deletedIds.add('new-2');
    now = DateTime(2026, 11, 27, 9);
    final plan = await review('- Buy milk\n', 'today');
    expect(plan.carry, isEmpty);
  });

  test('only the most recent earlier page carries over', () async {
    await yesterday();
    now = DateTime(2026, 11, 27, 9);
    await sync.execute(page('- Gym\n'), pageId: 'middle');
    now = DateTime(2026, 11, 28, 9);
    final plan = await review('- Buy milk\n', 'today');
    expect(plan.carry.map((c) => c.content), ['Gym']);
  });

  test('the page being reviewed is never its own carry-over', () async {
    await yesterday();
    final plan = await review('- Pharmacy\n', 'yesterday');
    expect(plan.carry, isEmpty);
  });

  test('nothing is offered with an empty ledger', () {
    expect(LedgerLinker.carryOver(const []), isEmpty);
  });

  test('carry-over items are listed in the plan\'s linked ids', () async {
    await yesterday();
    now = DateTime(2026, 11, 27, 9);
    final plan = await review('- Buy milk\n', 'today');
    expect(plan.linkedTodoistIds, containsAll(['new-1', 'new-2']));
  });
}
