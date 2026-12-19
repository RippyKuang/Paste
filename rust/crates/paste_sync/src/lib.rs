mod attachments;
pub mod config;
pub mod engine;
pub mod gdrive;
mod google_http;
pub mod local_dir;
pub mod oauth;
pub mod storage;
pub mod transport;

pub use config::{
    BlobCachePolicy, GoogleAuthTokens, OAuthFlowState, SyncConfig, SyncMode, SyncReport,
    SyncStatusSnapshot,
};
pub use engine::{SyncCoordinator, fetch_item_on_demand, run_sync_cycle};
pub use gdrive::GoogleDriveTransport;
pub use local_dir::LocalDirTransport;
pub use oauth::{build_google_auth_url, generate_pkce_verifier, pkce_challenge_s256};
pub use transport::{RemoteEntry, SyncTransport};

#[cfg(test)]
mod tests {
    use super::*;
    use paste_model::{
        ImageBlock, Item, NoteBlock, NoteFormat, NoteStyle, ReadingStatus, RectPt, SpatialAnchor,
        Stroke, StrokePoint, StrokeTool, StrokeTransform, Tag, new_id,
    };
    use paste_store::PasteVault;
    use tempfile::tempdir;

    #[test]
    fn pkce_s256_matches_rfc7636_test_vector() {
        // RFC 7636 Appendix B official test vector
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
        let expected = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM";
        assert_eq!(pkce_challenge_s256(verifier), expected);
    }

    #[test]
    fn two_devices_concurrent_offline_edits_sync_losslessly() {
        let dir = tempdir().unwrap();
        let remote_dir = dir.path().join("PasteLibrary");
        let transport = LocalDirTransport::new(&remote_dir).unwrap();
        let cfg = SyncConfig {
            mode: SyncMode::LocalDir,
            local_dir_path: Some(remote_dir.to_string_lossy().to_string()),
            export_open_mirror: true,
            blob_cache_policy: BlobCachePolicy::Full,
            compaction_threshold: 30,
            ..Default::default()
        };

        // Device A (Desktop) seeds collections, paper + PDF blob + image blob + Typst note
        let desktop = PasteVault::open(dir.path().join("vault_desktop")).unwrap();
        let c_root = desktop
            .create_collection(None, "Robotics", "folder", "#3B82F6", 0)
            .unwrap();
        let c_traj = desktop
            .create_collection(Some(&c_root.id), "Trajectory Planning", "folder", "#3B82F6", 1)
            .unwrap();

        let (pdf_sha, _) = desktop.blobs().put_pdf(b"%PDF-1.4 fake paper bytes").unwrap();
        let (img_sha, img_ext, _) = desktop.blobs().put_image(b"\x89PNGfakeimg", "png").unwrap();

        let mut paper = Item::new(new_id(), "Minimum Snap Trajectory Generation".into());
        paper.year = Some(2011);
        paper.pdf_sha256 = Some(pdf_sha.clone());
        paper.collection_ids = vec![c_traj.id.clone()];
        let paper = desktop.upsert_item(paper).unwrap();

        let note1 = NoteBlock {
            id: "note_1".into(),
            format: NoteFormat::Typst,
            anchor: SpatialAnchor {
                page_index: 0,
                x_pt: 540.0,
                y_pt: 120.0,
                width_pt: 320.0,
                min_height_pt: None,
                target_rect: None,
                show_connector: false,
            },
            content: "= Cost Function\n$ J = integral ||x^((4))(t)||^2 dif t $".into(),
            style: NoteStyle::default(),
            created_at: 1,
            updated_at: 1,
        };
        desktop.upsert_note(&paper.id, &note1).unwrap();
        desktop
            .upsert_image(
                &paper.id,
                &ImageBlock {
                    id: "img_1".into(),
                    page_index: 0,
                    x_pt: 540.0,
                    y_pt: 300.0,
                    width_pt: 200.0,
                    height_pt: 120.0,
                    rotation_deg: 0.0,
                    img_sha256: img_sha.clone(),
                    ext: img_ext.clone(),
                    caption: "Pipeline".into(),
                    target_rect: None,
                    show_connector: false,
                    z_index: 10,
                    created_at: 1,
                },
            )
            .unwrap();

        let r_desk1 = run_sync_cycle(&desktop, &transport, &cfg).unwrap();
        assert_eq!(r_desk1.catalog_ops_pushed, 1);
        assert_eq!(r_desk1.canvas_ops_pushed, 1);
        assert_eq!(r_desk1.blobs_uploaded, 2); // 1 PDF + 1 PNG
        let name = format!("{pdf_sha}.pdf");
        assert!(remote_dir.join("blobs/pdf").join(&name).is_file());
        assert!(remote_dir.join("exports").join("library.bib").is_file());

        // Simulate upgrading a device that had already synced a flat vault.
        let local = desktop.root().join("blobs/pdf");
        let file = desktop.blobs().pdf_path(&pdf_sha);
        drop(desktop);
        std::fs::rename(&file, local.join(&name)).unwrap();
        let desktop = PasteVault::open(dir.path().join("vault_desktop")).unwrap();
        assert_eq!(
            desktop.blobs().pdf_path(&pdf_sha),
            local.join(&pdf_sha).join(&name)
        );
        assert_eq!(desktop.get_canvas(&paper.id).unwrap().notes.len(), 1);
        let migrated = run_sync_cycle(&desktop, &transport, &cfg).unwrap();
        assert_eq!((migrated.blobs_uploaded, migrated.blobs_downloaded), (0, 0));

        // Device B (Android Tablet) bootstraps from empty vault
        let tablet = PasteVault::open(dir.path().join("vault_tablet")).unwrap();
        let r_tab1 = run_sync_cycle(&tablet, &transport, &cfg).unwrap();
        assert!(r_tab1.pulled_any_changes);
        assert_eq!(r_tab1.blobs_downloaded, 2);
        assert!(tablet.blobs().has_pdf(&pdf_sha));
        assert!(tablet.blobs().has_image(&img_sha, &img_ext));
        assert_eq!(tablet.list_all_items().unwrap().len(), 1);
        assert_eq!(tablet.get_canvas(&paper.id).unwrap().notes.len(), 1);

        // === OFFLINE CONCURRENT EDITS ON BOTH DEVICES ===
        // Tablet: draws 2 stylus ink strokes, tags paper, stars & sets Reading status
        for i in 0..2 {
            tablet
                .upsert_stroke(
                    &paper.id,
                    &Stroke {
                        id: format!("tab_st_{i}"),
                        page_index: 0,
                        tool: StrokeTool::Pen,
                        color_argb: 0xFFDC2626,
                        base_width_pt: 2.0,
                        opacity: 1.0,
                        points: vec![
                            StrokePoint {
                                x: 50.0 + i as f32 * 20.0,
                                y: 100.0,
                                pressure: 0.7,
                                tilt_x: 0.0,
                                tilt_y: 0.0,
                                dt_ms: 0,
                            },
                            StrokePoint {
                                x: 150.0,
                                y: 130.0,
                                pressure: 0.85,
                                tilt_x: 0.0,
                                tilt_y: 0.0,
                                dt_ms: 12,
                            },
                        ],
                        bbox: RectPt {
                            x: 45.0,
                            y: 95.0,
                            w: 110.0,
                            h: 40.0,
                        },
                        transform: StrokeTransform::default(),
                        z_index: 20,
                        created_at: 10 + i,
                    },
                )
                .unwrap();
        }
        let tag = tablet
            .upsert_tag(Tag {
                id: "tag_spen".into(),
                name: "S-Pen".into(),
                color: "#2563EB".into(),
            })
            .unwrap();
        tablet.set_item_tag(&paper.id, &tag.id, true).unwrap();
        tablet.set_item_starred(&paper.id, true).unwrap();
        tablet
            .set_item_reading_status(&paper.id, ReadingStatus::Reading)
            .unwrap();

        // Desktop (simultaneously offline!): creates new collection, adds many-to-many membership,
        // writes a second Markdown note & draws its own stroke!
        let c_fav = desktop
            .create_collection(None, "Favorites", "folder", "#F59E0B", 2)
            .unwrap();
        desktop
            .set_item_collection(&paper.id, &c_fav.id, true)
            .unwrap();
        desktop
            .upsert_note(
                &paper.id,
                &NoteBlock {
                    id: "note_2".into(),
                    format: NoteFormat::Markdown,
                    anchor: SpatialAnchor {
                        page_index: 0,
                        x_pt: 540.0,
                        y_pt: 460.0,
                        width_pt: 320.0,
                        min_height_pt: None,
                        target_rect: None,
                        show_connector: false,
                    },
                    content: "### QP Formulation\nConvex when $Q \\succeq 0$.".into(),
                    style: NoteStyle::default(),
                    created_at: 2,
                    updated_at: 2,
                },
            )
            .unwrap();
        desktop
            .upsert_stroke(
                &paper.id,
                &Stroke {
                    id: "desk_st_0".into(),
                    page_index: 0,
                    tool: StrokeTool::Highlighter,
                    color_argb: 0xFFEAB308,
                    base_width_pt: 12.0,
                    opacity: 0.34,
                    points: vec![StrokePoint {
                        x: 80.0,
                        y: 220.0,
                        pressure: 0.5,
                        tilt_x: 0.0,
                        tilt_y: 0.0,
                        dt_ms: 0,
                    }],
                    bbox: RectPt {
                        x: 70.0,
                        y: 210.0,
                        w: 20.0,
                        h: 20.0,
                    },
                    transform: StrokeTransform::default(),
                    z_index: 20,
                    created_at: 20,
                },
            )
            .unwrap();

        // Both devices sync back online -> zero-conflict convergence!
        run_sync_cycle(&tablet, &transport, &cfg).unwrap();
        let r_desk2 = run_sync_cycle(&desktop, &transport, &cfg).unwrap();
        assert!(r_desk2.pulled_any_changes);
        let r_tab2 = run_sync_cycle(&tablet, &transport, &cfg).unwrap();
        assert!(r_tab2.pulled_any_changes);

        // Verify both devices have identical converged state
        for (name, v) in [("desktop", &desktop), ("tablet", &tablet)] {
            let item = v.get_item(&paper.id).unwrap().unwrap();
            assert!(item.starred, "{name} should preserve starred");
            assert_eq!(item.reading_status, ReadingStatus::Reading, "{name} status");
            assert_eq!(
                item.collection_ids.len(),
                2,
                "{name} should preserve many-to-many collections"
            );
            assert_eq!(item.tag_ids.len(), 1, "{name} should have S-Pen tag");

            let canvas = v.get_canvas(&paper.id).unwrap();
            assert_eq!(canvas.strokes.len(), 3, "{name} should have all 3 strokes");
            assert_eq!(canvas.notes.len(), 2, "{name} should have both notes");
            assert_eq!(canvas.images.len(), 1, "{name} should have image");

            // FTS5 note search must work immediately on synced notes!
            let hits = v.full_text_search("Convex", 10).unwrap();
            assert!(!hits.is_empty(), "{name} should FTS5-index synced notes");
        }

        // Steady-state no-op sync pushes/pulls zero ops
        let r_noop = run_sync_cycle(&desktop, &transport, &cfg).unwrap();
        assert_eq!(r_noop.total_pushed(), 0);
        assert_eq!(r_noop.total_pulled(), 0);
    }

    #[test]
    fn compacts_oplogs_above_threshold_and_bootstraps_on_demand_phone() {
        let dir = tempdir().unwrap();
        let remote_dir = dir.path().join("PasteLibrary");
        let transport = LocalDirTransport::new(&remote_dir).unwrap();
        let compact_cfg = SyncConfig {
            mode: SyncMode::LocalDir,
            local_dir_path: Some(remote_dir.to_string_lossy().to_string()),
            export_open_mirror: false,
            blob_cache_policy: BlobCachePolicy::Full,
            compaction_threshold: 3,
            ..Default::default()
        };

        let desktop = PasteVault::open(dir.path().join("desktop")).unwrap();
        let (pdf_sha, _) = desktop.blobs().put_pdf(b"%PDF-1.4 compact test").unwrap();
        let mut item = Item::new(new_id(), "Compaction Paper".into());
        item.pdf_sha256 = Some(pdf_sha.clone());
        item.page_count = 1;
        item.starred = true;
        let item = desktop.upsert_item(item).unwrap();
        let added_path = dir.path().join("supplement.pdf");
        std::fs::write(&added_path, b"%PDF-1.4 separate supplement").unwrap();
        let state = desktop.insert_pdfs(&item.id, 1, "source:0", vec![(added_path, 2)]).unwrap();
        let added = &state.pdf_sources[0].sha256;

        // Trigger 4 incremental catalog syncs (> threshold 3 -> compaction!)
        let mut compacted_total = 0usize;
        for i in 0..4 {
            desktop
                .create_collection(None, &format!("Topic {i}"), "folder", "#3B82F6", i)
                .unwrap();
            let rep = run_sync_cycle(&desktop, &transport, &compact_cfg).unwrap();
            compacted_total += rep.snapshots_compacted;
        }
        assert!(compacted_total >= 1, "expected snapshot compaction");

        // Verify remote sync/catalog now has a snap_000001_*.loro file and 0 leftover ops_*
        let catalog_entries = transport.list_entries("sync/catalog").unwrap();
        assert!(catalog_entries.iter().any(|e| e.name.starts_with("snap_000001_")));
        assert!(!catalog_entries.iter().any(|e| e.name.starts_with("ops_")));

        // Connect a 3rd fresh device (Phone with OnDemand cache policy!)
        let phone = PasteVault::open(dir.path().join("phone")).unwrap();
        let phone_cfg = SyncConfig {
            blob_cache_policy: BlobCachePolicy::OnDemand,
            ..compact_cfg.clone()
        };
        let r_phone = run_sync_cycle(&phone, &transport, &phone_cfg).unwrap();
        assert!(r_phone.pulled_any_changes);
        assert_eq!(phone.list_all_items().unwrap().len(), 1);
        assert_eq!(phone.get_collection_tree().unwrap().len(), 4);
        // OnDemand phone did NOT eagerly download the PDF blob
        assert!(!phone.blobs().has_pdf(&pdf_sha));

        // Opening the paper on phone fetches its PDF on demand
        let r_fetch = fetch_item_on_demand(&phone, &transport, &item.id, 3).unwrap();
        assert_eq!(r_fetch.blobs_downloaded, 2);
        assert!(phone.blobs().has_pdf(&pdf_sha));
        assert!(phone.blobs().has_pdf(added));
        assert_ne!(
            phone.blobs().pdf_path(&pdf_sha).parent(),
            phone.blobs().pdf_path(added).parent(),
        );
        assert_eq!(phone.get_canvas(&item.id).unwrap().pages, state.pages);
        let tablet = PasteVault::open(dir.path().join("tablet")).unwrap();
        let tablet_cfg = SyncConfig {
            blob_cache_policy: BlobCachePolicy::PinnedAndActive,
            ..compact_cfg
        };
        run_sync_cycle(&tablet, &transport, &tablet_cfg).unwrap();
        assert!(tablet.blobs().has_pdf(added));
        assert_eq!(tablet.get_canvas(&item.id).unwrap().pages, state.pages);
    }
}
