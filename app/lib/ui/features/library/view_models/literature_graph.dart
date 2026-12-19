import 'dart:math' as math;
import 'dart:ui';

import '../../../../domain/models/library_models.dart';
import 'library_citations.dart';

/// One edge per pair. Arrows are independent, and a manual link can coexist
/// with either or both citation directions.
typedef LiteratureEdge = ({
  int from,
  int to,
  bool forward,
  bool reverse,
  bool manual,
});

class LiteratureGraph {
  LiteratureGraph({
    required LiteratureItem root,
    required LiteratureItem? Function(String) lookup,
    required LibraryCitations citations,
    required Iterable<DocLinkModel> links,
  }) {
    final manual = <String, Set<String>>{};
    for (final link in links) {
      (manual[link.srcItemId] ??= {}).add(link.dstItemId);
      (manual[link.dstItemId] ??= {}).add(link.srcItemId);
    }

    // The growing list is a breadth-first queue. Index a node as soon as it
    // is discovered, so cycles, diamonds and very deep chains are safe.
    final indices = {root.id: 0};
    nodes.add(root);
    degree.add(0);
    for (var i = 0; i < nodes.length; i++) {
      final id = nodes[i].id;
      final outgoing = citations.references(id);
      final incoming = citations.citedBy(id);
      final ids = {...outgoing.keys, ...incoming.keys, ...?manual[id]};
      // Keep the layout stable even if PDF batches arrive in a different order.
      final adjacent =
          ids
              .map(lookup)
              .whereType<LiteratureItem>()
              .where((item) => !item.deleted)
              .toList()
            ..sort((a, b) {
              final order = a.title.compareTo(b.title);
              return order != 0 ? order : a.id.compareTo(b.id);
            });
      for (final item in adjacent) {
        final neighbor = item.id;
        var j = indices[neighbor];
        if (j == null) {
          j = nodes.length;
          indices[neighbor] = j;
          nodes.add(item);
          degree.add(0);
          _parent.add(i);
          _depth.add(_depth[i] + 1);
        }
        // The walk reaches each pair from both sides. Keep both citation
        // directions on the first visit and skip self-links.
        if (j <= i) continue;
        edges.add((
          from: i,
          to: j,
          forward: outgoing.containsKey(neighbor),
          reverse: incoming.containsKey(neighbor),
          manual: manual[id]?.contains(neighbor) ?? false,
        ));
        degree[i]++;
        degree[j]++;
      }
    }
  }

  final nodes = <LiteratureItem>[];
  final edges = <LiteratureEdge>[];
  final degree = <int>[];
  final _parent = [0];
  final _depth = [0];

  /// Keep siblings together on concentric rings. Rotate each ring to align
  /// children with their parents without a continuous physics simulation.
  List<Offset> layout() {
    final points = [Offset.zero];
    final hasCrossLinks = edges.length >= nodes.length;
    var radius = 0.0;
    for (int start = 1; start < nodes.length;) {
      int end = start + 1;
      while (end < nodes.length && _depth[end] == _depth[start]) {
        end++;
      }
      final count = end - start;
      // Break exact symmetry so a cross-link between opposite nodes can
      // move off the center of the graph during relaxation.
      final step = 2 * math.pi / (hasCrossLinks ? count + .15 : count);
      radius = math.max(radius + 118, 124 / step);
      Offset rotation = Offset.zero;
      for (int i = start; i < end; i++) {
        final parent = points[_parent[i]];
        if (parent != Offset.zero) {
          rotation += Offset.fromDirection(
            parent.direction - (i - start) * step,
          );
        }
      }
      final phase = rotation.distance < .001
          ? -math.pi / 2 + (count > 2 && count.isEven ? step / 2 : 0)
          : rotation.direction;
      for (int i = start; i < end; i++) {
        points.add(Offset.fromDirection(phase + (i - start) * step, radius));
      }
      start = end;
    }
    if (_depth.last > 1 || hasCrossLinks) _relax(points);
    return points;
  }

  /// Pull long cross-links together while keeping space for titles. Limit
  /// work on dense graphs and check repulsion only in adjacent grid cells.
  /// The layout stops before interaction, so dragging one node moves only it.
  void _relax(List<Offset> points) {
    const spacing = 128.0;
    final rounds = math.min(36, 16000 ~/ (nodes.length + edges.length));
    final force = List.filled(points.length, Offset.zero);
    for (int pass = 0; pass < rounds; pass++) {
      force.fillRange(0, force.length, Offset.zero);
      for (final edge in edges) {
        final v = points[edge.to] - points[edge.from];
        final d = v.distance;
        if (d <= spacing) continue;
        final pull = v * ((d - spacing) / d * .14);
        force[edge.from] += pull;
        force[edge.to] -= pull;
      }
      final cells = <(int, int), List<int>>{};
      for (final (i, p) in points.indexed) {
        final x = (p.dx / spacing).floor(), y = (p.dy / spacing).floor();
        for (var a = x - 1; a <= x + 1; a++) {
          for (var b = y - 1; b <= y + 1; b++) {
            final peers = cells[(a, b)];
            if (peers == null) continue;
            for (final j in peers) {
              final v = p - points[j];
              final d = v.distance;
              if (d >= spacing) continue;
              final push = d < .001
                  ? const Offset(2, 1)
                  : v * ((spacing - d) / d * .32);
              force[i] += push;
              force[j] -= push;
            }
          }
        }
        (cells[(x, y)] ??= []).add(i);
      }
      for (int i = 1; i < points.length; i++) {
        final f = force[i];
        points[i] += f * (14 / math.max(14, f.distance));
      }
    }
  }
}
