import 'dart:io';

// A searchable PDF without a bookmark tree, with one content stream per page.
File textPdf(
  Directory dir,
  String name,
  List<List<String>> pages, {
  Map<int, String> annotations = const {},
  Map<int, String> graphics = const {},
}) {
  final kids = [for (var i = 0; i < pages.length; i++) '${4 + i} 0 R']
      .join(' ');
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [$kids] /Count ${pages.length} >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    for (var i = 0; i < pages.length; i++)
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
          '${annotations.containsKey(i) ? "/Annots [${annotations[i]}] " : ""}'
          '/Resources << /Font << /F1 3 0 R >> >> /Contents ${4 + pages.length + i} 0 R >>',
  ];
  for (final (index, lines) in pages.indexed) {
    final content =
        'BT /F1 12 Tf 60 735 Td 18 TL '
        '${lines.map((s) => '($s) Tj T*').join(' ')} ET\n${graphics[index] ?? ''}';
    objects.add('<< /Length ${content.length} >>\nstream\n$content\nendstream');
  }
  final pdf = StringBuffer('%PDF-1.5\n');
  final offsets = <int>[];
  for (final obj in objects) {
    offsets.add(pdf.length);
    pdf.writeln('${offsets.length} 0 obj\n$obj\nendobj');
  }
  final xref = pdf.length;
  pdf.writeln('xref\n0 ${objects.length + 1}\n0000000000 65535 f ');
  for (final offset in offsets) {
    pdf.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  pdf.writeln(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF',
  );
  return File('${dir.path}/$name.pdf')..writeAsStringSync(pdf.toString());
}
