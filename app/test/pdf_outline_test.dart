import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/ui/features/canvas/view_models/pdf_outline.dart';
import 'package:paste_app/ui/features/canvas/view_models/pdf_outline_source.dart';
import 'package:pdfrx/pdfrx.dart';

import 'text_pdf.dart';

const _body = (font: 'Serif', size: 9.0, bold: false);
const _section = (font: 'Sans-Bold', size: 10.0, bold: true);
const _subsection = (font: 'Sans-Bold', size: 9.0, bold: true);

OutlineLine line(
  String text,
  double y, {
  LineStyle style = _body,
  double x = 48,
  bool mixed = false,
}) => OutlineLine(text, style, x, x + 240, y, mixed: mixed);

OutlineLine prose(double y, {double x = 48}) =>
    line('The trajectory was evaluated over several days.', y, x: x);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    await pdfrxFlutterInitialize();
  });

  test('The PDFium worker returns font metrics and top coordinates for an unbookmarked page', () async {
    final dir = Directory.systemTemp.createTempSync('paste_outline_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final pdf = textPdf(dir, 'paper', [
      ['1. Introduction', 'A short paragraph of text.'],
    ]);
    final doc = await PdfDocument.openFile(pdf.path);
    addTearDown(doc.dispose);
    expect(await readBookmarks(doc, 0), isEmpty);
    final page = await readOutlinePage(doc, 0);
    final heading = page!.lines.first;
    expect(heading.text, '1. Introduction');
    expect(heading.style.font, contains('Helvetica'));
    expect(heading.style.size, 12);
    expect(heading.top, greaterThan(page.lines.last.top));
    final index = PdfHeadingIndex();
    await index.scanPage(doc, 0);
    final dest = index.build(start: 3).single.dest!;
    expect(dest.pageNumber, 4);
    expect(dest.params![1], heading.top);
  });

  test('Unnumbered two-column sections exclude body text, equations, figures and citations', () {
    final index = PdfHeadingIndex();
    index.addLines(0, 800, [
      line('Results', 709, style: _section),
      prose(692),
      prose(680),
      prose(668),
      prose(656),
      line(
        'ThermalPoint [23] to achieve robust feature detection on RGB',
        644,
        style: _section,
        mixed: true,
      ),
      line('0.184 APE w.r.t. translation part (m)', 620),
      line(
        'Air Obscurants Textureless Low Light',
        602,
        style: _subsection,
        x: 92,
        mixed: true,
      ),
      line('On average, it improved trajectory error', 585),
      line('2 and', 573),
      line('Rθ ∈ SO(2), the rotated covariance for each 2D feature is:', 560),
      line('Xn', 535),
      line('Problem Definition', 501, style: _subsection),
      prose(486),
      line('Adaptive Sensor Fusion', 710, style: _subsection, x: 320),
      prose(693, x: 320),
      prose(681, x: 320),
      line('References', 508, style: _section, x: 320),
      line('1. A. Researcher', 487, x: 320),
    ]);
    final nodes = index.build();
    expect(nodes.map((n) => n.title), ['Results', 'References']);
    expect(nodes.first.children.map((n) => n.title), [
      'Problem Definition',
      'Adaptive Sensor Fusion',
    ]);
    expect(nodes.first.children.last.dest!.params![1], 710);
    expect(nodes.last.children, isEmpty);
  });

  test(
    'Recurring small bold italics form a third level, unlike a single caption',
    () {
      const minor = (font: 'Sans-BoldOblique', size: 8.0, bold: true);
      const caption = (font: 'Serif-BoldItalic', size: 8.0, bold: true);
      final index = PdfHeadingIndex();
      index.addLines(0, 800, [
        line('Supplementary Materials', 730, style: _section),
        line('Experimental Design', 701, style: _subsection),
        prose(685),
        prose(673),
        line('Ablation Study', 622, style: minor),
        prose(608),
        line('Baseline Performance', 571, style: minor),
        prose(558),
        line('Learning Curves', 500, style: caption),
        prose(486),
        line('Evaluation Metrics', 426, style: _subsection),
        prose(412),
        line('Rotation Error', 376, style: minor),
        prose(363),
      ]);
      final sections = index.build().single.children;
      expect(sections.map((n) => n.title), [
        'Experimental Design',
        'Evaluation Metrics',
      ]);
      expect(sections.first.children.map((n) => n.title), [
        'Ablation Study',
        'Baseline Performance',
      ]);
      expect(sections.last.children.single.title, 'Rotation Error');
    },
  );

  test(
    'A repeated running title and pseudo-code steps do not create sections',
    () {
      final index = PdfHeadingIndex();
      index.addLines(0, 800, [
        line('3 Training Models', 690, style: _section),
        line('3.1 Conditional Distributions', 640, style: _subsection),
        prose(625),
        prose(613),
        prose(601),
        prose(589),
        line('6: Compute loss', 529),
        line('7: Update parameters', 517),
        line('11: Predict logits', 468),
        line('1 Sample points', 430),
        line('2 Compute gradients', 418),
      ]);
      index.addLines(1, 800, [
        line('3.1 Conditional Distributions', 760),
        prose(702),
        line('3.1.1 Density Estimation', 661, style: _subsection),
        prose(648),
        line('APPENDIX A', 582),
        line('A.1 Random vectors', 550),
      ]);
      final nodes = index.build();
      expect(nodes.map((n) => n.title), ['3 Training Models', 'APPENDIX A']);
      final child = nodes.first.children.single;
      expect(child.title, '3.1 Conditional Distributions');
      expect(child.dest!.pageNumber, 1);
      expect(child.children.single.title, '3.1.1 Density Estimation');
      expect(nodes.last.children.single.title, 'A.1 Random vectors');
    },
  );

  test('Wrapped Roman headings join across lines but not columns or section numbers', () {
    final index = PdfHeadingIndex();
    index.addLines(0, 800, [
      line('II. LOCALIZATION USING', 680),
      line('VISUAL FEATURES', 669),
      line('A. Local Map', 641),
      prose(623),
      line('III. GLOBAL OPTIMIZATION', 572),
      line('IV. DISCUSSION', 561),
      line('OTHER COLUMN', 551, x: 320),
    ]);
    final nodes = index.build();
    expect(nodes.map((n) => n.title), [
      'II. LOCALIZATION USING VISUAL FEATURES',
      'III. GLOBAL OPTIMIZATION',
      'IV. DISCUSSION',
    ]);
    expect(nodes.first.children.single.title, 'A. Local Map');
    expect(nodes.first.dest!.params![1], 680);
  });

  test('Semantic PDF headings take precedence and retain their logical level and destination', () {
    final index = PdfHeadingIndex();
    index.addStructure(
      0,
      PdfPageStructTree(1, [
        PdfStructElement('H1', const [], actualText: 'Chapter One'),
        PdfStructElement('H2', [
          PdfStructContent(
            PdfStructResolved([
              PdfStructRun(
                'Why is this important?',
                rects: [const PdfRect(10, 610, 40, 600)],
              ),
            ]),
          ),
        ]),
      ]),
    );
    index.addLines(0, 800, [line('Overview', 665)]);
    final nodes = index.build();
    expect(nodes.single.title, 'Chapter One');
    final child = nodes.single.children.single;
    expect(child.title, 'Why is this important?');
    expect(child.dest!.params![1], 610);
  });
}
