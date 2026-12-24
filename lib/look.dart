import 'package:material_ui/material_ui.dart';

/// Colours and shapes of the interface.
///
/// One accent only, the orange of the app icon, on neutral sand or charcoal
/// backgrounds. The other colours are kept for what they mean on the map and
/// in the banners: blue route, red jams and alerts, purple danger zones.
class Look {
  Look._();

  static const orange = Color(0xFFFF9100);

  /// On the orange: white would not be readable enough while driving.
  static const onOrange = Color(0xFF212121);
  static const alert = Color(0xFFE53935);

  /// Whether the map, and so every screen and dialog, is in night colours.
  static final night = ValueNotifier(false);

  static const cardRadius = 26.0, blockRadius = 18.0;

  static final _day = _theme(
    brightness: Brightness.light,
    card: const Color(0xFFFFFDFA),
    block: const Color(0xFFF5F0E8),
    line: const Color(0xFFE3DACD),
    ink: const Color(0xFF2A2521),
    muted: const Color(0xFF6F645B),
    tint: const Color(0xFFFFE9CC),
    onTint: const Color(0xFF7A4200),
  );
  static final _night = _theme(
    brightness: Brightness.dark,
    card: const Color(0xFF262427),
    block: const Color(0xFF343135),
    line: const Color(0xFF4A464C),
    ink: const Color(0xFFF5F0EA),
    muted: const Color(0xFFB3AAA3),
    tint: const Color(0xFF4A3318),
    onTint: const Color(0xFFFFB65C),
  );

  static ThemeData theme({required bool night}) => night ? _night : _day;

  /// [block]: areas set apart inside a [card]. [tint]: a faint orange for
  /// what is chosen, or for buttons of second rank.
  static ThemeData _theme({
    required Brightness brightness,
    required Color card,
    required Color block,
    required Color line,
    required Color ink,
    required Color muted,
    required Color tint,
    required Color onTint,
  }) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: orange,
      onPrimary: onOrange,
      primaryContainer: tint,
      onPrimaryContainer: onTint,
      secondary: orange,
      onSecondary: onOrange,
      secondaryContainer: tint,
      onSecondaryContainer: onTint,
      error: alert,
      onError: Colors.white,
      surface: card,
      onSurface: ink,
      onSurfaceVariant: muted,
      surfaceContainerLowest: card,
      surfaceContainerLow: card,
      surfaceContainer: card,
      surfaceContainerHigh: card,
      surfaceContainerHighest: block,
      surfaceTint: Colors.transparent,
      outline: muted,
      outlineVariant: line,
    );
    const bold = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: card,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(shape: const StadiumBorder(), textStyle: bold),
      ),
      // Orange text on a light card is too faint.
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: onTint, textStyle: bold),
      ),
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: muted)),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: card,
        foregroundColor: orange,
        shape: const CircleBorder(),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: block,
        selectedColor: tint,
        checkmarkColor: onTint,
        side: BorderSide.none,
        shape: const StadiumBorder(),
        labelStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ink),
        iconTheme: const IconThemeData(color: orange, size: 18),
      ),
      cardTheme: CardThemeData(
        color: card,
        elevation: 4,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius)),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(blockRadius)),
      ),
      sliderTheme: SliderThemeData(
        inactiveTrackColor: line,
        activeTickMarkColor: Colors.transparent,
        inactiveTickMarkColor: Colors.transparent,
        valueIndicatorColor: orange,
        valueIndicatorTextStyle: bold.copyWith(color: onOrange),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? orange : line),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
    );
  }
}

/// A few exclusive choices side by side, the current one in a raised pill.
class PillChoice<T> extends StatelessWidget {
  final List<(T value, IconData? icon, String label)> choices;
  final T selected;

  /// Null while a choice cannot be made.
  final ValueChanged<T>? onChanged;
  final double height;

  /// Behind the pills; to change when the row lies on a block already.
  final Color? background;

  const PillChoice({
    super.key,
    required this.choices,
    required this.selected,
    required this.onChanged,
    this.height = 48,
    this.background,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return Container(
      height: height,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: background ?? scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(height / 2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (value, icon, label) in choices)
            Expanded(
              child: Semantics(
                button: true,
                selected: value == selected,
                inMutuallyExclusiveGroup: true,
                child: Material(
                  color: value != selected
                      ? Colors.transparent
                      : dark
                          ? const Color(0xFF5A555C)
                          : scheme.surface,
                  elevation: value == selected ? 2 : 0,
                  shape: const StadiumBorder(),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: onChanged == null || value == selected ? null : () => onChanged!(value),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (icon != null) ...[
                            Icon(icon, size: 19, color: value == selected ? Look.orange : scheme.onSurfaceVariant),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: value == selected ? scheme.onSurface : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Icon on a small orange tile, at the start of a settings line.
class IconTile extends StatelessWidget {
  final IconData icon;
  const IconTile(this.icon, {super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(color: Look.orange, borderRadius: BorderRadius.circular(11)),
        child: Icon(icon, size: 21, color: Look.onOrange),
      );
}

/// Rounded banner over the map: danger zone (purple) or alert (red).
class MapBanner extends StatelessWidget {
  final Color color;
  final String text;
  const MapBanner({super.key, required this.color, required this.text});

  @override
  Widget build(BuildContext context) => Material(
        color: color,
        elevation: 4,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              const Icon(Icons.warning_rounded, color: Colors.white),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      );
}
