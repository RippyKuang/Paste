import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paste_app/data/repositories/canvas_repository.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/clipboard_image_service.dart';
import 'package:paste_app/data/services/online_translation.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';
import 'package:paste_app/data/services/translation_service.dart';
import 'package:paste_app/domain/models/canvas_models.dart';
import 'package:paste_app/domain/models/pdf_text.dart';
import 'package:paste_app/domain/models/translation.dart';
import 'package:paste_app/ui/core/theme.dart';
import 'package:paste_app/ui/features/canvas/view_models/canvas_view_model.dart';
import 'package:paste_app/ui/features/canvas/views/spatial_canvas_screen.dart';
import 'package:paste_app/ui/features/canvas/widgets/canvas_painters.dart';
import 'package:paste_app/ui/features/canvas/widgets/translation_card.dart';
import 'package:pdfrx/pdfrx.dart' show Pdfrx, pdfrxFlutterInitialize;

import 'pdf_fixture.dart';

// Preload the actual PDF with runAsync before pumping the widget tree.
// The viewport will otherwise try to reopen it under the test clock.
class _LoadedCanvas extends CanvasViewModel {
  _LoadedCanvas({
    required super.item,
    required super.repository,
    required super.pdfPath,
    required super.translator,
  }) : super(clipboardService: ClipboardImageService());

  @override
  Future<void> initialize(Size size, double dpr) async {
    if (pdfDoc == null) await super.initialize(size, dpr);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });

  test('Double-click boundaries use source offsets, including wrapped and accented words', () {
    const sample =
        "We analyse (contribution), U-Net’s naïve archi-\r\ntectures.";
    String? word(String fragment) =>
        pdfWordAt(sample, sample.indexOf(fragment))?.textInside(sample);
    expect(word('rib'), 'contribution');
    expect(word(','), isNull);
    expect(word('Net'), 'U-Net’s');
    expect(word('ï'), 'naïve');
    expect(word('tect'), 'archi-\r\ntectures');
    expect(normalizePdfText(word('tect')!), 'architectures');
    expect(normalizePdfText('  input \r\n to   output '), 'input to output');
    expect(pdfWordAt('测试中文分词', 2)?.textInside('测试中文分词'), isNot('测试中文分词'));
  });

  test(
    'Dictionary handles inflections without sending words to the network',
    () async {
      final cancelled = Completer<void>();
      var calls = 0;
      final service = TranslationService(
        online: (text, cancel) async {
          calls++;
          return TranslationResult(text);
        },
      );
      final word = await service.translate('Contribution', cancelled.future);
      expect(word.text, contains('贡献'));
      expect(word.offline, isTrue);
      expect(word.phonetic, isNotEmpty);
      expect(
        (await service.translate('contributions', cancelled.future)).text,
        contains('贡献'),
      );
      expect(
        (await service.translate('convolution', cancelled.future)).text,
        contains('卷积'),
      );
      expect(calls, 0);
      final result = await service.translate(
        'test of archi-\ntectures',
        cancelled.future,
      );
      expect(result.text, 'test of architectures');
      await service.translate('test of architectures', cancelled.future);
      expect(calls, 1);
      for (final mode in [TranslationMode.offline, TranslationMode.disabled]) {
        service.setMode(mode);
        await expectLater(
          service.translate('test of architectures', cancelled.future),
          throwsA(isA<TranslationException>()),
        );
      }
      expect(calls, 1);
      cancelled.complete();
      service.dispose();
    },
  );

  test(
    'Translation mode survives restarting the app without saving the selection',
    () {
      final dir = Directory.systemTemp.createTempSync('translation_setting_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/prefs');
      final first = TranslationService.open(file)
        ..setMode(TranslationMode.offline);
      first.dispose();
      final second = TranslationService.open(file);
      expect(second.value, TranslationMode.offline);
      expect(file.readAsStringSync(), 'offline');
      second.dispose();
    },
  );

  test('Service joins sentence parts and excludes transliteration rows', () {
    final result = parseTranslation(
      '[[["这是","This is"],["测试。","a test."],[null,null,"abc"]],null,"en"]',
      'This is a test.',
    );
    expect(result.text, '这是测试。');
    expect(
      parseTranslation('[[["测试","test"]],[["verb",["试验","测验"]]]]', 'test').text,
      'v. 试验；测验',
    );
    expect(
      () => parseTranslation('[]', 'text'),
      throwsA(isA<TranslationException>()),
    );
  });

  testWidgets(
    'S double-click translates a word. Dragging translates only after release.',
    (tester) async {
      final phone = defaultTargetPlatform == TargetPlatform.android;
      final input = phone
          ? ui.PointerDeviceKind.touch
          : ui.PointerDeviceKind.mouse;
      final size = phone ? const Size(360, 680) : const Size(1100, 760);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final dir = Directory.systemTemp.createTempSync('translation_pdf_');
      final ffi = PasteFfiService.open(dir.path);
      final pending = <Completer<TranslationResult>>[];
      final queries = <String>[];
      final cancelled = <String>[];
      final translator = TranslationService(
        online: (text, cancel) {
          final job = Completer<TranslationResult>();
          pending.add(job);
          queries.add(text);
          cancel.then((_) => cancelled.add(text));
          return job.future;
        },
      );
      late _LoadedCanvas vm;
      late Offset Function(String fragment) glyph;
      await tester.runAsync(() async {
        final library = LibraryRepository(ffi: ffi);
        final paper = await library.seedDemoWorkspace();
        vm = _LoadedCanvas(
          item: paper,
          pdfPath: library.resolvePdfPath(paper.pdfSha256),
          repository: CanvasRepository(ffi: ffi),
          translator: translator,
        );
        await vm.initialize(size, 1);
        final page = vm.pdfDoc!.pages.first;
        final text = (await page.loadText())!;
        glyph = (s) {
          final box = text.charRects[text.fullText.indexOf(s)];
          final p = vm.layout.pageLocalToWorld(
            0,
            (box.left + box.right) / 2,
            page.height - (box.top + box.bottom) / 2,
          )!;
          return vm.worldToScreen(p.dx, p.dy);
        };
        await translator.translate('distribution', Completer<void>().future);
      });
      addTearDown(() {
        vm.dispose();
        translator.dispose();
        ffi.dispose();
        return deletePdfFixture(dir);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: PasteTheme.light(),
          home: Scaffold(
            body: SpatialCanvasScreen(viewModel: vm, onBackToLibrary: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final view = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SpatialPaperAndInkPainter,
      );
      Offset at(String s) => tester.getTopLeft(view) + glyph(s);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.pump();
      final target = at('stribution');
      await tester.tapAt(target, kind: input);
      await tester.pump(const Duration(milliseconds: 75));
      expect(vm.selectionDraft, isNull);
      await tester.tapAt(target, kind: input);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(vm.selectionDraft?.text, 'distribution');
      expect(find.text('离线词典'), findsNothing);
      expect(find.byTooltip('复制译文'), findsNothing);
      expect(find.textContaining('分布'), findsOneWidget);
      expect(find.byTooltip('高亮'), findsOneWidget);
      expect(queries, isEmpty);
      await tester.tap(find.byTooltip('收起翻译'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('显示翻译'), findsOneWidget);
      await tester.tap(find.byTooltip('显示翻译'));
      await tester.pumpAndSettle();
      expect(find.textContaining('分布'), findsOneWidget);

      Future<void> select(String start, String end) async {
        final gesture = await tester.startGesture(at(start), kind: input);
        await gesture.moveTo(at(end));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(TranslationCard), findsNothing);
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        },
      );
      Future<void> copySelection() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      if (phone) {
        final definition = find.textContaining('分布');
        await tester.longPressAt(
          tester.getTopLeft(definition) + const Offset(5, 10),
        );
        await tester.pumpAndSettle();
        final copyLabel = MaterialLocalizations.of(tester.element(definition))
            .copyButtonLabel;
        await tester.tap(find.text(copyLabel));
        await tester.pumpAndSettle();
        expect(copied, isNotEmpty);
        expect(tester.widget<Text>(definition).data, contains(copied));
        expect(vm.selectionDraft?.text, 'distribution');

        final old = vm.fingerAction;
        vm.setFingerAction(FingerAction.useTool);
        await select('Creating', 'easy');
        pending.single.complete(TranslationResult('这是一段长译文。' * 80));
        await tester.pumpAndSettle();
        final scroll = find.descendant(
          of: find.byType(TranslationCard),
          matching: find.byType(SingleChildScrollView),
        );
        final area = tester.getRect(scroll);
        expect(area.left, greaterThan(0));
        expect(area.right, lessThan(size.width));
        final before = vm.pan;
        await tester.drag(scroll, const Offset(0, -72));
        await tester.pumpAndSettle();
        final state = tester.state<ScrollableState>(
          find.descendant(of: scroll, matching: find.byType(Scrollable)),
        );
        expect(state.position.pixels, greaterThan(0));
        expect(vm.pan, before);
        expect(find.byTooltip('高亮'), findsOneWidget);
        vm.setFingerAction(old);
        await tester.pumpWidget(const SizedBox());
        return;
      }
      await select('Creating', 'easy');
      expect(queries.single, startsWith('Creating noise'));
      await select('framework', 'smoothly');
      expect(cancelled, [queries.first]);
      expect(pending, hasLength(2));
      pending.last.complete(const TranslationResult('新译文'));
      await tester.pumpAndSettle();
      pending.first.complete(const TranslationResult('旧译文'));
      await tester.pumpAndSettle();
      expect(find.text('新译文'), findsOneWidget);
      expect(find.text('Google 翻译'), findsNothing);
      expect(find.byTooltip('复制译文'), findsNothing);
      expect(find.text('旧译文'), findsNothing);
      final start = tester.getTopLeft(find.text('新译文')) + const Offset(1, 10);
      final drag = await tester.startGesture(start, kind: input);
      await drag.moveBy(const Offset(27, 0));
      await drag.up();
      await tester.pumpAndSettle();
      await copySelection();
      expect(copied, '新译');
      expect(vm.selectionDraft?.text, startsWith('framework'));
      await select('complex', 'prior');
      pending.last.completeError(const TranslationException('翻译超时'));
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      expect(find.byTooltip('复制选中文本'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pump();
      pending.last.complete(const TranslationResult('恢复'));
      await tester.pumpAndSettle();
      expect(find.text('恢复'), findsOneWidget);
      translator.setMode(TranslationMode.disabled);
      await tester.pumpAndSettle();
      expect(find.byType(TranslationCard), findsNothing);
      await tester.tap(find.byTooltip('高亮'));
      await tester.pumpAndSettle();
      expect(vm.selectedHighlight, isNotNull);
      expect(find.byTooltip('删除高亮'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.android,
    }),
  );
}
