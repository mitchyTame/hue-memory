import '../ocr/ocr_client.dart';
import '../vault/daily_note_path.dart';
import '../writers/canvas_writer.dart';
import 'daily_todoist_parser.dart';
import 'task_text.dart';

/// One parsed daily mindmap: Todoist sync payload + optional hub date.
class DailyMindmapParseResult {
  const DailyMindmapParseResult({
    required this.sync,
    this.hubDate,
    this.structuredMarkdown = '',
  });

  final DailyTodoistParseResult sync;
  final DateTime? hubDate;

  /// Section markdown mirroring the tree (confirm / fallback / debug).
  final String structuredMarkdown;

  bool get hasWork => sync.hasWork;
}

/// Turns a · daily **mindmap** into Todoist creates / done.
///
/// Ink layout (same linking as △ canvas):
/// - Center hub: calendar day → due date on root tasks
/// - First ring: section headings / names → Todoist labels (created even
///   when nothing hangs off them yet)
/// - Next ring: tasks under a section
/// - Further links **from** a task → Todoist **subtasks** (`parent_id`)
/// - Extra links **to** an already-seen task node → same Todoist task
///   (recorded as [DailyTodoistCreate.extraParentNodeIds])
///
/// Hand-drawn lines have no arrowheads, so Gemini's `fromNode` / `toNode`
/// order is arbitrary (left-side branches often point *at* the hub). Edges
/// are therefore re-oriented outward from the hub by ring distance before
/// the tree is walked.
class DailyMindmapParser {
  const DailyMindmapParser();

  DailyMindmapParseResult parse({
    required List<OcrRegion> regions,
    List<CanvasEdge> edges = const [],
    DateTime? referenceDate,
  }) {
    final labels = <String, String>{};
    for (final r in regions) {
      labels[r.id] = r.text.trim();
    }
    final hasAnyText = labels.values.any((t) => t.isNotEmpty) ||
        edges.any((e) => (e.label ?? '').trim().isNotEmpty);
    if (labels.isEmpty || !hasAnyText) {
      return const DailyMindmapParseResult(sync: DailyTodoistParseResult());
    }

    final validEdges = <CanvasEdge>[
      for (final e in edges)
        if (labels.containsKey(e.fromNode) &&
            labels.containsKey(e.toNode) &&
            e.fromNode != e.toNode)
          e,
    ];

    final neighbours = <String, List<String>>{};
    void link(String a, String b) {
      final list = neighbours.putIfAbsent(a, () => []);
      if (!list.contains(b)) list.add(b);
    }

    final drawnChildren = <String, List<String>>{};
    final drawnIncoming = <String, List<String>>{};
    for (final e in validEdges) {
      link(e.fromNode, e.toNode);
      link(e.toNode, e.fromNode);
      drawnChildren.putIfAbsent(e.fromNode, () => []).add(e.toNode);
      drawnIncoming.putIfAbsent(e.toNode, () => []).add(e.fromNode);
    }

    final dates = <String, DateTime>{};
    for (final entry in labels.entries) {
      if (entry.value.isEmpty) continue;
      final d = DailyNoteDate.tryParseLoose(
        entry.value,
        reference: referenceDate,
      );
      if (d != null) dates[entry.key] = d;
    }

    final hubId = _pickHub(
      labels: labels,
      dates: dates,
      neighbours: neighbours,
      drawnChildren: drawnChildren,
      drawnIncoming: drawnIncoming,
    );
    if (hubId == null) {
      return const DailyMindmapParseResult(sync: DailyTodoistParseResult());
    }
    final hubDate = dates[hubId];
    // Only a task's own `| HH:MM` gives it a due date (on this day); tasks
    // with nothing written get none.
    final pageDate = hubDate ?? referenceDate;

    final ring = _ringDistances(hubId, neighbours);
    final children = <String, List<String>>{};
    final edgeLabels = <(String, String), String>{};
    for (final e in validEdges) {
      final df = ring[e.fromNode];
      final dt = ring[e.toNode];
      if (df == null || dt == null) continue;
      String from;
      String to;
      if (df < dt) {
        from = e.fromNode;
        to = e.toNode;
      } else if (dt < df) {
        from = e.toNode;
        to = e.fromNode;
      } else {
        // Same ring: a line between two section names (or hub-level noise)
        // is not a parent/child relation; deeper task↔task links keep the
        // drawn direction.
        if (df <= 1) continue;
        from = e.fromNode;
        to = e.toNode;
      }
      final edgeLabel = e.label?.trim();
      if (edgeLabel != null && edgeLabel.isNotEmpty) {
        edgeLabels.putIfAbsent((from, to), () => edgeLabel);
      }
      final kids = children.putIfAbsent(from, () => []);
      if (kids.contains(to)) continue;
      kids.add(to);
    }

    final creates = <DailyTodoistCreate>[];
    final done = <String>[];
    final sectionLabels = <String>[];
    final md = StringBuffer();
    final emitted = <String>{}; // node ids already queued as creates
    // nodeId → index in [creates] for attaching extra parents
    final createIndex = <String, int>{};

    final branches = children[hubId] ?? const <String>[];
    if (branches.isEmpty) {
      return DailyMindmapParseResult(
        sync: const DailyTodoistParseResult(),
        hubDate: hubDate,
      );
    }

    final visitedHubConnectors = <String>{hubId};
    final iconTrail = <String>{};

    void emitInlineItems({
      required String branchId,
      required List<String> items,
      required String label,
      required int? priority,
    }) {
      for (var i = 0; i < items.length; i++) {
        final item = TaskText.withoutMarks(items[i]);
        if (item.isEmpty) continue;
        if (TaskText.isTicked(items[i])) {
          done.add(item);
          md.writeln('- [x] $item');
          continue;
        }
        md.writeln('- $item');
        creates.add(
          DailyTodoistParser.taskFromText(
            text: item,
            label: label,
            priority: priority,
            nodeId: '$branchId#${i + 1}',
            pageDate: pageDate,
            pageDateIsHub: hubDate != null,
          ),
        );
      }
    }

    late void Function({
      required String? fromNodeId,
      required String nodeId,
      required String? parentTaskNodeId,
      required String sectionLabel,
      required int? priority,
      required int depth,
    }) emitTaskTree;

    late void Function({
      required String branchId,
      required ({String heading, List<String> items}) split,
    }) emitSectionNode;

    void emitEdgeLabelledSection({
      required String edgeLabel,
      required String targetNodeId,
    }) {
      final action = _classifyGroup(edgeLabel);
      if (action.isSkip) return;

      final targetText = labels[targetNodeId] ?? '';
      final targetIsIcon = isIconOnly(targetText);
      final targetKids = children[targetNodeId] ?? const <String>[];

      if (action.isDone) {
        if (targetIsIcon) {
          if (targetKids.isEmpty) return;
          if (md.isNotEmpty) md.writeln();
          md.writeln('**Done:**');
          for (final leafId in targetKids) {
            _collectDoneLeaves(
              id: leafId,
              children: children,
              labels: labels,
              done: done,
              md: md,
            );
          }
        } else {
          if (md.isNotEmpty) md.writeln();
          md.writeln('**Done:**');
          _collectDoneLeaves(
            id: targetNodeId,
            children: children,
            labels: labels,
            done: done,
            md: md,
          );
        }
        return;
      }

      final label = action.label!;
      if (!sectionLabels.contains(label)) sectionLabels.add(label);
      final priority =
          action.priority ?? DailyTodoistParser.priorityForLabel(label);
      if (md.isNotEmpty) md.writeln();
      md.writeln('**${edgeLabel.trim()}:**');

      if (targetIsIcon) {
        for (final taskId in targetKids) {
          emitTaskTree(
            fromNodeId: targetNodeId,
            nodeId: taskId,
            parentTaskNodeId: null,
            sectionLabel: label,
            priority: priority,
            depth: 0,
          );
        }
        return;
      }

      final targetSplit = splitBranchText(targetText);
      if (_classifyGroup(targetSplit.heading).label == label) {
        emitInlineItems(
          branchId: targetNodeId,
          items: targetSplit.items,
          label: label,
          priority: priority,
        );
        for (final taskId in targetKids) {
          emitTaskTree(
            fromNodeId: targetNodeId,
            nodeId: taskId,
            parentTaskNodeId: null,
            sectionLabel: label,
            priority: priority,
            depth: 0,
          );
        }
        return;
      }

      emitTaskTree(
        fromNodeId: null,
        nodeId: targetNodeId,
        parentTaskNodeId: null,
        sectionLabel: label,
        priority: priority,
        depth: 0,
      );
    }

    emitSectionNode = ({
      required String branchId,
      required ({String heading, List<String> items}) split,
    }) {
      if (split.heading.isEmpty) return;
      final action = _classifyGroup(split.heading);
      if (action.isSkip) return;

      final kids = children[branchId] ?? const <String>[];

      if (action.isDone) {
        if (kids.isEmpty && split.items.isEmpty) return;
        if (md.isNotEmpty) md.writeln();
        md.writeln('**Done:**');
        for (final item in split.items) {
          final text = TaskText.withoutMarks(item);
          if (text.isEmpty) continue;
          done.add(text);
          md.writeln('- $text');
        }
        for (final leafId in kids) {
          _collectDoneLeaves(
            id: leafId,
            children: children,
            labels: labels,
            done: done,
            md: md,
          );
        }
        return;
      }

      final label = action.label!;
      if (!sectionLabels.contains(label)) sectionLabels.add(label);
      final priority =
          action.priority ?? DailyTodoistParser.priorityForLabel(label);
      if (md.isNotEmpty) md.writeln();
      md.writeln('**${split.heading.trim()}:**');

      emitInlineItems(
        branchId: branchId,
        items: split.items,
        label: label,
        priority: priority,
      );

      for (final taskId in kids) {
        emitTaskTree(
          fromNodeId: branchId,
          nodeId: taskId,
          parentTaskNodeId: null,
          sectionLabel: label,
          priority: priority,
          depth: 0,
        );
      }
    };

    emitTaskTree = ({
      required String? fromNodeId,
      required String nodeId,
      required String? parentTaskNodeId,
      required String sectionLabel,
      required int? priority,
      required int depth,
    }) {
      if (fromNodeId != null) {
        final incomingLabel = edgeLabels[(fromNodeId, nodeId)];
        if (incomingLabel != null && !isIconOnly(incomingLabel)) {
          emitEdgeLabelledSection(
            edgeLabel: incomingLabel,
            targetNodeId: nodeId,
          );
          return;
        }
      }

      final text = labels[nodeId]?.trim() ?? '';
      final kids = children[nodeId] ?? const <String>[];

      if (isIconOnly(text)) {
        if (!iconTrail.add(nodeId)) return;
        for (final childId in kids) {
          emitTaskTree(
            fromNodeId: nodeId,
            nodeId: childId,
            parentTaskNodeId: parentTaskNodeId,
            sectionLabel: sectionLabel,
            priority: priority,
            depth: depth,
          );
        }
        iconTrail.remove(nodeId);
        return;
      }

      if (emitted.contains(nodeId)) {
        // Extra link into an already-emitted task (multi-parent mindmap).
        if (parentTaskNodeId != null) {
          final idx = createIndex[nodeId];
          if (idx != null) {
            final existing = creates[idx];
            if (existing.parentNodeId != parentTaskNodeId &&
                !existing.extraParentNodeIds.contains(parentTaskNodeId)) {
              creates[idx] = existing.copyWith(
                extraParentNodeIds: [
                  ...existing.extraParentNodeIds,
                  parentTaskNodeId,
                ],
              );
            }
          }
        }
        return;
      }

      emitted.add(nodeId);
      final indent = '  ' * depth;
      final clean = TaskText.withoutMarks(text);
      final ticked = TaskText.isTicked(text) && clean.isNotEmpty;
      // Ticked off on paper: close the existing task instead of creating it;
      // anything hanging off it stays a task of the section.
      if (ticked) {
        done.add(TaskText.splitNewMarker(clean).text);
        md.writeln('$indent- [x] $clean');
      } else {
        md.writeln('$indent- $clean');
        creates.add(
          DailyTodoistParser.taskFromText(
            text: clean.isEmpty ? text : clean,
            label: sectionLabel,
            priority: parentTaskNodeId == null ? priority : null,
            nodeId: nodeId,
            parentNodeId: parentTaskNodeId,
            pageDate: pageDate,
            pageDateIsHub: hubDate != null,
          ),
        );
        createIndex[nodeId] = creates.length - 1;
      }

      for (final childId in kids) {
        emitTaskTree(
          fromNodeId: nodeId,
          nodeId: childId,
          parentTaskNodeId: ticked ? parentTaskNodeId : nodeId,
          sectionLabel: sectionLabel,
          priority: priority,
          depth: depth + 1,
        );
      }
    };

    void walkHubChildren(String parentId) {
      final kids = children[parentId] ?? const <String>[];
      for (final childId in kids) {
        final incomingLabel = edgeLabels[(parentId, childId)];
        if (incomingLabel != null && !isIconOnly(incomingLabel)) {
          emitEdgeLabelledSection(
            edgeLabel: incomingLabel,
            targetNodeId: childId,
          );
          continue;
        }
        final childText = labels[childId] ?? '';
        if (isIconOnly(childText)) {
          if (visitedHubConnectors.add(childId)) {
            walkHubChildren(childId);
          }
          continue;
        }
        final split = splitBranchText(childText);
        if (split.heading.isEmpty) continue;
        final grandkids = children[childId] ?? const <String>[];
        if (split.items.isEmpty &&
            grandkids.isNotEmpty &&
            _wrappedGroupCount(
                  nodeId: childId,
                  children: children,
                  labels: labels,
                  edgeLabels: edgeLabels,
                  visiting: <String>{},
                ) >=
                2) {
          if (visitedHubConnectors.add(childId)) {
            walkHubChildren(childId);
          }
          continue;
        }
        emitSectionNode(branchId: childId, split: split);
      }
    }

    walkHubChildren(hubId);

    return DailyMindmapParseResult(
      sync: DailyTodoistParseResult(
        creates: creates,
        done: done,
        sectionLabels: sectionLabels,
      ),
      hubDate: hubDate,
      structuredMarkdown: md.toString().trimRight(),
    );
  }

  static final RegExp _hasWordChar = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final RegExp _bracketedIcon = RegExp(
    r'^[\[(]\s*[^\])]*\b(?:icons?|symbols?|emoji|pill|ellipse|glyph|sketch|drawing|badge)\b[^\])]*[\])]$',
    caseSensitive: false,
  );
  /// True when a mindmap node holds only a drawn icon / emoji / empty shape
  /// (or a bracketed icon placeholder such as `[calendar icon]`) rather than
  /// written words.
  static bool isIconOnly(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return true;
    if (_bracketedIcon.hasMatch(t)) return true;
    final stripped = DailyTodoistParser.normalizeSectionKey(t);
    return stripped.isEmpty || !_hasWordChar.hasMatch(stripped);
  }

  static final RegExp _wrappingBrackets = RegExp(r'^[\[(]\s*(.*?)\s*[\])]$');

  /// Group name as written, without wrapping `[ ]` / `( )`.
  static String _stripBrackets(String raw) {
    var t = raw.trim();
    while (true) {
      final m = _wrappingBrackets.firstMatch(t);
      if (m == null) return t;
      t = m.group(1)!.trim();
    }
  }

  /// A group's Todoist label comes from its own text (lowercased, icons and
  /// brackets stripped) whatever it is called. Only `done` / journal noise
  /// are special, and only high / medium / low carry a priority.
  static DailySectionAction _classifyGroup(String rawName) =>
      DailyTodoistParser.classifySection(_stripBrackets(rawName));

  /// How many groups [nodeId] wraps when it only connects groups, else 0.
  /// A group is a child named by an edge label, or a written name whose items
  /// hang off drawn icons that lead on to written items. A wrapper needs at
  /// least two groups: one written box with one icon beside it is a task
  /// with a drawn annotation, not a group, and its parent stays the label.
  /// Purely structural: no name is ever compared against a list.
  static int _wrappedGroupCount({
    required String nodeId,
    required Map<String, List<String>> children,
    required Map<String, String> labels,
    required Map<(String, String), String> edgeLabels,
    required Set<String> visiting,
  }) {
    if (!visiting.add(nodeId)) return 0;
    final kids = children[nodeId] ?? const <String>[];
    var groups = 0;
    for (final k in kids) {
      final edgeLabel = edgeLabels[(nodeId, k)];
      if (edgeLabel != null && !isIconOnly(edgeLabel)) {
        groups++;
        continue;
      }
      final text = labels[k] ?? '';
      if (isIconOnly(text)) {
        final inner = _wrappedGroupCount(
          nodeId: k,
          children: children,
          labels: labels,
          edgeLabels: edgeLabels,
          visiting: visiting,
        );
        if (inner == 0) {
          groups = 0;
          break;
        }
        groups += inner;
        continue;
      }
      final grand = children[k] ?? const <String>[];
      final isGroup = grand.isNotEmpty &&
          grand.every(
            (g) =>
                isIconOnly(labels[g] ?? '') &&
                _leadsToWriting(g, children, labels, <String>{}),
          );
      if (!isGroup) {
        groups = 0;
        break;
      }
      groups++;
    }
    visiting.remove(nodeId);
    return groups;
  }

  static bool _leadsToWriting(
    String id,
    Map<String, List<String>> children,
    Map<String, String> labels,
    Set<String> seen,
  ) {
    if (!seen.add(id)) return false;
    for (final k in children[id] ?? const <String>[]) {
      final text = labels[k] ?? '';
      if (!isIconOnly(text) || _leadsToWriting(k, children, labels, seen)) {
        return true;
      }
    }
    return false;
  }

  /// A branch node may hold just a name (`Deshan`), a heading with its items
  /// written inside the same box (`Errands\n- Post office\n- Pharmacy`), or
  /// an inline `Shopping: milk`.
  static ({String heading, List<String> items}) splitBranchText(String raw) {
    final lines = raw
        .split(RegExp(r'[\r\n]+'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return (heading: '', items: const <String>[]);

    var heading = lines.first;
    final items = <String>[
      for (final l in lines.skip(1))
        if (DailyTodoistParser.cleanItemLine(l).isNotEmpty)
          DailyTodoistParser.cleanItemLine(l),
    ];

    if (items.isEmpty) {
      final inline = DailyTodoistParser.inlineSectionLine.firstMatch(heading);
      if (inline != null) {
        final rest = heading.substring(inline.group(0)!.length - 1).trim();
        final item = DailyTodoistParser.cleanItemLine(rest);
        heading = inline.group(1)!.trim();
        if (item.isNotEmpty) items.add(item);
      }
    }
    return (heading: heading, items: items);
  }

  static void _collectDoneLeaves({
    required String id,
    required Map<String, List<String>> children,
    required Map<String, String> labels,
    required List<String> done,
    required StringBuffer md,
    Set<String>? visited,
  }) {
    final seen = visited ?? <String>{};
    if (!seen.add(id)) return;
    final text = labels[id]?.trim() ?? '';
    final kids = children[id];
    if (kids == null || kids.isEmpty) {
      if (isIconOnly(text)) return;
      final clean = TaskText.withoutMarks(text);
      final item = clean.isEmpty ? text : clean;
      done.add(item);
      md.writeln('- $item');
      return;
    }
    for (final child in kids) {
      _collectDoneLeaves(
        id: child,
        children: children,
        labels: labels,
        done: done,
        md: md,
        visited: seen,
      );
    }
  }

  /// Hub choice, in order:
  /// 1. A node that reads as a date (most links wins — a dated task leaf
  ///    has one).
  /// 2. The drawn root with most children, when following the drawn
  ///    direction from it reaches its whole cluster (consistently drawn).
  /// 3. The centre of the largest cluster ignoring direction.
  static String? _pickHub({
    required Map<String, String> labels,
    required Map<String, DateTime> dates,
    required Map<String, List<String>> neighbours,
    required Map<String, List<String>> drawnChildren,
    required Map<String, List<String>> drawnIncoming,
  }) {
    if (labels.isEmpty) return null;
    final order = labels.keys.toList();
    int degree(String id) => neighbours[id]?.length ?? 0;
    bool isRoot(String id) => !(drawnIncoming[id]?.isNotEmpty ?? false);

    if (dates.isNotEmpty) {
      final ids = dates.keys.toList()
        ..sort((a, b) {
          final byDegree = degree(b).compareTo(degree(a));
          if (byDegree != 0) return byDegree;
          final byRoot = (isRoot(b) ? 1 : 0).compareTo(isRoot(a) ? 1 : 0);
          if (byRoot != 0) return byRoot;
          return order.indexOf(a).compareTo(order.indexOf(b));
        });
      return ids.first;
    }

    if (neighbours.isEmpty) return order.first;

    final roots =
        order
            .where(
              (id) => isRoot(id) && (drawnChildren[id]?.isNotEmpty ?? false),
            )
            .toList()
          ..sort((a, b) {
            final ca = drawnChildren[a]?.length ?? 0;
            final cb = drawnChildren[b]?.length ?? 0;
            if (ca != cb) return cb.compareTo(ca);
            return a.compareTo(b);
          });
    if (roots.isNotEmpty) {
      final candidate = roots.first;
      final reach = _reachable(candidate, drawnChildren);
      final cluster = _ringDistances(candidate, neighbours);
      if (reach.length == cluster.length) return candidate;
    }

    // Largest cluster, then the node with the smallest eccentricity in it.
    final seen = <String>{};
    Map<String, int>? largest;
    for (final id in order) {
      if (seen.contains(id) || !neighbours.containsKey(id)) continue;
      final cluster = _ringDistances(id, neighbours);
      seen.addAll(cluster.keys);
      if (largest == null || cluster.length > largest.length) {
        largest = cluster;
      }
    }
    if (largest == null) return order.first;

    String? best;
    var bestEcc = 1 << 30;
    for (final id in order) {
      if (!largest.containsKey(id)) continue;
      final ecc = _ringDistances(
        id,
        neighbours,
      ).values.fold<int>(0, (m, v) => v > m ? v : m);
      if (best == null ||
          ecc < bestEcc ||
          (ecc == bestEcc && degree(id) > degree(best))) {
        best = id;
        bestEcc = ecc;
      }
    }
    return best;
  }

  /// Breadth-first ring distance from [start], ignoring edge direction.
  static Map<String, int> _ringDistances(
    String start,
    Map<String, List<String>> neighbours,
  ) {
    final dist = <String, int>{start: 0};
    final queue = <String>[start];
    for (var i = 0; i < queue.length; i++) {
      final id = queue[i];
      final d = dist[id]!;
      for (final n in neighbours[id] ?? const <String>[]) {
        if (dist.containsKey(n)) continue;
        dist[n] = d + 1;
        queue.add(n);
      }
    }
    return dist;
  }

  static Set<String> _reachable(
    String start,
    Map<String, List<String>> children,
  ) {
    final seen = <String>{start};
    final stack = <String>[start];
    while (stack.isNotEmpty) {
      final id = stack.removeLast();
      for (final c in children[id] ?? const <String>[]) {
        if (seen.add(c)) stack.add(c);
      }
    }
    return seen;
  }
}
