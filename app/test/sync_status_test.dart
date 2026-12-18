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
      },
    });
  }
}

void main() {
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
