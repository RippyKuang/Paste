use crate::canvas::{RectPt, Stroke};
use rstar::{AABB, RTree, RTreeObject};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SpatialEntityKind {
    Stroke,
    Note,
    Image,
    Highlight,
}

#[derive(Debug, Clone)]
pub struct SpatialEntry {
    pub id: String,
    pub kind: SpatialEntityKind,
    pub rect: RectPt,
}

impl RTreeObject for SpatialEntry {
    type Envelope = AABB<[f32; 2]>;

    fn envelope(&self) -> Self::Envelope {
        AABB::from_corners([self.rect.x, self.rect.y], [self.rect.max_x(), self.rect.max_y()])
    }
}

/// Per-page R-Tree spatial index for O(log N) viewport culling and hit-testing.
#[derive(Debug, Default)]
pub struct PageSpatialIndex {
    tree: RTree<SpatialEntry>,
}

impl PageSpatialIndex {
    pub fn bulk_load(entries: Vec<SpatialEntry>) -> Self {
        Self {
            tree: RTree::bulk_load(entries),
        }
    }

    pub fn query_rect(&self, viewport: RectPt) -> Vec<&SpatialEntry> {
        let env = AABB::from_corners(
            [viewport.x, viewport.y],
            [viewport.max_x(), viewport.max_y()],
        );
        self.tree.locate_in_envelope_intersecting(&env).collect()
    }

    /// Return stroke IDs whose polyline segments pass within `radius_pt` of `(px, py)`.
    pub fn hit_test_strokes<'a>(
        &self,
        px: f32,
        py: f32,
        radius_pt: f32,
        strokes: &'a [Stroke],
    ) -> Vec<&'a str> {
        let probe = RectPt::new(px - radius_pt, py - radius_pt, radius_pt * 2.0, radius_pt * 2.0);
        let candidate_ids: std::collections::HashSet<&str> = self
            .query_rect(probe)
            .into_iter()
            .filter(|e| e.kind == SpatialEntityKind::Stroke)
            .map(|e| e.id.as_str())
            .collect();

        let r2 = radius_pt * radius_pt;
        let mut hits = Vec::new();
        for s in strokes {
            if !candidate_ids.contains(s.id.as_str()) {
                continue;
            }
            if stroke_hits_point(s, px, py, r2) {
                hits.push(s.id.as_str());
            }
        }
        hits
    }
}

fn stroke_hits_point(stroke: &Stroke, px: f32, py: f32, radius_sq: f32) -> bool {
    let tf = stroke.transform;
    let pts = &stroke.points;
    if pts.is_empty() {
        return false;
    }
    let to_pt = |p: &crate::StrokePoint| (p.x * tf.sx + tf.dx, p.y * tf.sy + tf.dy);
    if pts.len() == 1 {
        let (ax, ay) = to_pt(&pts[0]);
        let dx = px - ax;
        let dy = py - ay;
        return dx * dx + dy * dy <= radius_sq;
    }
    for win in pts.windows(2) {
        let (ax, ay) = to_pt(&win[0]);
        let (bx, by) = to_pt(&win[1]);
        if dist_sq_point_segment(px, py, ax, ay, bx, by) <= radius_sq {
            return true;
        }
    }
    false
}

fn dist_sq_point_segment(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) -> f32 {
    let abx = bx - ax;
    let aby = by - ay;
    let len_sq = abx * abx + aby * aby;
    if len_sq <= 1e-6 {
        let dx = px - ax;
        let dy = py - ay;
        return dx * dx + dy * dy;
    }
    let t = (((px - ax) * abx + (py - ay) * aby) / len_sq).clamp(0.0, 1.0);
    let cx = ax + t * abx;
    let cy = ay + t * aby;
    let dx = px - cx;
    let dy = py - cy;
    dx * dx + dy * dy
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        CanvasSizeMode, DocumentLayout, PageMetrics, SheetConfig, StrokePoint, StrokeTool,
        StrokeTransform,
    };

    #[test]
    fn layout_preserves_page_local_coordinates_when_margins_expand() {
        let metrics = vec![
            PageMetrics {
                page_index: 0,
                width_pt: 516.0,
                height_pt: 729.0,
            },
            PageMetrics {
                page_index: 1,
                width_pt: 516.0,
                height_pt: 729.0,
            },
        ];

        let cfg1 = SheetConfig::default();
        let layout1 = DocumentLayout::compute(&metrics, &cfg1);
        let (wx1, wy1) = layout1.page_local_to_world(1, 560.0, 120.0).unwrap();
        let (p1, lx1, ly1) = layout1.world_to_page_local(wx1, wy1).unwrap();
        assert_eq!(p1, 1);
        assert!((lx1 - 560.0).abs() < 1e-3);
        assert!((ly1 - 120.0).abs() < 1e-3);

        // Expand right margin by 400pt: local anchor remains identical!
        let mut cfg2 = cfg1.clone();
        cfg2.right_margin_pt += 400.0;
        let layout2 = DocumentLayout::compute(&metrics, &cfg2);
        let (wx2, wy2) = layout2.page_local_to_world(1, 560.0, 120.0).unwrap();
        let (p2, lx2, ly2) = layout2.world_to_page_local(wx2, wy2).unwrap();
        assert_eq!(p2, 1);
        assert!((lx2 - 560.0).abs() < 1e-3);
        assert!((ly2 - 120.0).abs() < 1e-3);

        // Switch to CustomSize (2400 x 1400 pt) & Infinite: local anchors remain identical!
        let mut cfg3 = cfg1.clone();
        cfg3.size_mode = CanvasSizeMode::CustomSize;
        cfg3.custom_width_pt = 2400.0;
        cfg3.custom_height_pt = 1400.0;
        cfg3.pdf_anchor_x_ratio = 0.25;
        let layout3 = DocumentLayout::compute(&metrics, &cfg3);
        assert!((layout3.pages[0].sheet_world_rect.w - 2400.0).abs() < 1e-3);
        assert!((layout3.pages[0].sheet_world_rect.h - 1400.0).abs() < 1e-3);
        let (wx3, wy3) = layout3.page_local_to_world(1, 560.0, 120.0).unwrap();
        let (p3, lx3, ly3) = layout3.world_to_page_local(wx3, wy3).unwrap();
        assert_eq!(p3, 1);
        assert!((lx3 - 560.0).abs() < 1e-3);
        assert!((ly3 - 120.0).abs() < 1e-3);

        let mut cfg4 = cfg1;
        cfg4.size_mode = CanvasSizeMode::Infinite;
        let layout4 = DocumentLayout::compute(&metrics, &cfg4);
        let (wx4, wy4) = layout4.page_local_to_world(0, -320.0, 410.0).unwrap();
        let (p4, lx4, ly4) = layout4.world_to_page_local(wx4, wy4).unwrap();
        assert_eq!(p4, 0);
        assert!((lx4 - (-320.0)).abs() < 1e-3);
        assert!((ly4 - 410.0).abs() < 1e-3);
    }

    #[test]
    fn rtree_hit_tests_ink_strokes_accurately() {
        let pts = vec![
            StrokePoint {
                x: 10.0,
                y: 10.0,
                pressure: 0.5,
                tilt_x: 0.0,
                tilt_y: 0.0,
                dt_ms: 0,
            },
            StrokePoint {
                x: 110.0,
                y: 10.0,
                pressure: 0.7,
                tilt_x: 0.0,
                tilt_y: 0.0,
                dt_ms: 16,
            },
        ];
        let stroke = Stroke {
            id: "s1".into(),
            page_index: 0,
            tool: StrokeTool::Pen,
            color_argb: 0xFF000000,
            base_width_pt: 2.0,
            opacity: 1.0,
            bbox: Stroke::compute_bbox(&pts, 2.0),
            points: pts,
            transform: StrokeTransform::default(),
            z_index: 1,
            created_at: 0,
        };
        let index = PageSpatialIndex::bulk_load(vec![SpatialEntry {
            id: stroke.id.clone(),
            kind: SpatialEntityKind::Stroke,
            rect: stroke.transformed_bbox(),
        }]);

        assert_eq!(index.hit_test_strokes(60.0, 12.0, 5.0, &[stroke.clone()]), vec!["s1"]);
        assert!(index.hit_test_strokes(60.0, 35.0, 5.0, &[stroke]).is_empty());
    }
}
