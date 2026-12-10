import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// ⌘ on Apple platforms, Ctrl elsewhere.
bool get _apple =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// Desktops, where a keyboard is a given and shortcuts are worth showing.
bool get _desktop =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux;

/// [key] with the platform's command modifier (⌘ or Ctrl).
SingleActivator commandKey(LogicalKeyboardKey key) =>
    SingleActivator(key, meta: _apple, control: !_apple);

/// [label] followed by its shortcut, e.g. "Hide shelf (⌘\)", on desktops;
/// just [label] elsewhere. [key] is the key after the command modifier, or
/// a whole key name such as "Esc" when [command] is false.
String withShortcut(String label, String key, {bool command = true}) {
  if (!_desktop) return label;
  final keys = command ? (_apple ? '⌘$key' : 'Ctrl+$key') : key;
  return '$label ($keys)';
}

/// Whether the keyboard focus is in a text field (so Esc should leave the
/// field rather than act on the screen).
bool get textFieldHasFocus {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}
