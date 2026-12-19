import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/sync_repository.dart';
import 'package:paste_app/domain/models/sync_models.dart';
import 'package:paste_app/ui/features/sync/view_models/sync_view_model.dart';
import 'package:paste_app/ui/features/sync/views/sync_settings_dialog.dart';

class _SyncSource extends Fake implements SyncRepository {
  @override
  bool isRunning = false;
  String? error;
  int finished = 1;
  int statusReads = 0;
  bool metered = false;
  final storageCalls = <String?>[];

  @override
  Future<SyncStorageReport> manageStorage({String? preview}) async {
    storageCalls.add(preview);
    return SyncStorageReport.fromJson({
      'totalFiles': 113,
      'totalBytes': 656930362,
      'unusedPdfs': 83,
      'unusedImages': 0,
      'unusedBytes': 439100248,
      'preview': 'verified set',
      'trashed': preview == null ? 0 : 83,
    });
  }

  @override
  Future<SyncStatusModel> getStatus() async {
    statusReads++;
    return SyncStatusModel.fromJson({
      'config': {'mode': 'googleDrive', 'autoSync': false},
      'isSyncing': isRunning,
      'gdriveConnected': true,
      'lastError': error,
      'lastReport': {
        'pulledAnyChanges': true,
        'finishedAtMs': finished,
        'blobsDownloaded': 3,
        if (metered) ...{
          'uploadedBytes': 0,
          'filesUploaded': 0,
          'downloadedBytes': 217830114,
          'filesDownloaded': 30,
        },
      },
    });
  }
}

void main() {
  testWidgets(
    'Displays file bytes and requires a fresh confirmation before cleanup',
    (tester) async {
      final source = _SyncSource()..metered = true;
      final vm = SyncViewModel(repository: source);
      addTearDown(vm.dispose);
      await vm.initialize();
      await tester.pumpWidget(
        MaterialApp(home: SyncSettingsDialog(viewModel: vm)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('217.83 MB'), findsOneWidget);
      final scan = find.text('查看并清理云端附件');
      await tester.ensureVisible(scan);
      await tester.tap(scan);
      await tester.pumpAndSettle();
      expect(find.textContaining('439.10 MB'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(source.storageCalls, [null]);
      await tester.tap(scan);
      await tester.pumpAndSettle();
      await tester.tap(find.text('移入回收站（83）'));
      await tester.pumpAndSettle();
      expect(source.storageCalls, [null, null, 'verified set']);
      expect(find.textContaining('已将 83 个附件'), findsOneWidget);
    },
  );

  testWidgets(
    'Polls without rebuilding and hides stale counts on sync failure',
    (tester) async {
      final source = _SyncSource();
      final vm = SyncViewModel(repository: source);
      addTearDown(vm.dispose);
      var reloads = 0;
      vm.onRemoteChangesPulled = () => reloads++;
      await vm.initialize();
      await tester.pumpWidget(
        MaterialApp(home: SyncSettingsDialog(viewModel: vm)),
      );
      await tester.pump();
      expect(reloads, 0);
      expect(find.textContaining('拉取 3 项'), findsOneWidget);

      source.isRunning = true;
      await vm.refreshStatus();
      final reads = source.statusReads;
      await tester.pump(const Duration(seconds: 2));
      expect(source.statusReads, reads);
      expect(find.textContaining('拉取 3 项'), findsNothing);

      source.isRunning = false;
      source.error = '连接超时';
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(vm.isPolling, isFalse);
      expect(find.text('连接超时'), findsOneWidget);
      expect(find.textContaining('拉取 3 项'), findsNothing);
      expect(reloads, 0);

      source.error = null;
      source.finished++;
      await vm.refreshStatus();
      await vm.refreshStatus();
      await tester.pump();
      expect(reloads, 1);
      expect(find.textContaining('拉取 3 项'), findsOneWidget);
      expect(find.text('连接超时'), findsNothing);
    },
  );
}
