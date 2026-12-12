import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import 'theme.dart';

/// A color scheme the reader can pick: the accent [seed] plus matching
/// light-mode page and card colors.
class ThemePalette {
  const ThemePalette(
    this.id,
    this.name, {
    required this.seed,
    required this.background,
    required this.card,
  });

  /// Saved on the device; don't change once shipped.
  final String id;
  final String name;
  final Color seed;
  final Color background;
  final Color card;

  ThemeData light() =>
      BookBuddyTheme.light(seed: seed, background: background, card: card);

  /// Dark mode tints near-black with [seed]; Terracotta keeps its walnut.
  ThemeData dark() => id == 'terracotta'
      ? BookBuddyTheme.dark()
      : BookBuddyTheme.dark(
          seed: seed,
          background: Color.lerp(const Color(0xFF151413), seed, 0.05)!,
          card: Color.lerp(const Color(0xFF221F1D), seed, 0.08)!,
        );
}

const themePalettes = [
  ThemePalette(
    'terracotta',
    'Terracotta',
    seed: Color(0xFFB85D3B),
    background: Color(0xFFFAF6F0),
    card: Color(0xFFF3ECE1),
  ),
  ThemePalette(
    'sage',
    'Sage',
    seed: Color(0xFF5E7D5A),
    background: Color(0xFFF6F7F2),
    card: Color(0xFFECEFE5),
  ),
  ThemePalette(
    'teal',
    'Deep teal',
    seed: Color(0xFF2E7D7A),
    background: Color(0xFFF3F8F7),
    card: Color(0xFFE5EFEE),
  ),
  ThemePalette(
    'ink',
    'Ink blue',
    seed: Color(0xFF3A6EA5),
    background: Color(0xFFF5F7FA),
    card: Color(0xFFE9EEF5),
  ),
  ThemePalette(
    'plum',
    'Plum',
    seed: Color(0xFF7B4B8A),
    background: Color(0xFFF9F5FA),
    card: Color(0xFFF0E8F2),
  ),
  ThemePalette(
    'rose',
    'Rose',
    seed: Color(0xFFC2506E),
    background: Color(0xFFFCF5F6),
    card: Color(0xFFF5E8EC),
  ),
  ThemePalette(
    'ochre',
    'Ochre',
    seed: Color(0xFFB8862B),
    background: Color(0xFFFBF7EE),
    card: Color(0xFFF3ECDB),
  ),
  ThemePalette(
    'slate',
    'Slate',
    seed: Color(0xFF56606B),
    background: Color(0xFFF6F6F5),
    card: Color(0xFFECECEA),
  ),
];

const themePalettePrefsKey = 'appearance.palette';
const themeModePrefsKey = 'appearance.theme_mode';

/// The reader's color scheme, saved on this device.
final themePaletteProvider =
    NotifierProvider<ThemePaletteNotifier, ThemePalette>(
      ThemePaletteNotifier.new,
    );

class ThemePaletteNotifier extends Notifier<ThemePalette> {
  @override
  ThemePalette build() {
    final saved = ref
        .watch(sharedPreferencesProvider)
        ?.getString(themePalettePrefsKey);
    return themePalettes.firstWhere(
      (p) => p.id == saved,
      orElse: () => themePalettes.first,
    );
  }

  void select(ThemePalette palette) {
    state = palette;
    ref
        .read(sharedPreferencesProvider)
        ?.setString(themePalettePrefsKey, palette.id);
  }
}

/// Light, dark, or following the system, saved on this device.
final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    final saved = ref
        .watch(sharedPreferencesProvider)
        ?.getString(themeModePrefsKey);
    return ThemeMode.values.firstWhere(
      (m) => m.name == saved,
      orElse: () => ThemeMode.system,
    );
  }

  void select(ThemeMode mode) {
    state = mode;
    ref
        .read(sharedPreferencesProvider)
        ?.setString(themeModePrefsKey, mode.name);
  }
}

/// Opens the color scheme and light/dark picker in a sheet.
Future<void> showAppearanceSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      // Wider than Material's 640 so all the schemes fit on one line.
      constraints: const BoxConstraints(maxWidth: 720),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Appearance', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              const AppearancePicker(),
            ],
          ),
        ),
      ),
    );

/// Swatches for each color scheme, and a light/dark/system switch. Changes
/// apply straight away.
class AppearancePicker extends ConsumerWidget {
  const AppearancePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = ref.watch(themePaletteProvider);
    final mode = ref.watch(themeModeProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Color scheme', style: theme.textTheme.labelLarge),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 10,
          children: [
            for (final p in themePalettes)
              _PaletteOption(
                palette: p,
                selected: p.id == current.id,
                onTap: () => ref.read(themePaletteProvider.notifier).select(p),
              ),
          ],
        ),
        const SizedBox(height: 20),
        Text('Mode', style: theme.textTheme.labelLarge),
        const SizedBox(height: 10),
        SegmentedButton<ThemeMode>(
          key: const Key('theme_mode'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(
              value: ThemeMode.system,
              icon: Icon(Icons.brightness_auto_rounded),
              label: Text('System'),
            ),
            ButtonSegment(
              value: ThemeMode.light,
              icon: Icon(Icons.light_mode_rounded),
              label: Text('Light'),
            ),
            ButtonSegment(
              value: ThemeMode.dark,
              icon: Icon(Icons.dark_mode_rounded),
              label: Text('Dark'),
            ),
          ],
          selected: {mode},
          onSelectionChanged: (s) =>
              ref.read(themeModeProvider.notifier).select(s.single),
        ),
      ],
    );
  }
}

class _PaletteOption extends StatelessWidget {
  const _PaletteOption({
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  final ThemePalette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final swatch = ColorScheme.fromSeed(seedColor: palette.seed);
    return Semantics(
      button: true,
      selected: selected,
      label: palette.name,
      excludeSemantics: true,
      child: InkWell(
        key: Key('palette_${palette.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          width: 64,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [swatch.primary, swatch.primaryContainer],
                    ),
                    border: Border.all(
                      color: selected
                          ? theme.colorScheme.onSurface
                          : theme.colorScheme.outlineVariant,
                      width: selected ? 3 : 1,
                    ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 20,
                          color: swatch.onPrimary,
                        )
                      : null,
                ),
                const SizedBox(height: 6),
                Text(
                  palette.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: selected ? FontWeight.w700 : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
