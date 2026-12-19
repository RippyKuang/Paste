import 'package:material_ui/material_ui.dart';

void showPasteLicenses(BuildContext context) {
  showLicensePage(
    context: context,
    applicationName: 'Paste',
    applicationLegalese:
        'Copyright © 2026 Paste contributors\n'
        'GPL-3.0-only · 本软件不提供任何担保。\n'
        '请在 paste_app 条目中查看许可证全文。',
  );
}
