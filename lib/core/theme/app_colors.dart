import 'package:material_ui/material_ui.dart';

/// EVYAHE palette, from the brand identity guide.
///
/// Four brand colors: Electric Teal, Energy Cyan, Midnight Navy and Pure
/// White. The rest are tints and shades of those four, plus status colors
/// that are always paired with a text label so that meaning never depends on
/// color alone.
///
/// Teal and cyan are bright, so they are used for fills, lines, rings and
/// icons with navy on top. Text on white uses navy, or the darker
/// [cyanDeep] and [tealDeep] shades, which keep a 4.5:1 contrast.
class AppColors {
  AppColors._();

  // Brand
  static const teal = Color(0xFF00E699); // Electric Teal: accent
  static const cyan = Color(0xFF00B4D8); // Energy Cyan: primary
  static const navy = Color(0xFF0B1120); // Midnight Navy: text, dark surfaces
  static const white = Color(0xFFFFFFFF); // Pure White: background

  /// The logo's teal-to-cyan sweep, for primary buttons and brand marks.
  static const brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [teal, cyan],
  );

  // Derived from cyan
  static const cyanLight = Color(0xFFB6EBF5); // hero cards, navy text
  static const cyanSoft = Color(0xFFE5F7FB);
  static const cyanMist = Color(0xFFF3FAFC);
  static const cyanDeep = Color(0xFF00758C); // text-safe on white

  // Derived from teal
  static const tealSoft = Color(0xFFE2FBF1);
  static const tealDeep = Color(0xFF007A55); // text-safe on white

  // Text and lines (navy and its greys)
  static const ink = navy;
  static const inkSoft = Color(0xFF5B6779);
  static const inkFaint = Color(0xFF98A3B3);
  static const line = Color(0xFFE3E9F0);

  // Status
  static const success = Color(0xFF15936A);
  static const successSoft = Color(0xFFE2F5EE);
  static const warning = Color(0xFFC98512);
  static const warningSoft = Color(0xFFFFF3DC);
  static const danger = Color(0xFFD9485F);
  static const dangerSoft = Color(0xFFFDE8EC);
}
