import 'package:flutter/material.dart';

import '../core/storage.dart';
import 'theme.dart';

/// Local to this installation, including the signed-out screens.
class Appearance extends InheritedWidget {
  const Appearance({
    super.key,
    required this.mode,
    required this.select,
    required super.child,
  });
  final ThemeMode mode;
  final ValueChanged<ThemeMode> select;
  static const storageKey = 'ui.themeMode.v1';
  static Future<ThemeMode> restore(Storage storage) async {
    try {
      final name = await storage.read(storageKey);
      return ThemeMode.values.firstWhere(
        (v) => v.name == name,
        orElse: () => ThemeMode.system,
      );
    } catch (_) {
      return ThemeMode.system;
    }
  }

  static Appearance? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<Appearance>();
  @override
  bool updateShouldNotify(Appearance oldWidget) => mode != oldWidget.mode;
}

const _options = {
  ThemeMode.system: ('حسب الجهاز', Icons.brightness_auto_outlined),
  ThemeMode.light: ('فاتح', Icons.light_mode_outlined),
  ThemeMode.dark: ('داكن', Icons.dark_mode_outlined),
};

class AppearancePicker extends StatelessWidget {
  const AppearancePicker({super.key, this.compact = false});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final settings = Appearance.of(context);
    if (settings == null) return const SizedBox.shrink();
    final current = _options[settings.mode]!;
    void choose() async {
      final value = await showModalBottomSheet<ThemeMode>(
        context: context,
        useSafeArea: true,
        builder: (c) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('مظهر التطبيق', style: Theme.of(c).textTheme.titleLarge),
                const SizedBox(height: 12),
                for (final entry in _options.entries)
                  ListTile(
                    key: ValueKey('appearance-${entry.key.name}'),
                    selected: settings.mode == entry.key,
                    selectedTileColor: c.deen.soft,
                    selectedColor: c.deen.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(actionRadius),
                    ),
                    leading: Icon(entry.value.$2),
                    title: Text(entry.value.$1),
                    trailing: settings.mode == entry.key
                        ? const Icon(Icons.check_rounded)
                        : null,
                    onTap: () => Navigator.pop(c, entry.key),
                  ),
              ],
            ),
          ),
        ),
      );
      if (value != null && context.mounted) settings.select(value);
    }

    if (compact) {
      return IconButton(
        onPressed: choose,
        icon: Icon(current.$2),
        tooltip: 'مظهر التطبيق',
      );
    }
    return ListTile(
      key: const Key('appearance-picker'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10),
      leading: Icon(current.$2),
      title: const Text('مظهر التطبيق'),
      subtitle: Text(current.$1),
      trailing: const Icon(Icons.expand_more_rounded),
      onTap: choose,
    );
  }
}
