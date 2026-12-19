import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/library_models.dart';

/// Crisp Zotero 7 inspired light neutral desktop color tokens.
class PasteColors {
  static const tabBarBg = Color(0xFFE4E5E9);
  static const tabInactive = Color(0xFFDCDDE2);
  static const toolbarBg = Color(0xFFF6F6F7);
  static const sidebar = Color(0xFFF2F3F5);
  static const surface = Color(0xFFFFFFFF);
  static const card = Color(0xFFFFFFFF);
  static const zebraOdd = Color(0xFFF7F8FA);
  static const rowHover = Color(0xFFEEF2F8);
  static const rowSelected = Color(0xFFD6E4FF);
  static const desk = Color(0xFFE5E7EB);
  static const border = Color(0xFFDCDFE4);
  static const ink = Color(0xFF18181B);
  static const inkMuted = Color(0xFF64748B);
  static const accent = Color(0xFF2563EB);
  static const accentSoft = Color(0xFFDBEAFE);
  static const readerAccent = Color(0xFF7550E6);
  static const folderBlue = Color(0xFF3B82F6);
  static const searchFocus = Color(0xFFEA580C);
  static const warmAmber = Color(0xFFD97706);
  static const emerald = Color(0xFF059669);
  static const crimson = Color(0xFFDC2626);
  static const pdfRed = Color(0xFFDC2626);
}

class PasteTheme {
  static ThemeData light() {
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final family = windows ? 'Segoe UI' : null;
    final fallback = windows
        ? const [
            'Microsoft YaHei UI',
            'Microsoft YaHei',
            '微软雅黑',
            'Noto Sans CJK SC',
            'Source Han Sans SC',
            'Segoe UI Emoji',
          ]
        : null;
    final overlayText = TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
    );
    final scheme = ColorScheme.fromSeed(
      seedColor: PasteColors.accent,
      brightness: Brightness.light,
      surface: PasteColors.surface,
    );
    return ThemeData(
      useMaterial3: true,
      fontFamily: family,
      fontFamilyFallback: fallback,
      colorScheme: scheme,
      scaffoldBackgroundColor: PasteColors.surface,
      dividerColor: PasteColors.border,
      visualDensity: VisualDensity.compact,
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 450),
        textStyle: overlayText.copyWith(fontSize: 12.5, color: Colors.white),
        decoration: BoxDecoration(
          color: const Color(0xE618181B),
          borderRadius: BorderRadius.circular(5),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: Colors.white,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: const BorderSide(color: PasteColors.border),
        ),
        textStyle: overlayText.copyWith(fontSize: 13.5, color: PasteColors.ink),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      cardTheme: CardThemeData(
        color: PasteColors.card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: const BorderSide(color: PasteColors.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5),
          borderSide: const BorderSide(color: PasteColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5),
          borderSide: const BorderSide(color: PasteColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5),
          borderSide: const BorderSide(color: PasteColors.accent, width: 1.4),
        ),
      ),
    );
  }

  static Color parseHexColor(
    String hex, {
    Color fallback = PasteColors.folderBlue,
  }) {
    final cleaned = hex.trim().replaceFirst('#', '');
    if (cleaned.length == 6) {
      final v = int.tryParse('FF$cleaned', radix: 16);
      if (v != null) return Color(v);
    } else if (cleaned.length == 8) {
      final v = int.tryParse(cleaned, radix: 16);
      if (v != null) return Color(v);
    }
    return fallback;
  }

  static Color statusColor(ReadingStatus status) => switch (status) {
    ReadingStatus.unread => const Color(0xFF64748B),
    ReadingStatus.reading => PasteColors.accent,
    ReadingStatus.read => PasteColors.emerald,
    ReadingStatus.reproducing => PasteColors.warmAmber,
    ReadingStatus.reproduced => const Color(0xFF795CB4),
  };

  static IconData statusIcon(ReadingStatus status) => switch (status) {
    ReadingStatus.unread => Icons.description_outlined,
    ReadingStatus.reading => Icons.menu_book_rounded,
    ReadingStatus.read => Icons.task_rounded,
    ReadingStatus.reproducing => Icons.science_outlined,
    ReadingStatus.reproduced => Icons.done_all_rounded,
  };

  static IconData itemTypeIcon(ItemType type) => switch (type) {
    ItemType.article => Icons.article_outlined,
    ItemType.inproceedings => Icons.description_outlined,
    ItemType.preprint => Icons.feed_outlined,
    ItemType.book => Icons.menu_book_outlined,
    ItemType.thesis => Icons.school_outlined,
    ItemType.report => Icons.assignment_outlined,
    ItemType.note => Icons.edit_note_rounded,
    ItemType.misc => Icons.insert_drive_file_outlined,
  };
}
