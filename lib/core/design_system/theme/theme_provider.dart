import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';

enum AppFontStyle {
  inter,
  poppins,
  roboto,
  plusJakartaSans,
  dmSans,
  openSans,
  lato,
  montserrat,
  nunito,
  spaceGrotesk,
  lora,
  playfairDisplay,
  jetbrainsMono,
  firaCode,
}

extension AppFontStyleExtension on AppFontStyle {
  String get displayName {
    switch (this) {
      case AppFontStyle.inter:
        return 'Inter (Default)';
      case AppFontStyle.poppins:
        return 'Poppins';
      case AppFontStyle.roboto:
        return 'Roboto';
      case AppFontStyle.plusJakartaSans:
        return 'Plus Jakarta Sans';
      case AppFontStyle.dmSans:
        return 'DM Sans';
      case AppFontStyle.openSans:
        return 'Open Sans';
      case AppFontStyle.lato:
        return 'Lato';
      case AppFontStyle.montserrat:
        return 'Montserrat';
      case AppFontStyle.nunito:
        return 'Nunito';
      case AppFontStyle.spaceGrotesk:
        return 'Space Grotesk';
      case AppFontStyle.lora:
        return 'Lora (Serif)';
      case AppFontStyle.playfairDisplay:
        return 'Playfair Display (Serif)';
      case AppFontStyle.jetbrainsMono:
        return 'JetBrains Mono';
      case AppFontStyle.firaCode:
        return 'Fira Code (Mono)';
    }
  }

  TextStyle get _baseStyle {
    switch (this) {
      case AppFontStyle.inter:
        return GoogleFonts.inter();
      case AppFontStyle.poppins:
        return GoogleFonts.poppins();
      case AppFontStyle.roboto:
        return GoogleFonts.roboto();
      case AppFontStyle.plusJakartaSans:
        return GoogleFonts.plusJakartaSans();
      case AppFontStyle.dmSans:
        return GoogleFonts.dmSans();
      case AppFontStyle.openSans:
        return GoogleFonts.openSans();
      case AppFontStyle.lato:
        return GoogleFonts.lato();
      case AppFontStyle.montserrat:
        return GoogleFonts.montserrat();
      case AppFontStyle.nunito:
        return GoogleFonts.nunito();
      case AppFontStyle.spaceGrotesk:
        return GoogleFonts.spaceGrotesk();
      case AppFontStyle.lora:
        return GoogleFonts.lora();
      case AppFontStyle.playfairDisplay:
        return GoogleFonts.playfairDisplay();
      case AppFontStyle.jetbrainsMono:
        return GoogleFonts.jetBrainsMono();
      case AppFontStyle.firaCode:
        return GoogleFonts.firaCode();
    }
  }

  String? get fontFamily => _baseStyle.fontFamily;

  TextTheme applyToTextTheme(TextTheme base) {
    switch (this) {
      case AppFontStyle.inter:
        return GoogleFonts.interTextTheme(base);
      case AppFontStyle.poppins:
        return GoogleFonts.poppinsTextTheme(base);
      case AppFontStyle.roboto:
        return GoogleFonts.robotoTextTheme(base);
      case AppFontStyle.plusJakartaSans:
        return GoogleFonts.plusJakartaSansTextTheme(base);
      case AppFontStyle.dmSans:
        return GoogleFonts.dmSansTextTheme(base);
      case AppFontStyle.openSans:
        return GoogleFonts.openSansTextTheme(base);
      case AppFontStyle.lato:
        return GoogleFonts.latoTextTheme(base);
      case AppFontStyle.montserrat:
        return GoogleFonts.montserratTextTheme(base);
      case AppFontStyle.nunito:
        return GoogleFonts.nunitoTextTheme(base);
      case AppFontStyle.spaceGrotesk:
        return GoogleFonts.spaceGroteskTextTheme(base);
      case AppFontStyle.lora:
        return GoogleFonts.loraTextTheme(base);
      case AppFontStyle.playfairDisplay:
        return GoogleFonts.playfairDisplayTextTheme(base);
      case AppFontStyle.jetbrainsMono:
        return GoogleFonts.jetBrainsMonoTextTheme(base);
      case AppFontStyle.firaCode:
        return GoogleFonts.firaCodeTextTheme(base);
    }
  }

  TextStyle previewTextStyle({
    required double fontSize,
    required FontWeight fontWeight,
    required Color color,
  }) {
    return _baseStyle.copyWith(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
    );
  }
}

class FontStyleNotifier extends Notifier<AppFontStyle> {
  static const _fontKey = 'app_font_style';

  @override
  AppFontStyle build() {
    _loadFont();
    return AppFontStyle.inter;
  }

  Future<void> _loadFont() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_fontKey);
    if (saved != null) {
      state = AppFontStyle.values.firstWhere(
        (e) => e.toString() == saved,
        orElse: () => AppFontStyle.inter,
      );
    }
  }

  Future<void> setFontStyle(AppFontStyle style) async {
    state = style;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_fontKey, style.toString());
  }
}

final fontStyleProvider = NotifierProvider<FontStyleNotifier, AppFontStyle>(
  FontStyleNotifier.new,
);

enum AppThemeType {
  white,
  blueGradient,
  pink,
  emerald,
  ocean,
  midnight,
  sunset,
  softBlue,
  lavender,
}

extension AppThemePalette on AppThemeType {
  String get displayName {
    switch (this) {
      case AppThemeType.white:
        return 'White (Light)';
      case AppThemeType.blueGradient:
        return 'Blue Gradient (Dark)';
      case AppThemeType.pink:
        return 'Pink (Dark)';
      case AppThemeType.emerald:
        return 'Emerald (Dark)';
      case AppThemeType.ocean:
        return 'Ocean (Dark)';
      case AppThemeType.midnight:
        return 'Midnight (Dark)';
      case AppThemeType.sunset:
        return 'Sunset Amber (Dark)';
      case AppThemeType.softBlue:
        return 'Soft Blue (Light)';
      case AppThemeType.lavender:
        return 'Lavender (Light)';
    }
  }

  bool get isLight =>
      this == AppThemeType.white ||
      this == AppThemeType.softBlue ||
      this == AppThemeType.lavender;

  bool get isDark => !isLight;

  Color get accentColor {
    switch (this) {
      case AppThemeType.white:
      case AppThemeType.blueGradient:
        return AppColors.primary;
      case AppThemeType.pink:
        return const Color(0xFFD946EF);
      case AppThemeType.emerald:
        return const Color(0xFF10B981);
      case AppThemeType.ocean:
        return const Color(0xFF14B8A6);
      case AppThemeType.midnight:
        return const Color(0xFF6366F1);
      case AppThemeType.sunset:
        return const Color(0xFFF59E0B);
      case AppThemeType.softBlue:
        return const Color(0xFF2563EB);
      case AppThemeType.lavender:
        return const Color(0xFF7C3AED);
    }
  }

  /// Solid color for top nav bar (null when [navGradient] is used).
  Color? get navColor {
    switch (this) {
      case AppThemeType.white:
      case AppThemeType.blueGradient:
        return null;
      case AppThemeType.pink:
        return AppColors.pinkThemeNav;
      case AppThemeType.emerald:
        return const Color(0xFF022C22);
      case AppThemeType.ocean:
        return const Color(0xFF0F3D3E);
      case AppThemeType.midnight:
        return const Color(0xFF09090B);
      case AppThemeType.sunset:
        return const Color(0xFF2A1215);
      case AppThemeType.softBlue:
        return const Color(0xFF1E3A8A);
      case AppThemeType.lavender:
        return const Color(0xFF312E81);
    }
  }

  Gradient? get navGradient {
    if (navColor != null) return null;
    return const LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [AppColors.primaryDark, AppColors.slate900],
    );
  }

  /// Solid color for sidebars (null when [sidebarGradient] is used).
  Color? get sidebarColor {
    switch (this) {
      case AppThemeType.white:
      case AppThemeType.blueGradient:
        return null;
      case AppThemeType.pink:
        return AppColors.pinkThemeSidebar;
      case AppThemeType.emerald:
        return const Color(0xFF064E3B);
      case AppThemeType.ocean:
        return const Color(0xFF134E4A);
      case AppThemeType.midnight:
        return const Color(0xFF18181B);
      case AppThemeType.sunset:
        return const Color(0xFF3B1518);
      case AppThemeType.softBlue:
        return const Color(0xFF1E40AF);
      case AppThemeType.lavender:
        return const Color(0xFF3730A3);
    }
  }

  Gradient? get sidebarGradient {
    if (sidebarColor != null) return null;
    return const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [AppColors.primaryDark, AppColors.slate900],
    );
  }

  Color? get mainBackgroundColor {
    switch (this) {
      case AppThemeType.white:
        return null;
      case AppThemeType.blueGradient:
      case AppThemeType.ocean:
      case AppThemeType.sunset:
        return null;
      case AppThemeType.pink:
        return AppColors.pinkThemeMain;
      case AppThemeType.emerald:
        return const Color(0xFF0F1715);
      case AppThemeType.midnight:
        return const Color(0xFF111113);
      case AppThemeType.softBlue:
        return const Color(0xFFF0F7FF);
      case AppThemeType.lavender:
        return const Color(0xFFF5F3FF);
    }
  }

  Gradient? get mainBackgroundGradient {
    switch (this) {
      case AppThemeType.blueGradient:
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF0F172A),
            Color(0xFF1E3A8A),
            Color(0xFF020617),
          ],
        );
      case AppThemeType.ocean:
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF0F172A),
            Color(0xFF0F766E),
            Color(0xFF042F2E),
          ],
        );
      case AppThemeType.sunset:
        return const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF181416),
            Color(0xFF3B1518),
            Color(0xFF120B0D),
          ],
        );
      default:
        return null;
    }
  }

  List<Color> get previewColors {
    switch (this) {
      case AppThemeType.white:
        return [Colors.white, AppColors.primary];
      case AppThemeType.blueGradient:
        return [const Color(0xFF1E3A8A), const Color(0xFF0F172A)];
      case AppThemeType.pink:
        return [AppColors.pinkThemeSidebar, const Color(0xFFD946EF)];
      case AppThemeType.emerald:
        return [const Color(0xFF064E3B), const Color(0xFF10B981)];
      case AppThemeType.ocean:
        return [const Color(0xFF0F766E), const Color(0xFF14B8A6)];
      case AppThemeType.midnight:
        return [const Color(0xFF18181B), const Color(0xFF6366F1)];
      case AppThemeType.sunset:
        return [const Color(0xFF3B1518), const Color(0xFFF59E0B)];
      case AppThemeType.softBlue:
        return [const Color(0xFFE0F2FE), const Color(0xFF2563EB)];
      case AppThemeType.lavender:
        return [const Color(0xFFEDE9FE), const Color(0xFF7C3AED)];
    }
  }
}

class ThemeNotifier extends Notifier<AppThemeType> {
  static const _themeKey = 'app_theme_type';
  // Legacy key for migration if needed
  static const _legacyThemeKey = 'theme_mode';

  @override
  AppThemeType build() {
    _loadTheme();
    return AppThemeType.white; // Default until loaded
  }

  Future<void> _loadTheme() async {
    final prefs = await SharedPreferences.getInstance();
    
    // Check for legacy theme setting first if new setting is not found
    final String? themeTypeString = prefs.getString(_themeKey);
    
    if (themeTypeString != null) {
      state = AppThemeType.values.firstWhere(
        (e) => e.toString() == themeTypeString,
        orElse: () => AppThemeType.white,
      );
    } else {
      // Migrate from old bool if it exists
      final isDark = prefs.getBool(_legacyThemeKey);
      if (isDark != null) {
        state = isDark ? AppThemeType.blueGradient : AppThemeType.white;
        // Save using the new format
        await prefs.setString(_themeKey, state.toString());
      }
    }
  }

  Future<void> setTheme(AppThemeType type) async {
    state = type;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeKey, type.toString());
  }
}

final themeProvider = NotifierProvider<ThemeNotifier, AppThemeType>(ThemeNotifier.new);
