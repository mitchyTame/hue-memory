import 'dart:convert';
import 'dart:math' as math;

import '../capture/title_suggestion.dart';
import '../ocr/ocr_client.dart';
import '../writers/canvas_writer.dart';
import 'gemini_client.dart';

/// Parsed Gemini diagram → Obsidian Canvas with center ink-ghost file node.
class GeminiCanvasDraft {
  const GeminiCanvasDraft({
    required this.textNodes,
    required this.edges,
    required this.regions,
    this.suggestedTitle = '',
  });

  final List<CanvasNode> textNodes;
  final List<CanvasEdge> edges;

  /// Label list for confirm UI (bbox optional / ring-derived).
  final List<OcrRegion> regions;
  final String suggestedTitle;
}

/// Build / validate Obsidian-shaped Canvas from Gemini Flash JSON.
class ObsidianCanvasFromGemini {
  const ObsidianCanvasFromGemini({this.maxTextNodes = defaultMaxTextNodes});

  /// Enhanced Bot Mode inbox canvases.
  static const int defaultMaxTextNodes = 24;

  /// △ diagrams and · daily mindmaps (hub + every name + every task).
  static const int diagramMaxTextNodes = 80;

  /// Text nodes beyond this are dropped (with their edges).
  final int maxTextNodes;

  /// Parse model JSON; commit injects the real photo file node path.
  ///
  /// [markDone] (· daily pages): a node flagged `"done": true` keeps that
  /// state as a leading `✓ ` in its text, so confirm edits and the Todoist
  /// planner both see it as ticked.
  ///
  /// Throws [GeminiException] (never raw [FormatException]) so UI / queue
  /// never surface SDK-style "line N, character M" as a mystery OCR failure.
  GeminiCanvasDraft parse(String raw, {bool markDone = false}) {
    final sliced = GeminiClient.stripFencesAndSliceJson(raw);
    if (sliced.trim().isEmpty) {
      throw const GeminiException(
        statusCode: 200,
        body: 'empty canvas json',
        userMessage:
            'Gemini diagram JSON was empty — retry or switch Flash model',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(sliced);
    } on FormatException catch (e) {
      // e.message often looks like "Unexpected character … line 502, character 7"
      // — that is the *JSON body* offset, not app.dart source.
      throw GeminiException(
        statusCode: 200,
        body: e.message,
        userMessage:
            'Gemini diagram JSON was invalid — retry or switch Flash model',
      );
    }
    if (decoded is! Map) {
      throw const GeminiException(
        statusCode: 200,
        body: 'canvas json not object',
        userMessage: 'Gemini diagram JSON must be an object',
      );
    }
    final map = Map<String, dynamic>.from(decoded);
    final nodesRaw = map['nodes'];
    final edgesRaw = map['edges'];
    if (nodesRaw is! List || nodesRaw.isEmpty) {
      throw const GeminiException(
        statusCode: 200,
        body: 'missing nodes',
        userMessage: 'Gemini diagram JSON needs a non-empty nodes list',
      );
    }

    final textNodes = <CanvasNode>[];
    final seen = <String>{};
    for (
      var i = 0;
      i < nodesRaw.length && textNodes.length < maxTextNodes;
      i++
    ) {
      final item = nodesRaw[i];
      if (item is! Map) continue;
      final type = '${item['type'] ?? 'text'}'.toLowerCase();
      // Skip any file nodes — app owns the ink-ghost photo.
      if (type == 'file') continue;
      var text = '${item['text'] ?? item['label'] ?? ''}'.trim();
      if (text.isEmpty) continue;
      if (markDone && _isDone(item) && !text.startsWith('✓')) {
        text = '✓ $text';
      }
      var id = '${item['id'] ?? 'n${textNodes.length + 1}'}'.trim();
      if (id.isEmpty || id == 'img' || id == 'ghost') {
        id = 'n${textNodes.length + 1}';
      }
      if (!seen.add(id)) {
        id = '${id}_${textNodes.length + 1}';
        seen.add(id);
      }
      // Keep Gemini x/y as-is — no ringLayout tidy (Obsidian owns arrange).
      textNodes.add(
        CanvasNode(
          id: id,
          type: 'text',
          text: text,
          x: item['x'] is num ? (item['x'] as num).round() : 0,
          y: item['y'] is num ? (item['y'] as num).round() : 0,
          width: _dim(item['width'], fallback: 200, min: 120, max: 420),
          height: _dim(item['height'], fallback: 80, min: 48, max: 280),
          color: item['color']?.toString(),
        ),
      );
    }
    if (textNodes.isEmpty) {
      throw const GeminiException(
        statusCode: 200,
        body: 'no text nodes',
        userMessage: 'Gemini diagram JSON had no usable text nodes',
      );
    }

    // Model edges only — photo-above shift is in CanvasWriter.buildDiagramCanvas.
    final connected = _parseEdges(edgesRaw, textNodes.map((n) => n.id).toSet());

    final regions = <OcrRegion>[
      for (var i = 0; i < textNodes.length; i++)
        OcrRegion(
          id: textNodes[i].id,
          text: textNodes[i].text ?? '',
          confidence: 0.85,
          bbox: _bboxHint(i, textNodes.length),
        ),
    ];

    // Hint only — confirm still requires Mitch's typed title. Sanitize so
    // image/markdown scraps never become a filename suggestion.
    final suggested = TitleSuggestion.sanitize(textNodes.first.text ?? '');

    return GeminiCanvasDraft(
      textNodes: textNodes,
      edges: connected,
      regions: regions,
      suggestedTitle: suggested,
    );
  }

  static bool _isDone(Map<dynamic, dynamic> item) {
    for (final key in const ['done', 'ticked', 'checked', 'struck', 'completed']) {
      final v = item[key];
      if (v == true || '$v'.toLowerCase() == 'true') return true;
    }
    return false;
  }

  /// Merge confirm label edits onto draft text nodes; keep geometry.
  static List<CanvasNode> applyLabelEdits({
    required List<CanvasNode> textNodes,
    required List<OcrRegion> edited,
  }) {
    final byId = {for (final r in edited) r.id: r.text};
    return [
      for (final n in textNodes)
        CanvasNode(
          id: n.id,
          type: n.type,
          text: byId.containsKey(n.id) ? byId[n.id] : n.text,
          x: n.x,
          y: n.y,
          width: n.width,
          height: n.height,
          color: n.color,
        ),
    ];
  }

  /// Hub-ring layout when the model returns ordered nodes without coords.
  static List<CanvasNode> ringLayout(List<CanvasNode> nodes) {
    if (nodes.isEmpty) return nodes;
    final hub = nodes.first;
    final placed = <CanvasNode>[
      CanvasNode(
        id: hub.id,
        type: 'text',
        text: hub.text,
        x: -hub.width ~/ 2,
        y: -hub.height ~/ 2,
        width: hub.width,
        height: hub.height,
        color: hub.color ?? '1',
      ),
    ];
    if (nodes.length == 1) return placed;

    const radius = 420.0;
    final spokes = nodes.length - 1;
    for (var i = 1; i < nodes.length; i++) {
      final n = nodes[i];
      final angle = -math.pi / 2 + (2 * math.pi * (i - 1) / spokes);
      final cx = (radius * math.cos(angle)).round();
      final cy = (radius * math.sin(angle)).round();
      placed.add(
        CanvasNode(
          id: n.id,
          type: 'text',
          text: n.text,
          x: cx - n.width ~/ 2,
          y: cy - n.height ~/ 2,
          width: n.width,
          height: n.height,
          color: n.color,
        ),
      );
    }
    return placed;
  }

  /// Ensure every non-hub text node is linked; add hub→orphan edges.
  static List<CanvasEdge> ensureConnected(
    List<CanvasNode> textNodes,
    List<CanvasEdge> edges,
  ) {
    if (textNodes.length < 2) return edges;
    final hubId = textNodes.first.id;
    final ids = textNodes.map((n) => n.id).toSet();
    final linked = <String>{hubId};
    for (final e in edges) {
      if (ids.contains(e.fromNode) && ids.contains(e.toNode)) {
        linked.add(e.fromNode);
        linked.add(e.toNode);
      }
    }
    final out = List<CanvasEdge>.from(edges);
    var i = out.length;
    for (final n in textNodes.skip(1)) {
      if (linked.contains(n.id)) continue;
      i++;
      out.add(
        CanvasEdge(
          id: 'e_hub_$i',
          fromNode: hubId,
          toNode: n.id,
        ),
      );
      linked.add(n.id);
    }
    if (out.isEmpty) {
      for (var k = 1; k < textNodes.length; k++) {
        out.add(
          CanvasEdge(
            id: 'e$k',
            fromNode: hubId,
            toNode: textNodes[k].id,
          ),
        );
      }
    }
    return out;
  }

  static List<CanvasEdge> _parseEdges(Object? edgesRaw, Set<String> ids) {
    final edges = <CanvasEdge>[];
    if (edgesRaw is! List) return edges;
    for (var i = 0; i < edgesRaw.length; i++) {
      final item = edgesRaw[i];
      if (item is! Map) continue;
      final from = '${item['fromNode'] ?? item['from'] ?? ''}'.trim();
      final to = '${item['toNode'] ?? item['to'] ?? ''}'.trim();
      if (from.isEmpty || to.isEmpty || from == to) continue;
      if (!ids.contains(from) || !ids.contains(to)) continue;
      final rawLabel = item['label']?.toString().trim();
      edges.add(
        CanvasEdge(
          id: '${item['id'] ?? 'e${i + 1}'}',
          fromNode: from,
          toNode: to,
          fromSide: item['fromSide']?.toString(),
          toSide: item['toSide']?.toString(),
          label: rawLabel == null || rawLabel.isEmpty ? null : rawLabel,
        ),
      );
    }
    return edges;
  }

  static int _dim(
    Object? v, {
    required int fallback,
    required int min,
    required int max,
  }) {
    if (v is num) {
      return v.round().clamp(min, max);
    }
    return fallback;
  }

  static List<double> _bboxHint(int index, int total) {
    final slot = index / math.max(1, total);
    return [0.12, 0.10 + slot * 0.7, 0.36, 0.08];
  }
}
