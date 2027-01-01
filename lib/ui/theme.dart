import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Brand fills are kept separate from foreground colors for contrast.
const navy = Color(0xFF272B73);
const orange = Color(0xFFE95F24);
const brandGradient = LinearGradient(
  begin: Alignment.topRight,
  end: Alignment.bottomLeft,
  colors: [Color(0xFF202453), Color(0xFF383D8A)],
);
const actionRadius = 14.0;
const panelRadius = 18.0;

class DeenColors {
  const DeenColors(this.dark);
  final bool dark;
  Color get page => dark ? const Color(0xFF0E1129) : const Color(0xFFF5F6FA);
  Color get surface => dark ? const Color(0xFF191E3B) : Colors.white;
  Color get inset => dark ? const Color(0xFF232947) : const Color(0xFFF2F4FA);
  Color get panel => dark ? const Color(0xFF1B2145) : const Color(0xFFEEEFF7);
  Color get edge => dark ? const Color(0xFF343B5E) : const Color(0xFFE1E4EF);
  Color get outline => dark ? const Color(0xFF848CB6) : const Color(0xFF969CB8);
  Color get text => dark ? const Color(0xFFF5F6FF) : const Color(0xFF191C46);
  Color get secondary =>
      dark ? const Color(0xFFC7CBE1) : const Color(0xFF535D76);
  Color get muted => dark ? const Color(0xFFA9AFCB) : const Color(0xFF646D83);
  Color get primary => dark ? const Color(0xFFC8CBFF) : navy;
  Color get solid => dark ? const Color(0xFF5056AE) : navy;
  Color get soft => dark ? const Color(0xFF2B315C) : const Color(0xFFE8EAFE);
  Color get success => dark ? const Color(0xFF65E1CA) : const Color(0xFF006E5C);
  Color get paid => dark ? const Color(0xFF087665) : const Color(0xFF007460);
  Color get mint => dark ? const Color(0xFF163343) : const Color(0xFFE2F5EF);
  Color get warm => dark ? const Color(0xFFFFA677) : const Color(0xFFB54012);
  Color get peach => dark ? const Color(0xFF412B38) : const Color(0xFFFFF1E9);
  Color get danger => dark ? const Color(0xFFFF9BA9) : const Color(0xFFBE123C);
  Color get dangerStrong =>
      dark ? const Color(0xFFFFBBC8) : const Color(0xFF881337);
  Color get dangerSoft =>
      dark ? const Color(0xFF422436) : const Color(0xFFFFF1F2);
}

extension DeenTheme on BuildContext {
  DeenColors get deen => Theme.of(this).brightness == Brightness.dark
      ? const DeenColors(true)
      : const DeenColors(false);
}

TextStyle appText(
  double size, {
  FontWeight weight = FontWeight.w700,
  Color? color,
  double height = 1.5,
}) => TextStyle(
  fontFamily: 'Cairo',
  fontFamilyFallback: const ['Money', 'Symbols'],
  fontSize: size,
  fontWeight: weight,
  color: color,
  height: height,
  leadingDistribution: TextLeadingDistribution.even,
);

ThemeData appTheme([Brightness brightness = Brightness.light]) {
  final dark = brightness == Brightness.dark;
  final p = DeenColors(dark);
  final scheme = ColorScheme.fromSeed(seedColor: navy, brightness: brightness)
      .copyWith(
        primary: p.primary,
        onPrimary: dark ? navy : Colors.white,
        primaryContainer: p.soft,
        onPrimaryContainer: p.primary,
        secondary: p.success,
        onSecondary: dark ? const Color(0xFF053831) : Colors.white,
        secondaryContainer: p.soft,
        onSecondaryContainer: p.primary,
        tertiary: p.warm,
        tertiaryContainer: p.peach,
        onTertiaryContainer: p.warm,
        error: p.danger,
        onError: dark ? const Color(0xFF4C1024) : Colors.white,
        errorContainer: p.dangerSoft,
        onErrorContainer: p.dangerStrong,
        surface: p.surface,
        onSurface: p.text,
        onSurfaceVariant: p.secondary,
        surfaceContainerLowest: p.page,
        surfaceContainerLow: p.surface,
        surfaceContainer: p.inset,
        surfaceContainerHigh: p.inset,
        surfaceContainerHighest: p.soft,
        outline: p.outline,
        outlineVariant: p.edge,
        surfaceTint: Colors.transparent,
      );
  final typography =
      TextTheme(
            headlineLarge: appText(28, weight: FontWeight.w900, height: 1.25),
            headlineSmall: appText(24, weight: FontWeight.w900, height: 1.35),
            titleLarge: appText(18, weight: FontWeight.w900),
            titleMedium: appText(16, weight: FontWeight.w800),
            titleSmall: appText(14, weight: FontWeight.w800),
            bodyLarge: appText(14),
            bodyMedium: appText(12, weight: FontWeight.w600),
            bodySmall: appText(11, weight: FontWeight.w600),
            labelLarge: appText(12, weight: FontWeight.w800),
            labelMedium: appText(11, weight: FontWeight.w800),
            labelSmall: appText(10, weight: FontWeight.w800),
          )
          .apply(bodyColor: p.text, displayColor: p.text)
          .copyWith(
            bodySmall: appText(11, weight: FontWeight.w600, color: p.secondary),
          );
  final shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(actionRadius),
  );
  final cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(panelRadius),
    side: BorderSide(color: p.edge),
  );
  final label = appText(13, weight: FontWeight.w800);
  const pad = EdgeInsets.symmetric(horizontal: 12, vertical: 10);
  const size = Size(44, 48);
  final filled = FilledButton.styleFrom(
    backgroundColor: p.solid,
    foregroundColor: Colors.white,
    shape: shape,
    minimumSize: size,
    padding: pad,
    textStyle: label,
  );
  OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(actionRadius),
    borderSide: BorderSide(color: c, width: w),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: 'Cairo',
    fontFamilyFallback: const ['Money', 'Symbols'],
    scaffoldBackgroundColor: p.page,
    canvasColor: p.surface,
    cardColor: p.surface,
    textTheme: typography,
    dividerColor: p.edge,
    iconTheme: IconThemeData(color: p.primary),
    listTileTheme: ListTileThemeData(iconColor: p.primary, textColor: p.text),
    appBarTheme: AppBarTheme(
      backgroundColor: p.surface,
      foregroundColor: p.primary,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 0,
      toolbarHeight: 60,
      titleTextStyle: appText(16, color: p.text, weight: FontWeight.w900),
      systemOverlayStyle: systemBars(brightness),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface,
      isDense: true,
      labelStyle: appText(12, color: p.secondary, weight: FontWeight.w700),
      hintStyle: appText(13, color: p.muted, weight: FontWeight.w600),
      prefixIconColor: p.secondary,
      suffixIconColor: p.secondary,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: border(p.edge),
      enabledBorder: border(p.edge),
      focusedBorder: border(p.primary, 1.6),
      errorBorder: border(p.danger),
      focusedErrorBorder: border(p.danger, 1.6),
    ),
    filledButtonTheme: FilledButtonThemeData(style: filled),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: filled.copyWith(elevation: const WidgetStatePropertyAll(0)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.primary,
        minimumSize: size,
        padding: pad,
        textStyle: label,
        shape: shape,
        side: BorderSide(color: p.outline),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.primary,
        textStyle: appText(12, weight: FontWeight.w800),
        shape: shape,
        minimumSize: const Size(36, 40),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.surface,
      selectedColor: p.soft,
      labelStyle: appText(12, color: p.text, weight: FontWeight.w800),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      side: BorderSide(color: p.edge),
      showCheckmark: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      modalBackgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: p.outline,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      elevation: 0,
      shape: cardShape,
      surfaceTintColor: Colors.transparent,
    ),
    dividerTheme: DividerThemeData(color: p.edge, thickness: 1),
    drawerTheme: DrawerThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: cardShape,
    ),
    popupMenuTheme: PopupMenuThemeData(color: p.surface, shape: shape),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: p.surface,
      rangePickerBackgroundColor: p.page,
      headerBackgroundColor: p.soft,
      headerForegroundColor: p.text,
      rangePickerHeaderBackgroundColor: p.surface,
      rangePickerHeaderForegroundColor: p.text,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: dark ? p.soft : navy,
      contentTextStyle: appText(13, color: Colors.white),
      actionTextColor: const Color(0xFFFFC69C),
    ),
  );
}

SystemUiOverlayStyle systemBars(Brightness brightness) {
  final icons = brightness == Brightness.dark
      ? Brightness.light
      : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: icons,
    statusBarBrightness: brightness,
    systemNavigationBarColor: DeenColors(brightness == Brightness.dark).surface,
    systemNavigationBarIconBrightness: icons,
  );
}
