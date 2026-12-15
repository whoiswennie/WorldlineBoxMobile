// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const appName = '世界线盒子';
const messageChannel = MethodChannel('worldlinebox/messages');
final workspaceRoutes = RouteObserver<ModalRoute<dynamic>>();
final _version = messageChannel
    .invokeMethod<String>('version')
    .catchError((_) => null);

/// Neutral surfaces keep artwork and messages in focus. Only actionable
/// text, connection state and primary actions use the accent.
ThemeData mobileTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  Color tone(int day, int night) => Color(dark ? night : day);
  final surface = tone(0xffffffff, 0xff202323);
  final background = tone(0xfff6f7f7, 0xff151717);
  final ink = tone(0xff202525, 0xfff1f3f3);
  final muted = tone(0xff626b6a, 0xffb5bdbb);
  final edge = tone(0xffe5e9e8, 0xff393f3f);
  final accent = tone(0xff32665a, 0xffa5d5c5);
  final soft = tone(0xffe8f2ee, 0xff2c443d);
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xff40685e),
    brightness: brightness,
    primary: accent,
    onPrimary: tone(0xffffffff, 0xff14362d),
    primaryContainer: soft,
    onPrimaryContainer: tone(0xff264f45, 0xffd0f1e6),
    secondaryContainer: tone(0xffedf0ef, 0xff373c3b),
    onSecondaryContainer: ink,
    surface: surface,
    surfaceContainerLowest: dark ? background : surface,
    surfaceContainerLow: background,
    surfaceContainer: tone(0xfff1f3f3, 0xff292d2d),
    surfaceContainerHigh: tone(0xffeeefef, 0xff303434),
    surfaceContainerHighest: tone(0xffe6ebea, 0xff3d4242),
    onSurface: ink,
    onSurfaceVariant: muted,
    outline: tone(0xff838d89, 0xff98a29e),
    outlineVariant: edge,
    surfaceTint: Colors.transparent,
    error: tone(0xffaf3843, 0xffffb4ba),
  );
  final base = ThemeData(colorScheme: scheme);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: BorderSide(color: edge),
  );
  return base.copyWith(
    scaffoldBackgroundColor: background,
    dividerColor: edge,
    dividerTheme: DividerThemeData(color: edge, thickness: 1, space: 1),
    appBarTheme: AppBarThemeData(
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: surface,
      foregroundColor: ink,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: base.textTheme.titleLarge?.copyWith(
        fontSize: 19,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
    ),
    cardTheme: CardThemeData(
      color: surface,
      elevation: 0,
      shape: shape.copyWith(side: BorderSide(color: edge)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: surface,
      modalBackgroundColor: surface,
      dragHandleColor: edge,
      dragHandleSize: const Size(38, 4),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: shape,
      backgroundColor: scheme.inverseSurface,
      elevation: 2,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 46),
        foregroundColor: ink,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(color: edge),
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: background,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      hintStyle: TextStyle(color: muted, fontSize: 14),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: BorderSide(color: accent, width: 1.5),
      ),
      prefixIconColor: muted,
      suffixIconColor: muted,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: muted,
      titleTextStyle: base.textTheme.titleMedium?.copyWith(
        color: ink,
        fontSize: 15,
      ),
      subtitleTextStyle: base.textTheme.bodyMedium?.copyWith(
        color: muted,
        fontSize: 13,
      ),
    ),
  );
}

class BrandTitle extends StatelessWidget {
  const BrandTitle({super.key, this.subtitle});
  final Widget? subtitle;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: Image.asset(
            'assets/worldlinebox-logo.png',
            width: 36,
            height: 36,
            excludeFromSemantics: true,
          ),
        ),
        const SizedBox(width: 11),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                appName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 18,
                  height: 1.3,
                  color: colors.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              DefaultTextStyle(
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: colors.onSurfaceVariant,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: subtitle ?? const AppVersion(),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class AppVersion extends StatelessWidget {
  const AppVersion({super.key});
  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _version,
    builder: (_, value) =>
        value.data == null ? const SizedBox.shrink() : Text('v${value.data}'),
  );
}

class BrandLaunch extends StatelessWidget {
  const BrandLaunch({super.key});
  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: BrandTitle()));
}
