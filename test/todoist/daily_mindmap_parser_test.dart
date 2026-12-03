import 'package:flutter_test/flutter_test.dart';
import 'package:hue_memory/gemini/obsidian_canvas_from_gemini.dart';
import 'package:hue_memory/ocr/ocr_client.dart';
import 'package:hue_memory/todoist/daily_mindmap_parser.dart';
import 'package:hue_memory/todoist/daily_todoist_parser.dart';
import 'package:hue_memory/writers/canvas_writer.dart';

void main() {
  const parser = DailyMindmapParser();

  List<OcrRegion> nodes(Map<String, String> labels) => [
        for (final e in labels.entries)
          OcrRegion(
            id: e.key,
            text: e.value,
            confidence: 0.9,
            bbox: const [0.1, 0.1, 0.2, 0.08],
          ),
      ];

  List<CanvasEdge> links(List<(String, String)> pairs) => [
        for (var i = 0; i < pairs.length; i++)
          CanvasEdge(
            id: 'e$i',
            fromNode: pairs[i].$1,
            toNode: pairs[i].$2,
          ),
      ];

  test('date hub → branches → leaves become labeled Todoist creates', () {
    // Matches Mitch’s · daily ink: center date, section icons, task leaves.
    final result = parser.parse(
      regions: nodes({
        'hub': "20 Nov '26",
        'shopping': 'shopping',
        'blender': 'portable blender',
        'done': 'Done',
        'high': 'High',
        'hue': 'Hue',
        'audit': 'Audit audio logs',
        'paused': 'Paused',
        'play': 'Playbour',
        'events': 'Events',
        'walk': 'Deshan walk Sunday @ 07:30',
        'reminders': 'Reminders',
        'car': 'Book Car Service',
        'screen': 'prostate screening',
      }),
      edges: links([
        ('hub', 'shopping'),
        ('shopping', 'blender'),
        ('hub', 'done'),
        ('hub', 'high'),
        ('high', 'hue'),
        ('high', 'audit'),
        ('hub', 'paused'),
        ('paused', 'play'),
        ('hub', 'events'),
        ('events', 'walk'),
        ('hub', 'reminders'),
        ('reminders', 'car'),
        ('reminders', 'screen'),
      ]),
    );

    expect(result.hubDate, isNotNull);
    expect(result.hubDate!.year, 2026);
    expect(result.hubDate!.month, 11);
    expect(result.hubDate!.day, 20);

    expect(
      result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
      [
        'shopping:portable blender',
        'high:Hue',
        'high:Audit audio logs',
        'paused:Playbour',
        'events:Deshan walk',
        'reminders:Book Car Service',
        'reminders:prostate screening',
      ],
    );
    // "Sunday @ 07:30" is the due (the Sunday after the 20 Nov hub), never
    // sent with the "@".
    final walk = result.sync.creates.firstWhere((c) => c.content == 'Deshan walk');
    expect(walk.dueDate, DateTime(2026, 11, 22, 7, 30));
    expect(walk.dueHasTime, isTrue);
    expect(walk.dueString, '22 Nov 2026 at 07:30');
    expect(
      result.sync.creates.where((c) => c.content != 'Deshan walk').every((c) => !c.hasDue),
      isTrue,
    );
    expect(result.sync.done, isEmpty); // Done branch has no leaves
    expect(result.sync.creates.where((c) => c.label == 'high').first.priority, 4);
    expect(result.hasWork, isTrue);
    expect(result.structuredMarkdown, contains('**High:**'));
    expect(result.structuredMarkdown, contains('- portable blender'));
  });

  test('done branch leaves go to close-list, not creates', () {
    final result = parser.parse(
      regions: nodes({
        'hub': '2026-11-20',
        'done': 'done',
        'a': 'Ship release',
        'high': 'high',
        'b': 'New work',
      }),
      edges: links([
        ('hub', 'done'),
        ('done', 'a'),
        ('hub', 'high'),
        ('high', 'b'),
      ]),
    );
    expect(result.sync.done, ['Ship release']);
    expect(result.sync.creates.single.content, 'New work');
  });

  test('flat OCR dump without edges yields no invented tasks', () {
    final result = parser.parse(
      regions: nodes({
        'n1': "20 Nov '26",
        'n2': 'shopping',
        'n3': 'portable blender',
        'n4': 'High',
        'n5': 'Hue',
      }),
      edges: const [],
    );
    expect(result.hasWork, isFalse);
  });

  test('links from a task become nested subtasks (parentNodeId)', () {
    final result = parser.parse(
      regions: nodes({
        'hub': '2026-11-20',
        'high': 'High',
        'hue': 'Hue',
        'a': 'Wire subtasks',
        'b': 'Link shared nodes',
      }),
      edges: links([
        ('hub', 'high'),
        ('high', 'hue'),
        ('hue', 'a'),
        ('hue', 'b'),
      ]),
    );

    expect(result.sync.creates, hasLength(3));
    final root = result.sync.creates.first;
    expect(root.content, 'Hue');
    expect(root.nodeId, 'hue');
    expect(root.parentNodeId, isNull);
    // Nothing written next to the task: no due date (not the hub date).
    expect(root.dueDate, isNull);

    final subs = result.sync.creates.skip(1).toList();
    expect(subs.every((c) => c.parentNodeId == 'hue'), isTrue);
    expect(subs.map((c) => c.content).toList(), [
      'Wire subtasks',
      'Link shared nodes',
    ]);
  });

  test('multiple links to the same node keep one create + extra parents', () {
    final result = parser.parse(
      regions: nodes({
        'hub': '2026-11-20',
        'high': 'High',
        'shop': 'shopping',
        'a': 'Parent A',
        'b': 'Parent B',
        'shared': 'Shared follow-up',
      }),
      edges: links([
        ('hub', 'high'),
        ('hub', 'shop'),
        ('high', 'a'),
        ('shop', 'b'),
        ('a', 'shared'),
        ('b', 'shared'),
      ]),
    );

    final shared = result.sync.creates.where((c) => c.nodeId == 'shared');
    expect(shared, hasLength(1));
    expect(shared.single.parentNodeId, 'a');
    expect(shared.single.extraParentNodeIds, ['b']);
  });

  group('names off the day', () {
    // Gemini JSON shaped like a real hand-drawn daily: ink lines have no
    // arrowheads, so left-side branches come back pointing *at* the hub, one
    // box holds a heading plus its items, and one name has no tasks yet.
    const geminiDaily = '''
{"nodes":[
 {"id":"hub","type":"text","text":"Fri 27 Nov '26","x":0,"y":0},
 {"id":"b1","type":"text","text":"Deshan","x":300,"y":-200},
 {"id":"t1","type":"text","text":"Walk Sunday @ 07:30","x":520,"y":-260},
 {"id":"t2","type":"text","text":"Send braai list","x":520,"y":-160},
 {"id":"b2","type":"text","text":"Zoë","x":-300,"y":-200},
 {"id":"t3","type":"text","text":"Book piano lesson","x":-560,"y":-240},
 {"id":"b3","type":"text","text":"Shanolin","x":-300,"y":150},
 {"id":"t4","type":"text","text":"License Management","x":-560,"y":180},
 {"id":"b4","type":"text","text":"Errands\\n- Post office\\n- Pharmacy","x":300,"y":200},
 {"id":"b5","type":"text","text":"Thabo","x":0,"y":300},
 {"id":"b6","type":"text","text":"Notes","x":0,"y":-300},
 {"id":"t6","type":"text","text":"Long journal line","x":0,"y":-420}
],
"edges":[
 {"id":"e1","fromNode":"hub","fromSide":"right","toNode":"b1","toSide":"left"},
 {"id":"e2","fromNode":"b1","fromSide":"right","toNode":"t1","toSide":"left"},
 {"id":"e3","fromNode":"b1","fromSide":"right","toNode":"t2","toSide":"left"},
 {"id":"e4","fromNode":"b2","fromSide":"right","toNode":"hub","toSide":"left"},
 {"id":"e5","fromNode":"t3","fromSide":"right","toNode":"b2","toSide":"left"},
 {"id":"e6","fromNode":"b3","fromSide":"right","toNode":"hub","toSide":"left"},
 {"id":"e7","fromNode":"t4","fromSide":"right","toNode":"b3","toSide":"left"},
 {"id":"e8","fromNode":"hub","fromSide":"right","toNode":"b4","toSide":"left"},
 {"id":"e9","fromNode":"hub","fromSide":"bottom","toNode":"b5","toSide":"top"},
 {"id":"e10","fromNode":"b6","fromSide":"bottom","toNode":"hub","toSide":"top"},
 {"id":"e11","fromNode":"t6","fromSide":"bottom","toNode":"b6","toSide":"top"}
]}''';

    DailyMindmapParseResult parseGemini(String raw) {
      final draft = const ObsidianCanvasFromGemini(
        maxTextNodes: ObsidianCanvasFromGemini.diagramMaxTextNodes,
      ).parse(raw);
      return parser.parse(
        regions: draft.regions,
        edges: draft.edges,
        referenceDate: DateTime(2026, 11, 27),
      );
    }

    test('every name becomes a label; tasks keep their name', () {
      final result = parseGemini(geminiDaily);

      expect(result.hubDate, DateTime(2026, 11, 27));
      expect(result.sync.sectionLabels, [
        'deshan',
        'zoë',
        'shanolin',
        'errands',
        'thabo',
        'notes',
      ]);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        [
          'deshan:Walk',
          'deshan:Send braai list',
          'zoë:Book piano lesson',
          'shanolin:License Management',
          'errands:Post office',
          'errands:Pharmacy',
          'notes:Long journal line',
        ],
      );
      expect(result.sync.creates.every((c) => c.parentNodeId == null), isTrue);
      expect(
        result.sync.creates.first.dueDate,
        DateTime(2026, 11, 29, 7, 30),
      );
      expect(
        result.sync.creates.skip(1).every((c) => !c.hasDue),
        isTrue,
      );
    });

    test('every edge drawn inward still walks hub → name → task', () {
      final result = parser.parse(
        regions: nodes({
          'hub': "27 Nov '26",
          'a': 'Deshan',
          'a1': 'Walk Sunday',
          'a2': 'Braai',
          'b': 'Shanolin',
          'b1': 'Audit logs',
        }),
        edges: links([
          ('a1', 'a'),
          ('a2', 'a'),
          ('a', 'hub'),
          ('b1', 'b'),
          ('b', 'hub'),
        ]),
      );
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        ['deshan:Walk', 'deshan:Braai', 'shanolin:Audit logs'],
      );
    });

    test('undated hub with inward edges is found as the centre', () {
      final result = parser.parse(
        regions: nodes({
          'hub': 'Today',
          'a': 'Deshan',
          'a1': 'Walk',
          'a2': 'Braai',
          'a3': 'Call',
          'b': 'Zoë',
          'b1': 'Piano',
          'c': 'Thabo',
        }),
        edges: links([
          ('a1', 'a'),
          ('a2', 'a'),
          ('a3', 'a'),
          ('a', 'hub'),
          ('b1', 'b'),
          ('b', 'hub'),
          ('c', 'hub'),
        ]),
      );
      expect(result.sync.sectionLabels, ['deshan', 'zoë', 'thabo']);
      expect(result.sync.creates, hasLength(4));
    });

    test('undated single-branch drawing keeps the drawn root as hub', () {
      final result = parser.parse(
        regions: nodes({
          'hub': 'Today',
          'a': 'Deshan',
          'a1': 'Walk',
          'a2': 'Braai',
        }),
        edges: links([('hub', 'a'), ('a', 'a1'), ('a', 'a2')]),
      );
      expect(result.sync.sectionLabels, ['deshan']);
      expect(result.sync.creates.map((c) => c.content).toList(), [
        'Walk',
        'Braai',
      ]);
    });

    test('lines between two names do not nest one name under another', () {
      final result = parser.parse(
        regions: nodes({
          'hub': '2026-11-27',
          'a': 'Deshan',
          'a1': 'Walk',
          'b': 'Zoë',
          'b1': 'Piano',
        }),
        edges: links([
          ('hub', 'a'),
          ('hub', 'b'),
          ('a', 'b'),
          ('a', 'a1'),
          ('b', 'b1'),
        ]),
      );
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        ['deshan:Walk', 'zoë:Piano'],
      );
    });

    test('edges listed both ways do not duplicate tasks', () {
      final result = parser.parse(
        regions: nodes({'hub': '2026-11-27', 'a': 'Deshan', 'a1': 'Walk'}),
        edges: links([('hub', 'a'), ('a', 'hub'), ('a', 'a1'), ('a1', 'a')]),
      );
      expect(result.sync.creates.single.content, 'Walk');
      expect(result.sync.sectionLabels, ['deshan']);
    });

    test('icon, colon and inline-item names normalise to one label', () {
      final result = parser.parse(
        regions: nodes({
          'hub': '2026-11-27',
          'a': '🛒 Shopping:',
          'a1': 'Milk',
          'b': 'Thandiwé: call about lift club',
          'c': '**High**',
          'c1': 'Hue',
        }),
        edges: links([
          ('hub', 'a'),
          ('a', 'a1'),
          ('hub', 'b'),
          ('hub', 'c'),
          ('c', 'c1'),
        ]),
      );
      expect(result.sync.sectionLabels, ['shopping', 'thandiwé', 'high']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        ['shopping:Milk', 'thandiwé:call about lift club', 'high:Hue'],
      );
      expect(result.sync.creates.last.priority, 4);
    });

    test('a name with no tasks still counts as work (label only)', () {
      final result = parser.parse(
        regions: nodes({'hub': '2026-11-27', 'a': 'Thabo'}),
        edges: links([('hub', 'a')]),
      );
      expect(result.hasWork, isTrue);
      expect(result.sync.creates, isEmpty);
      expect(result.sync.sectionLabels, ['thabo']);
    });

    test('busy daily past the old 24-node cap keeps every name', () {
      final buffer = StringBuffer('{"nodes":[')
        ..write('{"id":"hub","type":"text","text":"27 Nov \'26"}');
      final edges = <String>[];
      for (var b = 1; b <= 8; b++) {
        buffer.write(',{"id":"b$b","type":"text","text":"Name $b"}');
        edges.add('{"fromNode":"hub","toNode":"b$b"}');
        for (var t = 1; t <= 3; t++) {
          buffer.write(',{"id":"b${b}t$t","type":"text","text":"Task $b.$t"}');
          edges.add('{"fromNode":"b$b","toNode":"b${b}t$t"}');
        }
      }
      buffer.write('],"edges":[${edges.join(',')}]}');

      final result = parseGemini(buffer.toString());
      expect(result.sync.sectionLabels, hasLength(8));
      expect(result.sync.creates, hasLength(24));
    });
  });

  group('icon-only nodes and edge labels (3 Dec mindmap)', () {
    test('3 Dec diagram: edge label High, calendar/pill/person icons, Events, Reminders',
        () {
      // Exact 3 Dec page layout:
      // - Hub date "03 Dec '26" connected to a calendar/table icon
      // - Arrow labelled "High" from calendar icon up to a pill (task-list icon)
      //   with 3 tasks: Permission email update, Audit Logs, Clover Adrian review
      // - Arrow from calendar icon to "Events" -> pair of person icons ->
      //   "Michael parents arriving @ 18:30"
      // - Down arrow from "03 Dec '26" to clock icon labelled "Reminders" with
      //   3 tasks: prostate test, car service, Add Ross b-day 11 April
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'cal': '📅',
          'pill': '📋',
          't1': 'Permission email update',
          't2': 'Audit Logs',
          't3': 'Clover Adrian review',
          'events': 'Events',
          'people': '👥',
          't4': 'Michael parents arriving @ 18:30',
          'reminders': '⏰ Reminders',
          't5': 'prostate test',
          't6': 'car service',
          't7': 'Add Ross b-day 11 April',
        }),
        edges: const [
          CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'cal'),
          CanvasEdge(id: 'e2', fromNode: 'cal', toNode: 'pill', label: 'High'),
          CanvasEdge(id: 'e3', fromNode: 'pill', toNode: 't1'),
          CanvasEdge(id: 'e4', fromNode: 'pill', toNode: 't2'),
          CanvasEdge(id: 'e5', fromNode: 'pill', toNode: 't3'),
          CanvasEdge(id: 'e6', fromNode: 'cal', toNode: 'events'),
          CanvasEdge(id: 'e7', fromNode: 'events', toNode: 'people'),
          CanvasEdge(id: 'e8', fromNode: 'people', toNode: 't4'),
          CanvasEdge(id: 'e9', fromNode: 'hub', toNode: 'reminders'),
          CanvasEdge(id: 'e10', fromNode: 'reminders', toNode: 't5'),
          CanvasEdge(id: 'e11', fromNode: 'reminders', toNode: 't6'),
          CanvasEdge(id: 'e12', fromNode: 'reminders', toNode: 't7'),
        ],
        referenceDate: DateTime(2026, 12, 3),
      );

      expect(result.hubDate, DateTime(2026, 12, 3));
      expect(result.sync.sectionLabels, ['high', 'events', 'reminders']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        [
          'high:Permission email update',
          'high:Audit Logs',
          'high:Clover Adrian review',
          'events:Michael parents arriving',
          'reminders:prostate test',
          'reminders:car service',
          'reminders:Add Ross b-day',
        ],
      );
      // Group names and icon-only nodes never become tasks.
      expect(
        result.sync.creates.map((c) => c.content.toLowerCase()),
        isNot(anyElement(isIn(['high', 'events', 'reminders', '📅', '📋', '👥']))),
      );
      // Every task stays a root task (icons do not demote children to subtasks).
      expect(result.sync.creates.every((c) => c.parentNodeId == null), isTrue);
      // Priority mapping still applies for the "high" edge label.
      final highTasks =
          result.sync.creates.where((c) => c.label == 'high').toList();
      expect(highTasks, hasLength(3));
      expect(highTasks.every((c) => c.priority == 4), isTrue);
      // "@ 18:30" resolves on the hub day (3 Dec 2026).
      final michael = result.sync.creates
          .firstWhere((c) => c.content == 'Michael parents arriving');
      expect(michael.dueDate, DateTime(2026, 12, 3, 18, 30));
      expect(michael.dueHasTime, isTrue);
    });

    test('Gemini JSON with edge label + bracketed icon nodes parses end-to-end',
        () {
      const geminiJson = '''
{"nodes":[
 {"id":"hub","type":"text","text":"03 Dec '26","x":0,"y":0},
 {"id":"cal","type":"text","text":"[calendar icon]","x":0,"y":-120},
 {"id":"pill","type":"text","text":"[task-list icon]","x":0,"y":-260},
 {"id":"t1","type":"text","text":"Permission email update","x":-220,"y":-360},
 {"id":"t2","type":"text","text":"Audit Logs","x":0,"y":-380},
 {"id":"t3","type":"text","text":"Clover Adrian review","x":220,"y":-360},
 {"id":"ev","type":"text","text":"Events","x":240,"y":-120},
 {"id":"ppl","type":"text","text":"[person icons]","x":400,"y":-120},
 {"id":"t4","type":"text","text":"Michael parents arriving @ 18:30","x":580,"y":-120},
 {"id":"rem","type":"text","text":"Reminders","x":0,"y":140},
 {"id":"t5","type":"text","text":"prostate test","x":-180,"y":260},
 {"id":"t6","type":"text","text":"car service","x":0,"y":280},
 {"id":"t7","type":"text","text":"Add Ross b-day 11 April","x":180,"y":260}
],
"edges":[
 {"id":"e1","fromNode":"cal","toNode":"hub"},
 {"id":"e2","fromNode":"pill","toNode":"cal","label":"High"},
 {"id":"e3","fromNode":"pill","toNode":"t1"},
 {"id":"e4","fromNode":"pill","toNode":"t2"},
 {"id":"e5","fromNode":"pill","toNode":"t3"},
 {"id":"e6","fromNode":"cal","toNode":"ev"},
 {"id":"e7","fromNode":"ev","toNode":"ppl"},
 {"id":"e8","fromNode":"ppl","toNode":"t4"},
 {"id":"e9","fromNode":"hub","toNode":"rem"},
 {"id":"e10","fromNode":"rem","toNode":"t5"},
 {"id":"e11","fromNode":"rem","toNode":"t6"},
 {"id":"e12","fromNode":"rem","toNode":"t7"}
]}''';

      final draft = const ObsidianCanvasFromGemini(
        maxTextNodes: ObsidianCanvasFromGemini.diagramMaxTextNodes,
      ).parse(geminiJson);
      final result = parser.parse(
        regions: draft.regions,
        edges: draft.edges,
        referenceDate: DateTime(2026, 12, 3),
      );

      expect(result.sync.sectionLabels, ['high', 'events', 'reminders']);
      expect(result.sync.creates, hasLength(7));
      expect(
        result.sync.creates.where((c) => c.label == 'high').every((c) => c.priority == 4),
        isTrue,
      );
      expect(result.sync.creates.every((c) => c.parentNodeId == null), isTrue);
    });

    test('text container node ("Calendar") wrapping High and Events does not turn them into tasks',
        () {
      // Even when Gemini labels the calendar icon with a plain word and turns
      // the "High" arrow label into its own node before the pill icon.
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'cal': 'Calendar',
          'high': 'High',
          'pill': '',
          't1': 'Permission email update',
          't2': 'Audit Logs',
          'events': 'Events',
          'people': '👥',
          't4': 'Michael parents arriving @ 18:30',
        }),
        edges: const [
          CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'cal'),
          CanvasEdge(id: 'e2', fromNode: 'cal', toNode: 'high'),
          CanvasEdge(id: 'e3', fromNode: 'high', toNode: 'pill'),
          CanvasEdge(id: 'e4', fromNode: 'pill', toNode: 't1'),
          CanvasEdge(id: 'e5', fromNode: 'pill', toNode: 't2'),
          CanvasEdge(id: 'e6', fromNode: 'cal', toNode: 'events'),
          CanvasEdge(id: 'e7', fromNode: 'events', toNode: 'people'),
          CanvasEdge(id: 'e8', fromNode: 'people', toNode: 't4'),
        ],
        referenceDate: DateTime(2026, 12, 3),
      );

      expect(result.sync.sectionLabels, ['high', 'events']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        [
          'high:Permission email update',
          'high:Audit Logs',
          'events:Michael parents arriving',
        ],
      );
      expect(result.sync.creates.every((c) => c.parentNodeId == null), isTrue);
    });

    test('edge label or icon-reached name with no tasks still becomes a label; heading with items still splits',
        () {
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'cal': '📅',
          'emptyPill': '📋',
          'solo': 'Thabo',
          'packed': 'Errands\n- Post office\n- Pharmacy',
        }),
        edges: const [
          CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'cal'),
          CanvasEdge(id: 'e2', fromNode: 'cal', toNode: 'emptyPill', label: 'High'),
          CanvasEdge(id: 'e3', fromNode: 'cal', toNode: 'solo'),
          CanvasEdge(id: 'e4', fromNode: 'cal', toNode: 'packed'),
        ],
      );

      expect(result.hasWork, isTrue);
      expect(result.sync.sectionLabels, ['high', 'thabo', 'errands']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        ['errands:Post office', 'errands:Pharmacy'],
      );
    });
  });

  group('labels are dynamic — no group name decides label vs task', () {
    // The 3 Dec graph shape with arbitrary group names substituted.
    DailyMindmapParseResult threeDec({
      required String edgeGroup,
      required String iconGroup,
      required String directGroup,
    }) {
      return parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'cal': '📅',
          'pill': '📋',
          'a1': 'Task A1',
          'a2': 'Task A2',
          'a3': 'Task A3',
          'grp': iconGroup,
          'people': '👥',
          'b1': 'Task B1 @ 18:30',
          'direct': directGroup,
          'c1': 'Task C1',
          'c2': 'Task C2',
          'c3': 'Task C3',
        }),
        edges: [
          const CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'cal'),
          CanvasEdge(
            id: 'e2',
            fromNode: 'cal',
            toNode: 'pill',
            label: edgeGroup,
          ),
          const CanvasEdge(id: 'e3', fromNode: 'pill', toNode: 'a1'),
          const CanvasEdge(id: 'e4', fromNode: 'pill', toNode: 'a2'),
          const CanvasEdge(id: 'e5', fromNode: 'pill', toNode: 'a3'),
          const CanvasEdge(id: 'e6', fromNode: 'cal', toNode: 'grp'),
          const CanvasEdge(id: 'e7', fromNode: 'grp', toNode: 'people'),
          const CanvasEdge(id: 'e8', fromNode: 'people', toNode: 'b1'),
          const CanvasEdge(id: 'e9', fromNode: 'hub', toNode: 'direct'),
          const CanvasEdge(id: 'e10', fromNode: 'direct', toNode: 'c1'),
          const CanvasEdge(id: 'e11', fromNode: 'direct', toNode: 'c2'),
          const CanvasEdge(id: 'e12', fromNode: 'direct', toNode: 'c3'),
        ],
        referenceDate: DateTime(2026, 12, 3),
      );
    }

    for (final names in const [
      ['High', 'Events', 'Reminders'],
      ['Errands', 'Waiting for', 'Ideas'],
      ['Ideas', 'Errands', 'Waiting for'],
      ['Events', 'High', 'Calendar'],
    ]) {
      test('${names[0]} / ${names[1]} / ${names[2]} each become a label', () {
        final result = threeDec(
          edgeGroup: names[0],
          iconGroup: names[1],
          directGroup: names[2],
        );
        final keys = [
          for (final n in names) DailyTodoistParser.normalizeSectionKey(n),
        ];
        expect(result.sync.sectionLabels, keys);
        expect(result.sync.creates, hasLength(7));
        expect(
          result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
          [
            '${keys[0]}:Task A1',
            '${keys[0]}:Task A2',
            '${keys[0]}:Task A3',
            '${keys[1]}:Task B1',
            '${keys[2]}:Task C1',
            '${keys[2]}:Task C2',
            '${keys[2]}:Task C3',
          ],
        );
        final contents = result.sync.creates.map((c) => c.content.toLowerCase());
        for (final n in names) {
          expect(contents, isNot(contains(n.toLowerCase())));
        }
        expect(result.sync.creates.every((c) => c.parentNodeId == null), isTrue);
      });
    }

    test('only high / medium / low carry a priority', () {
      final result = threeDec(
        edgeGroup: 'High',
        iconGroup: 'Errands',
        directGroup: 'Low',
      );
      int? priorityOf(String label) =>
          result.sync.creates.firstWhere((c) => c.label == label).priority;
      expect(priorityOf('high'), 4);
      expect(priorityOf('errands'), isNull);
      expect(priorityOf('low'), 2);
    });

    test('plain-word container over two groups is not itself a label', () {
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'cal': 'Calendar',
          'g1': 'Waiting for',
          'p1': '👥',
          't1': 'Alice reply',
          'g2': 'Ideas',
          'p2': '💡',
          't2': 'Try dark mode',
        }),
        edges: links([
          ('hub', 'cal'),
          ('cal', 'g1'),
          ('g1', 'p1'),
          ('p1', 't1'),
          ('cal', 'g2'),
          ('g2', 'p2'),
          ('p2', 't2'),
        ]),
        referenceDate: DateTime(2026, 12, 3),
      );
      expect(result.sync.sectionLabels, ['waiting for', 'ideas']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        ['waiting for:Alice reply', 'ideas:Try dark mode'],
      );
    });

    test('any plain name off the hub with written tasks is a label', () {
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'g': 'Calendar',
          't1': 'Dentist',
          'solo': '[Waiting for]',
        }),
        edges: links([('hub', 'g'), ('g', 't1'), ('hub', 'solo')]),
        referenceDate: DateTime(2026, 12, 3),
      );
      expect(result.sync.sectionLabels, ['calendar', 'waiting for']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        ['calendar:Dentist'],
      );
    });

    test('no aliases: Important, Notes, Event are their own labels', () {
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'a': 'Important',
          'a1': 'Call dentist',
          'b': 'Notes',
          'b1': 'Journal line',
          'c': 'Event',
          'c1': 'Braai',
          'd': 'Med',
          'd1': 'Refill',
        }),
        edges: links([
          ('hub', 'a'),
          ('a', 'a1'),
          ('hub', 'b'),
          ('b', 'b1'),
          ('hub', 'c'),
          ('c', 'c1'),
          ('hub', 'd'),
          ('d', 'd1'),
        ]),
        referenceDate: DateTime(2026, 12, 3),
      );
      expect(result.sync.sectionLabels, ['important', 'notes', 'event', 'med']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        [
          'important:Call dentist',
          'notes:Journal line',
          'event:Braai',
          'med:Refill',
        ],
      );
      expect(result.sync.creates.every((c) => c.priority == null), isTrue);
    });

    test('tasks carrying a drawn icon stay tasks; their parent stays the label',
        () {
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'cal': '📅',
          'pill': '📋',
          'bolt': 'bolt | 16:50',
          'rem': 'Reminders',
          'r1': 'Book Car Service',
          'r1i': '🔔',
          'r2': 'Screening',
          'r2i': '📅',
          'solo': 'Errands',
          'e1': 'Post office',
          'e1i': '✉️',
        }),
        edges: [
          const CanvasEdge(id: 'e1', fromNode: 'hub', toNode: 'cal'),
          const CanvasEdge(
            id: 'e2',
            fromNode: 'cal',
            toNode: 'pill',
            label: 'High',
          ),
          const CanvasEdge(id: 'e3', fromNode: 'pill', toNode: 'bolt'),
          ...links([
            ('hub', 'rem'),
            ('rem', 'r1'),
            ('r1', 'r1i'),
            ('rem', 'r2'),
            ('r2', 'r2i'),
            ('hub', 'solo'),
            ('solo', 'e1'),
            ('e1', 'e1i'),
          ]),
        ],
        referenceDate: DateTime(2026, 12, 3),
      );
      expect(result.sync.sectionLabels, ['high', 'reminders', 'errands']);
      expect(
        result.sync.creates.map((c) => '${c.label}:${c.content}').toList(),
        [
          'high:bolt',
          'reminders:Book Car Service',
          'reminders:Screening',
          'errands:Post office',
        ],
      );
    });

    test('a written name with one icon-led note is a task, not a wrapper', () {
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'g': 'Calendar',
          't': 'Dentist',
          'i': '📞',
          'note': 'ask about x-rays',
        }),
        edges: links([('hub', 'g'), ('g', 't'), ('t', 'i'), ('i', 'note')]),
        referenceDate: DateTime(2026, 12, 3),
      );
      expect(result.sync.sectionLabels, ['calendar']);
      expect(result.sync.creates.first.label, 'calendar');
      expect(result.sync.creates.first.content, 'Dentist');
    });

    test('done branch is still the close-list when reached via an icon', () {
      final result = parser.parse(
        regions: nodes({
          'hub': "03 Dec '26",
          'cal': '📅',
          'done': 'Done',
          'd1': 'Ship release',
          'g': 'Ideas',
          'i1': 'Try dark mode',
        }),
        edges: links([
          ('hub', 'cal'),
          ('cal', 'done'),
          ('done', 'd1'),
          ('cal', 'g'),
          ('g', 'i1'),
        ]),
        referenceDate: DateTime(2026, 12, 3),
      );
      expect(result.sync.done, ['Ship release']);
      expect(result.sync.sectionLabels, ['ideas']);
    });
  });
}
