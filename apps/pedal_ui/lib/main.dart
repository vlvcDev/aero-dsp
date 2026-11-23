import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

part 'transcription.dart';
part 'tab_editor.dart';
part 'capture_carousel.dart';
part 'practice_tabs.dart';
part 'chords.dart';
part 'phrase_tab.dart';
part 'node_editor.dart';
part 'node_canvas.dart';
part 'node_cables.dart';
part 'node_audio.dart';
part 'tone_workbench.dart';
part 'node_library.dart';
part 'tone_browser.dart';
part 'scales.dart';
part 'tuner.dart';
part 'help.dart';
part 'tone_lab.dart';
part 'board.dart';
part 'board_view.dart';
part 'node_face.dart';
part 'deck_panels.dart';
part 'deck_sliders.dart';
part 'deck_graphs.dart';
part 'deck_pickers.dart';
part 'visual_activity.dart';
part 'command_bar.dart';

const _windowChromeChannel = MethodChannel('aero_dsp/window_chrome');

void main() => runApp(const PedalApp());

abstract final class LostChrome {
  static const midnight = Color(0xff030a1a);
  static const navy = Color(0xff071b42);
  static const ocean = Color(0xff083d86);
  static const cobalt = Color(0xff126dc3);
  static const electric = Color(0xff29b9ff);
  static const ice = Color(0xffbceeff);
  static const pearl = Color(0xffeffbff);
  static const lime = Color(0xffc9ff68);
  static const glass = Color(0xff102b5b);
}

/// The engine's clean-input pitch analyzer, shared by the tuner and every
/// scored practice run. Screens [hold] it while open and [release] it when
/// they close; it stays on until the last one closes, so a practice run
/// opened from inside Daily Drill cannot switch it off under the drill.
class PitchAnalyzer {
  PitchAnalyzer._();
  static final instance = PitchAnalyzer._();

  /// Sends the on/off request to the engine; set once by the app.
  Future<void> Function(bool enabled)? send;
  int _holders = 0;

  Future<void> hold() async {
    _holders++;
    if (_holders == 1) await send?.call(true);
  }

  Future<void> release() async {
    if (_holders == 0) return;
    _holders--;
    if (_holders == 0) await send?.call(false);
  }
}

/// Small settings that make the app pick up where the player left off
/// (practice tempo, the last scale and progression, tuner A4, ...), kept in
/// one JSON file. Under `flutter test` nothing is read or written.
class PracticeMemory {
  PracticeMemory({String? path}) : path = path ?? _defaultPath();
  static final instance = PracticeMemory();

  final String path;
  Map<String, Object?> _values = {};
  Future<void>? _loading;
  Timer? _save;

  static bool get _testing => Platform.environment['FLUTTER_TEST'] == 'true';

  static String _defaultPath() {
    final stateHome = Platform.environment['XDG_STATE_HOME'];
    final home = Platform.environment['HOME'] ?? '.';
    final root =
        stateHome?.isNotEmpty == true ? stateHome! : '$home/.local/state';
    return '$root/lost-audio/practice-state.json';
  }

  /// Reads the file once; later calls return the same future.
  Future<void> load() => _loading ??= () async {
        if (_testing && path == _defaultPath()) return;
        try {
          _values = Map<String, Object?>.from(
              jsonDecode(await File(path).readAsString()) as Map);
        } catch (_) {
          // Missing or unreadable: start fresh.
        }
      }();

  T? get<T>(String key) {
    final value = _values[key];
    return value is T ? value : null;
  }

  int intOr(String key, int fallback) =>
      (_values[key] as num?)?.toInt() ?? fallback;

  void set(String key, Object? value) {
    if (_values[key] == value) return;
    _values[key] = value;
    if (_testing && path == _defaultPath()) return;
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), flush);
  }

  Future<void> flush() async {
    _save?.cancel();
    try {
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(_values));
    } catch (_) {
      // Remembering is a convenience; never fail the action over it.
    }
  }
}

/// Undo for big tone changes (loading a preset or capture, applying a Tone
/// Maker rig or a Tone Lab change, removing a pedal). Each records the rig as
/// it was before; [undo] puts it back exactly, including which preset it was.
class RigHistory {
  RigHistory._();
  static final instance = RigHistory._();

  /// The engine; set once by the app. Without it nothing is recorded.
  ControlClient? client;
  final _entries = <(String, Map<String, dynamic>)>[];

  /// Bumps whenever the history changes, so an undo button can update.
  final changes = ValueNotifier<int>(0);

  bool get canUndo => _entries.isNotEmpty;
  String? get lastLabel => _entries.isEmpty ? null : _entries.last.$1;

  /// The rig now, or null when the engine can't say.
  Future<Map<String, dynamic>?> snapshot() async {
    try {
      return await client?.rigSnapshot();
    } catch (_) {
      return null;
    }
  }

  /// Remembers [before] (from [snapshot]) as the state before [label].
  void push(String label, Map<String, dynamic>? before) {
    if (before == null) return;
    _entries.add((label, before));
    if (_entries.length > 30) _entries.removeAt(0);
    changes.value++;
  }

  /// Runs a big change, remembering the rig before it.
  Future<T> record<T>(String label, Future<T> Function() change) async {
    final before = await snapshot();
    final result = await change();
    push(label, before);
    return result;
  }

  /// Restores the rig from before the last change; returns its label.
  Future<String?> undo() async {
    final engine = client;
    if (_entries.isEmpty || engine == null) return null;
    final (label, before) = _entries.removeLast();
    changes.value++;
    await engine.restoreRig(before);
    return label;
  }

  void clear() {
    _entries.clear();
    changes.value++;
  }
}

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "Nov 19 14:02": a readable default name for things saved right now.
String timestampName(DateTime t) =>
    '${_monthNames[t.month - 1]} ${t.day} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Copies a riff's rig and clean recordings to [folder] (default
/// ~/Music/Aero DSP) as `NAME.wav` and `NAME (DI).wav`, never
/// overwriting; returns the folder.
Future<String> exportRiff(RiffCapture riff, {String? folder}) async {
  final home = Platform.environment['HOME'] ?? '.';
  final target = folder ?? '$home/Music/Aero DSP';
  await Directory(target).create(recursive: true);
  final base = riff.name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '-').trim();
  Future<void> copy(String from, String suffix) async {
    var path = '$target/$base$suffix.wav';
    for (var n = 2; await File(path).exists(); n++) {
      path = '$target/$base$suffix ($n).wav';
    }
    await File(from).copy(path);
  }

  await copy(riff.processedPath, '');
  if (riff.cleanPath != riff.processedPath) await copy(riff.cleanPath, ' (DI)');
  return target;
}

/// The system file chooser (zenity); null if cancelled or unavailable.
Future<String?> pickSystemFile(
    {required String title, String? filter, bool directory = false}) async {
  try {
    final result = await Process.run('zenity', [
      '--file-selection',
      '--title=$title',
      if (directory) '--directory',
      if (filter != null) '--file-filter=$filter',
    ]);
    if (result.exitCode != 0) return null;
    final path = (result.stdout as String).trim();
    return path.isEmpty ? null : path;
  } on ProcessException {
    return null;
  }
}

/// "Today 14:02", "Yesterday 09:15", "Mon 18:40" or "Nov 3".
String relativeDate(DateTime t, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final days = DateTime(today.year, today.month, today.day)
      .difference(DateTime(t.year, t.month, t.day))
      .inDays;
  final time =
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (days == 0) return 'Today $time';
  if (days == 1) return 'Yesterday $time';
  if (days < 7) {
    return '${const [
      'Mon',
      'Tue',
      'Wed',
      'Thu',
      'Fri',
      'Sat',
      'Sun'
    ][t.weekday - 1]} $time';
  }
  return '${_monthNames[t.month - 1]} ${t.day}';
}

/// "24 s" or "1:32".
String shortDuration(double seconds) => seconds < 60
    ? '${seconds.round()} s'
    : '${seconds ~/ 60}:${(seconds % 60).round().toString().padLeft(2, '0')}';

/// A snackbar for a big tone change, with UNDO.
///
/// From inside a bay that is about to close, pass [root] so the snackbar
/// shows on the main screen rather than in the closing bay.
void showUndoSnackBar(BuildContext context, String message,
    {VoidCallback? afterUndo, bool root = false}) {
  final messenger = ScaffoldMessenger.of(
      root ? Navigator.of(context, rootNavigator: true).context : context);
  messenger.showSnackBar(SnackBar(
    content: Text(message),
    action: RigHistory.instance.canUndo
        ? SnackBarAction(
            label: 'UNDO',
            onPressed: () async {
              try {
                final label = await RigHistory.instance.undo();
                if (label != null) {
                  messenger
                      .showSnackBar(SnackBar(content: Text('Undid: $label')));
                  afterUndo?.call();
                }
              } catch (error) {
                messenger.showSnackBar(SnackBar(content: Text('$error')));
              }
            },
          )
        : null,
  ));
}

/// The full-screen, touch-friendly window used for tools that live outside
/// the signal path.  Keeping it in one place makes every utility feel like a
/// part of the hardware instead of a platform dialog.
Future<T?> showAeroControlBay<T>(
  BuildContext context, {
  required String title,
  required IconData icon,
  required Widget child,
  double heightFactor = .88,
  bool cartridge = false,
}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close $title',
    barrierColor: const Color(0xd9000617),
    transitionDuration: const Duration(milliseconds: 210),
    // Each bay gets its own messenger and scaffold so its snackbars appear
    // above the dimmed backdrop instead of on the board behind it. The
    // scaffold covers the screen, so a tap outside the bay closes it here.
    pageBuilder: (dialogContext, animation, secondaryAnimation) =>
        ScaffoldMessenger(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.maybePop(dialogContext),
          child: SafeArea(
            minimum: const EdgeInsets.all(12),
            child: Align(
              alignment: cartridge ? Alignment.bottomCenter : Alignment.center,
              child: GestureDetector(
                // Taps inside the bay never close it.
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: _AeroControlBay(
                  title: title,
                  icon: icon,
                  heightFactor: heightFactor,
                  cartridge: cartridge,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: .96, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _AeroControlBay extends StatelessWidget {
  const _AeroControlBay({
    required this.title,
    required this.icon,
    required this.heightFactor,
    required this.cartridge,
    required this.child,
  });

  final String title;
  final IconData icon;
  final double heightFactor;
  final bool cartridge;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context).height;
    // Short windows: give panels most of the height so their sliders are
    // not cut off.
    final factor = screen <= 720 ? math.max(heightFactor, .9) : heightFactor;
    final maxHeight = screen * factor;
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxWidth: cartridge ? 760 : 920, maxHeight: maxHeight),
      child: Material(
        color: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xff1b65a4), Color(0xff0b2858), Color(0xff071735)],
            ),
            borderRadius: BorderRadius.circular(cartridge ? 28 : 24),
            border: Border.all(color: LostChrome.ice, width: 1.4),
            boxShadow: const [
              BoxShadow(
                  color: Color(0xaa00040f),
                  blurRadius: 36,
                  offset: Offset(0, 18)),
              BoxShadow(color: Color(0x7729b9ff), blurRadius: 18),
            ],
          ),
          child: Column(
            children: [
              Container(
                height: cartridge ? 58 : 64,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.vertical(
                      top: Radius.circular(cartridge ? 27 : 23)),
                  gradient: const LinearGradient(
                    colors: [
                      Color(0xffc7f3ff),
                      Color(0xff36b9f7),
                      Color(0xff1660ad)
                    ],
                  ),
                  border: const Border(
                      bottom: BorderSide(color: Color(0xffbceeff), width: 1)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: LostChrome.navy.withValues(alpha: .7),
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                            color: LostChrome.pearl.withValues(alpha: .8)),
                      ),
                      child: Icon(icon, color: LostChrome.pearl),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(title.toUpperCase(),
                          style: const TextStyle(
                              color: LostChrome.midnight,
                              fontWeight: FontWeight.w900,
                              fontSize: 17,
                              letterSpacing: 1.1)),
                    ),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(11),
                        onTap: () => Navigator.of(context).maybePop(),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: LostChrome.navy.withValues(alpha: .78),
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                                color: LostChrome.pearl.withValues(alpha: .9)),
                            boxShadow: const [
                              BoxShadow(
                                  color: Color(0x55104a90), blurRadius: 6),
                            ],
                          ),
                          child: const Tooltip(
                            message: 'Close',
                            child: Icon(Icons.close_rounded,
                                color: LostChrome.pearl, size: 22),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                  child: ClipRRect(
                borderRadius: BorderRadius.vertical(
                    bottom: Radius.circular(cartridge ? 27 : 23)),
                child: child,
              )),
            ],
          ),
        ),
      ),
    );
  }
}

class PedalApp extends StatelessWidget {
  const PedalApp({super.key, this.client, this.legacyDraftPath, this.catalog});

  /// The engine connection (tests pass their own); see [RigScreen].
  final ControlClient? client;

  /// The catalog service (tests pass their own).
  final CatalogClient? catalog;
  final String? legacyDraftPath;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorObservers: [aeroVisualRoutes],
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: const ColorScheme.dark(
          primary: LostChrome.electric,
          onPrimary: LostChrome.midnight,
          secondary: LostChrome.ice,
          onSecondary: LostChrome.midnight,
          surface: LostChrome.glass,
          onSurface: LostChrome.pearl,
          error: Color(0xffff6c8c),
          onError: LostChrome.midnight,
        ),
        scaffoldBackgroundColor: LostChrome.midnight,
        textTheme: ThemeData.dark().textTheme.apply(
              bodyColor: LostChrome.pearl,
              displayColor: LostChrome.pearl,
              fontFamily: 'Arial',
            ),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: Color(0xff081938),
          modalBackgroundColor: Color(0xff081938),
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            side: BorderSide(color: Color(0xff5bcfff), width: 1.2),
          ),
        ),
        dialogTheme: const DialogThemeData(
          backgroundColor: Color(0xff0a2048),
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(20)),
            side: BorderSide(color: Color(0xff5bcfff)),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            foregroundColor: LostChrome.midnight,
            backgroundColor: LostChrome.ice,
            textStyle:
                const TextStyle(fontWeight: FontWeight.w900, letterSpacing: .5),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: LostChrome.ice,
            side: const BorderSide(color: Color(0xff6bcfff)),
            textStyle:
                const TextStyle(fontWeight: FontWeight.w800, letterSpacing: .4),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          ),
        ),
        sliderTheme: const SliderThemeData(
          activeTrackColor: LostChrome.electric,
          inactiveTrackColor: Color(0xff254a81),
          thumbColor: LostChrome.pearl,
          overlayColor: Color(0x3329b9ff),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: const Color(0xff0d2b59),
          selectedColor: LostChrome.ice,
          secondarySelectedColor: LostChrome.ice,
          labelStyle: const TextStyle(
              color: LostChrome.pearl, fontWeight: FontWeight.w700),
          secondaryLabelStyle: const TextStyle(
              color: LostChrome.midnight, fontWeight: FontWeight.w900),
          side: const BorderSide(color: Color(0xff4d8ec9)),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        useMaterial3: true,
      ),
      home: RigScreen(
          client: client, legacyDraftPath: legacyDraftPath, catalog: catalog),
    );
  }
}

class _AeroDspBrand extends StatelessWidget {
  const _AeroDspBrand({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'AERO>>DSP',
          style: TextStyle(
            color: LostChrome.ice,
            fontSize: compact ? 14 : 17,
            fontWeight: FontWeight.w900,
            fontStyle: FontStyle.italic,
            letterSpacing: -0.9,
            shadows: const [
              Shadow(color: LostChrome.electric, blurRadius: 9),
              Shadow(color: Color(0xff2c55c9), offset: Offset(2, 2)),
            ],
          ),
        ),
        if (!compact)
          const Text(
            'PEDALBOARD // V0',
            style: TextStyle(
              color: LostChrome.lime,
              fontSize: 8,
              fontWeight: FontWeight.w900,
              letterSpacing: 1.5,
            ),
          ),
      ],
    );
  }
}

/// The two primary workspaces intentionally live in the chrome rather than a
/// modal: switching views must not interrupt the live audio engine.
class _WorkspaceTabs extends StatelessWidget {
  const _WorkspaceTabs({
    required this.compact,
    required this.tracksSelected,
    required this.onPedalboard,
    required this.onTracks,
    required this.chordsSelected,
    required this.onChords,
  });

  final bool compact;
  final bool tracksSelected;
  final bool chordsSelected;
  final VoidCallback onChords;
  final VoidCallback onPedalboard;
  final VoidCallback onTracks;

  @override
  Widget build(BuildContext context) => Container(
        height: compact ? 34 : 40,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: const Color(0xff061938).withValues(alpha: .9),
          borderRadius: BorderRadius.circular(compact ? 12 : 15),
          border: Border.all(color: LostChrome.electric.withValues(alpha: .7)),
          boxShadow: const [BoxShadow(color: Color(0x4429b9ff), blurRadius: 9)],
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _WorkspaceTabButton(
            selected: !tracksSelected && !chordsSelected,
            compact: compact,
            icon: Icons.electric_bolt_rounded,
            label: 'PEDALS',
            onTap: onPedalboard,
          ),
          _WorkspaceTabButton(
            selected: tracksSelected,
            compact: compact,
            icon: Icons.view_timeline_outlined,
            label: 'STUDIO',
            onTap: onTracks,
          ),
          _WorkspaceTabButton(
              selected: chordsSelected,
              compact: compact,
              icon: Icons.music_note_outlined,
              label: 'PRACTICE',
              onTap: onChords),
        ]),
      );
}

class _HeaderMenuItem {
  const _HeaderMenuItem(this.icon, this.label, this.onSelected,
      {this.shortcut, this.key, this.groupStart = false});

  /// Starts a new group: a divider above it.
  final bool groupStart;
  final IconData icon;
  final String label;

  /// Null: shown but unavailable (e.g. engine offline).
  final VoidCallback? onSelected;
  final String? shortcut;
  final Key? key;
}

/// A labelled header pill (icon, label, ▾) that opens a short menu of
/// related tools; icon-only on the small touchscreen.
class _HeaderMenu extends StatelessWidget {
  const _HeaderMenu({
    super.key,
    required this.compact,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.items,
  });

  final String tooltip;
  final bool compact;
  final IconData icon;
  final String label;
  final List<_HeaderMenuItem> items;

  @override
  Widget build(BuildContext context) => PopupMenuButton<int>(
        tooltip: tooltip,
        position: PopupMenuPosition.under,
        constraints: const BoxConstraints(minWidth: 240, maxWidth: 360),
        color: const Color(0xff0b2650),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: LostChrome.electric.withValues(alpha: .6)),
        ),
        onSelected: (i) => items[i].onSelected?.call(),
        itemBuilder: (_) => [
          for (final (i, item) in items.indexed) ...[
            if (item.groupStart && i > 0) const PopupMenuDivider(),
            PopupMenuItem<int>(
              key: item.key,
              value: i,
              enabled: item.onSelected != null,
              child: Row(children: [
                Icon(item.icon, size: 18, color: LostChrome.lime),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: LostChrome.pearl,
                          fontWeight: FontWeight.w700)),
                ),
                if (item.shortcut != null) ...[
                  const SizedBox(width: 16),
                  Text(item.shortcut!,
                      style:
                          const TextStyle(color: LostChrome.ice, fontSize: 11)),
                ],
              ]),
            ),
          ],
        ],
        child: Container(
          height: compact ? 30 : 34,
          padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(compact ? 10 : 12),
            color: const Color(0xff061938).withValues(alpha: .7),
            border:
                Border.all(color: LostChrome.electric.withValues(alpha: .55)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: compact ? 16 : 17, color: LostChrome.pearl),
            if (!compact) ...[
              const SizedBox(width: 6),
              Text(label,
                  style: const TextStyle(
                      color: LostChrome.pearl,
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.1)),
            ],
            const Icon(Icons.arrow_drop_down, size: 18, color: LostChrome.ice),
          ]),
        ),
      );
}

class _WorkspaceTabButton extends StatelessWidget {
  const _WorkspaceTabButton({
    required this.selected,
    required this.compact,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final bool selected;
  final bool compact;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(compact ? 9 : 11),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: compact ? 31 : 79,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(compact ? 9 : 11),
              gradient: selected
                  ? const LinearGradient(
                      colors: [Color(0xffe9fbff), Color(0xff81ddff)])
                  : null,
              color: selected ? null : Colors.transparent,
              boxShadow: selected
                  ? const [BoxShadow(color: Color(0x6629b9ff), blurRadius: 8)]
                  : null,
            ),
            child: compact
                ? Icon(icon,
                    size: 17,
                    color: selected ? LostChrome.navy : LostChrome.ice)
                : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(icon,
                        size: 14,
                        color: selected ? LostChrome.navy : LostChrome.ice),
                    const SizedBox(width: 3),
                    // PRACTICE is the longest label; it shrinks a touch
                    // rather than widening every tab.
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(label,
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                letterSpacing: .45,
                                color: selected
                                    ? LostChrome.navy
                                    : LostChrome.ice)),
                      ),
                    ),
                  ]),
          ),
        ),
      );
}

class _PresetHeaderButton extends StatelessWidget {
  const _PresetHeaderButton({
    required this.title,
    required this.onTap,
    required this.compact,
  });

  final String title;
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final chrome = BoxDecoration(
      gradient: const LinearGradient(
        colors: [Color(0x991a5eac), Color(0x774fc9ee), Color(0x992a5598)],
      ),
      borderRadius: BorderRadius.circular(compact ? 12 : 15),
      border: Border.all(color: const Color(0xffa9eaff)),
      boxShadow: const [
        BoxShadow(color: Color(0x6639bfff), blurRadius: 12),
      ],
    );

    return Tooltip(
      message: 'Presets: $title',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(compact ? 12 : 15),
          onTap: onTap,
          child: Container(
            height: compact ? 34 : 40,
            padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 12),
            decoration: chrome,
            child: compact
                ? const Icon(Icons.album, size: 18, color: LostChrome.ice)
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.album, size: 16, color: LostChrome.ice),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          title,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 3),
                      const Icon(Icons.expand_more,
                          size: 19, color: LostChrome.ice),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _WindowCloseButton extends StatelessWidget {
  const _WindowCloseButton();

  @override
  Widget build(BuildContext context) => Tooltip(
        message: 'Close AERO>>DSP',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: SystemNavigator.pop,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xff326ca9), Color(0xff123969)],
                ),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xff9edfff)),
                boxShadow: const [
                  BoxShadow(color: Color(0x5529b9ff), blurRadius: 10),
                ],
              ),
              child: const Icon(Icons.close_rounded,
                  size: 23, color: LostChrome.pearl),
            ),
          ),
        ),
      );
}

/// Borderless-window resizing: generous edge and corner grab zones that
/// show resize cursors, plus a grip in the bottom-right corner. Mouse only,
/// so the touchscreen is unaffected; presses still reach the content below.
class _WindowResizeFrame extends StatelessWidget {
  const _WindowResizeFrame({required this.child});

  final Widget child;

  static const edge = 10.0;
  static const corner = 24.0;

  @override
  Widget build(BuildContext context) {
    Widget zone(String name, MouseCursor cursor) => MouseRegion(
          cursor: cursor,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) {
              if (event.kind == ui.PointerDeviceKind.mouse &&
                  event.buttons == 1) {
                unawaited(_windowChromeChannel.invokeMethod<void>(
                    'beginResize', name));
              }
            },
          ),
        );
    return Stack(children: [
      Positioned.fill(child: child),
      // Edges first so the corners (added after) win where they overlap.
      Positioned(
          left: corner,
          right: corner,
          top: 0,
          height: edge,
          child: zone('north', SystemMouseCursors.resizeUp)),
      Positioned(
          left: corner,
          right: corner,
          bottom: 0,
          height: edge,
          child: zone('south', SystemMouseCursors.resizeDown)),
      Positioned(
          top: corner,
          bottom: corner,
          left: 0,
          width: edge,
          child: zone('west', SystemMouseCursors.resizeLeft)),
      Positioned(
          top: corner,
          bottom: corner,
          right: 0,
          width: edge,
          child: zone('east', SystemMouseCursors.resizeRight)),
      Positioned(
          left: 0,
          top: 0,
          width: corner,
          height: corner,
          child: zone('northWest', SystemMouseCursors.resizeUpLeft)),
      Positioned(
          right: 0,
          top: 0,
          width: corner,
          height: corner,
          child: zone('northEast', SystemMouseCursors.resizeUpRight)),
      Positioned(
          left: 0,
          bottom: 0,
          width: corner,
          height: corner,
          child: zone('southWest', SystemMouseCursors.resizeDownLeft)),
      Positioned(
        right: 0,
        bottom: 0,
        width: corner,
        height: corner,
        child: Stack(children: [
          const Positioned(
            right: 3,
            bottom: 3,
            child: IgnorePointer(
              child: CustomPaint(
                  size: Size.square(12), painter: _ResizeGripPainter()),
            ),
          ),
          Positioned.fill(
              child: zone('southEast', SystemMouseCursors.resizeDownRight)),
        ]),
      ),
    ]);
  }
}

class _ResizeGripPainter extends CustomPainter {
  const _ResizeGripPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = LostChrome.ice.withValues(alpha: .55)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    for (final inset in [0.0, 4.0, 8.0]) {
      canvas.drawLine(
          Offset(size.width, inset), Offset(inset, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_ResizeGripPainter oldDelegate) => false;
}

class _WindowDragRegion extends StatelessWidget {
  const _WindowDragRegion({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (event.kind == ui.PointerDeviceKind.mouse && event.buttons == 1) {
            unawaited(_windowChromeChannel.invokeMethod<void>('beginMove'));
          }
        },
        child: child,
      );
}

class _ChromeBackdrop extends StatelessWidget {
  const _ChromeBackdrop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                LostChrome.midnight,
                Color(0xff061d4a),
                LostChrome.midnight
              ],
            ),
          ),
        ),
        const IgnorePointer(
          child: CustomPaint(painter: _ChromeRipplePainter()),
        ),
        Positioned(
          top: -85,
          right: -35,
          child: _GlassOrb(size: 210, color: Color(0x3329b9ff)),
        ),
        Positioned(
          bottom: 22,
          left: -68,
          child: _GlassOrb(size: 180, color: Color(0x222f7ee9)),
        ),
        child,
      ],
    );
  }
}

class _GlassOrb extends StatelessWidget {
  const _GlassOrb({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color.withValues(alpha: .95),
              color.withValues(alpha: .08),
              Colors.transparent
            ],
          ),
          border: Border.all(color: LostChrome.ice.withValues(alpha: .2)),
          boxShadow: [BoxShadow(color: color, blurRadius: 44)],
        ),
      );
}

class _ChromeRipplePainter extends CustomPainter {
  const _ChromeRipplePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = LostChrome.ice.withValues(alpha: .16);
    final path = Path()
      ..moveTo(-30, size.height * .27)
      ..cubicTo(size.width * .19, size.height * .06, size.width * .36,
          size.height * .48, size.width * .58, size.height * .22)
      ..cubicTo(size.width * .75, size.height * .02, size.width * .87,
          size.height * .36, size.width + 30, size.height * .13);
    canvas.drawPath(path, paint);
    canvas.drawPath(path.shift(Offset(0, 9)),
        paint..color = LostChrome.electric.withValues(alpha: .1));
    canvas.drawCircle(Offset(size.width * .16, size.height * .78), 96,
        paint..color = LostChrome.ice.withValues(alpha: .08));
  }

  @override
  bool shouldRepaint(covariant _ChromeRipplePainter oldDelegate) => false;
}

class RigScreen extends StatefulWidget {
  const RigScreen({super.key, this.client, this.legacyDraftPath, this.catalog});

  /// The engine connection; tests pass their own.
  final ControlClient? client;
  final CatalogClient? catalog;

  /// Where Patch Lab's old autosaved draft may be; by default next to the
  /// practice state (never looked for under tests).
  final String? legacyDraftPath;

  @override
  State<RigScreen> createState() => _RigScreenState();
}

class _RigScreenState extends State<RigScreen> {
  late final ControlClient _client = widget.client ?? ControlClient();
  final _studio = GlobalKey<_TrackManagerSheetState>();
  final _practice = GlobalKey<TheoryWorkspaceState>();
  late final CatalogClient _catalog = widget.catalog ?? CatalogClient();
  EngineSnapshot _engine = const EngineSnapshot.disconnected();

  /// Meter readings arrive ten times a second; only the widgets that
  /// draw them listen, so the rest of the screen is not rebuilt.
  final _meters = ValueNotifier(const MeterSnapshot.silent());
  bool _patchActive = false;
  StreamSubscription<EngineSnapshot>? _subscription;
  StreamSubscription<MeterSnapshot>? _meterSubscription;
  Process? _previewPlayer;
  OverlayEntry? _toneCheckEntry;
  bool _previewBusy = false;
  bool _previewPlaying = false;
  bool _tracksWorkspace = false;
  bool _chordsWorkspace = false;

  /// The pedals screen shows every node (advanced) instead of pedals.
  bool _advanced = false;

  /// The rig, as the graph document the engine plays: the board and Patch
  /// Lab are both views of it, kept in step with the engine by [_rigSync].
  final _patchDocument = PatchDocument();
  late final _rigSync = RigSync(_patchDocument, _client);
  StreamSubscription<String>? _rigErrors;
  LegacyPatchDraft? _legacyDraft;
  String? _importedPreviewPath;

  /// A custom patch is the rig: the board shows and edits its nodes.
  bool get _custom => _rigSync.custom;

  @override
  void initState() {
    super.initState();
    _subscription = _client.snapshots.listen((snapshot) {
      if (!mounted) return;
      setState(() => _engine = snapshot);
    });
    _rigErrors = _rigSync.errors.listen((error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Not applied: $error')));
    });
    _meterSubscription = _client.meters.listen((snapshot) {
      if (!mounted) return;
      _meters.value = snapshot;
      if (snapshot.patchActive != _patchActive) {
        setState(() => _patchActive = snapshot.patchActive);
      }
    });
    PitchAnalyzer.instance.send = _client.setTunerEnabled;
    RigHistory.instance.client = _client;
    unawaited(PracticeMemory.instance.load().then((_) {
      if (mounted) _restoreLayout();
    }));
    unawaited(_findLegacyDraft());
    // Whether the command bar's local intent model is running (not under
    // tests, unless they bring their own catalog).
    if (widget.catalog != null ||
        Platform.environment['FLUTTER_TEST'] != 'true') {
      unawaited(_catalog.intentAvailable().then((ready) {
        if (mounted) _intentReady = ready;
      }));
    }
    _client.connect();
  }

  @override
  void dispose() {
    _dismissToneCheck();
    _previewPlayer?.kill();
    _subscription?.cancel();
    _meterSubscription?.cancel();
    _meters.dispose();
    _rigErrors?.cancel();
    _rigSync.dispose();
    _client.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Studio tabs need enough horizontal room to remain legible. Below this
    // width the existing touch-friendly icon chrome is the safer layout.
    final compactHeader = MediaQuery.sizeOf(context).width < 1100;
    // Leave the two-pixel outer margin unpainted. The Linux runner supplies
    // an RGBA surface, so the rounded shell can reveal the desktop there.
    return CallbackShortcuts(
      bindings: _shortcuts,
      child: Focus(
        autofocus: true,
        child: VisualActivity(child: _buildHome(context, compactHeader)),
      ),
    );
  }

  /// Patch Lab used to autosave a draft of its own; offered once in Patch
  /// Lab now that the editor is the rig itself.
  Future<void> _findLegacyDraft() async {
    final path = widget.legacyDraftPath ??
        (Platform.environment['FLUTTER_TEST'] == 'true'
            ? null
            : LegacyPatchDraft.defaultPath);
    if (path == null) return;
    final draft = await LegacyPatchDraft.find(path);
    if (mounted && draft != null) setState(() => _legacyDraft = draft);
  }

  /// Keyboard shortcuts for the main screen. Bays and dialogs have their own
  /// focus, so these never fire inside them; single-key shortcuts also skip
  /// while a text field has focus.
  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    // Single keys must not fire while typing in a text field.
    VoidCallback key(VoidCallback action) => () {
          if (FocusManager.instance.primaryFocus?.context?.widget
              is! EditableText) {
            action();
          }
        };
    final studio = _tracksWorkspace ? _studio.currentState : null;
    return {
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): _quickSave,
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
      const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
        if (_engine.connected) unawaited(_saveLastRiff());
      },
      const SingleActivator(LogicalKeyboardKey.keyT): key(() {
        if (_engine.connected) unawaited(_showTuner());
      }),
      // The command bar (docs/command-bar-plan.md).
      const CharacterActivator('/'): key(_openCommandBar),
      if (studio != null)
        for (final entry in studio.keyBindings.entries)
          entry.key: (entry.key as SingleActivator).control
              ? entry.value
              : key(entry.value),
    };
  }

  /// One click: the most recent playing goes into the Riff Vault, trimmed,
  /// named by date and time.
  Future<void> _saveLastRiff() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final riff = await _client
          .saveRiff('Riff ${timestampName(DateTime.now())}', autoTrim: true);
      messenger.showSnackBar(SnackBar(
        content: Text(
            'Saved “${riff.name}” (${shortDuration(riff.durationSeconds)}) to the Riff Vault'),
        action: SnackBarAction(label: 'OPEN', onPressed: _showRiffVault),
      ));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  /// Puts the rig back as it was before the last big tone change.
  Future<void> _undo() async {
    if (!_engine.connected || !RigHistory.instance.canUndo) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final label = await RigHistory.instance.undo();
      if (label != null) {
        messenger.showSnackBar(SnackBar(
            duration: const Duration(seconds: 2),
            content: Text('Undid: $label')));
      }
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  /// Saves over the loaded preset in one step; with no preset loaded yet,
  /// opens the Preset Bay to name one.
  Future<void> _quickSave() async {
    if (!_engine.connected) return;
    if (_engine.presetId == null) {
      _showPresets();
      return;
    }
    if (!_engine.presetDirty) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _client.updatePreset();
      messenger.showSnackBar(SnackBar(
          duration: const Duration(seconds: 2),
          content: Text('Saved “${_engine.preset}”')));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Widget _buildHome(BuildContext context, bool compactHeader) {
    // The Pi's touchscreen class: every pixel goes to the live controls.
    final tinyHeader = MediaQuery.sizeOf(context).width < 640;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _WindowResizeFrame(
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: LostChrome.ice.withValues(alpha: .42),
                width: 1,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: _ChromeBackdrop(
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        IconButtonTheme(
                          data: IconButtonThemeData(
                            style: IconButton.styleFrom(
                              // The Pi's 480px-wide touch display needs all primary
                              // controls in one row.
                              minimumSize: Size.square(compactHeader ? 34 : 48),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                          child: Builder(builder: (context) {
                            final header = Row(
                              children: [
                                // The small touchscreen runs fullscreen: its
                                // width goes to the controls, not the logo.
                                if (!tinyHeader) ...[
                                  _WindowDragRegion(
                                    child:
                                        _AeroDspBrand(compact: compactHeader),
                                  ),
                                  SizedBox(width: compactHeader ? 4 : 12),
                                ],
                                _WorkspaceTabs(
                                  compact: compactHeader,
                                  tracksSelected: _tracksWorkspace,
                                  chordsSelected: _chordsWorkspace,
                                  onPedalboard: () => setState(() {
                                    _tracksWorkspace = false;
                                    _chordsWorkspace = false;
                                  }),
                                  onTracks: () => setState(() {
                                    _tracksWorkspace = true;
                                    _chordsWorkspace = false;
                                  }),
                                  onChords: () => setState(() {
                                    _tracksWorkspace = false;
                                    _chordsWorkspace = true;
                                  }),
                                ),
                                SizedBox(width: compactHeader ? 4 : 10),
                                if (compactHeader)
                                  // The preset name and its unsaved mark stay
                                  // readable on small windows too.
                                  SizedBox(
                                    width: 150,
                                    child: _PresetHeaderButton(
                                      title: _engine.presetTitle,
                                      onTap: _engine.connected
                                          ? _showPresets
                                          : null,
                                      compact: false,
                                    ),
                                  )
                                else
                                  Expanded(
                                    child: _PresetHeaderButton(
                                      title: _engine.presetTitle,
                                      onTap: _engine.connected
                                          ? _showPresets
                                          : null,
                                      compact: false,
                                    ),
                                  ),
                                ValueListenableBuilder<int>(
                                  valueListenable: RigHistory.instance.changes,
                                  builder: (context, _, __) => _engine
                                              .connected &&
                                          RigHistory.instance.canUndo
                                      ? IconButton(
                                          key: const ValueKey('header-undo'),
                                          tooltip:
                                              'Undo: ${RigHistory.instance.lastLabel} (Ctrl+Z)',
                                          onPressed: _undo,
                                          icon: const Icon(Icons.undo),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                                if (_engine.connected && _engine.presetDirty)
                                  IconButton(
                                    key: const ValueKey('header-save'),
                                    tooltip: _engine.presetId == null
                                        ? 'Save as a preset (Ctrl+S)'
                                        : 'Save “${_engine.preset}” (Ctrl+S)',
                                    onPressed: _quickSave,
                                    icon: const Icon(Icons.save_outlined,
                                        color: LostChrome.lime),
                                  ),
                                const SizedBox(width: 8),
                                // The tuner lives in PRACTICE (and on T); this
                                // only shows while it's running.
                                if (_engine.tunerEnabled)
                                  IconButton(
                                    tooltip: 'Tuner is on (T)',
                                    onPressed:
                                        _engine.connected ? _showTuner : null,
                                    icon: const Icon(Icons.speed,
                                        color: LostChrome.lime),
                                  ),
                                // By job: getting a tone, and takes. The
                                // small touchscreen gets one TOOLS menu.
                                if (tinyHeader)
                                  _HeaderMenu(
                                    key: const ValueKey('header-tools-menu'),
                                    compact: true,
                                    icon: Icons.apps,
                                    label: 'TOOLS',
                                    tooltip: 'Tools',
                                    items: [
                                      ..._toneItems(),
                                      ..._takeItems(),
                                    ],
                                  )
                                else ...[
                                  _HeaderMenu(
                                    key: const ValueKey('header-tone-menu'),
                                    compact: compactHeader,
                                    icon: Icons.auto_awesome,
                                    label: 'TONE',
                                    tooltip: 'Get a tone',
                                    items: _toneItems(),
                                  ),
                                  SizedBox(width: compactHeader ? 2 : 6),
                                  _HeaderMenu(
                                    key: const ValueKey('header-takes-menu'),
                                    compact: compactHeader,
                                    icon: Icons.bookmark_added_outlined,
                                    label: 'TAKES',
                                    tooltip: 'Takes',
                                    items: _takeItems(),
                                  ),
                                ],
                                // Live controls: always one tap away.
                                Container(
                                  width: 1,
                                  height: 24,
                                  margin: EdgeInsets.symmetric(
                                      horizontal: compactHeader ? 3 : 8),
                                  color:
                                      LostChrome.electric.withValues(alpha: .5),
                                ),
                                GestureDetector(
                                  // Click replays the last choice; hold or
                                  // right-click to choose a different one.
                                  onLongPress: _engine.connected &&
                                          !_previewBusy &&
                                          !_previewPlaying
                                      ? _choosePreview
                                      : null,
                                  onSecondaryTap: _engine.connected &&
                                          !_previewBusy &&
                                          !_previewPlaying
                                      ? _choosePreview
                                      : null,
                                  child: IconButton(
                                    tooltip: _previewPlaying
                                        ? 'Stop test audio'
                                        : 'Test audio (right-click or hold to choose)',
                                    onPressed:
                                        _engine.connected && !_previewBusy
                                            ? _previewPlaying
                                                ? _stopPreview
                                                : _replayPreview
                                            : null,
                                    icon: _previewBusy
                                        ? const SizedBox.square(
                                            dimension: 17,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2),
                                          )
                                        : Icon(_previewPlaying
                                            ? Icons.stop_circle_outlined
                                            : Icons.music_note),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Output',
                                  onPressed: _showAudioOutputs,
                                  icon: const Icon(Icons.volume_up_outlined),
                                ),
                                IconButton(
                                  tooltip: _engine.bypassed
                                      ? 'Engage rig'
                                      : 'Bypass rig',
                                  onPressed: _engine.connected
                                      ? () =>
                                          _client.setBypass(!_engine.bypassed)
                                      : null,
                                  icon: Icon(
                                    Icons.power_settings_new,
                                    color: !_engine.connected
                                        ? LostChrome.ice
                                        : _engine.bypassed
                                            ? Theme.of(context)
                                                .colorScheme
                                                .error
                                            : LostChrome.lime,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Tooltip(
                                  message: _engine.connected
                                      ? 'Engine online'
                                      : 'Engine offline: reconnecting',
                                  child:
                                      _StatusDot(connected: _engine.connected),
                                ),
                                if (!compactHeader) ...[
                                  const SizedBox(width: 8),
                                  const _WindowCloseButton(),
                                ],
                              ],
                            );
                            return compactHeader
                                ? SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: header,
                                  )
                                : header;
                          }),
                        ),
                        const SizedBox(height: 6),
                        RepaintBoundary(
                          child: VisualValueListenableBuilder(
                            valueListenable: _meters,
                            builder: (context, meters, _) =>
                                MeterStrip(snapshot: meters),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: Stack(children: [
                            Positioned.fill(
                                child: IndexedStack(
                              index: _chordsWorkspace
                                  ? 2
                                  : _tracksWorkspace
                                      ? 1
                                      : _advanced
                                          ? 3
                                          : 0,
                              children: [
                                TickerMode(
                                  enabled: !_tracksWorkspace &&
                                      !_chordsWorkspace &&
                                      !_advanced,
                                  child: RepaintBoundary(
                                    child: ListenableBuilder(
                                      listenable: Listenable.merge(
                                          [_patchDocument, _rigSync]),
                                      builder: (context, _) =>
                                          _buildPedalboardWorkspace(),
                                    ),
                                  ),
                                ),
                                TickerMode(
                                  enabled: _tracksWorkspace,
                                  child: RepaintBoundary(
                                    child: TrackManagerSheet(
                                      key: _studio,
                                      client: _client,
                                      catalog: _catalog,
                                      toneSnapshot: _engine.presetTitle,
                                      active: _tracksWorkspace,
                                    ),
                                  ),
                                ),
                                TickerMode(
                                  enabled: _chordsWorkspace,
                                  child: RepaintBoundary(
                                    child: TheoryWorkspace(
                                      key: _practice,
                                      active: _chordsWorkspace,
                                      drill: () => DailyLessonSheet(
                                        meters: _client.meters,
                                        lessons: DailyLesson.dailySession(
                                            DateTime.now()),
                                        onMetronomeChanged:
                                            _client.setMetronome,
                                        inPractice: true,
                                      ),
                                      meters: _client.meters,
                                      onMetronomeChanged: _client.setMetronome,
                                      onHarmonyKey: (root) async {
                                        await _client.setControl(
                                            'harmonizer_key', root.toDouble());
                                        await _client.setControl(
                                            'harmonizer_scale', 0);
                                      },
                                      chords: (active) => ChordWorkspace(
                                          catalog: _catalog,
                                          client: _client,
                                          active: active),
                                    ),
                                  ),
                                ),
                                TickerMode(
                                  enabled: _advanced &&
                                      !_tracksWorkspace &&
                                      !_chordsWorkspace,
                                  child: RepaintBoundary(
                                    child: PatchEditor(
                                        document: _patchDocument,
                                        client: _client,
                                        sync: _rigSync,
                                        legacyDraft: _legacyDraft,
                                        onSimple: () => _setAdvanced(false)),
                                  ),
                                ),
                              ],
                            )),
                            if (!_engine.connected)
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: _OfflineBanner(
                                    onReconnect: _client.connect),
                              ),
                          ]),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Board layout: what is selected, and the sizes set with the grab bars,
  // remembered between sessions.
  BoardItem? _selectedItem;
  double _boardFraction = .6;

  /// Null until the deck's grab bar is dragged: the fish tank is square.
  double? _controlsFraction;
  double _pedalSize = pedalSizes[1];
  bool _deckShown = true;

  void _restoreLayout() {
    final m = PracticeMemory.instance;
    setState(() {
      _boardFraction = (m.get<num>('layout:board') ?? .6).toDouble();
      _controlsFraction = m.get<num>('layout:deck')?.toDouble();
      _pedalSize = (m.get<num>('layout:pedal') ?? pedalSizes[1]).toDouble();
      _advanced = m.get<bool>('pedals:advanced') ?? false;
    });
  }

  /// Shows [item]'s controls in the deck; with no room for the deck, in a
  /// window as before.
  void _select(BoardItem item) {
    if (_deckShown) {
      setState(() => _selectedItem = item);
      return;
    }
    if (item.startsWith('node:')) {
      _showNodeControls(item);
      return;
    }
    switch (item) {
      case 'pre':
        _showSlotControls(ModelSlot.pre);
      case 'amp':
        _showSlotControls(ModelSlot.amp);
      case 'cab':
        _showCabinetControls();
      case 'looper':
        _showLooperControls();
      default:
        if (effectOfItem(item) case final effect?) _showEffectControls(effect);
    }
  }

  /// The selected item's controls, or null if it is no longer on the board.
  (String, IconData, Widget, bool)? _inlineControls() {
    final item = _selectedItem;
    if (item == null) return null;
    if (item.startsWith('node:')) {
      if (!_custom) return null;
      final panel = _nodePanel(item);
      return panel == null ? null : (panel.$1, panel.$2, panel.$3, true);
    }
    if (_custom) return null;
    final effect = effectOfItem(item);
    final onBoard = switch (item) {
      'pre' => _engine.preModel != null,
      'amp' => _engine.model != null,
      'cab' => _engine.cabinetIr != null,
      'looper' => _engine.looperVisible,
      _ => effect != null && _engine.pedalVisible(_engine.pedalOf(effect)),
    };
    if (!onBoard) return null;
    final key = ValueKey('$item-${_engine.presetId}-${_engine.preset}');
    void deselect() => setState(() => _selectedItem = null);
    return switch (item) {
      'pre' || 'amp' => (
          item == 'pre' ? 'DRIVE' : 'AMP',
          item == 'pre' ? Icons.bolt : Icons.speaker,
          SlotControlsSheet(
            key: key,
            slot: item == 'pre' ? ModelSlot.pre : ModelSlot.amp,
            snapshot: _engine,
            onChanged: _client.setControl,
            onToggle: (on) => _client.setSlotBypass(
                item == 'pre' ? ModelSlot.pre : ModelSlot.amp, !on),
            catalog: _catalog,
            onCaptureSelected: (model) => _client.selectModel(
                model, item == 'pre' ? ModelSlot.pre : ModelSlot.amp),
            onChangeTone: () => _showToneBrowser(
                item == 'pre' ? ToneTarget.pre : ToneTarget.amp),
            rail: (
              title: item == 'pre' ? 'DRIVE' : 'AMP',
              icon: item == 'pre' ? Icons.bolt : Icons.speaker,
              onClose: deselect,
            ),
          ),
          true,
        ),
      'cab' => (
          'CAB IR',
          Icons.speaker_outlined,
          CabinetControlsSheet(
            key: key,
            snapshot: _engine,
            onChanged: _client.setControl,
            onToggle: (on) => _client.setCabinetBypass(!on),
            onChooseIr: () => _showToneBrowser(ToneTarget.cabinet),
            onChooseFolder: () async {
              await _chooseCabinetFolder();
            },
            onSelectPreset: (path, folder) =>
                _client.selectCabinet(path, folder: folder),
            onClear: _client.clearCabinet,
            rail: (
              title: 'CAB IR',
              icon: Icons.speaker_outlined,
              onClose: deselect
            ),
          ),
          true,
        ),
      'looper' => (
          'LOOPER',
          Icons.loop,
          LooperControlsSheet(
            key: key,
            inline: true,
            mode: _engine.looperMode,
            bpm: _engine.looperBpm,
            bars: _engine.looperBars,
            onAction: _client.looperAction,
            onRemove: () => _removePedal(OptionalPedal.looper),
            rail: (title: 'LOOPER', icon: Icons.loop, onClose: deselect),
          ),
          true,
        ),
      _ => (
          effect!.label,
          effect.icon,
          EffectControlsSheet(
            key: key,
            effect: effect,
            snapshot: _engine,
            onChanged: _client.setControl,
            onToggle: (on) => _client.setEffectBypass(effect, !on),
            onRemove: () => _removePedal(_engine.pedalOf(effect)),
            onRemoved: deselect,
            rail: (title: effect.label, icon: effect.icon, onClose: deselect),
            onLearn: effect == EffectKind.dehiss ? _client.dehissLearn : null,
            // GR readouts, and the live level behind threshold lines.
            meters: const {
              EffectKind.compressor,
              EffectKind.demud,
              EffectKind.gate,
              EffectKind.dehiss,
            }.contains(effect)
                ? _client.meters
                : null,
          ),
          true,
        ),
    };
  }

  /// ADVANCED on the pedals screen: every node of the rig, or the simple
  /// pedals. Remembered.
  void _setAdvanced(bool on) {
    setState(() {
      _advanced = on;
      _tracksWorkspace = false;
      _chordsWorkspace = false;
    });
    PracticeMemory.instance.set('pedals:advanced', on);
  }

  void _openPatchLab() => _setAdvanced(true);

  /// The header's TONE menu: ways to get a tone.
  List<_HeaderMenuItem> _toneItems() => [
        _HeaderMenuItem(Icons.auto_awesome, 'AI Tone Maker', _showToneMaker,
            groupStart: true),
        _HeaderMenuItem(
            Icons.cloud_download_outlined, 'TONE3000', _showTone3000),
      ];

  void _showWorkspace({bool studio = false, bool practice = false}) =>
      setState(() {
        _tracksWorkspace = studio;
        _chordsWorkspace = practice;
      });

  void _showPractice(PracticeSection section) {
    _showWorkspace(practice: true);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _practice.currentState?.show(section));
  }

  /// Presets for the command bar, fetched when it opens.
  List<PresetSummary> _barPresets = const [];

  /// The command bar's intent model answered last time we asked.
  bool _intentReady = false;
  bool _barBatching = false;

  /// Runs several bar changes as one undo step.
  Future<void> _barBatch(String label, List<Future<void> Function()> changes) =>
      _barChange(label, () async {
        _barBatching = true;
        try {
          for (final change in changes) {
            await change();
          }
        } finally {
          _barBatching = false;
        }
      });

  /// Layer 3: asks the local intent model what [text] means. It chooses
  /// among the bar's best matches and decides which way the rig's likely
  /// controls should move; sure answers run, the rest come back as
  /// suggestions with previews.
  Future<BarAnswer> _barAsk(String text, List<BarCommand> top) async {
    final pedals = _barPedals();
    final candidates = _barCandidateControls(text, pedals);
    final result = await _catalog.interpret(text,
        screen: _tracksWorkspace
            ? 'studio'
            : _chordsWorkspace
                ? 'practice'
                : 'pedals',
        commands: [
          for (final c in top) {'id': c.id, 'title': c.title}
        ],
        controls: [
          for (final (p, c) in candidates)
            {
              'id': '${p.title}/${c.keyName}',
              'label': '${p.title.toLowerCase()} ${c.label.toLowerCase()}',
              'value': _barFormat(c, p.values[c.keyName] ?? c.minimum),
            }
        ]);
    final byId = {for (final c in top) c.id: c};
    final chosen = result['command'] as Map<String, dynamic>?;
    final command = chosen == null ? null : byId[chosen['id']];
    final changes = <(BarCommand, bool)>[];
    for (final a in (result['adjust'] as List? ?? const [])
        .cast<Map<String, dynamic>>()) {
      final id = a['id'] as String? ?? '';
      final slash = id.indexOf('/');
      if (slash < 0) continue;
      final pick = candidates
          .where((e) =>
              e.$1.title == id.substring(0, slash) &&
              e.$2.keyName == id.substring(slash + 1))
          .firstOrNull;
      if (pick == null) continue;
      final step = _barStep(pick.$2, pick.$1.values[pick.$2.keyName] ?? 0,
          a['step'] as String? ?? 'keep');
      if (step == null) continue;
      if (step.$1 == pick.$1.values[pick.$2.keyName]) continue;
      changes
          .add((_barStepCommand(pick.$1, pick.$2, step.$1), a['sure'] == true));
    }
    final sure = [
      for (final (c, s) in changes)
        if (s) c
    ];
    if (command != null && chosen?['sure'] == true && changes.isEmpty) {
      return BarAnswer(run: command);
    }
    if (sure.isNotEmpty && sure.length == changes.length && command == null) {
      return BarAnswer(run: _barApplyAll(text, sure));
    }
    final all = [for (final (c, _) in changes) c];
    return BarAnswer(suggestions: [
      if (all.length > 1) _barApplyAll(text, all),
      ...all,
      if (command != null) command,
    ]);
  }

  /// One command that makes [changes] together, as one undo step.
  BarCommand _barApplyAll(String text, List<BarCommand> changes) => BarCommand(
        id: 'ask.all',
        title: 'Apply all: ${changes.map((c) => c.title).join(', ')}',
        section: 'SUGGESTED',
        icon: Icons.auto_awesome,
        color: LostChrome.electric,
        path: '“$text”',
        run: () => _barBatch(
            '“$text”', [for (final c in changes) () async => await c.run!()]),
      );

  /// A suggested move of [c] on [pedal] to [value], previewed like a typed
  /// change.
  BarCommand _barStepCommand(
          BarPedal pedal, _ControlDefinition c, double value) =>
      BarCommand(
        id: 'ask.${pedal.title}.${c.keyName}',
        title: '${pedal.title} › ${_titleCase(c.label)}',
        section: 'SUGGESTED',
        icon: Icons.tune,
        color: pedal.color,
        value: _barFormat(c, pedal.values[c.keyName] ?? c.minimum),
        change: _barFormat(c, value),
        pedal: pedal,
        preview: {...pedal.values, c.keyName: value},
        highlight: {c.keyName},
        run: () => pedal.setValue(c.keyName, value),
      );

  /// Where a step ("lower", "raise_lot"…) takes [c] from [now]: a tenth or a
  /// quarter of its travel; levels move 2 or 5 dB; cuts that are off come on
  /// at their usual frequency (or a stronger one).
  (double,)? _barStep(_ControlDefinition c, double now, String step) {
    final sign = switch (step) {
      'lower' || 'lower_lot' => -1,
      'raise' || 'raise_lot' => 1,
      _ => 0,
    };
    if (sign == 0) return null;
    final big = step.endsWith('_lot');
    if (_barOffable.contains(c.keyName) && now == 0) {
      // Off: turning it "down" (a high cut) or "up" (low cut, TIGHT) turns
      // it on; the other way it stays off.
      final high = c.keyName == 'cabinet_high_cut_hz';
      if ((sign < 0) != high) return null;
      final usual = _barCutDefaults[c.keyName]!;
      return (high ? (big ? usual * .7 : usual) : (big ? usual * 1.6 : usual),);
    }
    if (_barLoud.contains(c.keyName)) {
      return (
        (now + sign * (big ? 5 : 2)).clamp(c.minimum, c.maximum).toDouble(),
      );
    }
    final lo = c.sliderValue(c.minimum), hi = c.sliderValue(c.maximum);
    var slider = (c.sliderValue(now) + sign * (big ? .25 : .1) * (hi - lo))
        .clamp(lo, hi)
        .toDouble();
    // On the knob's own steps, as a drag would land.
    if (c.divisions > 0) {
      final step = (hi - lo) / c.divisions;
      slider = lo + ((slider - lo) / step).round() * step;
    }
    final value = c.actualValue(slider);
    return (c.logarithmic ? value : double.parse(value.toStringAsFixed(6)),);
  }

  /// The rig's controls a request is likely about, at most ten: the ones its
  /// tone words point to, those of any unit it names, else the amp's tone
  /// stack. The model then decides which actually move, and which way.
  List<(BarPedal, _ControlDefinition)> _barCandidateControls(
      String text, List<BarPedal> pedals) {
    final words = _barNormal(text).split(' ').toSet();
    bool any(List<String> list) => list.any(words.contains);
    final keys = <String>{
      if (any([
        'dark',
        'darker',
        'bright',
        'brighter',
        'warm',
        'warmer',
        'harsh',
        'fizzy',
        'fizz',
        'sharp',
        'mellow',
        'muffled',
        'treble',
        'top',
        'shrill',
        'ice',
        'icepick'
      ])) ...['amp_treble_db', 'cabinet_high_cut_hz', 'eq_high_db'],
      if (any([
        'warm',
        'warmer',
        'thin',
        'thinner',
        'thick',
        'thicker',
        'boomy',
        'muddy',
        'mud',
        'bass',
        'low',
        'heavy',
        'heavier',
        'chunky',
        'full',
        'fuller'
      ])) ...['amp_bass_db', 'eq_low_db', 'cabinet_low_cut_hz', 'amp_tight_hz'],
      if (any([
        'mid',
        'mids',
        'honk',
        'honky',
        'nasal',
        'scooped',
        'scoop',
        'cut',
        'through',
        'mix',
        'quack'
      ])) ...['amp_mid_db', 'eq_mid_db'],
      if (any([
        'gain',
        'dirt',
        'dirtier',
        'distortion',
        'crunch',
        'crunchier',
        'clean',
        'cleaner',
        'drive',
        'saturated',
        'hairy',
        'heavy',
        'heavier',
        'aggressive'
      ])) ...['pedal_drive_db', 'pedal_mix', 'amp_volume_db'],
      if (any([
        'tight',
        'tighter',
        'loose',
        'looser',
        'flubby',
        'chug',
        'palm',
        'djent'
      ])) ...['amp_tight_hz', 'gate_threshold_db', 'demud_threshold_db'],
      if (any([
        'space',
        'spacious',
        'wet',
        'wetter',
        'dry',
        'drier',
        'ambient',
        'room',
        'hall',
        'big',
        'bigger',
        'distant',
        'washy',
        'verb'
      ])) ...['reverb_mix', 'reverb_decay_seconds', 'delay_mix'],
      if (any(['echo', 'echoes', 'slapback', 'repeats', 'delay'])) ...[
        'delay_mix',
        'delay_feedback',
        'delay_time_ms'
      ],
      if (any([
        'louder',
        'quieter',
        'loud',
        'quiet',
        'volume',
        'level',
        'softer'
      ])) ...['amp_volume_db', 'cabinet_gain_db', 'pedal_level_db'],
      if (any([
        'sustain',
        'squash',
        'squashed',
        'even',
        'compressed',
        'punchy',
        'punch',
        'dynamic'
      ])) ...['compressor_threshold_db', 'compressor_ratio'],
      if (any(['noise', 'noisy', 'hiss', 'hum', 'buzz'])) ...[
        'gate_threshold_db',
        'dehiss_threshold_db'
      ],
      if (any(['wobble', 'movement', 'swirl', 'wide', 'wider', 'shimmer'])) ...[
        'chorus_mix',
        'chorus_depth',
        'tremolo_depth'
      ],
    };
    final out = <(BarPedal, _ControlDefinition)>[];
    for (final p in pedals) {
      final named = [p.title, ...p.aliases]
          .map(_barNormal)
          .any((n) => n.split(' ').every(words.contains));
      for (final c in p._controls) {
        if (c.labels != null) continue;
        if (keys.contains(c.keyName) || named) out.add((p, c));
      }
    }
    if (out.isEmpty) {
      for (final p in pedals) {
        if (p.title != 'AMP') continue;
        for (final c in p._controls) {
          if (c.keyName.startsWith('amp_') && c.keyName != 'amp_tight_hz') {
            out.add((p, c));
          }
        }
      }
    }
    return out.take(10).toList();
  }

  Future<void> _openCommandBar() async {
    if (ModalRoute.of(context)?.isCurrent == false) return;
    if (_engine.connected) {
      try {
        _barPresets = await _client
            .listPresets()
            .timeout(const Duration(milliseconds: 400));
      } catch (_) {
        // The list is a nicety; the bar opens without it.
      }
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    // Whether the local intent model answers; checked again in the
    // background for next time, so the bar never waits for it.
    if (widget.catalog != null ||
        Platform.environment['FLUTTER_TEST'] != 'true') {
      unawaited(_catalog.intentAvailable().then((ready) {
        if (mounted) _intentReady = ready;
      }));
    }
    await showCommandBar(context,
        commands: _barCommands,
        pedals: _barPedals,
        ask: _intentReady ? _barAsk : null,
        askUnavailable:
            _intentReady ? null : 'The local model (laya-serve) is not running',
        here: _tracksWorkspace
            ? const {'STUDIO'}
            : _chordsWorkspace
                ? const {'GO TO'}
                : const {'PEDALS', 'TONE'});
  }

  /// Runs a change from the command bar as an undoable step, and says so.
  /// Inside [_barBatch] the changes join the batch's one step.
  Future<void> _barChange(String label, Future<void> Function() change) async {
    if (_barBatching) return change();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await RigHistory.instance.record(label, change);
      if (mounted) showUndoSnackBar(context, label);
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  String _barLabel(String title, List<_ControlDefinition> controls,
      String control, double value) {
    final c = controls.where((c) => c.keyName == control).firstOrNull;
    if (c == null) return title;
    return '$title ${c.label.toLowerCase()} ${_barFormat(c, value)}';
  }

  /// Opens a pedal or rack unit's controls on the pedals screen.
  void _barOpen(BoardItem item) {
    _showWorkspace();
    if (_advanced) _setAdvanced(false);
    _select(item);
  }

  /// The rig's pedals and its drive, amp and cab, for the command bar: read
  /// like the board reads them, changed the way the board changes them.
  List<BarPedal> _barPedals() {
    if (!_engine.connected || !_rigSync.loaded) return const [];
    final view = BoardView.fromDocument(_patchDocument.data);
    final e = _engine;
    BarPedal unit(
            String title,
            IconData icon,
            Color color,
            List<_ControlDefinition> controls,
            List<String> aliases,
            bool on,
            String item,
            Future<void> Function(bool on) toggle) =>
        BarPedal._unit(
          title: title,
          icon: icon,
          color: color,
          controls: controls,
          aliases: aliases,
          on: on,
          values: {
            for (final c in controls)
              c.keyName:
                  (e.audioSettings[c.keyName] as num?)?.toDouble() ?? c.minimum,
          },
          setValue: (control, value) => _barChange(
              _barLabel(title, controls, control, value),
              () => _client.setControl(control, value)),
          setOn: (on) =>
              _barChange('$title ${on ? 'on' : 'off'}', () => toggle(on)),
          open: () => _barOpen(item),
        );
    return [
      for (final p in view.pedals)
        () {
          final title =
              '${p.effect.label}${p.number == null ? '' : ' #${p.number}'}';
          final controls = _effectControlDefinitions(p.effect);
          return BarPedal(
            effect: p.effect,
            title: title,
            on: p.enabled,
            values: nodeSnapshot(_engine, p.effect, p.params)
                .effectControls(p.effect),
            setValue: (control, value) => _barChange(
                _barLabel(title, controls, control, value),
                _custom
                    ? () async => _patchDocument.setNodeControl(
                        p.nodeId, p.effect, control, value)
                    : () => _client.setControl(control, value)),
            setOn: (on) => _barChange(
                '$title ${on ? 'on' : 'off'}',
                _custom
                    ? () async => _patchDocument.setNodeEnabled(p.nodeId, on)
                    : () => _toggleEffect(p.effect, !on)),
            open: () => _barOpen(_custom ? p.item : 'effect:${p.effect.name}'),
          );
        }(),
      // The rack's units go through the engine's controls; a custom
      // patch's captures are edited as nodes, in advanced mode.
      if (!_custom) ...[
        if (e.preModel != null)
          unit(
              'DRIVE',
              Mdi.lightningBolt,
              NodeColors.drive,
              _slotControlDefinitions(ModelSlot.pre),
              ['boost', 'overdrive', 'od', 'distortion', 'pedal capture'],
              !e.preBypassed,
              'pre',
              (on) => _toggleSlot(ModelSlot.pre, !on)),
        if (e.model != null)
          unit(
              'AMP',
              Mdi.amplifier,
              NodeColors.capture,
              _slotControlDefinitions(ModelSlot.amp),
              ['amplifier', 'head', 'tone stack'],
              !e.ampBypassed,
              'amp',
              (on) => _toggleSlot(ModelSlot.amp, !on)),
        if (e.cabinetIr != null)
          unit(
              'CAB',
              Mdi.speaker,
              NodeColors.cabinet,
              _CabinetControlsSheetState._controls,
              ['cabinet', 'ir', 'speaker'],
              e.cabinetEnabled,
              'cab',
              (on) => _toggleCabinet(!on)),
      ],
    ];
  }

  /// Everything else the command bar reaches: screens, tools and actions.
  /// The header menus' items come straight from the menus, so the bar has
  /// everything they have.
  List<BarCommand> _barCommands() {
    final online = _engine.connected;
    const offline = 'Engine offline';
    const route = Color(0xff5d6f8a);
    BarCommand go(String id, String title, IconData icon, VoidCallback run,
            {String path = '', List<String> aliases = const []}) =>
        BarCommand(
            id: 'go.$id',
            title: title,
            section: 'GO TO',
            icon: icon,
            color: route,
            path: path,
            aliases: aliases,
            run: run);
    BarCommand act(String section, String id, String title, IconData icon,
            FutureOr<void> Function() run,
            {String path = '',
            List<String> aliases = const [],
            String? shortcut,
            bool needsEngine = true}) =>
        BarCommand(
            id: 'act.$id',
            title: title,
            section: section,
            icon: icon,
            color: route,
            path: path,
            aliases: aliases,
            shortcut: shortcut,
            run: run,
            disabledReason: needsEngine && !online ? offline : null);
    BarCommand menu(String section, _HeaderMenuItem item,
            {List<String> aliases = const []}) =>
        BarCommand(
            id: 'menu.${item.label}',
            title: item.label,
            section: section,
            icon: item.icon,
            color: route,
            path: section == 'TONE' ? 'Tone menu' : 'Takes menu',
            aliases: aliases,
            shortcut: item.shortcut,
            run: item.onSelected,
            disabledReason: item.onSelected == null ? offline : null);
    const menuAliases = {
      'AI Tone Maker': ['ai', 'make a tone', 'describe a tone'],
      'TONE3000': ['download captures', 'tone 3000'],
      'Save what I just played': ['save riff', 'keep that', 'capture'],
      'Riff Vault': ['riffs', 'takes', 'recordings'],
      'Tone Lab (last take)': ['tone lab', 'compare tones'],
    };
    return [
      go('pedals', 'Pedals', Icons.electric_bolt_rounded,
          () => _showWorkspace(),
          aliases: ['pedalboard', 'board', 'rig']),
      go('studio', 'Studio', Icons.view_timeline_outlined,
          () => _showWorkspace(studio: true),
          aliases: ['tracks', 'record', 'timeline', 'daw']),
      go('practice', 'Practice', Icons.music_note_outlined,
          () => _showWorkspace(practice: true),
          aliases: ['theory', 'learn']),
      for (final section in PracticeSection.values)
        go('practice.${section.name}', _titleCase(section.label), section.icon,
            () => _showPractice(section),
            path: 'Practice',
            aliases: switch (section) {
              PracticeSection.drill => ['daily drill', 'exercise', 'lesson'],
              PracticeSection.tabs => ['tablature', 'songs'],
              PracticeSection.scales => ['modes', 'fretboard'],
              PracticeSection.chords => ['chord library', 'chord chart'],
              PracticeSection.tuner => ['tune', 'tuning'],
            }),
      go('advanced', _advanced ? 'Simple pedalboard' : 'Advanced pedalboard',
          Icons.account_tree_outlined, () {
        _showWorkspace();
        _setAdvanced(!_advanced);
      },
          path: 'Pedals',
          aliases: ['advanced', 'graph', 'nodes', 'patch lab', 'routing']),
      for (final item in _toneItems())
        menu('TONE', item, aliases: menuAliases[item.label] ?? const []),
      for (final item in _takeItems())
        menu('TAKES', item, aliases: menuAliases[item.label] ?? const []),
      act('TONE', 'presets', 'Presets', Icons.star_outline, _showPresets,
          aliases: ['load preset', 'save preset', 'patches']),
      for (final preset in _barPresets)
        BarCommand(
          id: 'preset.${preset.id}',
          title: preset.name,
          section: 'PRESETS',
          icon: Icons.star,
          color: NodeColors.capture,
          path:
              preset.id == _engine.presetId ? 'Preset · playing now' : 'Preset',
          aliases: ['preset ${preset.name}', 'load ${preset.name}'],
          value: preset.id == _engine.presetId ? 'NOW' : null,
          disabledReason: online ? null : offline,
          run: () => _barChange(
              'Load “${preset.name}”', () => _client.loadPreset(preset.id)),
        ),
      act('TONE', 'amp', 'Change amp capture', Mdi.amplifier,
          () => _showToneBrowser(ToneTarget.amp),
          path: 'Tone browser', aliases: ['amp', 'nam', 'model']),
      act('TONE', 'drive', 'Change drive capture', Mdi.lightningBolt,
          () => _showToneBrowser(ToneTarget.pre),
          path: 'Tone browser', aliases: ['drive', 'boost', 'pedal capture']),
      act('TONE', 'cab', 'Change cab IR', Mdi.speaker,
          () => _showToneBrowser(ToneTarget.cabinet),
          path: 'Tone browser', aliases: ['cab', 'cabinet', 'ir', 'impulse']),
      act('PEDALS', 'add-pedal', 'Add a pedal', Icons.add_box_outlined,
          _showAddPedal,
          aliases: ['new pedal', 'insert']),
      act('TOOLS', 'tuner', 'Tuner', Icons.speed, _showTuner,
          shortcut: 'T', aliases: ['tune']),
      act('TOOLS', 'outputs', 'Audio outputs', Icons.speaker_group_outlined,
          _showAudioOutputs,
          aliases: ['sound card', 'interface', 'output device', 'settings']),
      act(
          'TOOLS',
          'test-audio',
          _previewPlaying ? 'Stop test audio' : 'Play test audio',
          _previewPlaying ? Icons.stop : Icons.play_arrow,
          _previewPlaying ? _stopPreview : _replayPreview,
          aliases: ['preview', 'test riff', 'audition']),
      act('EDIT', 'undo', 'Undo', Icons.undo, _undo,
          shortcut: 'Ctrl+Z', aliases: ['go back', 'revert']),
      act('EDIT', 'save', 'Save preset', Icons.save_outlined, _quickSave,
          shortcut: 'Ctrl+S'),
      ...?_studio.currentState?.barCommands(() => _showWorkspace(studio: true)),
    ];
  }

  /// The header's TAKES menu: what you played.
  List<_HeaderMenuItem> _takeItems() => [
        _HeaderMenuItem(Icons.bookmark_add_outlined, 'Save what I just played',
            _engine.connected ? _saveLastRiff : null,
            shortcut: 'Ctrl+R',
            key: const ValueKey('header-save-riff'),
            groupStart: true),
        _HeaderMenuItem(
            Icons.bookmark_added_outlined, 'Riff Vault', _showRiffVault),
        _HeaderMenuItem(Icons.science_outlined, 'Tone Lab (last take)',
            _engine.connected ? _showToneLab : null),
      ];

  void _toggleNode(int id) => _patchDocument.toggleNode(id);

  /// The deck's editor for a node of the custom patch: title, icon, panel.
  /// Pedals get the same panel as on the board, editing their own node
  /// (a #2 duplicate edits #2); NAM and cab units get plain sliders.
  (String, IconData, Widget)? _nodePanel(String item, {bool inline = true}) {
    final id = int.tryParse(item.substring(5));
    if (id == null) return null;
    final view = BoardView.fromDocument(_patchDocument.data);
    final pedal = view.pedals.where((p) => p.nodeId == id).firstOrNull;
    final unit = view.rack.where((r) => r.nodeId == id).firstOrNull;
    if (pedal == null && unit == null) return null;
    final title = pedal == null
        ? unit!.label
        : '${pedal.effect.label}${pedal.number == null ? '' : ' #${pedal.number}'}';
    final icon = pedal?.effect.icon ??
        (unit!.kind == RackKind.cab ? Icons.speaker_outlined : Icons.speaker);
    void deselect() => setState(() => _selectedItem = null);
    if (pedal != null && effectNodeControls.containsKey(pedal.effect)) {
      final effect = pedal.effect;
      return (
        title,
        icon,
        EffectControlsSheet(
          // A load from the engine (a preset, say) starts the panel again.
          key: ValueKey('node-panel-$id-${_rigSync.loads}'),
          effect: effect,
          snapshot: nodeSnapshot(_engine, effect, pedal.params),
          onChanged: (control, value) async =>
              _patchDocument.setNodeControl(id, effect, control, value),
          onToggle: (on) async => _patchDocument.setNodeEnabled(id, on),
          onRemove: () async => _removeNode(id, title),
          onRemoved: deselect,
          rail: inline ? (title: title, icon: icon, onClose: deselect) : null,
        ),
      );
    }
    return (
      title,
      icon,
      NodeParamsPanel(
        key: ValueKey('node-panel-$id'),
        document: _patchDocument,
        nodeId: id,
        title: title,
        onClose: deselect,
        onRemove: () => _removeNode(id, title),
      ),
    );
  }

  /// No room for the deck: the node's controls open in a bay instead.
  void _showNodeControls(String item) {
    final panel = _nodePanel(item, inline: false);
    if (panel == null) return;
    showAeroControlBay<void>(
      context,
      title: panel.$1,
      icon: panel.$2,
      heightFactor: .6,
      child: panel.$3,
    );
  }

  /// Removes a chain node from the custom patch (it goes live like any
  /// edit); nodes on a split are left to Patch Lab.
  bool _removeNode(int id, String title) {
    if (!_patchDocument.removeChainNode(id)) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Turn on ADVANCED to remove this one')));
      return false;
    }
    setState(() => _selectedItem = null);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Removed $title')));
    return true;
  }

  Widget _buildPedalboardWorkspace() => LayoutBuilder(
        builder: (context, constraints) {
          const minDeck = 150.0;
          const bar = 14.0;
          final height = constraints.maxHeight;
          // Too short for a deck: the board takes it all and pedals open in
          // windows as before.
          final deck =
              height * (1 - _boardFraction) - bar >= minDeck && height >= 420;
          if (deck != _deckShown) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _deckShown = deck);
            });
          }
          final boardHeight = deck ? height * _boardFraction : height;
          final board = SplitPedalboard(
            // The rig document; before it first arrives the board is drawn
            // from the snapshot.
            view: _rigSync.loaded
                ? BoardView.fromDocument(_patchDocument.data)
                : null,
            patchMode: _custom,
            onNodeToggle: _toggleNode,
            onNodeParam: (id, key, value) {
              _patchDocument.setNodeParam(id, key, value);
            },
            onOpenPatchLab: _openPatchLab,
            onAdvanced: () => _setAdvanced(true),
            snapshot: _engine,
            selected: deck ? _selectedItem : null,
            pedalSize: _pedalSize,
            onSelect: _select,
            onEffectToggle: _toggleEffect,
            onSlotToggle: (slot, bypassed) => _toggleSlot(slot, bypassed),
            onCabinetToggle: _toggleCabinet,
            onAdd: _showAddPedal,
            onAddNam: _showToneBrowser,
            onControlChanged: _client.setControl,
            onPedalSize: (size) {
              setState(() => _pedalSize = size);
              PracticeMemory.instance.set('layout:pedal', size);
            },
          );
          if (!deck) return board;
          final controls = _inlineControls();
          return Column(
            children: [
              SizedBox(height: boardHeight, child: board),
              GrabBar(
                key: const ValueKey('board-grab'),
                vertical: false,
                fraction: _boardFraction,
                extent: height,
                max: 1 - (minDeck + bar) / height,
                onChanged: (fraction) =>
                    setState(() => _boardFraction = fraction),
                onEnd: () =>
                    PracticeMemory.instance.set('layout:board', _boardFraction),
                onReset: () {
                  setState(() => _boardFraction = .6);
                  PracticeMemory.instance.set('layout:board', .6);
                },
              ),
              Expanded(
                child: _UtilityDeck(
                  meters: _meters,
                  onOpenRiffVault: _showRiffVault,
                  controls: controls,
                  onCloseControls: () => setState(() => _selectedItem = null),
                  controlsFraction: _controlsFraction,
                  onControlsDrag: (fraction) =>
                      setState(() => _controlsFraction = fraction),
                  onControlsDragEnd: () => PracticeMemory.instance
                      .set('layout:deck', _controlsFraction),
                ),
              ),
            ],
          );
        },
      );

  Future<void> _showToneBrowser(ToneTarget target, {ToneSource? source}) async {
    // Auditioning loads each tone as it is tapped; remember the rig from
    // before, so whatever is kept on DONE can be undone in one step.
    String? current() => switch (target) {
          ToneTarget.pre => _engine.preModel,
          ToneTarget.amp => _engine.model,
          ToneTarget.cabinet => _engine.cabinetIr,
        };
    final before = await RigHistory.instance.snapshot();
    final was = current();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ToneBrowser(
        catalog: _catalog,
        target: target,
        initialSource: source,
        nowPlayingPath: switch (target) {
          ToneTarget.pre => _engine.preModel,
          ToneTarget.amp => _engine.model,
          ToneTarget.cabinet => _engine.cabinetIr,
        },
        onSelectModel: _client.selectModel,
        onSelectCabinet: _client.selectCabinet,
        onBrowseFiles: target == ToneTarget.cabinet ? _chooseCabinetIr : null,
        onPlayTest: () async {
          if (_previewPlaying) _stopPreview();
          await _replayPreview();
        },
        onBrowseFolder: target == ToneTarget.cabinet
            ? () async {
                await _chooseCabinetFolder();
              }
            : null,
      ),
    ));
    final now = current();
    if (!mounted || now == was) return;
    final what = switch (target) {
      ToneTarget.pre => 'pedal',
      ToneTarget.amp => 'amp',
      ToneTarget.cabinet => 'cab',
    };
    final name = now?.split('/').last.replaceAll(RegExp(r'\.(nam|wav)$'), '');
    RigHistory.instance.push('Change $what', before);
    showUndoSnackBar(
        context, name == null ? 'Cleared the $what' : 'Now on $name ($what)');
  }

  void _stopPreview() {
    _previewPlayer?.kill();
    setState(() {
      _previewPlayer = null;
      _previewPlaying = false;
    });
  }

  Future<void> _choosePreview() async {
    final choice = await showAeroControlBay<PreviewChoice>(
      context,
      title: 'Test Audio',
      icon: Icons.music_note,
      heightFactor: .62,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('TEST AUDIO',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text(
                  'Compare the same clean guitar with and without your rig.'),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => Navigator.pop(
                        context,
                        const PreviewChoice(PreviewSource.builtIn, false),
                      ),
                      icon: const Icon(Icons.hearing),
                      label: const Text('DRY'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => Navigator.pop(
                        context,
                        const PreviewChoice(PreviewSource.builtIn, true),
                      ),
                      icon: const Icon(Icons.graphic_eq),
                      label: const Text('YOUR RIG'),
                    ),
                  ),
                ],
              ),
              if (_importedPreviewPath != null) ...[
                const SizedBox(height: 10),
                Text('IMPORTED: ${_importedPreviewPath!.split('/').last}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(
                          context,
                          PreviewChoice(PreviewSource.file, false,
                              path: _importedPreviewPath),
                        ),
                        child: const Text('PLAY DRY'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonal(
                        onPressed: () => Navigator.pop(
                          context,
                          PreviewChoice(PreviewSource.file, true,
                              path: _importedPreviewPath),
                        ),
                        child: const Text('PLAY THROUGH RIG'),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => Navigator.pop(
                  context,
                  const PreviewChoice(PreviewSource.pickFile, true),
                ),
                icon: const Icon(Icons.audio_file),
                label: const Text('CHOOSE YOUR OWN WAV'),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(
                  context,
                  const PreviewChoice(PreviewSource.synthetic, true),
                ),
                icon: const Icon(Icons.science_outlined),
                label: const Text('USE SYNTHETIC TEST RIFF'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice.source == PreviewSource.pickFile) {
      final path = await _pickWavFile();
      if (path == null || !mounted) return;
      setState(() => _importedPreviewPath = path);
      _lastPreview = PreviewChoice(PreviewSource.file, true, path: path);
      await _playPreview(_lastPreview!);
      return;
    }
    _lastPreview = choice;
    await _playPreview(choice);
  }

  /// The last Test Audio choice, replayed by a plain click.
  PreviewChoice? _lastPreview;

  /// One click: play the last choice again (the example riff through the
  /// rig the first time), rendered with the rig as it is now.
  Future<void> _replayPreview() => _playPreview(
      _lastPreview ?? const PreviewChoice(PreviewSource.builtIn, true));

  Future<String?> _pickWavFile() async {
    try {
      final result = await Process.run('zenity', [
        '--file-selection',
        '--title=Choose a clean guitar WAV',
        '--file-filter=Wave audio | *.wav *.WAV',
      ]);
      if (result.exitCode != 0) return null;
      final path = (result.stdout as String).trim();
      return path.isEmpty ? null : path;
    } on ProcessException {
      if (!mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The system file picker is unavailable')),
      );
      return null;
    }
  }

  Future<void> _playPreview(PreviewChoice choice) async {
    setState(() => _previewBusy = true);
    try {
      final preview = await _client.renderPreview(
        source: choice.source,
        processed: choice.processed,
        path: choice.path,
      );
      final player = await _startPreviewPlayer(preview.path);
      if (!mounted) {
        player.kill();
        return;
      }
      setState(() {
        _previewPlayer = player;
        _previewBusy = false;
        _previewPlaying = true;
      });
      unawaited(player.stdout.drain());
      unawaited(player.stderr.drain());
      await player.exitCode;
      if (mounted && identical(_previewPlayer, player)) {
        setState(() {
          _previewPlayer = null;
          _previewPlaying = false;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _previewBusy = false;
        _previewPlaying = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Preview failed: $error')),
      );
    }
  }

  Future<Process> _startPreviewPlayer(String path) =>
      _startLocalAudioPlayback(path);

  void _showTone3000() =>
      _showToneBrowser(ToneTarget.amp, source: ToneSource.tone3000);

  Future<void> _showToneMaker() async {
    final application = await showAeroControlBay<AiToneApplication>(
      context,
      title: 'AI Tone Maker',
      icon: Icons.auto_awesome,
      heightFactor: .9,
      child: ToneMakerSheet(
        catalog: _catalog,
        engineConnected: _engine.connected,
        onApply: _applyAiTone,
      ),
    );
    if (!mounted || application == null) return;
    _showToneMemoryFeedback(application);
  }

  void _showToneMemoryFeedback(AiToneApplication application) {
    _dismissToneCheck();
    final overlay = Overlay.of(context, rootOverlay: true);
    final messenger = ScaffoldMessenger.of(context);
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => _ToneCheckBanner(
        query: application.memoryQuery,
        onDismiss: _dismissToneCheck,
        onNotQuite: () async {
          _dismissToneCheck();
          // Not quite: go back to the tone from before, not just "not saved".
          try {
            final undone = await RigHistory.instance.undo();
            messenger.showSnackBar(SnackBar(
                content: Text(undone == null
                    ? 'Tone was not saved.'
                    : 'Back to your previous tone. Open the Tone Maker to try another rig.')));
          } catch (error) {
            messenger.showSnackBar(SnackBar(content: Text('$error')));
          }
        },
        onSave: () async {
          try {
            await _catalog.saveToneMemory(application.memoryCandidate, '');
            _dismissToneCheck();
            messenger.showSnackBar(
              const SnackBar(content: Text('Tone saved to local Tone Memory.')),
            );
          } catch (error) {
            messenger.showSnackBar(SnackBar(content: Text('$error')));
          }
        },
      ),
    );
    _toneCheckEntry = entry;
    overlay.insert(entry);
  }

  void _dismissToneCheck() {
    _toneCheckEntry?.remove();
    _toneCheckEntry = null;
  }

  Future<void> _applyAiTone(AiToneApplication application) async {
    if (!_engine.connected) {
      throw const EngineException(
          'Connect the audio engine before applying a tone');
    }
    await RigHistory.instance
        .record('AI Tone Maker rig', () => _loadAiTone(application));
  }

  Future<void> _loadAiTone(AiToneApplication application) async {
    // AI-selected NAM pairs can have very different idle gain. Turn on the
    // board's input-driven gate before loading them so model self-noise stays
    // closed until the player actually picks a note.
    await _client.setEffectBypass(EffectKind.gate, false);
    if (application.preModel case final pedal?) {
      await _client.selectModel(pedal, ModelSlot.pre);
    }
    await _client.selectModel(application.ampModel, ModelSlot.amp);
    if (application.cabinetIr case final cabinet?) {
      await _client.selectCabinet(cabinet.path);
    } else {
      // An Amp + Cab NAM already contains its cabinet response. Clear any
      // previous IR so this AI rig cannot run through two cab stages.
      await _client.clearCabinet();
    }
    for (final control in application.controls.entries) {
      await _client.setControl(control.key, control.value);
    }
    for (final effect in application.effects.entries) {
      if (!effect.value) continue;
      final pedal = switch (effect.key) {
        'eq' => OptionalPedal.eq,
        'chorus' => OptionalPedal.chorus,
        'delay' => OptionalPedal.delay,
        'reverb' => OptionalPedal.reverb,
        _ => null,
      };
      final kind = switch (effect.key) {
        'eq' => EffectKind.eq,
        'chorus' => EffectKind.chorus,
        'delay' => EffectKind.delay,
        'reverb' => EffectKind.reverb,
        _ => null,
      };
      if (pedal != null && kind != null) {
        await _client.setPedalVisible(pedal, true);
        await _client.setEffectBypass(kind, false);
      }
    }
  }

  void _showAudioOutputs() {
    showAeroControlBay<void>(
      context,
      title: 'Audio Output',
      icon: Icons.speaker,
      heightFactor: .65,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: FutureBuilder<List<SystemAudioOutput>>(
            future: SystemAudioService.listOutputs(),
            builder: (context, snapshot) {
              final outputs = snapshot.data;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('OUTPUT',
                      style:
                          TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  const Text('Choose where live audio and previews are heard.'),
                  TextButton.icon(
                    icon: const Icon(Icons.tune),
                    label: const Text('QUALITY & CALIBRATION'),
                    onPressed: _engine.connected
                        ? () => showAeroControlBay<void>(context,
                            title: 'Audio Quality',
                            icon: Icons.tune,
                            heightFactor: .9,
                            child: AudioQualitySheet(
                                snapshot: _engine,
                                onChanged: _client.setControl,
                                onMatch: _client.matchRigLevel,
                                onLearnFloor: _client.noiseFloorLearn))
                        : null,
                  ),
                  const SizedBox(height: 10),
                  if (snapshot.connectionState == ConnectionState.waiting)
                    const Center(child: CircularProgressIndicator())
                  else if (snapshot.hasError ||
                      outputs == null ||
                      outputs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 18),
                      child: Text(
                        'System output selection is unavailable on this device.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: outputs.length,
                        itemBuilder: (context, index) {
                          final output = outputs[index];
                          return ListTile(
                            leading: Icon(output.isBluetooth
                                ? Icons.bluetooth_audio
                                : output.isDefault
                                    ? Icons.volume_up
                                    : Icons.speaker),
                            title: Text(output.name),
                            subtitle: output.isBluetooth
                                ? const Text('Bluetooth adds noticeable delay')
                                : null,
                            trailing: output.isDefault
                                ? const Icon(Icons.check_circle)
                                : null,
                            onTap: () async {
                              try {
                                await SystemAudioService.select(output.id);
                                if (!mounted || !context.mounted) return;
                                Navigator.pop(context);
                                ScaffoldMessenger.of(this.context).showSnackBar(
                                  SnackBar(
                                      content: Text(
                                          'Output changed to ${output.name}')),
                                );
                              } catch (error) {
                                if (!mounted || !context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                      content: Text(
                                          'Could not change output: $error')),
                                );
                              }
                            },
                          );
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _showPresets() {
    showAeroControlBay<void>(
      context,
      title: 'Preset Bay',
      icon: Icons.bookmark,
      heightFactor: .86,
      child: PresetLibrarySheet(
        client: _client,
        currentPresetId: _engine.presetId,
        suggestedName: _engine.preset,
        dirty: _engine.presetDirty,
      ),
    );
  }

  void _showSlotControls(ModelSlot slot) {
    showAeroControlBay<void>(
      context,
      title: slot == ModelSlot.pre ? 'Drive NAM' : 'Amp NAM',
      icon: slot == ModelSlot.pre ? Icons.bolt : Icons.speaker,
      heightFactor: MediaQuery.sizeOf(context).height <= 360 ? .95 : .7,
      cartridge: true,
      child: SlotControlsSheet(
        slot: slot,
        snapshot: _engine,
        onChanged: _client.setControl,
        onToggle: (on) => _client.setSlotBypass(slot, !on),
        catalog: _catalog,
        onCaptureSelected: (model) => _client.selectModel(model, slot),
        onChangeTone: () {
          Navigator.pop(context);
          _showToneBrowser(
              slot == ModelSlot.pre ? ToneTarget.pre : ToneTarget.amp);
        },
      ),
    );
  }

  Future<void> _showTuner() async {
    try {
      await PitchAnalyzer.instance.hold();
      if (!mounted) return;
      await showAeroControlBay<void>(
        context,
        title: 'Tuner',
        icon: Icons.tune,
        heightFactor: .86,
        child: TunerSheet(meters: _client.meters),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      try {
        await PitchAnalyzer.instance.release();
      } catch (_) {
        // The next engine connection starts with the tuner disabled.
      }
    }
  }

  /// Tone Lab on the take used last (a recording, a Riff Vault take, or the
  /// example DI the first time).
  Future<void> _showToneLab() async {
    await PracticeMemory.instance.load();
    final last = PracticeMemory.instance.get<Map>('tonelab:source');
    final source = switch (last?['kind']) {
      'take' when last?['path'] is String =>
        ToneLabSource.take(last!['path'] as String, last['name'] as String),
      'recent' => const ToneLabSource.last('Your recording'),
      _ => const ToneLabSource.example(),
    };
    if (!mounted) return;
    showAeroControlBay<void>(
      context,
      title: 'Tone Lab',
      icon: Icons.science_outlined,
      heightFactor: .92,
      child: ToneLabSheet(backend: EngineToneLab(_client), source: source),
    );
  }

  void _showRiffVault() {
    showAeroControlBay<void>(
      context,
      title: 'Riff Vault',
      icon: Icons.inventory_2_outlined,
      heightFactor: .82,
      child: RiffVaultSheet(client: _client, catalog: _catalog),
    );
  }

  void _showEffectControls(EffectKind effect) {
    final optionalPedal = switch (effect) {
      EffectKind.eq => OptionalPedal.eq,
      EffectKind.chorus => OptionalPedal.chorus,
      EffectKind.flanger => OptionalPedal.flanger,
      EffectKind.tremolo => OptionalPedal.tremolo,
      EffectKind.octaver => OptionalPedal.octaver,
      EffectKind.dehiss => OptionalPedal.dehiss,
      EffectKind.demud => OptionalPedal.demud,
      EffectKind.delay => OptionalPedal.delay,
      EffectKind.reverb => OptionalPedal.reverb,
      EffectKind.harmonizer => OptionalPedal.harmonizer,
      EffectKind.gate => OptionalPedal.gate,
      EffectKind.compressor => OptionalPedal.compressor,
    };
    showAeroControlBay<void>(
      context,
      title: '${effect.label} Pedal',
      icon: effect.icon,
      heightFactor: .68,
      cartridge: true,
      child: EffectControlsSheet(
        effect: effect,
        snapshot: _engine,
        onChanged: _client.setControl,
        onToggle: (on) => _client.setEffectBypass(effect, !on),
        onRemove: () => _removePedal(optionalPedal),
        onLearn: effect == EffectKind.dehiss ? _client.dehissLearn : null,
        meters: effect == EffectKind.compressor || effect == EffectKind.demud
            ? _client.meters
            : null,
      ),
    );
  }

  void _showCabinetControls() {
    showAeroControlBay<void>(
      context,
      title: 'Cabinet IR',
      icon: Icons.speaker_outlined,
      heightFactor: MediaQuery.sizeOf(context).height <= 360 ? .95 : .7,
      cartridge: true,
      child: CabinetControlsSheet(
        snapshot: _engine,
        onChanged: _client.setControl,
        onToggle: (on) => _client.setCabinetBypass(!on),
        onChooseIr: () async {
          Navigator.pop(context);
          _showToneBrowser(ToneTarget.cabinet);
        },
        onChooseFolder: () async {
          Navigator.pop(context);
          if (await _chooseCabinetFolder() && mounted) _showCabinetControls();
        },
        onSelectPreset: (path, folder) =>
            _client.selectCabinet(path, folder: folder),
        onClear: _client.clearCabinet,
      ),
    );
  }

  Future<void> _chooseCabinetIr() async {
    try {
      final result = await Process.run('zenity', [
        '--file-selection',
        '--title=Choose a cabinet impulse response',
        '--file-filter=Wave impulse response | *.wav *.WAV',
      ]);
      if (result.exitCode != 0) return;
      final path = (result.stdout as String).trim();
      if (path.isEmpty) return;
      await _client.selectCabinet(path);
    } on ProcessException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('The system file picker is unavailable')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  /// Loads a folder of WAV IRs as one cab (its files become presets).
  /// Returns whether a cab was loaded.
  Future<bool> _chooseCabinetFolder() async {
    try {
      final result = await Process.run('zenity', [
        '--file-selection',
        '--directory',
        '--title=Choose a cab folder (each WAV inside is a preset)',
      ]);
      if (result.exitCode != 0) return false;
      final folder = (result.stdout as String).trim();
      if (folder.isEmpty) return false;
      final irs = cabinetFolderIrs(folder);
      if (irs.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('No WAV impulse responses in that folder')));
        }
        return false;
      }
      await _client.selectCabinet(irs.first, folder: folder);
      return true;
    } on ProcessException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('The system file picker is unavailable')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
    return false;
  }

  void _showLooperControls() {
    showAeroControlBay<void>(
      context,
      title: 'Looper Pedal',
      icon: Icons.loop,
      heightFactor: .72,
      cartridge: true,
      child: LooperControlsSheet(
        mode: _engine.looperMode,
        bpm: _engine.looperBpm,
        bars: _engine.looperBars,
        onAction: _client.looperAction,
        onRemove: () => _removePedal(OptionalPedal.looper),
      ),
    );
  }

  void _showAddPedal() {
    final graph = _custom;
    showAeroControlBay<void>(
      context,
      title: 'Add a Pedal',
      icon: Icons.add_circle_outline,
      heightFactor: .72,
      child: AddPedalSheet(
        snapshot: _engine,
        graphMode: graph,
        onAddNam: graph
            ? null
            : (target) {
                Navigator.pop(context);
                _showToneBrowser(target);
              },
        onAdd: (pedal) async {
          if (graph) {
            final effect = pedal.effect;
            if (effect == null) return;
            final id = _patchDocument.insertChainNode(effect);
            Navigator.pop(context);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _select('node:$id');
            });
            return;
          }
          try {
            // The engine switches an added pedal on; open its panel so it
            // can be set up straight away.
            await _client.setPedalVisible(pedal, true);
            if (!mounted) return;
            Navigator.pop(context);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              _select(pedal == OptionalPedal.looper
                  ? 'looper'
                  : effectItem(pedal.effect!));
            });
          } catch (error) {
            if (mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text('$error')));
            }
          }
        },
      ),
    );
  }

  Future<bool> _removePedal(OptionalPedal pedal) async {
    // No confirmation: removing is one click, and UNDO brings it back with
    // every setting.
    try {
      await RigHistory.instance.record(
          'Remove ${pedal.label}', () => _client.setPedalVisible(pedal, false));
      if (mounted) showUndoSnackBar(context, 'Removed ${pedal.label}');
      return true;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
      return false;
    }
  }

  Future<void> _toggleSlot(ModelSlot slot, bool bypassed) async {
    try {
      await _client.setSlotBypass(slot, bypassed);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$error')),
        );
      }
    }
  }

  Future<void> _toggleEffect(EffectKind effect, bool bypassed) async {
    try {
      await _client.setEffectBypass(effect, bypassed);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _toggleCabinet(bool bypassed) async {
    try {
      await _client.setCabinetBypass(bypassed);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }
}

enum EffectKind {
  gate,
  dehiss,
  demud,
  compressor,
  eq,
  chorus,
  flanger,
  tremolo,
  octaver,
  delay,
  reverb,
  harmonizer,
}

enum OptionalPedal {
  gate,
  compressor,
  dehiss,
  eq,
  chorus,
  flanger,
  tremolo,
  octaver,
  delay,
  reverb,
  harmonizer,
  demud,
  looper,
}

extension OptionalPedalDetails on OptionalPedal {
  String get label => switch (this) {
        OptionalPedal.gate => 'GATE',
        OptionalPedal.compressor => 'COMP',
        OptionalPedal.dehiss => 'DEHISS',
        OptionalPedal.demud => 'DE-MUD',
        OptionalPedal.eq => 'EQ',
        OptionalPedal.chorus => 'CHORUS',
        OptionalPedal.flanger => 'FLANGER',
        OptionalPedal.tremolo => 'TREMOLO',
        OptionalPedal.octaver => 'OCTAVER',
        OptionalPedal.delay => 'DELAY',
        OptionalPedal.reverb => 'REVERB',
        OptionalPedal.harmonizer => 'HARMONY',
        OptionalPedal.looper => 'LOOPER',
      };

  String get description => switch (this) {
        OptionalPedal.gate => 'Silence noise between notes',
        OptionalPedal.compressor => 'Even out your dynamics',
        OptionalPedal.dehiss => 'Remove amp hiss as notes fade',
        OptionalPedal.demud => 'Tame low-mid boom on palm mutes',
        OptionalPedal.eq => 'Shape low, mid, and high frequencies',
        OptionalPedal.chorus => 'Add width and movement',
        OptionalPedal.flanger => 'Sweep a metallic moving comb filter',
        OptionalPedal.tremolo => 'Pulse your volume with an LFO',
        OptionalPedal.octaver =>
          'Analog grit or clean, chord-capable octave down',
        OptionalPedal.delay => 'Repeat your signal over time',
        OptionalPedal.reverb => 'Add space and decay',
        OptionalPedal.harmonizer =>
          'A second guitar a third or fifth away, in key',
        OptionalPedal.looper => 'Capture and layer a performance',
      };

  /// The same icon as the pedal (EffectKind.icon); the looper has its own.
  IconData get icon => effect?.icon ?? Icons.loop;

  PedalCategory get category => switch (this) {
        OptionalPedal.looper => PedalCategory.looper,
        OptionalPedal.gate ||
        OptionalPedal.compressor ||
        OptionalPedal.dehiss ||
        OptionalPedal.demud =>
          PedalCategory.utility,
        _ => PedalCategory.effect,
      };

  EffectKind? get effect => switch (this) {
        OptionalPedal.gate => EffectKind.gate,
        OptionalPedal.compressor => EffectKind.compressor,
        OptionalPedal.dehiss => EffectKind.dehiss,
        OptionalPedal.demud => EffectKind.demud,
        OptionalPedal.eq => EffectKind.eq,
        OptionalPedal.chorus => EffectKind.chorus,
        OptionalPedal.flanger => EffectKind.flanger,
        OptionalPedal.tremolo => EffectKind.tremolo,
        OptionalPedal.octaver => EffectKind.octaver,
        OptionalPedal.delay => EffectKind.delay,
        OptionalPedal.reverb => EffectKind.reverb,
        OptionalPedal.harmonizer => EffectKind.harmonizer,
        OptionalPedal.looper => null,
      };
}

enum PedalCategory { utility, nam, effect, looper }

extension PedalCategoryDetails on PedalCategory {
  String get label => switch (this) {
        PedalCategory.utility => 'UTILITY',
        PedalCategory.nam => 'NAM',
        PedalCategory.effect => 'EFFECT',
        PedalCategory.looper => 'LOOPER',
      };

  Color get color => switch (this) {
        PedalCategory.utility => const Color(0xff18bfc7),
        PedalCategory.nam => const Color(0xff2679ec),
        PedalCategory.effect => const Color(0xff506bd6),
        PedalCategory.looper => const Color(0xff68bb76),
      };

  IconData get icon => switch (this) {
        PedalCategory.utility => Icons.tune,
        PedalCategory.nam => Icons.memory,
        PedalCategory.effect => Icons.auto_awesome,
        PedalCategory.looper => Icons.loop,
      };
}

extension EffectKindDetails on EffectKind {
  String get wireName => name;

  String get label => switch (this) {
        EffectKind.gate => 'GATE',
        EffectKind.dehiss => 'DEHISS',
        EffectKind.demud => 'DE-MUD',
        EffectKind.compressor => 'COMP',
        EffectKind.eq => 'EQ',
        EffectKind.chorus => 'CHORUS',
        EffectKind.flanger => 'FLANGER',
        EffectKind.tremolo => 'TREMOLO',
        EffectKind.octaver => 'OCTAVER',
        EffectKind.delay => 'DELAY',
        EffectKind.reverb => 'REVERB',
        EffectKind.harmonizer => 'HARMONY',
      };

  /// Shared by the board's pedals and advanced-mode nodes (Material Design
  /// Icons, see Mdi).
  IconData get icon => switch (this) {
        EffectKind.gate => Mdi.gate,
        EffectKind.dehiss => Mdi.broom,
        EffectKind.demud => Mdi.airFilter,
        EffectKind.compressor => Mdi.collapseVertical,
        EffectKind.eq => Mdi.equalizer,
        EffectKind.chorus => Mdi.wave,
        EffectKind.flanger => Mdi.triangleWave,
        EffectKind.tremolo => Mdi.sineWave,
        EffectKind.octaver => Mdi.clefBass,
        EffectKind.delay => Mdi.repeat,
        EffectKind.reverb => Mdi.blurRadial,
        EffectKind.harmonizer => Mdi.notePlus,
      };

  Color get color => switch (this) {
        EffectKind.gate => const Color(0xff1c5cc4),
        EffectKind.dehiss => const Color(0xff2a74d6),
        EffectKind.demud => const Color(0xff3c8ee0),
        EffectKind.compressor => const Color(0xff1d8ccf),
        EffectKind.eq => const Color(0xff18b1be),
        EffectKind.chorus => const Color(0xff315ccf),
        EffectKind.flanger => const Color(0xff7156d7),
        EffectKind.tremolo => const Color(0xff00a99a),
        EffectKind.octaver => const Color(0xff7a65dd),
        EffectKind.delay => const Color(0xff147cd1),
        EffectKind.reverb => const Color(0xff5466cf),
        EffectKind.harmonizer => const Color(0xff9a5bd6),
      };
}

/// A deliberately small, non-modal check-in after an AI rig is loaded. It is
/// an overlay rather than a dialog so the guitarist can keep playing while
/// deciding whether the result belongs in their local Tone Memory.
class _ToneCheckBanner extends StatefulWidget {
  const _ToneCheckBanner({
    required this.query,
    required this.onDismiss,
    required this.onNotQuite,
    required this.onSave,
  });

  final String query;
  final VoidCallback onDismiss;
  final VoidCallback onNotQuite;
  final Future<void> Function() onSave;

  @override
  State<_ToneCheckBanner> createState() => _ToneCheckBannerState();
}

class _ToneCheckBannerState extends State<_ToneCheckBanner> {
  var _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    await widget.onSave();
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        minimum: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        child: Align(
          alignment: Alignment.topCenter,
          child: Material(
            color: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: LostChrome.ice, width: 1.3),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xff267cc4),
                      Color(0xff123d7e),
                      Color(0xff081a42),
                    ],
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x7729b9ff),
                      blurRadius: 16,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.auto_awesome,
                            size: 17, color: LostChrome.lime),
                        const SizedBox(width: 7),
                        Text(
                          'TONE CHECK',
                          style:
                              Theme.of(context).textTheme.labelLarge?.copyWith(
                                    color: LostChrome.pearl,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1.3,
                                  ),
                        ),
                        const Spacer(),
                        IconButton(
                          onPressed: widget.onDismiss,
                          icon: const Icon(Icons.close_rounded),
                          color: LostChrome.pearl,
                          tooltip: 'Dismiss tone check',
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 4, bottom: 10),
                      child: Text(
                        'Does this sound like “${widget.query}”?',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: LostChrome.ice,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton(
                          onPressed: _saving ? null : widget.onNotQuite,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: LostChrome.pearl,
                            side: const BorderSide(color: LostChrome.ice),
                          ),
                          child: const Text('NOT QUITE'),
                        ),
                        const SizedBox(width: 9),
                        FilledButton.icon(
                          onPressed: _saving ? null : _save,
                          icon: _saving
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: LostChrome.navy,
                                  ),
                                )
                              : const Icon(Icons.bookmark_added_outlined),
                          label: Text(_saving ? 'SAVING' : 'YES, SAVE'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CaptureGainBadge extends StatelessWidget {
  const _CaptureGainBadge({required this.gainDb});

  final double gainDb;

  @override
  Widget build(BuildContext context) {
    final Color color;
    if (gainDb < 35) {
      color = LostChrome.lime;
    } else if (gainDb <= 55) {
      color = const Color(0xffffc857);
    } else {
      color = const Color(0xffff6b6b);
    }
    return _CaptureBadge(
      label: '${gainDb >= 0 ? '+' : ''}${gainDb.round()} dB',
      color: color,
      tooltip:
          'Small-signal gain: how hard this capture amplifies quiet signals. '
          'Prog/djent rhythm tones are usually +35 to +50 dB.',
    );
  }
}

class _CaptureCabBadge extends StatelessWidget {
  const _CaptureCabBadge();

  @override
  Widget build(BuildContext context) => const _CaptureBadge(
        label: 'CAB',
        color: Color(0xffffc857),
        tooltip:
            'This capture already includes a speaker cabinet. Turn the cab IR '
            'off to avoid double filtering.',
      );
}

class _CaptureBadge extends StatelessWidget {
  const _CaptureBadge({
    required this.label,
    required this.color,
    required this.tooltip,
  });

  final String label;
  final Color color;
  final String tooltip;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: color.withValues(alpha: .18),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: color.withValues(alpha: .8)),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w900,
              letterSpacing: .4,
            ),
          ),
        ),
      );
}

class _CabDoubleFilterWarning extends StatelessWidget {
  const _CabDoubleFilterWarning({required this.enabled, required this.onTap});

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        enabled: enabled,
        label: 'Capture includes a cab. Turn the cabinet IR off',
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: enabled ? onTap : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0x66ffb300),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: const Color(0xffffc857)),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.warning_amber_rounded,
                    size: 12, color: Color(0xffffc857)),
                SizedBox(width: 4),
                Flexible(
                  child: Text(
                    'Capture includes a cab — IR off?',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: LostChrome.pearl,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}

class _ChromeKnob extends StatelessWidget {
  const _ChromeKnob({
    required this.label,
    required this.position,
    required this.size,
    required this.onDelta,
    required this.onCommit,
    this.tooltip,
  });

  final String label;
  final double position;
  final double size;
  final ValueChanged<double> onDelta;
  final VoidCallback onCommit;
  final String? tooltip;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: tooltip ?? label,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: (details) => onDelta(-details.delta.dy),
              onVerticalDragEnd: (_) => onCommit(),
              child: SizedBox(
                width: size,
                height: size,
                child: Center(
                  child: Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: LostChrome.ice,
                        width: size > 40 ? 2.8 : 1.7,
                      ),
                      gradient: const RadialGradient(
                        center: Alignment(-.3, -.45),
                        colors: [
                          Color(0xff9bedff),
                          Color(0xff2674c1),
                          Color(0xff08285d),
                        ],
                      ),
                      boxShadow: const [
                        BoxShadow(color: Color(0x8822caff), blurRadius: 5),
                      ],
                    ),
                    child: Transform.rotate(
                      angle: -2.25 + position.clamp(0, 1) * 4.5,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: SizedBox(
                          width: size > 40 ? 5 : 3,
                          height: size * .29,
                          child: ColoredBox(color: LostChrome.pearl),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          SizedBox(
            width: math.max(size, 40),
            height: 12,
            child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    style: const TextStyle(
                        color: LostChrome.pearl,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w900))),
          ),
        ],
      );
}

class PresetLibrarySheet extends StatefulWidget {
  const PresetLibrarySheet({
    required this.client,
    required this.currentPresetId,
    required this.suggestedName,
    this.dirty = false,
    super.key,
  });

  final ControlClient client;
  final String? currentPresetId;
  final String suggestedName;

  /// The rig has changes that are not saved in [currentPresetId].
  final bool dirty;

  @override
  State<PresetLibrarySheet> createState() => _PresetLibrarySheetState();
}

class _PresetLibrarySheetState extends State<PresetLibrarySheet> {
  late Future<List<PresetSummary>> _presets;
  String? _busyId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _presets = widget.client.listPresets();
  }

  void _refresh() => setState(() => _presets = widget.client.listPresets());

  Future<String?> _askName(String title, String initial) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _NameDialog(title: title, initial: initial),
    );
    return name?.trim();
  }

  Future<void> _saveCurrent() async {
    final name = await _askName('Save as a new preset', widget.suggestedName);
    if (name == null || name.isEmpty) return;
    await _run(null, () => widget.client.savePreset(name));
  }

  /// Saves over the loaded preset: one click, no name, no duplicate.
  Future<void> _saveOver() =>
      _run(widget.currentPresetId, () => widget.client.updatePreset());

  /// Before the rig is replaced: keep, discard, or cancel unsaved changes.
  /// Returns false to cancel.
  Future<bool> _resolveUnsaved() async {
    if (!widget.dirty) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Save changes to “${widget.suggestedName}”?'),
        content: const Text(
            'The current rig has changes that are not saved in a preset.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('CANCEL'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'discard'),
            child: const Text('DISCARD'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'save'),
            child: const Text('SAVE'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return false;
    if (choice == 'save') {
      try {
        if (widget.currentPresetId != null) {
          await widget.client.updatePreset();
        } else {
          final name =
              await _askName('Save as a new preset', widget.suggestedName);
          if (name == null || name.isEmpty) return false;
          await widget.client.savePreset(name);
        }
      } catch (error) {
        if (mounted) setState(() => _error = '$error');
        return false;
      }
    }
    return true;
  }

  Future<void> _newPreset() async {
    // Saved presets are never touched; only unsaved changes need asking about.
    if (!await _resolveUnsaved() || !mounted) return;
    setState(() {
      _busyId = 'new';
      _error = null;
    });
    try {
      await RigHistory.instance
          .record('New preset', () => widget.client.newPreset());
      if (mounted) {
        showUndoSnackBar(context, 'Started a new preset', root: true);
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _load(PresetSummary preset) async {
    if (preset.id != widget.currentPresetId &&
        (!await _resolveUnsaved() || !mounted)) {
      return;
    }
    setState(() {
      _busyId = preset.id;
      _error = null;
    });
    try {
      await RigHistory.instance.record(
          'Load “${preset.name}”', () => widget.client.loadPreset(preset.id));
      if (mounted) {
        showUndoSnackBar(context, 'Loaded “${preset.name}”', root: true);
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _rename(PresetSummary preset) async {
    final name = await _askName('Rename preset', preset.name);
    if (name == null || name.isEmpty || name == preset.name) return;
    await _run(preset.id, () => widget.client.renamePreset(preset.id, name));
  }

  Future<void> _delete(PresetSummary preset) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete preset?'),
        content:
            Text('Delete “${preset.name}”? The current sound stays loaded.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCEL'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('DELETE'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _run(preset.id, () => widget.client.deletePreset(preset.id));
    }
  }

  Future<void> _run(String? id, Future<void> Function() action) async {
    setState(() {
      _busyId = id ?? 'save';
      _error = null;
    });
    try {
      await action();
      if (mounted) _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text('PRESETS', style: Theme.of(context).textTheme.titleLarge),
                const Spacer(),
                IconButton(
                  tooltip: 'Refresh presets',
                  onPressed: _busyId == null ? _refresh : null,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            Expanded(
              child: FutureBuilder<List<PresetSummary>>(
                future: _presets,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(child: Text('${snapshot.error}'));
                  }
                  final presets = snapshot.data ?? const [];
                  if (presets.isEmpty) {
                    return const Center(
                      child: Text('No presets saved yet.'),
                    );
                  }
                  return ListView.separated(
                    itemCount: presets.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final preset = presets[index];
                      final selected = preset.id == widget.currentPresetId;
                      final busy = preset.id == _busyId;
                      return ListTile(
                        selected: selected,
                        leading: Icon(selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked),
                        title: Text(preset.name),
                        subtitle: Text(preset.modelSummary),
                        enabled: _busyId == null,
                        onTap: () => _load(preset),
                        trailing: busy
                            ? const SizedBox.square(
                                dimension: 22,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : PopupMenuButton<String>(
                                enabled: _busyId == null,
                                onSelected: (action) => action == 'rename'
                                    ? _rename(preset)
                                    : _delete(preset),
                                itemBuilder: (context) => const [
                                  PopupMenuItem(
                                      value: 'rename', child: Text('Rename')),
                                  PopupMenuItem(
                                      value: 'delete', child: Text('Delete')),
                                ],
                              ),
                      );
                    },
                  );
                },
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busyId == null ? _newPreset : null,
                    icon: const Icon(Icons.add),
                    label: const Text('NEW PRESET'),
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.currentPresetId == null)
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: _busyId == null ? _saveCurrent : null,
                      icon: const Icon(Icons.save),
                      label: const Text('SAVE CURRENT RIG'),
                    ),
                  )
                else ...[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busyId == null ? _saveCurrent : null,
                      child: const Text('SAVE AS NEW'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('preset-save-over'),
                      onPressed:
                          _busyId == null && widget.dirty ? _saveOver : null,
                      icon: const Icon(Icons.save),
                      label: Text(widget.dirty ? 'SAVE' : 'SAVED'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A name prompt that owns its text controller, so closing it (including by
/// tapping outside) never touches a disposed controller.
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection =
        TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _controller,
          autofocus: true,
          maxLength: 64,
          decoration: const InputDecoration(labelText: 'Preset name'),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('CANCEL'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _controller.text),
            child: const Text('SAVE'),
          ),
        ],
      );
}

class AddPedalSheet extends StatelessWidget {
  const AddPedalSheet({
    required this.snapshot,
    required this.onAdd,
    this.onAddNam,
    this.graphMode = false,
    super.key,
  });

  /// A custom patch is the rig: any effect can be added again, and there is no
  /// looper.
  final bool graphMode;

  final EngineSnapshot snapshot;
  final Future<void> Function(OptionalPedal pedal) onAdd;

  /// Opens the Tone Browser for a NAM slot (drive, amp or cab IR).
  final ValueChanged<ToneTarget>? onAddNam;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.add_circle_outline,
                    color: LostChrome.electric),
                const SizedBox(width: 8),
                Text(onAddNam == null ? 'ADD A PEDAL' : 'ADD A NAM OR EFFECT',
                    style: Theme.of(context).textTheme.titleLarge),
              ],
            ),
            const Text(
              'Added switched on, in its place in the chain; saved with this preset.',
              style: TextStyle(color: LostChrome.ice),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView(
                children: [
                  if (onAddNam != null) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 4, 4, 0),
                      child: Text('NAM RIG',
                          style: TextStyle(
                              color: LostChrome.ice,
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.2)),
                    ),
                    for (final (target, label, hint, loaded) in [
                      (
                        ToneTarget.pre,
                        'Drive capture',
                        'A NAM pedal capture before the amp',
                        snapshot.preModel != null
                      ),
                      (
                        ToneTarget.amp,
                        'Amp capture',
                        'A NAM amp capture',
                        snapshot.model != null
                      ),
                      (
                        ToneTarget.cabinet,
                        'Cab IR',
                        'A speaker cabinet impulse response',
                        snapshot.cabinetIr != null
                      ),
                    ])
                      ListTile(
                        key: ValueKey('add-nam-${target.name}'),
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        leading: CircleAvatar(
                          backgroundColor:
                              PedalCategory.nam.color.withValues(alpha: .28),
                          child: Icon(
                              target == ToneTarget.cabinet
                                  ? Icons.speaker_outlined
                                  : Icons.memory,
                              color: LostChrome.pearl),
                        ),
                        title: Text(label),
                        subtitle: Text(hint),
                        trailing: loaded
                            ? const Chip(label: Text('LOADED · CHANGE'))
                            : const Icon(Icons.add_circle_outline),
                        onTap: () => onAddNam!(target),
                      ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 10, 4, 0),
                      child: Text('EFFECTS',
                          style: TextStyle(
                              color: LostChrome.ice,
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.2)),
                    ),
                  ],
                  for (final pedal in OptionalPedal.values)
                    if (!graphMode || pedal != OptionalPedal.looper)
                      ListTile(
                        key: ValueKey('add-pedal-${pedal.name}'),
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        leading: CircleAvatar(
                          backgroundColor:
                              pedal.category.color.withValues(alpha: .28),
                          child: Icon(pedal.icon, color: LostChrome.pearl),
                        ),
                        title: Text(pedal.label),
                        subtitle: Text(pedal.description),
                        trailing: !graphMode && snapshot.pedalVisible(pedal)
                            ? const Chip(label: Text('ON BOARD'))
                            : const Icon(Icons.add_circle_outline),
                        enabled: graphMode || !snapshot.pedalVisible(pedal),
                        onTap: !graphMode && snapshot.pedalVisible(pedal)
                            ? null
                            : () => onAdd(pedal),
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SlotControlsSheet extends StatefulWidget {
  const SlotControlsSheet({
    required this.slot,
    required this.snapshot,
    required this.onChanged,
    required this.onChangeTone,
    this.onToggle,
    this.catalog,
    this.onCaptureSelected,
    this.rail,
    super.key,
  });

  /// Shown in the deck: a rail beside a row of knobs instead of a window.
  final DeckRail? rail;
  final ModelSlot slot;
  final EngineSnapshot snapshot;
  final Future<void> Function(String, double) onChanged;
  final VoidCallback onChangeTone;

  /// Switches the capture on (true) or bypasses it.
  final Future<void> Function(bool on)? onToggle;
  final CatalogClient? catalog;
  final Future<void> Function(CatalogModel)? onCaptureSelected;

  @override
  State<SlotControlsSheet> createState() => _SlotControlsSheetState();
}

class _SlotControlsSheetState extends State<SlotControlsSheet> {
  late final Map<String, double> _values;
  bool _advanced = false;
  late bool _normalize;
  bool _normalizeBusy = false;
  final Map<String, double> _lastCut = {'amp_tight_hz': 120};
  late bool _on = !(widget.slot == ModelSlot.pre
      ? widget.snapshot.preBypassed
      : widget.snapshot.ampBypassed);

  Future<void> _setOn(bool on) async {
    final toggle = widget.onToggle;
    if (toggle == null) return;
    setState(() => _on = on);
    try {
      await toggle(on);
    } catch (_) {
      if (mounted) setState(() => _on = !on);
    }
  }

  Future<void> _setNormalize(bool value) async {
    setState(() => _normalizeBusy = true);
    try {
      await widget.onChanged(
          widget.slot == ModelSlot.pre
              ? 'pedal_normalize_enabled'
              : 'amp_normalize_enabled',
          value ? 1 : 0);
      if (mounted) setState(() => _normalize = value);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _normalizeBusy = false);
    }
  }

  Widget _buildRail(DeckRail rail) {
    // The capture's name is on its rack unit; the rail is for actions.
    return DeckRailLayout(
      rail: rail,
      railItems: [
        if (widget.onToggle != null)
          RailPower(
              on: _on,
              onChanged: _setOn,
              help: HelpButton(slotHelp(widget.slot))),
        RailChip(
            label: 'TONE',
            selected: !_advanced,
            onTap: () => setState(() => _advanced = false)),
        RailChip(
            label: '6-BAND EQ',
            selected: _advanced,
            onTap: () => setState(() => _advanced = true)),
        RailChip(
          label: 'NORMALIZE',
          icon: _normalize ? Icons.check : null,
          selected: _normalize,
          onTap: _normalizeBusy ? null : () => _setNormalize(!_normalize),
        ),
        if (widget.slot == ModelSlot.pre)
          RailToggleChip(
            label: 'DRY/WET ALIGN',
            tooltip: 'Lines up the drive capture\'s dry and wet signals',
            initial:
                widget.snapshot.audioSettings['pedal_align_enabled'] != false,
            onChanged: (on) =>
                widget.onChanged('pedal_align_enabled', on ? 1 : 0),
          ),
        RailChip(
          label: 'CHANGE CAPTURE',
          icon: Icons.library_music,
          onTap: widget.onChangeTone,
        ),
      ],
      body: IndexedStack(index: _advanced ? 1 : 0, children: [
        _DeckKnobBank(
          controls: _controls,
          values: _values,
          onChanged: _setValue,
          onChangeEnd: _commit,
          onToggle: _toggle,
        ),
        NamEqSheet(
          deck: true,
          prefix: widget.slot == ModelSlot.pre ? 'pedal_eq' : 'amp_eq',
          settings: widget.snapshot.audioSettings[widget.slot == ModelSlot.pre
                  ? 'pedal_eq'
                  : 'amp_eq'] as Map<String, dynamic>? ??
              const {},
          onChanged: widget.onChanged,
        ),
      ]),
    );
  }

  @override
  void initState() {
    super.initState();
    _normalize = widget.slot == ModelSlot.pre
        ? widget.snapshot.pedalNormalizeEnabled
        : widget.snapshot.ampNormalizeEnabled;
    _values = {
      'pedal_drive_db': widget.snapshot.pedalDriveDb,
      'pedal_mix': widget.snapshot.pedalMix,
      'pedal_level_db': widget.snapshot.pedalLevelDb,
      'amp_bass_db': widget.snapshot.ampBassDb,
      'amp_mid_db': widget.snapshot.ampMidDb,
      'amp_treble_db': widget.snapshot.ampTrebleDb,
      'amp_volume_db': widget.snapshot.ampVolumeDb,
      'amp_tight_hz': widget.snapshot.ampTightHz,
    };
    for (final key in _lastCut.keys) {
      if (_values[key]! > 0) _lastCut[key] = _values[key]!;
    }
  }

  void _setValue(_ControlDefinition control, double value) {
    setState(() {
      _values[control.keyName] = value;
      if (_lastCut.containsKey(control.keyName) && value > 0) {
        _lastCut[control.keyName] = value;
      }
    });
  }

  void _toggle(_ControlDefinition control) {
    final current = _values[control.keyName]!;
    final value = current == 0 ? _lastCut[control.keyName]! : 0.0;
    _setValue(control, value);
    _commit(control, value);
  }

  List<_ControlDefinition> get _controls =>
      _slotControlDefinitions(widget.slot);

  Future<void> _commit(_ControlDefinition control, double value) async {
    try {
      await widget.onChanged(control.keyName, value);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final rail = widget.rail;
    if (rail != null) return _buildRail(rail);
    final label = widget.slot == ModelSlot.pre ? 'PEDAL' : 'AMP';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(
                child: Text('$label CONTROLS',
                    style: const TextStyle(
                        color: LostChrome.ice,
                        fontWeight: FontWeight.w800,
                        letterSpacing: .8)),
              ),
              if (widget.onToggle != null)
                BayPowerSwitch(
                    on: !(widget.slot == ModelSlot.pre
                        ? widget.snapshot.preBypassed
                        : widget.snapshot.ampBypassed),
                    onToggle: widget.onToggle!),
              HelpButton(slotHelp(widget.slot)),
            ]),
            const SizedBox(height: 3),
            if (widget.catalog != null && widget.onCaptureSelected != null)
              CaptureCarousel(
                  catalog: widget.catalog!,
                  path: widget.slot == ModelSlot.pre
                      ? widget.snapshot.preModel
                      : widget.snapshot.model,
                  onSelected: widget.onCaptureSelected!),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('TONE')),
                ButtonSegment(value: true, label: Text('6-BAND EQ')),
              ],
              selected: {_advanced},
              onSelectionChanged: (v) => setState(() => _advanced = v.single),
            ),
            Expanded(
              child: IndexedStack(index: _advanced ? 1 : 0, children: [
                LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                            child: Column(children: [
                          Tooltip(
                            message: widget.slot == ModelSlot.pre
                                ? 'Uses capture loudness metadata with a -18 LUFS reference. Missing metadata means no automatic adjustment. Calibration may override Drive with a valid handoff.'
                                : 'Uses capture loudness metadata with a -18 LUFS reference. Missing metadata means no automatic adjustment.',
                            child: SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                  'NORMALIZE ${_normalize ? 'ON' : 'OFF'}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w800)),
                              subtitle: const Text(
                                  'Match capture levels using loudness data.',
                                  style: TextStyle(color: LostChrome.ice)),
                              value: _normalize,
                              onChanged: _normalizeBusy ? null : _setNormalize,
                            ),
                          ),
                          if (widget.slot == ModelSlot.pre)
                            DryWetAlignmentControl(
                                snapshot: widget.snapshot,
                                onChanged: widget.onChanged),
                          SizedBox(
                              height: math.max(
                                  220,
                                  constraints.maxHeight -
                                      (widget.slot == ModelSlot.pre ? 130 : 0)),
                              child: _VerticalControlBank(
                                controls: _controls,
                                values: _values,
                                onChanged: _setValue,
                                onChangeEnd: _commit,
                                onToggle: _toggle,
                              )),
                        ]))),
                NamEqSheet(
                  prefix: widget.slot == ModelSlot.pre ? 'pedal_eq' : 'amp_eq',
                  settings: widget.snapshot.audioSettings[
                          widget.slot == ModelSlot.pre
                              ? 'pedal_eq'
                              : 'amp_eq'] as Map<String, dynamic>? ??
                      const {},
                  onChanged: widget.onChanged,
                ),
              ]),
            ),
            OutlinedButton.icon(
              onPressed: widget.onChangeTone,
              icon: const Icon(Icons.library_music),
              label: const Text('CHANGE TONE'),
            ),
          ],
        ),
      ),
    );
  }
}

class DryWetAlignmentControl extends StatefulWidget {
  const DryWetAlignmentControl(
      {required this.snapshot, required this.onChanged, super.key});
  final EngineSnapshot snapshot;
  final Future<void> Function(String, double) onChanged;
  @override
  State<DryWetAlignmentControl> createState() => _DryWetAlignmentControlState();
}

class _DryWetAlignmentControlState extends State<DryWetAlignmentControl> {
  late bool _enabled =
      widget.snapshot.audioSettings['pedal_align_enabled'] != false;
  bool _busy = false;
  String? _error;
  Future<void> _toggle(bool value) async {
    setState(() => _busy = true);
    try {
      await widget.onChanged('pedal_align_enabled', value ? 1 : 0);
      if (mounted) {
        setState(() {
          _enabled = value;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final estimate = widget.snapshot.audioSettings['pedal_alignment'] as Map?;
    final samples = (estimate?['delay_samples'] as num?)?.toInt() ?? 0;
    final rate =
        (widget.snapshot.audioSettings['sample_rate'] as num?)?.toDouble() ??
            48000;
    final status = estimate?['status'];
    final detail = !_enabled
        ? 'Off — original dry blend.'
        : estimate == null
            ? 'No measured capture loaded.'
            : status == 'accepted'
                ? (samples == 0
                    ? 'Capture is already aligned.'
                    : 'Dry blend: +$samples samples (${(samples * 1000 / math.max(1, rate)).toStringAsFixed(2)} ms).')
                : status == 'inverted'
                    ? 'Inverted polarity detected — left unchanged.'
                    : 'Delay uncertain — left unchanged.';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('AUTO DRY/WET ALIGN',
              style: TextStyle(fontWeight: FontWeight.w800)),
          subtitle: Text(detail, style: const TextStyle(color: LostChrome.ice)),
          value: _enabled,
          onChanged: _busy ? null : _toggle),
      if (_error != null)
        Text(_error!, style: const TextStyle(color: LostChrome.ice)),
    ]);
  }
}

/// Shared editor for both NAM slots; the existing cartridge supplies the chrome.
class NamEqSheet extends StatefulWidget {
  const NamEqSheet(
      {required this.prefix,
      required this.settings,
      required this.onChanged,
      this.deck = false,
      super.key});

  /// Laid out for the deck: a row of chips above large knobs.
  final bool deck;
  final String prefix;
  final Map<String, dynamic> settings;
  final Future<void> Function(String, double) onChanged;
  @override
  State<NamEqSheet> createState() => _NamEqSheetState();
}

class _NamEqSheetState extends State<NamEqSheet> {
  int _band = 0;
  bool _busy = false;
  String? _error;
  late Map<String, double> _values;
  Map<String, double> _defaults() => {
        'enabled': 1,
        'pre': 0,
        for (var i = 0; i < 6; i++) ...{
          'band_${i}_freq_hz': [100.0, 250.0, 650.0, 1600.0, 3500.0, 8000.0][i],
          'band_${i}_gain_db': 0,
          'band_${i}_q': [.71, 1.0, 1.0, 1.0, 1.4, .71][i],
          'band_${i}_cut': 0,
        },
      };
  @override
  void initState() {
    super.initState();
    _values = _defaults();
    for (final key in ['enabled', 'pre']) {
      if (widget.settings[key] is bool) {
        _values[key] = widget.settings[key] == true ? 1 : 0;
      }
    }
    final bands = widget.settings['bands'] as List? ?? [];
    for (var i = 0; i < math.min(6, bands.length); i++) {
      final b = bands[i] as Map;
      for (final key in ['freq_hz', 'gain_db', 'q']) {
        if (b[key] is num) {
          _values['band_${i}_$key'] = (b[key] as num).toDouble();
        }
      }
      _values['band_${i}_cut'] = b['cut'] == true ? 1 : 0;
    }
  }

  Future<void> _commit(String key, double value) async {
    setState(() => _busy = true);
    try {
      await widget.onChanged('${widget.prefix}_$key', value);
      if (mounted) {
        setState(() {
          if (key == 'reset') {
            _values = _defaults();
          } else {
            _values[key] = value;
          }
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cut = (_band == 0 || _band == 5) && _values['band_${_band}_cut'] == 1;
    final definitions = [
      _ControlDefinition(
          'band_${_band}_freq_hz', 'FREQUENCY', 20, 20000, 600, 'Hz',
          logarithmic: true),
      if (!cut)
        _ControlDefinition('band_${_band}_gain_db', 'GAIN', -15, 15, 120, 'dB'),
      _ControlDefinition('band_${_band}_q', 'WIDTH / Q', .1, 10, 198, '',
          logarithmic: true),
    ];
    if (widget.deck) {
      Widget chip(String label, bool selected, VoidCallback? onTap) => SizedBox(
          width: 86,
          child: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: RailChip(label: label, selected: selected, onTap: onTap)));
      return Column(children: [
        SizedBox(
          height: 26,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            chip(
                'EQ ACTIVE',
                _values['enabled'] == 1,
                _busy
                    ? null
                    : () =>
                        _commit('enabled', _values['enabled'] == 1 ? 0 : 1)),
            chip(
                'PRE NAM',
                _values['pre'] == 1,
                _busy
                    ? null
                    : () => _commit('pre', _values['pre'] == 1 ? 0 : 1)),
            chip('RESET EQ', false, _busy ? null : () => _commit('reset', 1)),
            for (var i = 0; i < 6; i++)
              chip(['LOW', 'LOW MID', 'MID', 'HIGH MID', 'BITE', 'HIGH'][i],
                  i == _band, _busy ? null : () => setState(() => _band = i)),
            if (_band == 0 || _band == 5)
              chip(
                  _band == 0 ? 'LOW CUT' : 'HIGH CUT',
                  cut,
                  _busy
                      ? null
                      : () => _commit('band_${_band}_cut', cut ? 0 : 1)),
          ]),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: IgnorePointer(
            ignoring: _busy,
            child: _NamEqSliders(
                key: ValueKey('$_band-$_busy-${_values.toString()}'),
                deck: true,
                definitions: definitions,
                values: _values,
                onCommit: (c, v) => _commit(c.keyName, v)),
          ),
        ),
      ]);
    }
    return ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Row(children: [
            Expanded(
                child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('EQ ACTIVE'),
                    value: _values['enabled'] == 1,
                    onChanged:
                        _busy ? null : (v) => _commit('enabled', v ? 1 : 0))),
            TextButton(
                onPressed: _busy ? null : () => _commit('reset', 1),
                child: const Text('RESET EQ')),
            const HelpButton(namEqHelp),
          ]),
          SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 1, label: Text('PRE NAM')),
                ButtonSegment(value: 0, label: Text('POST NAM')),
              ],
              selected: {
                _values['pre']!.toInt()
              },
              onSelectionChanged:
                  _busy ? null : (v) => _commit('pre', v.single.toDouble())),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (var i = 0; i < 6; i++)
              ChoiceChip(
                  label: Text(
                      ['LOW', 'LOW MID', 'MID', 'HIGH MID', 'BITE', 'HIGH'][i]),
                  selected: i == _band,
                  onSelected: _busy ? null : (_) => setState(() => _band = i)),
          ]),
          if (_band == 0 || _band == 5)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SegmentedButton<int>(
                    segments: [
                      const ButtonSegment(value: 0, label: Text('SHELF')),
                      ButtonSegment(
                          value: 1,
                          label: Text(_band == 0 ? 'LOW CUT' : 'HIGH CUT')),
                    ],
                    selected: {
                      _values['band_${_band}_cut']!.toInt()
                    },
                    onSelectionChanged: _busy
                        ? null
                        : (v) =>
                            _commit('band_${_band}_cut', v.single.toDouble()))),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: LostChrome.ice)),
          // Remount after a confirmed edit/failure so a failed drag restores the
          // previous engine value. Local slider feedback remains immediate.
          SizedBox(
              height: 240,
              child: IgnorePointer(
                  ignoring: _busy,
                  child: _NamEqSliders(
                      key: ValueKey('$_band-$_busy-${_values.toString()}'),
                      definitions: definitions,
                      values: _values,
                      onCommit: (c, v) => _commit(c.keyName, v)))),
        ]);
  }
}

class _NamEqSliders extends StatefulWidget {
  const _NamEqSliders(
      {required this.definitions,
      required this.values,
      required this.onCommit,
      this.deck = false,
      super.key});
  final bool deck;
  final List<_ControlDefinition> definitions;
  final Map<String, double> values;
  final Future<void> Function(_ControlDefinition, double) onCommit;
  @override
  State<_NamEqSliders> createState() => _NamEqSlidersState();
}

class _NamEqSlidersState extends State<_NamEqSliders> {
  late final _local = Map<String, double>.from(widget.values);
  @override
  Widget build(BuildContext context) => widget.deck
      ? _DeckKnobBank(
          controls: widget.definitions,
          values: _local,
          onChanged: (c, v) => setState(() => _local[c.keyName] = v),
          onChangeEnd: widget.onCommit)
      : _VerticalControlBank(
          controls: widget.definitions,
          values: _local,
          onChanged: (c, v) => setState(() => _local[c.keyName] = v),
          onChangeEnd: widget.onCommit);
}

/// WAV IRs directly inside [folder], in natural order ("Mic 2" before
/// "Mic 10"). Empty when the folder is missing or unreadable.
List<String> cabinetFolderIrs(String folder) {
  try {
    final paths = Directory(folder)
        .listSync(followLinks: true)
        .whereType<File>()
        .map((f) => f.path)
        .where((p) => p.toLowerCase().endsWith('.wav'))
        .toList()
      ..sort((a, b) => _naturalCompare(
          _baseName(a).toLowerCase(), _baseName(b).toLowerCase()));
    return paths;
  } on FileSystemException {
    return const [];
  }
}

String _baseName(String path) => path.split(Platform.pathSeparator).last;

/// File name without the .wav extension, as shown for a cab preset.
String cabinetPresetName(String path) =>
    _baseName(path).replaceFirst(RegExp(r'\.wav$', caseSensitive: false), '');

/// Display name of a cab: the folder name for a folder cab, else the file.
String? cabinetDisplayName(String? ir, String? folder) => folder != null
    ? _baseName(folder)
    : ir == null
        ? null
        : cabinetPresetName(ir);

int _naturalCompare(String a, String b) {
  final chunk = RegExp(r'\d+|\D+');
  final left = chunk.allMatches(a).map((m) => m[0]!).toList();
  final right = chunk.allMatches(b).map((m) => m[0]!).toList();
  for (var i = 0; i < math.min(left.length, right.length); i++) {
    final x = int.tryParse(left[i]), y = int.tryParse(right[i]);
    final order =
        x != null && y != null ? x.compareTo(y) : left[i].compareTo(right[i]);
    if (order != 0) return order;
  }
  return left.length.compareTo(right.length);
}

class CabinetControlsSheet extends StatefulWidget {
  const CabinetControlsSheet({
    required this.snapshot,
    required this.onChanged,
    required this.onChooseIr,
    required this.onClear,
    this.onToggle,
    this.onChooseFolder,
    this.onSelectPreset,
    this.rail,
    super.key,
  });

  /// Shown in the deck: a rail beside a row of knobs instead of a window.
  final DeckRail? rail;
  final EngineSnapshot snapshot;
  final Future<void> Function(String, double) onChanged;
  final Future<void> Function() onChooseIr;

  /// Loads a folder of WAVs as one cab.
  final Future<void> Function()? onChooseFolder;

  /// Switches to another IR of the loaded folder cab.
  final Future<void> Function(String path, String folder)? onSelectPreset;
  final Future<void> Function() onClear;

  /// Switches the cab on (true) or bypasses it.
  final Future<void> Function(bool on)? onToggle;

  @override
  State<CabinetControlsSheet> createState() => _CabinetControlsSheetState();
}

class _CabinetControlsSheetState extends State<CabinetControlsSheet> {
  late final Map<String, double> _values;
  late String? _ir = widget.snapshot.cabinetIr;
  late final String? _folder = widget.snapshot.cabinetFolder;
  late final List<String> _presets =
      _folder == null ? const [] : cabinetFolderIrs(_folder);
  bool _switching = false;

  Future<void> _selectPreset(String path) async {
    final folder = _folder;
    if (folder == null || path == _ir || _switching) return;
    setState(() => _switching = true);
    try {
      await widget.onSelectPreset?.call(path, folder);
      if (mounted) setState(() => _ir = path);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  void _step(int delta) {
    if (_presets.isEmpty) return;
    final index = _presets.indexOf(_ir ?? '');
    final next = index < 0 ? 0 : (index + delta) % _presets.length;
    unawaited(_selectPreset(_presets[next]));
  }

  Widget _presetSwitcher() {
    final current = _presets.contains(_ir) ? _ir : null;
    return Row(
      children: [
        IconButton(
          tooltip: 'Previous cab preset',
          visualDensity: VisualDensity.compact,
          onPressed: _switching ? null : () => _step(-1),
          icon: const Icon(Icons.chevron_left, color: LostChrome.ice),
        ),
        Expanded(
          child: DropdownButton<String>(
            key: const ValueKey('cab-preset-dropdown'),
            value: current,
            isExpanded: true,
            isDense: true,
            dropdownColor: const Color(0xff0b2a5a),
            hint: const Text('Choose a preset',
                style: TextStyle(color: Color(0xffa2d5f5), fontSize: 12)),
            style: const TextStyle(color: LostChrome.ice, fontSize: 12),
            items: [
              for (final path in _presets)
                DropdownMenuItem(
                  value: path,
                  child: Text(cabinetPresetName(path),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _switching
                ? null
                : (path) {
                    if (path != null) unawaited(_selectPreset(path));
                  },
          ),
        ),
        IconButton(
          tooltip: 'Next cab preset',
          visualDensity: VisualDensity.compact,
          onPressed: _switching ? null : () => _step(1),
          icon: const Icon(Icons.chevron_right, color: LostChrome.ice),
        ),
      ],
    );
  }

  final Map<String, double> _lastCut = {
    'cabinet_low_cut_hz': 80,
    'cabinet_high_cut_hz': 8000,
  };

  static const _controls = [
    _ControlDefinition('cabinet_gain_db', 'LEVEL', -24, 12, 72, 'dB'),
    _ControlDefinition('cabinet_low_cut_hz', 'LOW CUT', 20, 500, 48, 'Hz'),
    _ControlDefinition(
      'cabinet_high_cut_hz',
      'HIGH CUT',
      1000,
      20000,
      52,
      'Hz',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _values = {
      'cabinet_gain_db': widget.snapshot.cabinetGainDb,
      'cabinet_low_cut_hz': widget.snapshot.cabinetLowCutHz,
      'cabinet_high_cut_hz': widget.snapshot.cabinetHighCutHz,
    };
    for (final key in _lastCut.keys) {
      if (_values[key]! > 0) _lastCut[key] = _values[key]!;
    }
  }

  @override
  void didUpdateWidget(covariant CabinetControlsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = [
      oldWidget.snapshot.cabinetLowCutHz,
      oldWidget.snapshot.cabinetHighCutHz,
    ];
    final current = [
      widget.snapshot.cabinetLowCutHz,
      widget.snapshot.cabinetHighCutHz,
    ];
    final keys = ['cabinet_low_cut_hz', 'cabinet_high_cut_hz'];
    for (var i = 0; i < keys.length; i++) {
      if (previous[i] != current[i]) {
        _values[keys[i]] = current[i];
        if (current[i] > 0) _lastCut[keys[i]] = current[i];
      }
    }
  }

  Future<void> _commit(_ControlDefinition control, double value) async {
    try {
      await widget.onChanged(control.keyName, value);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  void _setValue(_ControlDefinition control, double value) {
    setState(() {
      _values[control.keyName] = value;
      if (_lastCut.containsKey(control.keyName) && value > 0) {
        _lastCut[control.keyName] = value;
      }
    });
  }

  void _toggle(_ControlDefinition control) {
    final current = _values[control.keyName]!;
    final value = current == 0 ? _lastCut[control.keyName]! : 0.0;
    _setValue(control, value);
    _commit(control, value);
  }

  late bool _on = widget.snapshot.cabinetEnabled;

  Future<void> _setOn(bool on) async {
    final toggle = widget.onToggle;
    if (toggle == null) return;
    setState(() => _on = on);
    try {
      await toggle(on);
    } catch (_) {
      if (mounted) setState(() => _on = !on);
    }
  }

  Widget _buildRail(DeckRail rail) {
    // The cab's name is on its rack unit; the rail is for actions.
    return DeckRailLayout(
      rail: rail,
      railItems: [
        if (widget.onToggle != null)
          RailPower(
              on: _on, onChanged: _setOn, help: const HelpButton(cabinetHelp)),
        RailChip(
            label: 'CHOOSE IR',
            icon: Icons.folder_open,
            onTap: widget.onChooseIr),
        if (widget.onChooseFolder != null)
          RailChip(
              label: 'CHOOSE FOLDER',
              icon: Icons.folder_copy_outlined,
              onTap: widget.onChooseFolder),
        if (_folder != null)
          Row(children: [
            Expanded(
                child: RailChip(
                    label: 'PREV',
                    icon: Icons.chevron_left,
                    onTap: _switching ? null : () => _step(-1))),
            const SizedBox(width: 4),
            Expanded(
                child: RailChip(
                    label: 'NEXT',
                    icon: Icons.chevron_right,
                    onTap: _switching ? null : () => _step(1))),
          ]),
      ],
      railFooter: widget.snapshot.cabinetIr == null
          ? null
          : RailChip(
              label: 'CLEAR',
              icon: Icons.delete_outline,
              onTap: widget.onClear),
      body: _DeckKnobBank(
        controls: _controls,
        values: _values,
        onChanged: _setValue,
        onChangeEnd: _commit,
        onToggle: _toggle,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rail = widget.rail;
    if (rail != null) return _buildRail(rail);
    final name = cabinetDisplayName(_ir, _folder) ?? 'No cabinet IR loaded';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const Expanded(
                child: Text(
                  'CABINET RESPONSE',
                  style: TextStyle(
                    color: LostChrome.electric,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .9,
                  ),
                ),
              ),
              if (widget.onToggle != null)
                BayPowerSwitch(
                    on: widget.snapshot.cabinetEnabled,
                    onToggle: widget.onToggle!),
              const HelpButton(cabinetHelp),
            ]),
            const SizedBox(height: 3),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: LostChrome.ice, fontSize: 13),
            ),
            if (_folder != null)
              Text(
                'Folder cab • ${_presets.length} presets',
                style: const TextStyle(color: Color(0xffa2d5f5), fontSize: 11),
              ),
            if (_folder != null) _presetSwitcher(),
            const SizedBox(height: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final bank = _VerticalControlBank(
                    controls: _controls,
                    values: _values,
                    onChanged: _setValue,
                    onChangeEnd: _commit,
                    onToggle: _toggle,
                  );
                  return constraints.maxHeight < 200
                      ? SingleChildScrollView(
                          child: SizedBox(height: 200, child: bank),
                        )
                      : bank;
                },
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: widget.onChooseIr,
                    icon: const Icon(Icons.folder_open),
                    label: const Text('CHANGE IR'),
                  ),
                ),
                if (widget.onChooseFolder != null) ...[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: widget.onChooseFolder,
                    icon: const Icon(Icons.folder_copy_outlined),
                    label: const Text('FOLDER'),
                  ),
                ],
                if (widget.snapshot.cabinetIr != null) ...[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: widget.onClear,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('CLEAR'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class AudioQualitySheet extends StatefulWidget {
  const AudioQualitySheet(
      {required this.snapshot,
      required this.onChanged,
      required this.onMatch,
      this.onLearnFloor,
      super.key});
  final EngineSnapshot snapshot;
  final Future<void> Function(String, double) onChanged;
  final Future<double> Function() onMatch;

  /// Runs the NOISE FLOOR LEARN flow and resolves with the learned thresholds.
  final Future<({double squelchThresholdDb, double gateThresholdDb})>
      Function()? onLearnFloor;
  @override
  State<AudioQualitySheet> createState() => _AudioQualitySheetState();
}

class _AudioQualitySheetState extends State<AudioQualitySheet> {
  int _renderNamRevision = 0;
  int _renderOversamplingRevision = 0;
  late Map<String, double> _values;
  late bool _calibrated;
  bool _busy = false;
  bool _learningFloor = false;
  String? _message;
  @override
  void initState() {
    super.initState();
    final s = widget.snapshot.audioSettings;
    _values = {
      'quality_profile': (s['quality_profile'] as num?)?.toDouble() ?? 1,
      'render_quality_profile':
          (s['render_quality_profile'] as num?)?.toDouble() ?? 3,
      'nam_quality': (s['nam_quality'] as num?)?.toDouble() ?? 1,
      'render_nam_quality': (s['render_nam_quality'] as num?)?.toDouble() ?? 2,
      'nam_oversampling': (s['nam_oversampling'] as num?)?.toDouble() ?? 1,
      'render_nam_oversampling':
          (s['render_nam_oversampling'] as num?)?.toDouble() ?? 0,
      'input_reference_dbu':
          (s['input_reference_dbu'] as num?)?.toDouble() ?? 0,
      'input_trim_db': (s['input_trim_db'] as num?)?.toDouble() ?? 0,
      'rig_level_db': (s['rig_level_db'] as num?)?.toDouble() ?? 0,
      'squelch_enabled': (s['squelch_enabled'] as bool? ?? true) ? 1 : 0,
      'squelch_threshold_db':
          (s['squelch_threshold_db'] as num?)?.toDouble() ?? -105,
    };
    _calibrated = s['calibration_enabled'] as bool? ?? false;
  }

  Future<void> _learnFloor() async {
    final learn = widget.onLearnFloor;
    if (learn == null) return;
    setState(() => _learningFloor = true);
    try {
      final result = await learn();
      if (mounted) {
        setState(
            () => _values['squelch_threshold_db'] = result.squelchThresholdDb);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _learningFloor = false);
    }
  }

  Future<void> _commit(String key, double value) async {
    setState(() => _busy = true);
    try {
      await widget.onChanged(key, value);
      if (mounted) {
        setState(() {
          _values[key] = value;
          if (key == 'calibration_enabled') _calibrated = value == 1;
          _message = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      ListView(padding: const EdgeInsets.all(16), children: [
        const Text('LIVE CABINET QUALITY',
            style: TextStyle(fontWeight: FontWeight.w900)),
        SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('PORTABLE')),
              ButtonSegment(value: 1, label: Text('HIGH')),
            ],
            selected: {
              _values['quality_profile']!.toInt()
            },
            onSelectionChanged: _busy
                ? null
                : (v) => _commit('quality_profile', v.single.toDouble())),
        const Text(
            'Cabinet response: Portable 64 ms • High 500 ms. Device buffer and NAM sample rate stay unchanged.'),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
            isExpanded: true,
            initialValue: _values['render_quality_profile']!.toInt(),
            decoration:
                const InputDecoration(labelText: 'RENDER CABINET QUALITY'),
            items: const [
              DropdownMenuItem(value: 3, child: Text('Same as live')),
              DropdownMenuItem(value: 0, child: Text('Portable — 64 ms IR')),
              DropdownMenuItem(value: 1, child: Text('High — 500 ms IR')),
              DropdownMenuItem(
                  value: 2, child: Text('Offline — up to 1 second IR'))
            ],
            onChanged: _busy
                ? null
                : (v) {
                    if (v != null) {
                      _commit('render_quality_profile', v.toDouble());
                    }
                  }),
        const SizedBox(height: 12),
        const Text('LIVE NAM SIZE',
            style: TextStyle(fontWeight: FontWeight.w900)),
        SegmentedButton<int>(
          key: const Key('live-nam-size'),
          segments: const [
            ButtonSegment(value: 0, label: Text('LITE')),
            ButtonSegment(value: 1, label: Text('FULL')),
          ],
          selected: {_values['nam_quality']!.toInt()},
          onSelectionChanged:
              _busy ? null : (v) => _commit('nam_quality', v.single.toDouble()),
        ),
        const Text(
            'Applies to both NAM slots when the capture contains size tiers. Lite uses less processing; Full uses the largest available tier. Single-size files stay unchanged.'),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          key: ValueKey('render-nam-$_renderNamRevision'),
          isExpanded: true,
          initialValue: _values['render_nam_quality']!.toInt(),
          decoration: const InputDecoration(labelText: 'RENDER NAM SIZE'),
          items: const [
            DropdownMenuItem(value: 2, child: Text('Same as live NAM')),
            DropdownMenuItem(value: 0, child: Text('Lite NAM')),
            DropdownMenuItem(value: 1, child: Text('Full NAM')),
          ],
          onChanged: _busy
              ? null
              : (v) async {
                  if (v == null) return;
                  await _commit('render_nam_quality', v.toDouble());
                  // Recreate the form field from the confirmed value, including on
                  // failure. didChange would invoke onChanged again recursively.
                  if (mounted) setState(() => _renderNamRevision++);
                },
        ),
        const Text(
            'Rendering includes reamping and processed previews. Audition level matching always uses the live size. These device preferences persist across presets.'),
        const SizedBox(height: 12),
        const Text('NAM OVERSAMPLING',
            style: TextStyle(fontWeight: FontWeight.w900)),
        SegmentedButton<int>(
          key: const Key('live-nam-oversampling'),
          segments: const [
            ButtonSegment(value: 1, label: Text('OFF')),
            ButtonSegment(value: 2, label: Text('2X')),
            ButtonSegment(value: 4, label: Text('4X')),
            ButtonSegment(value: 8, label: Text('8X')),
          ],
          selected: {_values['nam_oversampling']!.toInt()},
          onSelectionChanged: _busy
              ? null
              : (v) => _commit('nam_oversampling', v.single.toDouble()),
        ),
        const Text(
            'Reduces high-gain aliasing fizz. Each step doubles NAM CPU; LSTM captures stay at 1x.'),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          key: ValueKey('render-nam-oversampling-$_renderOversamplingRevision'),
          isExpanded: true,
          initialValue: _values['render_nam_oversampling']!.toInt(),
          decoration:
              const InputDecoration(labelText: 'RENDER NAM OVERSAMPLING'),
          items: const [
            DropdownMenuItem(value: 0, child: Text('Same as live')),
            DropdownMenuItem(value: 1, child: Text('Off')),
            DropdownMenuItem(value: 2, child: Text('2x')),
            DropdownMenuItem(value: 4, child: Text('4x')),
            DropdownMenuItem(value: 8, child: Text('8x')),
          ],
          onChanged: _busy
              ? null
              : (v) async {
                  if (v == null) return;
                  await _commit('render_nam_oversampling', v.toDouble());
                  // Recreate the form field from the confirmed value, including on
                  // failure, as the render NAM size dropdown does.
                  if (mounted) setState(() => _renderOversamplingRevision++);
                },
        ),
        const Text(
            'Offline renders and previews only. Same as live uses the live oversampling setting.'),
        const SizedBox(height: 12),
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Use NAM calibration'),
            subtitle: const Text(
                'Only enable with a measured input reference at your current interface gain setting.'),
            value: _calibrated,
            onChanged: _busy
                ? null
                : (v) => _commit('calibration_enabled', v ? 1 : 0)),
        const Text(
            'Reference = analog dBu at digital full scale, not the knob position. Missing NAM metadata stays uncorrected. Parallel pedal mix disables automatic calibration; manual trim still works.'),
        const SizedBox(height: 8),
        SizedBox(
            height: 230,
            child: _VerticalControlBank(
                controls: const [
                  _ControlDefinition(
                      'input_trim_db', 'INPUT TRIM', -24, 24, 96, 'dB'),
                  _ControlDefinition(
                      'input_reference_dbu', 'REFERENCE', -30, 30, 600, 'dBu'),
                  _ControlDefinition(
                      'rig_level_db', 'RIG LEVEL', -24, 12, 72, 'dB'),
                ],
                values: _values,
                onChanged: (c, v) => setState(() => _values[c.keyName] = v),
                onChangeEnd: (c, v) => _commit(c.keyName, v))),
        const Text(
            'Input reference/trim and quality are device settings. Rig level saves with the preset. Recalibrate if the hardware gain changes. Reamping uses the current reference: restore the reference used when recording older DI takes.'),
        const SizedBox(height: 12),
        FilledButton.icon(
            icon: Icon(_busy ? Icons.hourglass_top : Icons.equalizer),
            label: const Text('MATCH AUDITION LEVEL'),
            onPressed: _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    try {
                      final gain = await widget.onMatch();
                      if (mounted) {
                        setState(() {
                          _values['rig_level_db'] = gain;
                          _message =
                              'Rig level set to ${gain.toStringAsFixed(1)} dB';
                        });
                      }
                    } catch (error) {
                      if (mounted) setState(() => _message = '$error');
                    } finally {
                      if (mounted) setState(() => _busy = false);
                    }
                  }),
        const Text(
            'Uses a fixed test performance to match RMS level, not an automatic gain rider. Only post-rig level changes; NAM drive and EQ stay untouched.'),
        const SizedBox(height: 12),
        const Text('NOISE FLOOR',
            style: TextStyle(fontWeight: FontWeight.w900)),
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Squelch input noise floor'),
            subtitle: const Text(
                "Feeds the amp exact silence while you're not playing, so high-gain captures can't amplify the interface's own noise."),
            value: _values['squelch_enabled']! == 1,
            onChanged:
                _busy ? null : (v) => _commit('squelch_enabled', v ? 1 : 0)),
        SizedBox(
            height: 230,
            child: _VerticalControlBank(
                controls: const [
                  _ControlDefinition(
                      'squelch_threshold_db', 'SQUELCH', -130, -60, 70, 'dB'),
                ],
                values: _values,
                onChanged: (c, v) => setState(() => _values[c.keyName] = v),
                onChangeEnd: (c, v) => _commit(c.keyName, v))),
        if (widget.onLearnFloor != null) ...[
          const SizedBox(height: 8),
          FilledButton.icon(
              icon: Icon(_learningFloor ? Icons.hourglass_top : Icons.hearing),
              label: Text(_learningFloor
                  ? 'LISTENING… DON\'T PLAY'
                  : 'LEARN NOISE FLOOR'),
              onPressed: _learningFloor ? null : _learnFloor),
        ],
        const Text(
            "Press LEARN with your guitar plugged in and volume up, without touching the strings. It sets the squelch and the noise gate just above your interface's noise floor."),
        if (_message != null)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_message!,
                  style: const TextStyle(color: LostChrome.lime))),
      ]);
}

/// ON / BYPASS in a panel's heading, so a pedal, capture or cab can be
/// switched without closing its panel.
class BayPowerSwitch extends StatefulWidget {
  const BayPowerSwitch({required this.on, required this.onToggle, super.key});

  final bool on;
  final Future<void> Function(bool on) onToggle;

  @override
  State<BayPowerSwitch> createState() => _BayPowerSwitchState();
}

class _BayPowerSwitchState extends State<BayPowerSwitch> {
  late bool _on = widget.on;

  Future<void> _set(bool on) async {
    setState(() => _on = on);
    try {
      await widget.onToggle(on);
    } catch (_) {
      if (mounted) setState(() => _on = !on);
    }
  }

  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Text(_on ? 'ON' : 'BYPASS',
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: _on ? LostChrome.lime : LostChrome.ice)),
        Switch(
            key: const ValueKey('bay-on-switch'), value: _on, onChanged: _set),
      ]);
}

class EffectControlsSheet extends StatefulWidget {
  const EffectControlsSheet({
    required this.effect,
    required this.snapshot,
    required this.onChanged,
    this.onRemove,
    this.onLearn,
    this.meters,
    this.onToggle,
    this.onRemoved,
    this.rail,
    super.key,
  });

  /// Shown in the deck: a rail beside a row of knobs instead of a window.
  final DeckRail? rail;

  /// Switches the pedal on (true) or bypasses it, from inside its panel.
  final Future<void> Function(bool on)? onToggle;

  /// Shown inline (in the deck): called after REMOVE instead of closing.
  final VoidCallback? onRemoved;

  final EffectKind effect;
  final EngineSnapshot snapshot;
  final Future<void> Function(String, double) onChanged;
  final Future<bool> Function()? onRemove;

  /// Runs the DEHISS LEARN flow and resolves with the learned threshold.
  final Future<double> Function()? onLearn;

  /// Live meters, used by the compressor's GR readout.
  final Stream<MeterSnapshot>? meters;

  @override
  State<EffectControlsSheet> createState() => _EffectControlsSheetState();
}

class _EffectControlsSheetState extends State<EffectControlsSheet> {
  late final Map<String, double> _values;
  bool _applyingGateFeel = false;
  bool _applyingCompressorFeel = false;
  late bool _autoMakeup;
  bool _learningDehiss = false;
  late bool _cleanOctave;
  bool _changingOctaveMode = false;
  late bool _on = widget.snapshot.effectEnabled(widget.effect);

  Future<void> _setOn(bool on) async {
    final toggle = widget.onToggle;
    if (toggle == null) return;
    setState(() => _on = on);
    try {
      await toggle(on);
    } catch (_) {
      if (mounted) setState(() => _on = !on);
    }
  }

  /// A knob change on a bypassed pedal switches it on: you want to hear
  /// what you are tweaking.
  Future<void> _change(String key, double value) async {
    if (!_on) unawaited(_setOn(true));
    await widget.onChanged(key, value);
  }

  @override
  void initState() {
    super.initState();
    _values = widget.snapshot.effectControls(widget.effect);
    _autoMakeup = widget.snapshot.compressorAutoMakeup;
    _cleanOctave = widget.snapshot.octaverClean;
  }

  Future<void> _setOctaveMode(bool clean) async {
    setState(() => _changingOctaveMode = true);
    try {
      await _change('octaver_clean', clean ? 1 : 0);
      if (mounted) setState(() => _cleanOctave = clean);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _changingOctaveMode = false);
    }
  }

  List<_ControlDefinition> get _controls =>
      _effectControlDefinitions(widget.effect);

  Future<void> _learnDehiss() async {
    final learn = widget.onLearn;
    if (learn == null) return;
    setState(() => _learningDehiss = true);
    try {
      final threshold = await learn();
      if (mounted) setState(() => _values['dehiss_threshold_db'] = threshold);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _learningDehiss = false);
    }
  }

  Future<void> _setCompressorFeel(double threshold, double ratio, double attack,
      double release, double mix) async {
    setState(() => _applyingCompressorFeel = true);
    try {
      for (final entry in {
        'compressor_threshold_db': threshold,
        'compressor_ratio': ratio,
        'compressor_attack_ms': attack,
        'compressor_release_ms': release,
        'compressor_mix': mix,
      }.entries) {
        await _change(entry.key, entry.value);
        if (!mounted) return;
        setState(() => _values[entry.key] = entry.value);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _applyingCompressorFeel = false);
    }
  }

  Future<void> _setAutoMakeup(bool on) async {
    try {
      await _change('compressor_auto_makeup', on ? 1 : 0);
      if (mounted) setState(() => _autoMakeup = on);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _setGateFeel(
      double hysteresis, double hold, double release, double range) async {
    setState(() => _applyingGateFeel = true);
    try {
      for (final entry in {
        'gate_hysteresis_db': hysteresis,
        'gate_hold_ms': hold,
        'gate_release_ms': release,
        'gate_range_db': range,
      }.entries) {
        await _change(entry.key, entry.value);
        if (!mounted) return;
        setState(() => _values[entry.key] = entry.value);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _applyingGateFeel = false);
    }
  }

  Future<void> _commit(_ControlDefinition control, double value) async {
    try {
      await _change(control.keyName, value);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _removeInline() async {
    final removed = await widget.onRemove!();
    if (removed && mounted) widget.onRemoved?.call();
  }

  Widget _buildRail(DeckRail rail) {
    final detail = widget.effect;
    TextStyle readout(BuildContext context) =>
        const TextStyle(fontSize: 11, fontWeight: FontWeight.w900);
    return DeckRailLayout(
      rail: rail,
      railItems: [
        if (widget.onToggle != null)
          RailPower(
            on: _on,
            onChanged: _setOn,
            help: HelpButton(effectHelp(detail, widget.snapshot)),
          ),
        if (detail == EffectKind.gate)
          for (final (label, feel) in const [
            ('TIGHT RHYTHM', (6.0, 10.0, 15.0, 80.0)),
            ('NATURAL SUSTAIN', (18.0, 60.0, 150.0, 80.0)),
            ('GENTLE CLEANUP', (12.0, 30.0, 200.0, 25.0)),
          ])
            RailChip(
              label: label,
              onTap: _applyingGateFeel
                  ? null
                  : () => _setGateFeel(feel.$1, feel.$2, feel.$3, feel.$4),
            ),
        if (detail == EffectKind.compressor) ...[
          for (final (label, feel) in const [
            ('SUSTAIN', (-30.0, 8.0, 1.0, 200.0, 1.0)),
            ('SNAP', (-24.0, 4.0, 20.0, 120.0, .7)),
            ('TRANSPARENT', (-20.0, 2.0, 10.0, 150.0, .5)),
          ])
            RailChip(
              label: label,
              onTap: _applyingCompressorFeel
                  ? null
                  : () => _setCompressorFeel(
                      feel.$1, feel.$2, feel.$3, feel.$4, feel.$5),
            ),
          RailChip(
            label: 'AUTO MAKEUP',
            icon: _autoMakeup ? Icons.check : null,
            selected: _autoMakeup,
            onTap: () => _setAutoMakeup(!_autoMakeup),
          ),
          if (widget.meters != null)
            StreamBuilder<MeterSnapshot>(
              stream: widget.meters,
              builder: (context, snapshot) => Text(
                  'GR ${(snapshot.data?.compressorReductionDb ?? 0).toStringAsFixed(1)} dB',
                  style: readout(context)),
            ),
        ],
        if (detail == EffectKind.octaver)
          for (final (label, clean) in const [
            ('ANALOG', false),
            ('CLEAN', true)
          ])
            RailChip(
              label: label,
              selected: _cleanOctave == clean,
              onTap: _changingOctaveMode || _cleanOctave == clean
                  ? null
                  : () => _setOctaveMode(clean),
            ),
        if (detail == EffectKind.demud && widget.meters != null)
          StreamBuilder<MeterSnapshot>(
            stream: widget.meters,
            builder: (context, snapshot) => Text(
                'CUT ${(snapshot.data?.demudReductionDb ?? 0).toStringAsFixed(1)} dB',
                style: readout(context)),
          ),
        if (detail == EffectKind.dehiss && widget.onLearn != null)
          RailChip(
            label: _learningDehiss ? 'LISTENING… DON\'T PLAY' : 'LEARN',
            icon: _learningDehiss ? Icons.hourglass_top : Icons.hearing,
            onTap: _learningDehiss ? null : _learnDehiss,
          ),
      ],
      railFooter: widget.onRemove == null
          ? null
          : RailChip(
              label: 'REMOVE',
              icon: Icons.remove_circle_outline,
              onTap: _removeInline,
            ),
      body: AbsorbPointer(
        absorbing: _applyingGateFeel || _applyingCompressorFeel,
        child: _DeckKnobBank(
          controls: _controls,
          values: _values,
          onChanged: (control, value) =>
              setState(() => _values[control.keyName] = value),
          onChangeEnd: _commit,
          meters: widget.meters,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final detail = widget.effect;
    final rail = widget.rail;
    if (rail != null) return _buildRail(rail);
    return LayoutBuilder(builder: (context, constraints) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                  child: Text('${detail.label.toUpperCase()} PARAMETERS',
                      style: TextStyle(
                          color: detail.color,
                          fontWeight: FontWeight.w900,
                          letterSpacing: .9)),
                ),
                if (widget.onToggle != null) ...[
                  Text(_on ? 'ON' : 'BYPASS',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          color: _on ? LostChrome.lime : LostChrome.ice)),
                  Switch(
                    key: const ValueKey('effect-on-switch'),
                    value: _on,
                    onChanged: _setOn,
                  ),
                ],
                HelpButton(effectHelp(detail, widget.snapshot)),
              ]),
              if (detail == EffectKind.gate) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 48,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      OutlinedButton(
                        onPressed: _applyingGateFeel
                            ? null
                            : () => _setGateFeel(6, 10, 15, 80),
                        child: const Text('TIGHT RHYTHM'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _applyingGateFeel
                            ? null
                            : () => _setGateFeel(18, 60, 150, 80),
                        child: const Text('NATURAL SUSTAIN'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _applyingGateFeel
                            ? null
                            : () => _setGateFeel(12, 30, 200, 25),
                        child: const Text('GENTLE CLEANUP'),
                      ),
                    ]),
                  ),
                ),
              ],
              if (detail == EffectKind.compressor) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 48,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      OutlinedButton(
                        onPressed: _applyingCompressorFeel
                            ? null
                            : () => _setCompressorFeel(-30, 8, 1, 200, 1),
                        child: const Text('SUSTAIN'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _applyingCompressorFeel
                            ? null
                            : () => _setCompressorFeel(-24, 4, 20, 120, .7),
                        child: const Text('SNAP'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _applyingCompressorFeel
                            ? null
                            : () => _setCompressorFeel(-20, 2, 10, 150, .5),
                        child: const Text('TRANSPARENT'),
                      ),
                    ]),
                  ),
                ),
                Row(children: [
                  Switch(value: _autoMakeup, onChanged: _setAutoMakeup),
                  const Text('AUTO MAKEUP',
                      style: TextStyle(color: LostChrome.ice, fontSize: 12)),
                  const Spacer(),
                  if (widget.meters != null)
                    StreamBuilder<MeterSnapshot>(
                      stream: widget.meters,
                      builder: (context, snapshot) {
                        final reduction =
                            snapshot.data?.compressorReductionDb ?? 0;
                        return Text(
                          reduction > .1
                              ? 'GR ${reduction.toStringAsFixed(1)} dB'
                              : 'GR 0.0 dB',
                          style: Theme.of(context).textTheme.labelSmall,
                        );
                      },
                    ),
                ]),
              ],
              if (detail == EffectKind.octaver) ...[
                const SizedBox(height: 8),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                        value: false,
                        label: Text('ANALOG'),
                        icon: Icon(Icons.bolt)),
                    ButtonSegment(
                        value: true,
                        label: Text('CLEAN'),
                        icon: Icon(Icons.graphic_eq)),
                  ],
                  selected: {_cleanOctave},
                  onSelectionChanged: _changingOctaveMode
                      ? null
                      : (values) => _setOctaveMode(values.single),
                ),
              ],
              if (detail == EffectKind.demud) ...[
                const SizedBox(height: 8),
                Row(children: [
                  if (widget.meters != null)
                    StreamBuilder<MeterSnapshot>(
                      stream: widget.meters,
                      builder: (context, snapshot) {
                        final cut = snapshot.data?.demudReductionDb ?? 0;
                        return Text(
                          'CUT ${cut.toStringAsFixed(1)} dB',
                          style: Theme.of(context).textTheme.labelSmall,
                        );
                      },
                    ),
                ]),
              ],
              if (detail == EffectKind.dehiss && widget.onLearn != null) ...[
                const SizedBox(height: 8),
                Row(children: [
                  FilledButton.icon(
                    icon: Icon(
                        _learningDehiss ? Icons.hourglass_top : Icons.hearing),
                    label: Text(
                        _learningDehiss ? 'LISTENING… DON\'T PLAY' : 'LEARN'),
                    onPressed: _learningDehiss ? null : _learnDehiss,
                  ),
                ]),
              ],
              const SizedBox(height: 8),
              Expanded(
                child: AbsorbPointer(
                  absorbing: _applyingGateFeel || _applyingCompressorFeel,
                  child: _VerticalControlBank(
                    controls: _controls,
                    values: _values,
                    onChanged: (control, value) =>
                        setState(() => _values[control.keyName] = value),
                    onChangeEnd: _commit,
                  ),
                ),
              ),
              if (widget.onRemove != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    final navigator = Navigator.of(context);
                    final removed = await widget.onRemove!();
                    if (!removed || !mounted) return;
                    // In the deck there is no window to close.
                    if (widget.onRemoved != null) {
                      widget.onRemoved!();
                    } else {
                      navigator.pop();
                    }
                  },
                  icon: const Icon(Icons.remove_circle_outline),
                  label: const Text('REMOVE FROM BOARD'),
                ),
              ],
            ],
          ),
        ),
      );
    });
  }
}

class LooperControlsSheet extends StatefulWidget {
  const LooperControlsSheet(
      {required this.mode,
      required this.bpm,
      required this.bars,
      required this.onAction,
      required this.onRemove,
      this.inline = false,
      this.rail,
      super.key});

  /// Shown in the deck: a rail beside large transport buttons.
  final DeckRail? rail;

  /// Shown in the deck rather than its own window: nothing to close.
  final bool inline;
  final String mode;
  final int bpm;
  final int bars;
  final Future<void> Function(String, {int? bpm, int? bars}) onAction;
  final Future<bool> Function() onRemove;

  @override
  State<LooperControlsSheet> createState() => _LooperControlsSheetState();
}

class _LooperControlsSheetState extends State<LooperControlsSheet> {
  late int _bpm;
  late int _bars;

  @override
  void initState() {
    super.initState();
    _bpm = widget.bpm;
    _bars = widget.bars;
  }

  @override
  Widget build(BuildContext context) {
    final rail = widget.rail;
    Future<void> choose(String action) async {
      try {
        await widget.onAction(action,
            bpm: action == 'record' ? _bpm : null,
            bars: action == 'record' ? _bars : null);
        if (context.mounted && !widget.inline) {
          Navigator.pop(context);
        }
      } catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$error')));
        }
      }
    }

    if (rail != null) {
      Widget transport(String action, IconData icon, String label,
              {bool primary = false}) =>
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: SizedBox.expand(
                child: FilledButton(
                  key: ValueKey('looper-$action'),
                  style: FilledButton.styleFrom(
                    backgroundColor: primary ? null : const Color(0xff0d2c5e),
                    foregroundColor: primary ? null : LostChrome.ice,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => choose(action),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(icon, size: 34),
                          const SizedBox(height: 4),
                          Text(label,
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w900)),
                        ]),
                  ),
                ),
              ),
            ),
          );
      return DeckRailLayout(
        rail: rail,
        railItems: [
          Row(children: [
            Expanded(
              child: Text('NOW: ${widget.mode.toUpperCase()}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: LostChrome.lime)),
            ),
            const HelpButton(looperHelp),
          ]),
          Row(children: [
            const Text('BPM',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
            const Spacer(),
            IconButton(
                tooltip: 'Decrease looper BPM',
                visualDensity: VisualDensity.compact,
                style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(26, 26)),
                constraints:
                    const BoxConstraints.tightFor(width: 26, height: 26),
                padding: EdgeInsets.zero,
                onPressed: _bpm > 30 ? () => setState(() => _bpm -= 5) : null,
                icon: const Icon(Icons.remove_circle_outline, size: 18)),
            Text('$_bpm',
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
            IconButton(
                tooltip: 'Increase looper BPM',
                visualDensity: VisualDensity.compact,
                style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(26, 26)),
                constraints:
                    const BoxConstraints.tightFor(width: 26, height: 26),
                padding: EdgeInsets.zero,
                onPressed: _bpm < 300 ? () => setState(() => _bpm += 5) : null,
                icon: const Icon(Icons.add_circle_outline, size: 18)),
          ]),
          Row(children: [
            for (final bars in [1, 2, 4, 8])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 3),
                  child: RailChip(
                      label: '${bars}B',
                      selected: _bars == bars,
                      onTap: () => setState(() => _bars = bars)),
                ),
              ),
          ]),
        ],
        railFooter: RailChip(
          label: 'REMOVE',
          icon: Icons.remove_circle_outline,
          onTap: () async {
            await widget.onRemove();
          },
        ),
        body: Row(children: [
          transport('record', Icons.fiber_manual_record, 'COUNT IN + RECORD',
              primary: true),
          transport('play', Icons.play_arrow, 'PLAY'),
          transport('overdub', Icons.add, 'OVERDUB'),
          transport('stop', Icons.stop, 'STOP'),
        ]),
      );
    }
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                const Icon(Icons.loop, color: LostChrome.lime),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('30 SECOND LOOPER',
                      style:
                          TextStyle(fontWeight: FontWeight.w900, fontSize: 19)),
                ),
                const HelpButton(looperHelp),
              ]),
              Text('Now: ${widget.mode.toUpperCase()}',
                  style: const TextStyle(color: Color(0xffa2d5f5))),
              const SizedBox(height: 12),
              const Text('QUANTIZED RECORD',
                  style: TextStyle(
                      fontWeight: FontWeight.w900, letterSpacing: 1.1)),
              const SizedBox(height: 7),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('BPM',
                      style: TextStyle(fontWeight: FontWeight.w800)),
                  IconButton(
                      tooltip: 'Decrease looper BPM',
                      onPressed:
                          _bpm > 30 ? () => setState(() => _bpm -= 5) : null,
                      icon: const Icon(Icons.remove_circle_outline)),
                  Text('$_bpm',
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w900)),
                  IconButton(
                      tooltip: 'Increase looper BPM',
                      onPressed:
                          _bpm < 300 ? () => setState(() => _bpm += 5) : null,
                      icon: const Icon(Icons.add_circle_outline)),
                  for (final bars in [1, 2, 4, 8])
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: ChoiceChip(
                          label: Text('$bars B'),
                          selected: _bars == bars,
                          onSelected: (_) => setState(() => _bars = bars)),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                      onPressed: () => choose('record'),
                      icon: const Icon(Icons.fiber_manual_record),
                      label: const Text('COUNT IN + RECORD')),
                  FilledButton.tonalIcon(
                      onPressed: () => choose('play'),
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('PLAY')),
                  FilledButton.tonalIcon(
                      onPressed: () => choose('overdub'),
                      icon: const Icon(Icons.add),
                      label: const Text('OVERDUB')),
                  OutlinedButton.icon(
                      onPressed: () => choose('stop'),
                      icon: const Icon(Icons.stop),
                      label: const Text('STOP')),
                ],
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  final removed = await widget.onRemove();
                  if (removed && context.mounted && !widget.inline) {
                    Navigator.pop(context);
                  }
                },
                icon: const Icon(Icons.remove_circle_outline),
                label: const Text('REMOVE FROM BOARD'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A short, deterministic exercise. The AI layer can later choose one of
/// these templates and adapt its key/BPM without being responsible for
/// generating valid fretboard data at audio time.
class DailyLesson {
  const DailyLesson({
    required this.title,
    required this.subtitle,
    required this.coaching,
    required this.bpm,
    required this.events,
    this.lengthBeats,
    this.stringLabels = const ['e', 'B', 'G', 'D', 'A', 'E'],
  });

  final String title;
  final String subtitle;
  final String coaching;
  final int bpm;
  final List<DailyLessonEvent> events;
  final double? lengthBeats;
  final List<String> stringLabels;

  /// The same lesson at another tempo (its notes are placed in beats).
  DailyLesson withBpm(int value) => value == bpm
      ? this
      : DailyLesson(
          title: title,
          subtitle: subtitle,
          coaching: coaching,
          bpm: value,
          events: events,
          lengthBeats: lengthBeats,
          stringLabels: stringLabels,
        );

  double beatAt(int index) => events[index].beat ?? index * .5;
  int timeAt(int index) => (beatAt(index) * 60000 / bpm).round();
  int indexAt(int milliseconds) {
    var low = 0, high = events.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (timeAt(mid) <= milliseconds) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low - 1;
  }

  int get durationMilliseconds =>
      ((lengthBeats ?? events.length * .5) * 60000 / bpm).round();

  int get stepMilliseconds => (60000 / bpm * .5).round();

  /// The daily session always contains three drills; only its starting order
  /// changes, so a player still gets scales, arpeggios, and picking work.
  static List<DailyLesson> dailySession(DateTime date) => List.unmodifiable([
        today(date),
        today(date.add(const Duration(days: 1))),
        today(date.add(const Duration(days: 2))),
      ]);

  static DailyLesson today(DateTime date) {
    const lessons = [
      DailyLesson(
        title: 'E MINOR PENTATONIC',
        subtitle: 'POSITION 1 // EIGHTH NOTES',
        coaching: 'Use even alternate picking. Let every note speak once.',
        bpm: 80,
        events: [
          DailyLessonEvent('E2', '6 / 0'),
          DailyLessonEvent('G2', '6 / 3'),
          DailyLessonEvent('A2', '5 / 0'),
          DailyLessonEvent('B2', '5 / 2'),
          DailyLessonEvent('D3', '4 / 0'),
          DailyLessonEvent('E3', '4 / 2'),
          DailyLessonEvent('D3', '4 / 0'),
          DailyLessonEvent('B2', '5 / 2'),
          DailyLessonEvent('A2', '5 / 0'),
          DailyLessonEvent('G2', '6 / 3'),
          DailyLessonEvent('E2', '6 / 0'),
        ],
      ),
      DailyLesson(
        title: 'A MAJOR TRIAD',
        subtitle: 'ARPEGGIO // ROOT POSITION',
        coaching:
            'Pick each voice cleanly. Do not let the previous string ring.',
        bpm: 72,
        events: [
          DailyLessonEvent('A2', '5 / 0'),
          DailyLessonEvent('C#3', '5 / 4'),
          DailyLessonEvent('E3', '4 / 2'),
          DailyLessonEvent('A3', '3 / 2'),
          DailyLessonEvent('C#4', '2 / 2'),
          DailyLessonEvent('E4', '1 / 0'),
          DailyLessonEvent('C#4', '2 / 2'),
          DailyLessonEvent('A3', '3 / 2'),
          DailyLessonEvent('E3', '4 / 2'),
          DailyLessonEvent('C#3', '5 / 4'),
          DailyLessonEvent('A2', '5 / 0'),
        ],
      ),
      DailyLesson(
        title: 'CHROMATIC ENGINE',
        subtitle: 'ONE STRING // ALTERNATE PICKING',
        coaching: 'Keep your wrist loose and make each pick stroke identical.',
        bpm: 88,
        events: [
          DailyLessonEvent('E2', '6 / 0'),
          DailyLessonEvent('F2', '6 / 1'),
          DailyLessonEvent('F#2', '6 / 2'),
          DailyLessonEvent('G2', '6 / 3'),
          DailyLessonEvent('G#2', '6 / 4'),
          DailyLessonEvent('A2', '6 / 5'),
          DailyLessonEvent('G#2', '6 / 4'),
          DailyLessonEvent('G2', '6 / 3'),
          DailyLessonEvent('F#2', '6 / 2'),
          DailyLessonEvent('F2', '6 / 1'),
          DailyLessonEvent('E2', '6 / 0'),
        ],
      ),
    ];
    final day = date.difference(DateTime(date.year)).inDays;
    return lessons[day % lessons.length];
  }
}

class DailyLessonEvent {
  const DailyLessonEvent(this.note, this.position, {this.beat});

  final String note;
  final String position;
  final double? beat;

  /// Positions are stored as guitar-tab `string / fret`, where 1 is the high
  /// e string and 6 is the low E string. Keeping that familiar notation in
  /// the lesson data also makes it straightforward to export later.
  int get stringNumber => int.parse(position.split('/').first.trim());

  int get fret => int.parse(position.split('/').last.trim());
}

class PracticeSessionRecord {
  const PracticeSessionRecord({
    required this.completedAt,
    required this.accuracyPercent,
    required this.hitCount,
    required this.noteCount,
    required this.averageTimingMilliseconds,
    required this.exerciseTitles,
  });

  factory PracticeSessionRecord.fromJson(Map<String, dynamic> json) {
    return PracticeSessionRecord(
      completedAt: DateTime.fromMillisecondsSinceEpoch(
          json['completed_at_ms'] as int? ?? 0),
      accuracyPercent: json['accuracy_percent'] as int? ?? 0,
      hitCount: json['hit_count'] as int? ?? 0,
      noteCount: json['note_count'] as int? ?? 0,
      averageTimingMilliseconds: json['average_timing_ms'] as int? ?? 0,
      exerciseTitles: (json['exercise_titles'] as List<dynamic>? ?? const [])
          .whereType<String>()
          .toList(growable: false),
    );
  }

  final DateTime completedAt;
  final int accuracyPercent;
  final int hitCount;
  final int noteCount;
  final int averageTimingMilliseconds;
  final List<String> exerciseTitles;

  Map<String, dynamic> toJson() => {
        'completed_at_ms': completedAt.millisecondsSinceEpoch,
        'accuracy_percent': accuracyPercent,
        'hit_count': hitCount,
        'note_count': noteCount,
        'average_timing_ms': averageTimingMilliseconds,
        'exercise_titles': exerciseTitles,
      };
}

class PracticeHistoryStore {
  PracticeHistoryStore({String? path}) : path = path ?? _defaultPath();

  final String path;

  static String _defaultPath() {
    final configured = Platform.environment['PEDAL_PRACTICE_HISTORY_FILE'];
    if (configured != null && configured.isNotEmpty) return configured;
    final stateHome = Platform.environment['XDG_STATE_HOME'];
    final home = Platform.environment['HOME'] ?? '.';
    final root =
        stateHome?.isNotEmpty == true ? stateHome! : '$home/.local/state';
    return '$root/lost-audio/practice-history.json';
  }

  Future<List<PracticeSessionRecord>> load() async {
    try {
      final json = jsonDecode(await File(path).readAsString()) as List<dynamic>;
      final records = json
          .whereType<Map<String, dynamic>>()
          .map(PracticeSessionRecord.fromJson)
          .toList(growable: false)
        ..sort((a, b) => b.completedAt.compareTo(a.completedAt));
      return records;
    } on FileSystemException {
      return const [];
    } on FormatException {
      return const [];
    }
  }

  Future<void> add(PracticeSessionRecord record) async {
    final records = await load();
    // A compact local history is enough for now; the newest 100 sessions are
    // plenty for the menu and keep startup/storage work negligible.
    final updated = [record, ...records].take(100).map((item) => item.toJson());
    final destination = File(path);
    await destination.parent.create(recursive: true);
    final temporary = File('$path.new');
    await temporary.writeAsString(jsonEncode(updated));
    await temporary.rename(path);
  }
}

enum _LessonEventState { pending, hit, missed }

class DailyLessonSheet extends StatefulWidget {
  DailyLessonSheet({
    required this.meters,
    DailyLesson? lesson,
    List<DailyLesson>? lessons,
    PracticeHistoryStore? historyStore,
    this.onMetronomeChanged,
    this.repeatCount = 2,
    this.customPractice = false,
    this.inPractice = false,
    this.now = DateTime.now,
    this.onTempoChanged,
    this.onRepeatsChanged,
    super.key,
  })  : assert(lesson != null || lessons != null),
        lessons = lessons ?? [lesson!],
        historyStore = historyStore ?? PracticeHistoryStore();

  final Stream<MeterSnapshot> meters;
  final List<DailyLesson> lessons;
  final PracticeHistoryStore historyStore;
  final int repeatCount;
  final bool customPractice;

  /// Shown in the PRACTICE workspace, where TABS is its own section.
  final bool inPractice;
  final DateTime Function() now;
  final Future<void> Function(bool enabled, int bpm)? onMetronomeChanged;

  /// Called with the new BPM when the player changes tempo, so it can be
  /// remembered for next time.
  final ValueChanged<int>? onTempoChanged;
  final ValueChanged<int>? onRepeatsChanged;

  @override
  State<DailyLessonSheet> createState() => _DailyLessonSheetState();
}

class _DailyLessonSheetState extends State<DailyLessonSheet> {
  static const _minimumConfidence = .62;
  static const _pitchToleranceCents = 35.0;

  late List<_LessonEventState> _eventStates;
  final List<int> _timingOffsets = [];
  StreamSubscription<MeterSnapshot>? _meterSubscription;
  Timer? _clock;
  DateTime? _startedAt;
  bool _running = false;
  bool _finished = false;
  bool _awaitingNextLesson = false;
  final Set<int> _doneLessons = {};
  int _lessonIndex = 0;
  int _round = 1;
  int _passCountInMilliseconds = 0;
  int _elapsedMilliseconds = 0;
  int _sessionHitCount = 0;
  int _sessionNoteCount = 0;
  final List<int> _sessionTimingOffsets = [];

  /// Tempo change from each lesson's own BPM, set with the ± buttons.
  int _bpmDelta = 0;
  late int _repeats = widget.repeatCount;

  void _cycleRepeats() {
    if (_running) return;
    const choices = [1, 2, 3, 4, 6, 8];
    final next = choices.firstWhere((n) => n > _repeats, orElse: () => 1);
    setState(() => _repeats = next);
    widget.onRepeatsChanged?.call(next);
  }

  DailyLesson get _lesson {
    final lesson = widget.lessons[_lessonIndex];
    return lesson.withBpm((lesson.bpm + _bpmDelta).clamp(30, 300));
  }

  void _nudgeTempo(int by) {
    if (_running) return;
    final base = widget.lessons[_lessonIndex].bpm;
    setState(() => _bpmDelta = (base + _bpmDelta + by).clamp(30, 300) - base);
    widget.onTempoChanged?.call(_lesson.bpm);
  }

  /// Runs it all again, optionally faster: the speed-building loop.
  void _again({int faster = 0}) {
    if (faster != 0) _nudgeTempo(faster);
    _restartSession();
  }

  void _stopPractice() {
    _clock?.cancel();
    setState(() {
      // Earlier exercises keep their results; only this pass is dropped.
      _running = false;
      _round = 1;
      _elapsedMilliseconds = 0;
      _passCountInMilliseconds = 0;
      _eventStates =
          List.filled(_lesson.events.length, _LessonEventState.pending);
    });
    unawaited(
        widget.onMetronomeChanged?.call(false, _lesson.bpm).catchError((_) {}));
  }

  /// Space: start, stop, next or again, whichever the big button says.
  void _primaryAction() {
    if (_running) {
      _stopPractice();
    } else if (_awaitingNextLesson) {
      // _nextLesson starts its count-in too: one click.
      _nextLesson();
    } else if (_finished) {
      _again();
    } else {
      _startCurrentLesson();
    }
  }

  @override
  void initState() {
    super.initState();
    _eventStates =
        List.filled(_lesson.events.length, _LessonEventState.pending);
    _meterSubscription = widget.meters.listen(_receiveMeter);
    // Every way into a scored run (Daily Drill, SCALES, practice tabs) needs
    // the pitch analyzer; without it every note scores as missed.
    unawaited(PitchAnalyzer.instance.hold().catchError((_) {}));
  }

  @override
  void dispose() {
    _meterSubscription?.cancel();
    _clock?.cancel();
    final metronome = widget.onMetronomeChanged;
    // The engine may already be gone; closing the sheet must not throw.
    if (metronome != null) {
      unawaited(metronome(false, _lesson.bpm).catchError((_) {}));
    }
    unawaited(PitchAnalyzer.instance.release().catchError((_) {}));
    super.dispose();
  }

  int get _practiceMilliseconds => _lesson.durationMilliseconds;

  // Four quarter-note pulses, rather than a fixed wall-clock delay, keep the
  // count-in honest as future lessons choose different tempos.
  int get _countInMilliseconds => (60000 / _lesson.bpm * 4).round();

  int get _lessonElapsedMilliseconds =>
      (_elapsedMilliseconds - _passCountInMilliseconds)
          .clamp(0, _practiceMilliseconds);

  int get _activeIndex {
    if (!_running || _elapsedMilliseconds < _passCountInMilliseconds) {
      return -1;
    }
    return _lesson.indexAt(_lessonElapsedMilliseconds);
  }

  double get _playheadPosition {
    return (_elapsedMilliseconds - _passCountInMilliseconds) *
        _lesson.bpm /
        60000;
  }

  int get _hitCount =>
      _eventStates.where((state) => state == _LessonEventState.hit).length;

  int _averageTiming(List<int> offsets) {
    if (offsets.isEmpty) return 0;
    return (offsets.map((offset) => offset.abs()).reduce((a, b) => a + b) /
            offsets.length)
        .round();
  }

  int get _sessionAccuracyPercent => _sessionNoteCount == 0
      ? 0
      : (_sessionHitCount / _sessionNoteCount * 100).round();

  void _restartSession() {
    _clock?.cancel();
    setState(() {
      _finished = false;
      _awaitingNextLesson = false;
      _doneLessons.clear();
      _lessonIndex = 0;
      _round = 1;
      _sessionHitCount = 0;
      _sessionNoteCount = 0;
      _sessionTimingOffsets.clear();
    });
    unawaited(_beginPass());
  }

  void _startCurrentLesson() {
    unawaited(_beginPass());
  }

  Future<void> _beginPass({bool countIn = true}) async {
    _clock?.cancel();
    if (countIn) {
      try {
        await widget.onMetronomeChanged?.call(true, _lesson.bpm);
      } catch (_) {
        // Practice scoring remains useful if the optional click cannot start.
      }
    }
    if (!mounted) return;
    setState(() {
      _eventStates =
          List.filled(_lesson.events.length, _LessonEventState.pending);
      _timingOffsets.clear();
      _startedAt = countIn
          ? widget.now()
          : _startedAt!.add(Duration(
              milliseconds: _passCountInMilliseconds + _practiceMilliseconds));
      _elapsedMilliseconds =
          widget.now().difference(_startedAt!).inMilliseconds;
      _passCountInMilliseconds = countIn ? _countInMilliseconds : 0;
      _running = true;
      _awaitingNextLesson = false;
    });
    // Another start may have run while this one awaited the metronome;
    // only one clock may tick.
    _clock?.cancel();
    _clock =
        Timer.periodic(const Duration(milliseconds: 33), (_) => _advance());
  }

  void _advance() {
    final startedAt = _startedAt;
    if (!_running || startedAt == null || !mounted) return;
    final elapsed = widget.now().difference(startedAt).inMilliseconds;
    final musicalTime = elapsed - _passCountInMilliseconds;
    var passFinished = false;
    setState(() {
      _elapsedMilliseconds = elapsed;
      // When the playhead passes a pending target, it becomes a miss. A later
      // pitch cannot be retroactively matched to an earlier note.
      for (var index = 0; index < _lesson.events.length; index++) {
        if (musicalTime > _lesson.timeAt(index) + _hitWindow(index) &&
            _eventStates[index] == _LessonEventState.pending) {
          _eventStates[index] = _LessonEventState.missed;
        }
      }
      if (musicalTime >= _practiceMilliseconds) {
        for (var index = 0; index < _eventStates.length; index++) {
          if (_eventStates[index] == _LessonEventState.pending) {
            _eventStates[index] = _LessonEventState.missed;
          }
        }
        _running = false;
        _clock?.cancel();
        passFinished = true;
      }
    });
    if (passFinished) _finishPass();
  }

  void _finishPass() {
    _sessionHitCount += _hitCount;
    _sessionNoteCount += _lesson.events.length;
    _sessionTimingOffsets.addAll(_timingOffsets);
    final anotherRound = _round < _repeats;
    final anotherLesson = _lessonIndex < widget.lessons.length - 1;
    if (anotherRound) {
      // The second pass is intentionally immediate: the click continues and
      // only the scoring grid resets, so there is no second count-in.
      setState(() => _round += 1);
      unawaited(_beginPass(countIn: false));
      return;
    }
    if (anotherLesson) {
      setState(() {
        _doneLessons.add(_lessonIndex);
        _awaitingNextLesson = true;
      });
      unawaited(widget.onMetronomeChanged?.call(false, _lesson.bpm));
      return;
    }
    if (!anotherRound && !anotherLesson) {
      setState(() {
        _doneLessons.add(_lessonIndex);
        _finished = true;
      });
      unawaited(_saveSession());
      unawaited(widget.onMetronomeChanged?.call(false, _lesson.bpm));
      return;
    }
  }

  void _jumpToLesson(int index) {
    if (index < 0 || index >= widget.lessons.length) return;
    if (index == _lessonIndex && !_finished) return;
    if (_running) _stopPractice();
    setState(() {
      _lessonIndex = index;
      _finished = false;
      _awaitingNextLesson = false;
      _round = 1;
      _passCountInMilliseconds = 0;
      _elapsedMilliseconds = 0;
      _eventStates =
          List.filled(_lesson.events.length, _LessonEventState.pending);
      _timingOffsets.clear();
    });
  }

  Widget _exerciseChips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (var i = 0; i < widget.lessons.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              key: ValueKey('drill-exercise-$i'),
              visualDensity: VisualDensity.compact,
              selected: i == _lessonIndex,
              avatar: _doneLessons.contains(i)
                  ? const Icon(Icons.check, size: 14)
                  : null,
              label: Text(widget.lessons[i].title,
                  style: const TextStyle(fontSize: 11)),
              onSelected: (_) => _jumpToLesson(i),
            ),
          ),
      ]),
    );
  }

  void _nextLesson() {
    if (!_awaitingNextLesson || _lessonIndex >= widget.lessons.length - 1) {
      return;
    }
    setState(() {
      _lessonIndex += 1;
      _round = 1;
      _passCountInMilliseconds = 0;
      _elapsedMilliseconds = 0;
      _eventStates =
          List.filled(_lesson.events.length, _LessonEventState.pending);
      _timingOffsets.clear();
      _awaitingNextLesson = false;
    });
    // One click: NEXT starts the next exercise's count-in straight away.
    unawaited(_beginPass());
  }

  Future<void> _saveSession() async {
    if (widget.customPractice) return;
    try {
      await widget.historyStore.add(PracticeSessionRecord(
        completedAt: DateTime.now(),
        accuracyPercent: _sessionAccuracyPercent,
        hitCount: _sessionHitCount,
        noteCount: _sessionNoteCount,
        averageTimingMilliseconds: _averageTiming(_sessionTimingOffsets),
        exerciseTitles: widget.lessons
            .map((lesson) => lesson.title)
            .toList(growable: false),
      ));
    } on FileSystemException {
      // A read-only development filesystem should not turn a completed drill
      // into a failure. The current session result stays visible.
    }
  }

  void _receiveMeter(MeterSnapshot meter) {
    final startedAt = _startedAt;
    if (!_running || startedAt == null || !mounted) return;
    if (meter.tunerHz <= 0 || meter.tunerConfidence < _minimumConfidence) {
      return;
    }
    final elapsed = widget.now().difference(startedAt).inMilliseconds;
    if (elapsed < _passCountInMilliseconds) return;
    final musicalTime = elapsed - _passCountInMilliseconds;
    final index = _lesson.indexAt(musicalTime);
    if (index < 0 ||
        index >= _lesson.events.length ||
        _eventStates[index] != _LessonEventState.pending) {
      return;
    }
    if (musicalTime - _lesson.timeAt(index) > _hitWindow(index)) return;
    final target = _lesson.events[index];
    final cents =
        1200 * math.log(meter.tunerHz / _noteFrequency(target.note)) / math.ln2;
    if (cents.abs() > _pitchToleranceCents) return;
    final targetTime = _passCountInMilliseconds + _lesson.timeAt(index);
    setState(() {
      _eventStates[index] = _LessonEventState.hit;
      _timingOffsets.add(elapsed - targetTime);
    });
  }

  String get _headline {
    if (_finished) return 'SESSION COMPLETE';
    if (_awaitingNextLesson) return 'EXERCISE COMPLETE';
    if (!_running) return 'READY WHEN YOU ARE';
    final remaining = _passCountInMilliseconds - _elapsedMilliseconds;
    if (remaining > 0) {
      return 'COUNT IN  ${(remaining * _lesson.bpm / 60000).ceil()}';
    }
    return _activeIndex < 0
        ? 'GET READY'
        : 'PLAY ${_lesson.events[_activeIndex].note}';
  }

  String get _subheadline {
    if (_finished) {
      if (widget.customPractice) {
        return '$_sessionHitCount HIT • ${_sessionNoteCount - _sessionHitCount} MISSED';
      }
      return '$_sessionHitCount / $_sessionNoteCount notes • ${_averageTiming(_sessionTimingOffsets)} ms average timing';
    }
    if (_awaitingNextLesson) {
      return '$_repeats passes complete. Choose NEXT when you are ready for exercise ${_lessonIndex + 2}.';
    }
    if (!_running) {
      return 'Scores clean pitch + timing. Fret position is your choice.';
    }
    if (_elapsedMilliseconds < _passCountInMilliseconds) {
      return 'Feel the pulse. First target comes after the count-in.';
    }
    if (_activeIndex < 0) return 'Wait for the first note to reach the marker.';
    final event = _lesson.events[_activeIndex];
    return 'STRING ${event.stringNumber} • FRET ${event.fret}  •  ±${_pitchToleranceCents.round()}¢ pitch window';
  }

  void _showHistory() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .78,
        child: PracticeHistorySheet(store: widget.historyStore),
      ),
    );
  }

  int _hitWindow(int index) => math.min(
      200,
      index + 1 < _lesson.events.length
          ? _lesson.timeAt(index + 1) - _lesson.timeAt(index)
          : _practiceMilliseconds - _lesson.timeAt(index));

  Future<void> _showCustomTabs() async {
    await showAeroControlBay<void>(context,
        title: 'Practice tabs',
        icon: Icons.library_music,
        heightFactor: .92,
        child: PracticeTabLibrary(
            meters: widget.meters,
            onMetronomeChanged: widget.onMetronomeChanged));
  }

  @override
  Widget build(BuildContext context) {
    final progress = _running
        ? (_lessonElapsedMilliseconds / _practiceMilliseconds).clamp(0.0, 1.0)
        : _finished
            ? 1.0
            : 0.0;
    final scrolling = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(Icons.school_outlined, color: LostChrome.lime),
            const SizedBox(width: 8),
            Text(widget.customPractice ? 'CUSTOM PRACTICE' : 'DAILY DRILL',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
            const Spacer(),
            if (!widget.customPractice && !widget.inPractice)
              IconButton(
                tooltip: 'My practice tabs',
                onPressed: _running ? null : _showCustomTabs,
                icon: const Icon(Icons.library_music),
              ),
            if (!widget.customPractice)
              IconButton(
                tooltip: 'Practice history',
                onPressed: _showHistory,
                icon: const Icon(Icons.history),
              ),
          ],
        ),
        Text(_lesson.subtitle,
            style: const TextStyle(
                color: LostChrome.lime,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.1)),
        const SizedBox(height: 3),
        Text(_lesson.title,
            style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w900)),
        if (widget.lessons.length > 1) ...[
          const SizedBox(height: 6),
          _exerciseChips(),
        ],
        const SizedBox(height: 4),
        Text(_lesson.coaching,
            style: const TextStyle(color: Color(0xffa2d5f5))),
        const SizedBox(height: 13),
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
                colors: [Color(0xee1659a5), Color(0xee081a43)]),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: LostChrome.ice, width: 1.2),
            boxShadow: const [
              BoxShadow(color: Color(0x5539bfff), blurRadius: 15)
            ],
          ),
          child: Column(
            children: [
              Text(_headline,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: LostChrome.pearl,
                      fontSize: 25,
                      fontWeight: FontWeight.w900,
                      letterSpacing: .5)),
              const SizedBox(height: 4),
              Text(_subheadline,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: LostChrome.ice, fontWeight: FontWeight.w700)),
              const SizedBox(height: 11),
              LinearProgressIndicator(
                value: progress,
                minHeight: 7,
                borderRadius: BorderRadius.circular(6),
                color: LostChrome.lime,
                backgroundColor: const Color(0xff164276),
              ),
              const SizedBox(height: 7),
              Text(
                  '${_lesson.bpm} BPM  •  EXERCISE ${_lessonIndex + 1}/${widget.lessons.length}  •  PASS $_round/$_repeats',
                  style: const TextStyle(
                      color: Color(0xffa2d5f5),
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: .8)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const Text('TABLATURE',
            style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1.2)),
        const SizedBox(height: 6),
        _TablatureDisplay(
          events: _lesson.events,
          stringLabels: _lesson.stringLabels,
          states: _eventStates,
          activeIndex: _activeIndex,
          playheadPosition: _playheadPosition,
          active: _running && _elapsedMilliseconds >= _passCountInMilliseconds,
        ),
        const SizedBox(height: 13),
        if (widget.customPractice && !_finished)
          Text(
              '${_sessionHitCount + _hitCount} HIT • ${_sessionNoteCount - _sessionHitCount + _eventStates.where((s) => s == _LessonEventState.missed).length} MISSED',
              textAlign: TextAlign.center),
        if (_finished && !widget.customPractice)
          _DailyDrillResult(
            accuracyPercent: _sessionAccuracyPercent,
            hitCount: _sessionHitCount,
            totalCount: _sessionNoteCount,
            averageTimingMilliseconds: _averageTiming(_sessionTimingOffsets),
          ),
        const SizedBox(height: 8),
        const Text(
          'Uses clean guitar pitch within each note’s timing window—not a particular string or fret. Repeated sustained pitches may count as hits.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xff8bc5e8), fontSize: 11),
        ),
      ],
    );
    // The main button stays pinned below the scrolling lesson, so it is
    // always on screen; Space presses it and +/- change tempo.
    return SafeArea(
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.space): _primaryAction,
          const SingleActivator(LogicalKeyboardKey.equal): () => _nudgeTempo(5),
          const SingleActivator(LogicalKeyboardKey.equal, shift: true): () =>
              _nudgeTempo(5),
          const SingleActivator(LogicalKeyboardKey.minus): () =>
              _nudgeTempo(-5),
        },
        child: Focus(
          autofocus: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 11, 18, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: SingleChildScrollView(child: scrolling)),
                const SizedBox(height: 8),
                _controls(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls() {
    final total = widget.lessons.length;
    final (IconData icon, String label) = _running
        ? (Icons.stop, 'STOP PRACTICE')
        : _awaitingNextLesson
            ? (Icons.navigate_next, 'NEXT EXERCISE ${_lessonIndex + 2}/$total')
            : _finished
                ? (
                    Icons.replay,
                    widget.customPractice ? 'AGAIN' : 'RUN SESSION AGAIN'
                  )
                : (
                    Icons.play_arrow,
                    'START EXERCISE ${_lessonIndex + 1}/$total'
                  );
    Widget tempo(int by) => TextButton(
          key: ValueKey('tempo-$by'),
          onPressed: _running ? null : () => _nudgeTempo(by),
          style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(40, 36)),
          child: Text(by > 0 ? '+$by' : '−${-by}'),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              tempo(-5),
              tempo(-1),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text('${_lesson.bpm} BPM',
                    key: const ValueKey('practice-bpm'),
                    style: const TextStyle(
                        fontWeight: FontWeight.w900, letterSpacing: .6)),
              ),
              tempo(1),
              tempo(5),
              const SizedBox(width: 12),
              TextButton(
                key: const ValueKey('practice-repeats'),
                onPressed: _running ? null : _cycleRepeats,
                child: Text('×$_repeats PASSES'),
              ),
            ])),
        const SizedBox(height: 4),
        Row(children: [
          Expanded(
            child: _running
                ? OutlinedButton.icon(
                    onPressed: _primaryAction,
                    icon: Icon(icon),
                    label: Text(label))
                : FilledButton.icon(
                    onPressed: _primaryAction,
                    icon: Icon(icon),
                    label: Text(label)),
          ),
          if (total > 1 && !_finished) ...[
            const SizedBox(width: 8),
            OutlinedButton.icon(
              key: const ValueKey('drill-skip'),
              onPressed: _lessonIndex < total - 1
                  ? () => _jumpToLesson(_lessonIndex + 1)
                  : null,
              icon: const Icon(Icons.skip_next),
              label: const Text('SKIP'),
            ),
          ],
          if (_finished) ...[
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('practice-again-faster'),
                onPressed: () => _again(faster: 5),
                icon: const Icon(Icons.speed),
                label: const Text('AGAIN +5 BPM'),
              ),
            ),
          ],
        ]),
      ],
    );
  }
}

class _TablatureDisplay extends StatelessWidget {
  const _TablatureDisplay({
    required this.events,
    required this.states,
    required this.activeIndex,
    required this.playheadPosition,
    required this.active,
    this.stringLabels = const ['e', 'B', 'G', 'D', 'A', 'E'],
  });

  final List<DailyLessonEvent> events;
  final List<_LessonEventState> states;
  final int activeIndex;
  final double playheadPosition;
  final bool active;
  final List<String> stringLabels;

  @override
  Widget build(BuildContext context) {
    // A 42px time column keeps double-digit frets readable. The surface can
    // scroll horizontally when a later lesson is longer than the small Pi UI.
    return Container(
      height: 146,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xdd081b42),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: LostChrome.ice.withValues(alpha: .78)),
        boxShadow: const [BoxShadow(color: Color(0x3339bfff), blurRadius: 11)],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          width: constraints.maxWidth,
          height: 144,
          child: CustomPaint(
            painter: _TablaturePainter(
              events: events,
              states: states,
              activeIndex: activeIndex,
              playheadPosition: playheadPosition,
              active: active,
              stringLabels: stringLabels,
            ),
          ),
        ),
      ),
    );
  }
}

class _TablaturePainter extends CustomPainter {
  const _TablaturePainter({
    required this.events,
    required this.states,
    required this.activeIndex,
    required this.playheadPosition,
    required this.active,
    required this.stringLabels,
  });

  final List<DailyLessonEvent> events;
  final List<_LessonEventState> states;
  final int activeIndex;
  final double playheadPosition;
  final bool active;
  final List<String> stringLabels;

  static const _leftGutter = 38.0;
  static const _columnWidth = 42.0;
  static const _top = 28.0;
  static const _stringGap = 17.0;

  @override
  void paint(Canvas canvas, Size size) {
    final stringPaint = Paint()
      ..color = LostChrome.ice.withValues(alpha: .56)
      ..strokeWidth = 1;
    final strongStringPaint = Paint()
      ..color = LostChrome.ice.withValues(alpha: .82)
      ..strokeWidth = 1.3;
    final labels = stringLabels;
    for (var index = 0; index < 6; index++) {
      final y = _top + index * _stringGap;
      canvas.drawLine(Offset(_leftGutter, y), Offset(size.width, y),
          index == 0 || index == 5 ? strongStringPaint : stringPaint);
      _paintText(
        canvas,
        labels[index],
        Offset(14, y - 8),
        const TextStyle(
            color: LostChrome.ice, fontSize: 13, fontWeight: FontWeight.w900),
      );
    }

    _paintText(
      canvas,
      'high',
      const Offset(6, 4),
      const TextStyle(color: Color(0xff8bc5e8), fontSize: 8),
    );
    _paintText(
      canvas,
      'low',
      const Offset(8, 119),
      const TextStyle(color: Color(0xff8bc5e8), fontSize: 8),
    );

    final markerX = math.min(120.0, size.width * .28);
    final beat = playheadPosition;
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(_leftGutter, 0, size.width, 123));
    for (var bar = math.max(0, (beat / 4).floor() - 1);
        bar * 4 < beat + size.width / 84;
        bar++) {
      final x = markerX + (bar * 4 - beat) * 84;
      canvas.drawLine(Offset(x, 21), Offset(x, 116), stringPaint);
      _paintText(canvas, '${bar + 1}', Offset(x + 4, 5),
          const TextStyle(color: LostChrome.ice, fontSize: 11));
    }
    for (var index = 0; index < events.length; index++) {
      final event = events[index];
      final x =
          markerX + ((event.beat ?? index * .5) - beat) * _columnWidth * 2;
      if (x < _leftGutter - 20 || x > size.width + 20) continue;
      final y = _top + (event.stringNumber - 1) * _stringGap;
      final state = states[index];
      final isCurrent = active && index == activeIndex;
      final accent = switch (state) {
        _LessonEventState.hit => LostChrome.lime,
        _LessonEventState.missed => const Color(0xffff7794),
        _LessonEventState.pending => LostChrome.pearl,
      };

      final fretText = '${event.fret}';
      final textPainter = _textPainter(
        fretText,
        TextStyle(
          color: isCurrent ? LostChrome.midnight : accent,
          fontSize: event.fret >= 10 ? 13 : 15,
          fontWeight: FontWeight.w900,
        ),
      );
      final pad = 5.0;
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(x, y),
          width: textPainter.width + pad * 2,
          height: textPainter.height + 2,
        ),
        const Radius.circular(5),
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..color = isCurrent
              ? LostChrome.lime
              : const Color(0xff0d2b59).withValues(alpha: .97),
      );
      if (state != _LessonEventState.pending && !isCurrent) {
        canvas.drawRRect(
          rect,
          Paint()
            ..color = accent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
      }
      textPainter.paint(canvas,
          Offset(x - textPainter.width / 2, y - textPainter.height / 2));
    }

    canvas.restore();
    {
      // Notes move past a fixed hit line; only visible notes are painted.
      final cursorX = markerX;
      final cursorPaint = Paint()
        ..color = LostChrome.lime
        ..strokeWidth = 2.2;
      canvas.drawLine(Offset(cursorX, _top - 17),
          Offset(cursorX, _top + 5 * _stringGap + 17), cursorPaint);
      final cursor = Path()
        ..moveTo(cursorX - 6, _top - 18)
        ..lineTo(cursorX + 6, _top - 18)
        ..lineTo(cursorX, _top - 10)
        ..close();
      canvas.drawPath(cursor, Paint()..color = LostChrome.lime);
    }

    _paintText(
      canvas,
      'PLAY AT THE MARKER • GREEN = HIT • RED = MISS',
      Offset(_leftGutter, 126),
      const TextStyle(
          color: Color(0xff8bc5e8), fontSize: 9, fontWeight: FontWeight.w800),
    );
  }

  static TextPainter _textPainter(String text, TextStyle style) {
    return TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
  }

  static void _paintText(
      Canvas canvas, String text, Offset offset, TextStyle style) {
    _textPainter(text, style).paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _TablaturePainter oldDelegate) =>
      oldDelegate.events != events ||
      oldDelegate.states != states ||
      oldDelegate.activeIndex != activeIndex ||
      oldDelegate.playheadPosition != playheadPosition ||
      oldDelegate.active != active;
}

class _DailyDrillResult extends StatelessWidget {
  const _DailyDrillResult({
    required this.accuracyPercent,
    required this.hitCount,
    required this.totalCount,
    required this.averageTimingMilliseconds,
  });

  final int accuracyPercent;
  final int hitCount;
  final int totalCount;
  final int averageTimingMilliseconds;

  @override
  Widget build(BuildContext context) {
    final message = accuracyPercent >= 90
        ? 'LOCKED IN'
        : accuracyPercent >= 70
            ? 'SOLID FOUNDATION'
            : 'SLOW IT DOWN + REPEAT';
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xdd0d2b59),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: LostChrome.lime.withValues(alpha: .72)),
      ),
      child: Row(
        children: [
          Text('$accuracyPercent%',
              style: const TextStyle(
                  color: LostChrome.lime,
                  fontSize: 25,
                  fontWeight: FontWeight.w900)),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
                '$message\n$hitCount/$totalCount pitches • $averageTimingMilliseconds ms timing',
                style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}

class PracticeHistorySheet extends StatefulWidget {
  const PracticeHistorySheet({required this.store, super.key});

  final PracticeHistoryStore store;

  @override
  State<PracticeHistorySheet> createState() => _PracticeHistorySheetState();
}

class _PracticeHistorySheetState extends State<PracticeHistorySheet> {
  late Future<List<PracticeSessionRecord>> _records;

  @override
  void initState() {
    super.initState();
    _records = widget.store.load();
  }

  void _refresh() => setState(() => _records = widget.store.load());

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: FutureBuilder<List<PracticeSessionRecord>>(
            future: _records,
            builder: (context, snapshot) {
              final records = snapshot.data ?? const [];
              final best = records.isEmpty
                  ? null
                  : records.reduce(
                      (a, b) => a.accuracyPercent >= b.accuracyPercent ? a : b);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.history, color: LostChrome.lime),
                      const SizedBox(width: 8),
                      const Text('PRACTICE HISTORY',
                          style: TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w900)),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Refresh history',
                        onPressed: _refresh,
                        icon: const Icon(Icons.refresh),
                      ),
                      IconButton(
                        tooltip: 'Close practice history',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  if (snapshot.connectionState == ConnectionState.waiting)
                    const Expanded(
                        child: Center(child: CircularProgressIndicator()))
                  else if (records.isEmpty)
                    const Expanded(
                      child: Center(
                        child: Text(
                          'No completed Daily Drill sessions yet.\nFinish one to set your first best score.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Color(0xffa2d5f5)),
                        ),
                      ),
                    )
                  else ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 9),
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                            colors: [Color(0xee1778bd), Color(0xee0b315d)]),
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: LostChrome.lime),
                      ),
                      child: Text(
                        'BEST SESSION  •  ${best!.accuracyPercent}%  •  ${best.hitCount}/${best.noteCount} NOTES',
                        style: const TextStyle(
                            color: LostChrome.pearl,
                            fontWeight: FontWeight.w900,
                            letterSpacing: .4),
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        itemCount: records.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final record = records[index];
                          return ListTile(
                            leading: Text('${record.accuracyPercent}%',
                                style: const TextStyle(
                                    color: LostChrome.lime,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 18)),
                            title: Text(_practiceDate(record.completedAt),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w900)),
                            subtitle: Text(
                                '${record.hitCount}/${record.noteCount} notes • ${record.averageTimingMilliseconds} ms timing'),
                            trailing: const Icon(Icons.check_circle_outline,
                                color: LostChrome.ice),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      );
}

String _practiceDate(DateTime value) {
  const months = [
    'JAN',
    'FEB',
    'MAR',
    'APR',
    'MAY',
    'JUN',
    'JUL',
    'AUG',
    'SEP',
    'OCT',
    'NOV',
    'DEC'
  ];
  final hour = value.hour == 0 ? 12 : (value.hour - 1) % 12 + 1;
  final period = value.hour < 12 ? 'AM' : 'PM';
  return '${months[value.month - 1]} ${value.day}, ${value.year} • $hour:${value.minute.toString().padLeft(2, '0')} $period';
}

enum TrackInput { guitar, vocal, backing }

enum TrackRecordMode { diAndRig, diOnly }

enum TrackPlaybackSource { rig, di }

enum TimelineSnap { bar, beat, off }

extension on TimelineSnap {
  String get label => switch (this) {
        TimelineSnap.bar => 'BAR',
        TimelineSnap.beat => 'BEAT',
        TimelineSnap.off => 'FREE',
      };
}

extension on TrackInput {
  String get label => switch (this) {
        TrackInput.guitar => 'GUITAR IN',
        TrackInput.vocal => 'VOCAL IN',
        TrackInput.backing => 'BACKING',
      };

  String get shortLabel => switch (this) {
        TrackInput.guitar => 'GUITAR',
        TrackInput.vocal => 'VOCAL',
        TrackInput.backing => 'BACKING',
      };

  IconData get icon => switch (this) {
        TrackInput.guitar => Icons.electric_bolt_rounded,
        TrackInput.vocal => Icons.mic_none_rounded,
        TrackInput.backing => Icons.music_note_rounded,
      };

  Color get color => switch (this) {
        TrackInput.guitar => LostChrome.electric,
        TrackInput.vocal => const Color(0xffff8bd5),
        TrackInput.backing => LostChrome.lime,
      };
}

class TimelineClip {
  const TimelineClip({
    required this.id,
    required this.takePath,
    this.cleanTakePath,
    required this.sourceDurationMilliseconds,
    this.timelineStartMilliseconds = 0,
    this.sourceStartMilliseconds = 0,
    int? sourceEndMilliseconds,
    this.toneSnapshot,
    this.riffId,
  }) : sourceEndMilliseconds =
            sourceEndMilliseconds ?? sourceDurationMilliseconds;

  factory TimelineClip.fromJson(Map<String, dynamic> json) => TimelineClip(
        id: json['id'] as String,
        takePath: json['take_path'] as String,
        cleanTakePath: json['clean_take_path'] as String?,
        sourceDurationMilliseconds:
            (json['source_duration_ms'] as num?)?.round() ?? 0,
        timelineStartMilliseconds:
            (json['timeline_start_ms'] as num?)?.round() ?? 0,
        sourceStartMilliseconds:
            (json['source_start_ms'] as num?)?.round() ?? 0,
        sourceEndMilliseconds: (json['source_end_ms'] as num?)?.round(),
        toneSnapshot: json['tone_snapshot'] as String?,
        riffId: json['riff_id'] as String?,
      );

  final String id;
  final String takePath;
  final String? cleanTakePath;
  final int sourceDurationMilliseconds;
  final int timelineStartMilliseconds;
  final int sourceStartMilliseconds;
  final int sourceEndMilliseconds;
  final String? toneSnapshot;
  final String? riffId;

  int get durationMilliseconds =>
      (sourceEndMilliseconds - sourceStartMilliseconds)
          .clamp(1, 1 << 31)
          .toInt();
  int get timelineEndMilliseconds =>
      timelineStartMilliseconds + durationMilliseconds;

  TimelineClip copyWith({
    String? id,
    String? takePath,
    String? cleanTakePath,
    int? sourceDurationMilliseconds,
    int? timelineStartMilliseconds,
    int? sourceStartMilliseconds,
    int? sourceEndMilliseconds,
    String? toneSnapshot,
    String? riffId,
  }) =>
      TimelineClip(
        id: id ?? this.id,
        takePath: takePath ?? this.takePath,
        cleanTakePath: cleanTakePath ?? this.cleanTakePath,
        sourceDurationMilliseconds:
            sourceDurationMilliseconds ?? this.sourceDurationMilliseconds,
        timelineStartMilliseconds:
            timelineStartMilliseconds ?? this.timelineStartMilliseconds,
        sourceStartMilliseconds:
            sourceStartMilliseconds ?? this.sourceStartMilliseconds,
        sourceEndMilliseconds:
            sourceEndMilliseconds ?? this.sourceEndMilliseconds,
        toneSnapshot: toneSnapshot ?? this.toneSnapshot,
        riffId: riffId ?? this.riffId,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'take_path': takePath,
        if (cleanTakePath != null) 'clean_take_path': cleanTakePath,
        'source_duration_ms': sourceDurationMilliseconds,
        'timeline_start_ms': timelineStartMilliseconds,
        'source_start_ms': sourceStartMilliseconds,
        'source_end_ms': sourceEndMilliseconds,
        if (toneSnapshot != null) 'tone_snapshot': toneSnapshot,
        if (riffId != null) 'riff_id': riffId,
      };
}

class TrackLane {
  const TrackLane({
    required this.id,
    required this.name,
    required this.input,
    this.takePath,
    this.cleanTakePath,
    this.durationSeconds,
    this.recordMode = TrackRecordMode.diAndRig,
    this.playbackSource = TrackPlaybackSource.rig,
    this.muted = false,
    this.solo = false,
    this.volume = 1,
    this.pan = 0,
    this.clipStartSeconds = 0,
    this.toneSnapshot,
    this.riffId,
    this.clips = const [],
  });

  factory TrackLane.fromJson(Map<String, dynamic> json) => TrackLane(
        id: json['id'] as String,
        name: json['name'] as String,
        input: TrackInput.values.byName(json['input'] as String),
        takePath: json['take_path'] as String?,
        cleanTakePath: json['clean_take_path'] as String?,
        durationSeconds: (json['duration_seconds'] as num?)?.toDouble(),
        recordMode: TrackRecordMode.values.byName(
            json['record_mode'] as String? ?? TrackRecordMode.diAndRig.name),
        playbackSource: TrackPlaybackSource.values.byName(
            json['playback_source'] as String? ?? TrackPlaybackSource.rig.name),
        muted: json['muted'] as bool? ?? false,
        solo: json['solo'] as bool? ?? false,
        volume: (json['volume'] as num?)?.toDouble() ?? 1,
        pan: (json['pan'] as num?)?.toDouble() ?? 0,
        clipStartSeconds: (json['clip_start_seconds'] as num?)?.toDouble() ?? 0,
        toneSnapshot: json['tone_snapshot'] as String?,
        riffId: json['riff_id'] as String?,
        clips: (json['clips'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TimelineClip.fromJson)
            .toList(growable: false),
      );

  final String id;
  final String name;
  final TrackInput input;
  final String? takePath;
  final String? cleanTakePath;
  final double? durationSeconds;
  final TrackRecordMode recordMode;
  final TrackPlaybackSource playbackSource;
  final bool muted;
  final bool solo;
  final double volume;
  final double pan;
  final double clipStartSeconds;
  final String? toneSnapshot;
  final String? riffId;
  final List<TimelineClip> clips;

  List<TimelineClip> get timelineClips {
    if (clips.isNotEmpty) return clips;
    final source = takePath;
    final duration = durationSeconds;
    if (source == null || duration == null || duration <= 0) return const [];
    return [
      TimelineClip(
        id: 'legacy-$id',
        takePath: source,
        cleanTakePath: cleanTakePath,
        sourceDurationMilliseconds: (duration * 1000).round(),
        timelineStartMilliseconds: (clipStartSeconds * 1000).round(),
        toneSnapshot: toneSnapshot,
        riffId: riffId,
      ),
    ];
  }

  bool get hasTake => timelineClips.isNotEmpty;
  String? get playbackPath => playbackSource == TrackPlaybackSource.di
      ? cleanTakePath ?? takePath
      : takePath ?? cleanTakePath;

  TrackLane copyWith({
    String? name,
    TrackInput? input,
    String? takePath,
    String? cleanTakePath,
    double? durationSeconds,
    TrackRecordMode? recordMode,
    TrackPlaybackSource? playbackSource,
    bool? muted,
    bool? solo,
    double? volume,
    double? pan,
    double? clipStartSeconds,
    String? toneSnapshot,
    String? riffId,
    List<TimelineClip>? clips,
  }) =>
      TrackLane(
        id: id,
        name: name ?? this.name,
        input: input ?? this.input,
        takePath:
            clips != null && clips.isEmpty ? null : takePath ?? this.takePath,
        cleanTakePath: clips != null && clips.isEmpty
            ? null
            : cleanTakePath ?? this.cleanTakePath,
        durationSeconds: clips != null && clips.isEmpty
            ? null
            : durationSeconds ?? this.durationSeconds,
        recordMode: recordMode ?? this.recordMode,
        playbackSource: playbackSource ?? this.playbackSource,
        muted: muted ?? this.muted,
        solo: solo ?? this.solo,
        volume: volume ?? this.volume,
        pan: pan ?? this.pan,
        clipStartSeconds: clipStartSeconds ?? this.clipStartSeconds,
        toneSnapshot: toneSnapshot ?? this.toneSnapshot,
        riffId: riffId ?? this.riffId,
        clips: clips ?? this.clips,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'input': input.name,
        if (takePath != null) 'take_path': takePath,
        if (cleanTakePath != null) 'clean_take_path': cleanTakePath,
        if (durationSeconds != null) 'duration_seconds': durationSeconds,
        'record_mode': recordMode.name,
        'playback_source': playbackSource.name,
        'muted': muted,
        'solo': solo,
        'volume': volume,
        'pan': pan,
        'clip_start_seconds': clipStartSeconds,
        if (toneSnapshot != null) 'tone_snapshot': toneSnapshot,
        if (riffId != null) 'riff_id': riffId,
        if (timelineClips.isNotEmpty)
          'clips': timelineClips.map((clip) => clip.toJson()).toList(),
      };
}

class TrackProject {
  const TrackProject({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.tracks,
    this.bpm = 100,
    this.timeSignature = '4/4',
    this.countInBars = 1,
    this.recordingDelayMilliseconds = 0,
    this.detectedBpm,
    this.tempoConfidence,
    this.tempoCandidates = const [],
    this.tempoConfirmed = false,
    this.openedAt,
  });

  factory TrackProject.fromJson(Map<String, dynamic> json) => TrackProject(
        id: json['id'] as String,
        name: json['name'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
            json['created_at_ms'] as int? ?? 0),
        tracks: (json['tracks'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TrackLane.fromJson)
            .toList(growable: false),
        bpm: (json['bpm'] as num?)?.toInt() ?? 100,
        timeSignature: json['time_signature'] as String? ?? '4/4',
        countInBars: (json['count_in_bars'] as num?)?.toInt() ?? 1,
        recordingDelayMilliseconds:
            (json['recording_delay_ms'] as num?)?.toInt() ?? 0,
        detectedBpm: (json['detected_bpm'] as num?)?.toInt(),
        tempoConfidence: (json['tempo_confidence'] as num?)?.toDouble(),
        tempoCandidates:
            (json['tempo_candidates'] as List<dynamic>? ?? const [])
                .whereType<Map<String, dynamic>>()
                .map(TempoCandidate.fromJson)
                .toList(growable: false),
        tempoConfirmed: json['tempo_confirmed'] as bool? ?? false,
        openedAt: json['opened_at_ms'] is int
            ? DateTime.fromMillisecondsSinceEpoch(json['opened_at_ms'] as int)
            : null,
      );

  final String id;
  final String name;
  final DateTime createdAt;

  /// When the project was last selected; the Studio reopens the most recent.
  final DateTime? openedAt;

  DateTime get lastUsed => openedAt ?? createdAt;
  final List<TrackLane> tracks;
  final int bpm;
  final String timeSignature;
  final int countInBars;
  final int recordingDelayMilliseconds;
  final int? detectedBpm;
  final double? tempoConfidence;
  final List<TempoCandidate> tempoCandidates;
  final bool tempoConfirmed;

  TrackProject copyWith({
    String? name,
    List<TrackLane>? tracks,
    int? bpm,
    String? timeSignature,
    int? countInBars,
    int? recordingDelayMilliseconds,
    int? detectedBpm,
    double? tempoConfidence,
    List<TempoCandidate>? tempoCandidates,
    bool? tempoConfirmed,
    DateTime? openedAt,
  }) =>
      TrackProject(
        id: id,
        name: name ?? this.name,
        createdAt: createdAt,
        openedAt: openedAt ?? this.openedAt,
        tracks: tracks ?? this.tracks,
        bpm: bpm ?? this.bpm,
        timeSignature: timeSignature ?? this.timeSignature,
        countInBars: countInBars ?? this.countInBars,
        recordingDelayMilliseconds:
            recordingDelayMilliseconds ?? this.recordingDelayMilliseconds,
        detectedBpm: detectedBpm ?? this.detectedBpm,
        tempoConfidence: tempoConfidence ?? this.tempoConfidence,
        tempoCandidates: tempoCandidates ?? this.tempoCandidates,
        tempoConfirmed: tempoConfirmed ?? this.tempoConfirmed,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'created_at_ms': createdAt.millisecondsSinceEpoch,
        'tracks': tracks.map((track) => track.toJson()).toList(),
        'bpm': bpm,
        'time_signature': timeSignature,
        'count_in_bars': countInBars,
        'recording_delay_ms': recordingDelayMilliseconds,
        if (detectedBpm != null) 'detected_bpm': detectedBpm,
        if (tempoConfidence != null) 'tempo_confidence': tempoConfidence,
        if (tempoCandidates.isNotEmpty)
          'tempo_candidates':
              tempoCandidates.map((candidate) => candidate.toJson()).toList(),
        'tempo_confirmed': tempoConfirmed,
        if (openedAt != null) 'opened_at_ms': openedAt!.millisecondsSinceEpoch,
      };
}

class TrackProjectStore {
  TrackProjectStore({String? path}) : path = path ?? _defaultPath();

  final String path;

  static String _defaultPath() {
    final configured = Platform.environment['PEDAL_TRACK_PROJECT_FILE'];
    if (configured != null && configured.isNotEmpty) return configured;
    final stateHome = Platform.environment['XDG_STATE_HOME'];
    final home = Platform.environment['HOME'] ?? '.';
    final root =
        stateHome?.isNotEmpty == true ? stateHome! : '$home/.local/state';
    return '$root/aero-dsp/track-projects.json';
  }

  Future<List<TrackProject>> load() async {
    try {
      final decoded =
          jsonDecode(await File(path).readAsString()) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(TrackProject.fromJson)
          .toList(growable: false);
    } on FileSystemException {
      return const [];
    } on FormatException {
      return const [];
    }
  }

  Future<void> save(List<TrackProject> projects) async {
    final destination = File(path);
    await destination.parent.create(recursive: true);
    final temporary = File('$path.new');
    await temporary.writeAsString(
        jsonEncode(projects.map((item) => item.toJson()).toList()));
    await temporary.rename(path);
  }
}

class TrackManagerSheet extends StatefulWidget {
  TrackManagerSheet({
    required this.client,
    required this.catalog,
    required this.toneSnapshot,
    TrackProjectStore? store,
    this.active = true,
    super.key,
  }) : store = store ?? TrackProjectStore();

  /// False while another workspace is showing: live meters are not drawn.
  final bool active;

  final ControlClient client;
  final CatalogClient catalog;
  final String toneSnapshot;
  final TrackProjectStore store;

  @override
  State<TrackManagerSheet> createState() => _TrackManagerSheetState();
}

class _TrackManagerSheetState extends State<TrackManagerSheet> {
  final _timelineScroll = ScrollController();
  List<TrackProject> _projects = const [];
  String? _selectedProjectId;
  bool _loading = true;
  String? _busyTrackId;
  String? _error;
  var _metronomeEnabled = false;
  var _metronomeBpm = 100;
  String? _recordingTrackId;
  String? _recordingProjectId;
  var _nativeCountInSeconds = 0;
  var _stoppingTransport = false;
  Timer? _playheadTimer;
  var _transportPlaying = false;

  /// The backing track being previewed through the transport, if any.
  final _backingPreview = ValueNotifier<String?>(null);
  var _transportLooping = false;
  var _transportGeneration = 0;
  var _transportPositionSeconds = 0.0;
  StreamSubscription<MeterSnapshot>? _meterSubscription;
  String? _armedTrackId;
  String? _countingInTrackId;
  final _liveInputLevel = ValueNotifier<double>(0);
  bool _visualActive = true;
  String? _selectedTimelineTrackId;
  String? _selectedTimelineClipId;
  TimelineClip? _clipClipboard;
  var _timelineSnap = TimelineSnap.beat;
  Timer? _timelineSaveTimer;

  TrackProject? get _project {
    for (final project in _projects) {
      if (project.id == _selectedProjectId) return project;
    }
    return _projects.isEmpty ? null : _projects.first;
  }

  @override
  void initState() {
    super.initState();
    _load();
    _meterSubscription = widget.client.meters.listen((meter) {
      final normalized = ((meter.inputDb + 60) / 60).clamp(0.0, 1.0);
      // Hidden, or no visible change: don't rebuild the whole Studio.
      if (!mounted ||
          !widget.active ||
          !_visualActive ||
          (normalized - _liveInputLevel.value).abs() < .01) {
        return;
      }
      _liveInputLevel.value = normalized;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visualActive = TickerMode.valuesOf(context).enabled;
  }

  @override
  void dispose() {
    _stopTransport(repaint: false);
    _backingPreview.dispose();
    _liveInputLevel.dispose();
    _timelineScroll.dispose();
    _timelineSaveTimer?.cancel();
    _meterSubscription?.cancel();
    super.dispose();
  }

  Future<void> _stopTransport({bool repaint = true}) async {
    if (_stoppingTransport) return;
    _stoppingTransport = true;
    _transportGeneration++;
    _playheadTimer?.cancel();
    _playheadTimer = null;
    try {
      final status = await widget.client.timelineCommand('timeline_stop', {});
      if (status['interrupted'] == true && mounted) {
        setState(() => _error =
            'Audio interruption stopped the timeline. Any captured take was retained; check its ending before continuing.');
      }
      final take = status['take'] as Map<String, dynamic>?;
      final project =
          _projects.where((p) => p.id == _recordingProjectId).firstOrNull ??
              _project;
      final trackId = _recordingTrackId;
      if (take != null && project != null && trackId != null) {
        final duration = ((take['duration_seconds'] as num) * 1000).round();
        final sourceIn = (take['source_in_ms'] as num).toInt();
        final length = (take['length_ms'] as num).toInt();
        if (length > 0) {
          final clip = TimelineClip(
            id: 'clip-${DateTime.now().microsecondsSinceEpoch}',
            takePath: take['processed_path'] as String,
            cleanTakePath: take['clean_path'] as String,
            sourceDurationMilliseconds: duration,
            timelineStartMilliseconds:
                (take['timeline_start_ms'] as num).toInt(),
            sourceStartMilliseconds: sourceIn,
            sourceEndMilliseconds: sourceIn + length,
            toneSnapshot: widget.toneSnapshot,
            riffId: take['id'] as String?,
          );
          final updated = project.copyWith(
              tracks: project.tracks
                  .map((t) => t.id == trackId
                      ? t.copyWith(
                          takePath: clip.takePath,
                          cleanTakePath: clip.cleanTakePath,
                          durationSeconds: duration / 1000,
                          riffId: clip.riffId,
                          toneSnapshot: widget.toneSnapshot,
                          playbackSource: t.recordMode == TrackRecordMode.diOnly
                              ? TrackPlaybackSource.di
                              : TrackPlaybackSource.rig,
                          clips: [...t.timelineClips, clip])
                      : t)
                  .toList());
          if (mounted) {
            await _replaceProject(updated);
            if (mounted) _selectTimelineClip(trackId, clip.id);
          } else {
            await widget.store.save(_projects
                .map((p) => p.id == updated.id ? updated : p)
                .toList());
          }
        }
      }
      _recordingTrackId = null;
      _recordingProjectId = null;
      await widget.client.setMetronome(_metronomeEnabled, _project?.bpm ?? 100);
    } catch (error) {
      if (mounted && repaint) {
        setState(() => _error = 'Could not stop transport: $error');
      }
    }
    _stoppingTransport = false;
    if (repaint && mounted) {
      setState(() {
        _transportPlaying = false;
        _backingPreview.value = null;
        _nativeCountInSeconds = 0;
      });
    }
  }

  Future<void> _playTracks(Iterable<TrackLane> tracks,
      {int? startAtMilliseconds, bool record = false}) async {
    if (_recordingTrackId != null && !record) {
      setState(() => _error =
          'Stop recording before seeking or starting another playback.');
      return;
    }
    final selected = tracks.toList();
    final start =
        startAtMilliseconds ?? (_transportPositionSeconds * 1000).round();
    final generation = ++_transportGeneration;
    _playheadTimer?.cancel();
    try {
      await widget.client.setMetronome(false, _project?.bpm ?? 100);
      await widget.client.timelineCommand('timeline_start', {
        'name': '${_project?.name ?? 'Session'} • Timeline take',
        'preset': widget.toneSnapshot,
        'bpm': _project?.bpm ?? 100,
        'beats_per_bar': _project == null ? 4 : _beatsPerBar(_project!),
        'count_in_bars': _project?.countInBars ?? 1,
        'click': _metronomeEnabled,
        'start_ms': start,
        'loop': _transportLooping,
        'record': record,
        'recording_delay_ms': _project?.recordingDelayMilliseconds ?? 0,
        'tracks': selected
            .map((track) => {
                  'id': track.id,
                  'volume': track.volume,
                  'pan': track.pan,
                  'muted': track.muted,
                  'solo': track.solo,
                  'clips': track.timelineClips.isEmpty &&
                          track.playbackPath != null
                      ? [
                          {
                            'path': track.playbackPath,
                            'start_ms': 0,
                            'source_in_ms': 0
                          }
                        ]
                      : track.timelineClips
                          .map((clip) => {
                                'path': track.playbackSource ==
                                        TrackPlaybackSource.di
                                    ? clip.cleanTakePath ?? clip.takePath
                                    : clip.takePath,
                                'start_ms': clip.timelineStartMilliseconds,
                                'source_in_ms': clip.sourceStartMilliseconds,
                                'length_ms': clip.sourceDurationMilliseconds > 0
                                    ? clip.durationMilliseconds
                                    : null,
                              })
                          .toList(),
                })
            .toList(),
      });
      if (!mounted || generation != _transportGeneration) return;
      setState(() {
        _transportPlaying = true;
        _error = null;
      });
      var polling = false;
      _playheadTimer =
          Timer.periodic(const Duration(milliseconds: 50), (_) async {
        if (polling || !mounted || generation != _transportGeneration) return;
        polling = true;
        try {
          final status =
              await widget.client.timelineCommand('timeline_status', {});
          if (!mounted || generation != _transportGeneration) return;
          final rate = (status['sample_rate'] as num?)?.toDouble() ?? 48000;
          final playing = status['playing'] == true;
          void updateStatus() {
            _transportPositionSeconds =
                (status['position_frames'] as num).toDouble() / rate;
            _transportPlaying = playing;
            if (!playing) _backingPreview.value = null;
            _nativeCountInSeconds =
                ((status['count_in_frames'] as num? ?? 0).toDouble() / rate)
                    .ceil();
          }

          if (widget.active && _visualActive) {
            setState(updateStatus);
          } else {
            updateStatus();
          }
          if (!playing) {
            _playheadTimer?.cancel();
            await _stopTransport();
          }
        } catch (error) {
          if (mounted) {
            if (widget.active && _visualActive) {
              setState(() => _error = 'Transport status: $error');
            } else {
              _error = 'Transport status: $error';
            }
          }
        } finally {
          polling = false;
        }
      });
    } catch (error) {
      // A start can time out after the audio thread has accepted it. Keep the
      // armed destination so Record/Stop can recover and attach a pending take.
      if (mounted) {
        setState(() {
          _error = 'Could not start timeline: $error';
          _transportPlaying = false;
          _backingPreview.value = null;
        });
      }
    }
  }

  Future<void> _toggleLoop() async {
    if (_recordingTrackId != null) return;
    final looping = !_transportLooping;
    try {
      if (_transportPlaying) {
        await widget.client
            .timelineCommand('timeline_loop', {'enabled': looping});
      }
      if (mounted) setState(() => _transportLooping = looping);
    } catch (error) {
      if (mounted) setState(() => _error = 'Loop: $error');
    }
  }

  /// Keyboard shortcuts, routed here by the main screen while the Studio is
  /// showing (see `_shortcuts` there).
  Map<ShortcutActivator, VoidCallback> get keyBindings {
    final project = _project;
    return {
      const SingleActivator(LogicalKeyboardKey.space): () => unawaited(
          _transportPlaying || _recordingTrackId != null
              ? _stopTransport()
              : _playTracks(project?.tracks ?? const [])),
      const SingleActivator(LogicalKeyboardKey.keyR): () =>
          unawaited(_recordTimeline()),
      const SingleActivator(LogicalKeyboardKey.keyL): () =>
          unawaited(_toggleLoop()),
      const SingleActivator(LogicalKeyboardKey.keyS): _splitSelectedClip,
      const SingleActivator(LogicalKeyboardKey.delete): _deleteSelectedClip,
      const SingleActivator(LogicalKeyboardKey.backspace): _deleteSelectedClip,
      const SingleActivator(LogicalKeyboardKey.keyC, control: true):
          _copySelectedClip,
      const SingleActivator(LogicalKeyboardKey.keyX, control: true):
          _cutSelectedClip,
      const SingleActivator(LogicalKeyboardKey.keyV, control: true): _pasteClip,
    };
  }

  /// The studio's actions for the command bar; [show] brings the studio up
  /// first.
  List<BarCommand> barCommands(VoidCallback show) {
    final project = _project;
    final playing = _transportPlaying || _recordingTrackId != null;
    final clip = _selectedTimelineClip();
    final noProject = project == null ? 'No project open' : null;
    final noClip = clip == null ? 'Select a clip first' : null;
    BarCommand studio(String id, String title, IconData icon,
            FutureOr<void> Function() run,
            {String? shortcut,
            List<String> aliases = const [],
            String? disabled,
            String? confirm}) =>
        BarCommand(
          id: 'studio.$id',
          title: title,
          section: 'STUDIO',
          icon: icon,
          color: const Color(0xff3aa0e0),
          path: 'Studio',
          shortcut: shortcut,
          aliases: aliases,
          disabledReason: disabled,
          confirm: confirm,
          run: () {
            show();
            return run();
          },
        );
    return [
      studio(playing ? 'stop' : 'play', playing ? 'Stop' : 'Play',
          playing ? Icons.stop : Icons.play_arrow, () {
        if (playing) return _stopTransport();
        return _playTracks(project?.tracks ?? const []);
      },
          shortcut: 'Space',
          aliases: ['transport', 'playback'],
          disabled: noProject),
      studio('record', _recordingTrackId != null ? 'Stop recording' : 'Record',
          Icons.fiber_manual_record, _recordTimeline,
          shortcut: 'R', aliases: ['rec', 'take'], disabled: noProject),
      studio('loop', 'Loop on/off', Icons.repeat, _toggleLoop,
          shortcut: 'L', aliases: ['cycle', 'repeat']),
      studio('metronome', _metronomeEnabled ? 'Metronome off' : 'Metronome on',
          Icons.av_timer, _toggleMetronome,
          aliases: ['click', 'tempo click']),
      studio('tempo', 'Check the tempo', Icons.speed, _showTempoVerify,
          aliases: ['bpm', 'tempo verify'], disabled: noProject),
      studio('backing', 'Make a backing track', Icons.auto_awesome,
          _openBackingFromProject,
          aliases: ['backing', 'accompaniment'], disabled: noProject),
      studio('split', 'Split clip at playhead', Icons.content_cut,
          _splitSelectedClip,
          shortcut: 'S', disabled: noClip),
      studio('copy', 'Copy clip', Icons.copy, _copySelectedClip,
          shortcut: 'Ctrl+C', disabled: noClip),
      studio('cut', 'Cut clip', Icons.content_cut, _cutSelectedClip,
          shortcut: 'Ctrl+X', disabled: noClip),
      studio('paste', 'Paste clip', Icons.content_paste, _pasteClip,
          shortcut: 'Ctrl+V', disabled: noProject),
      studio('delete', 'Delete clip', Icons.delete_outline, _deleteSelectedClip,
          shortcut: 'Del',
          disabled: noClip,
          confirm: 'Delete the selected clip from the timeline?'),
    ];
  }

  Future<void> _recordTimeline() async {
    if (_recordingTrackId != null) {
      await _stopTransport();
      return;
    }
    final project = _project;
    if (project == null) return;
    final guitars =
        project.tracks.where((t) => t.input == TrackInput.guitar).toList();
    if (guitars.isEmpty) {
      setState(() => _error = 'Add a guitar track before recording.');
      return;
    }
    final chosen = guitars.length == 1
        ? guitars.first
        : await showDialog<TrackLane>(
            context: context,
            builder: (context) => SimpleDialog(
                title: const Text('RECORD TO TRACK'),
                children: guitars
                    .map((t) => SimpleDialogOption(
                        onPressed: () => Navigator.pop(context, t),
                        child: Text(t.name)))
                    .toList()));
    if (chosen == null || !mounted) return;
    _recordingTrackId = chosen.id;
    _recordingProjectId = project.id;
    await _playTracks(project.tracks, record: true);
  }

  Future<void> _recordingSettings() async {
    final project = _project;
    if (project == null) return;
    var delay = project.recordingDelayMilliseconds.toDouble();
    final value = await showDialog<int>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: const Text('RECORDING ALIGNMENT'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text(
                        'Measured round-trip delay. Moves new takes earlier without deleting source audio. Leave at 0 if unknown; recalibrate when changing devices or buffers. Maximum take: 3 minutes.'),
                    Text('${delay.round()} ms'),
                    Slider(
                        value: delay,
                        min: 0,
                        max: 2000,
                        divisions: 2000,
                        onChanged: (v) => update(() => delay = v)),
                  ]),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, delay.round()),
                        child: const Text('SAVE'))
                  ],
                )));
    if (value != null) {
      await _replaceProject(
          project.copyWith(recordingDelayMilliseconds: value));
    }
  }

  Future<void> _load() async {
    final projects = await widget.store.load();
    if (!mounted) return;
    setState(() {
      _projects = projects;
      // Reopen the project used last (or the newest), not the oldest.
      _selectedProjectId = projects.isEmpty
          ? null
          : projects
              .reduce((a, b) => b.lastUsed.isAfter(a.lastUsed) ? b : a)
              .id;
      _loading = false;
    });
  }

  Future<void> _persist(List<TrackProject> projects, {String? selected}) async {
    setState(() {
      _projects = projects;
      _selectedProjectId = selected ?? _selectedProjectId;
    });
    try {
      await widget.store.save(projects);
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not save project: $error');
    }
  }

  Future<String?> _askName(String title, String initial) async {
    final controller = TextEditingController(text: initial);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(labelText: 'Project name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('CANCEL')),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: const Text('CREATE')),
        ],
      ),
    );
    controller.dispose();
    return name?.isNotEmpty == true ? name : null;
  }

  Future<void> _newProject() async {
    if (_transportPlaying || _recordingTrackId != null) {
      await _stopTransport();
      if (_recordingTrackId != null || !mounted) return;
    }
    final name = await _askName('NEW PROJECT', 'Untitled Project');
    if (name == null) return;
    final now = DateTime.now();
    final project = TrackProject(
      id: 'project-${now.microsecondsSinceEpoch}',
      name: name,
      createdAt: now,
      tracks: [
        TrackLane(
          id: 'track-${now.microsecondsSinceEpoch}',
          name: 'Guitar 1',
          input: TrackInput.guitar,
        ),
      ],
    );
    await _persist([..._projects, project], selected: project.id);
  }

  Future<void> _addTrack() async {
    final project = _project;
    if (project == null) return;
    final input = await showDialog<TrackInput>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('ADD TRACK'),
        children: TrackInput.values
            .map((input) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, input),
                  child: Row(children: [
                    Icon(input.icon, color: input.color),
                    const SizedBox(width: 10),
                    Expanded(child: Text(input.shortLabel)),
                    if (input != TrackInput.guitar)
                      const Text('SOON', style: TextStyle(fontSize: 10)),
                  ]),
                ))
            .toList(growable: false),
      ),
    );
    if (input == null) return;
    final count =
        project.tracks.where((track) => track.input == input).length + 1;
    final track = TrackLane(
      id: 'track-${DateTime.now().microsecondsSinceEpoch}',
      name:
          '${input.shortLabel.substring(0, 1)}${input.shortLabel.substring(1).toLowerCase()} $count',
      input: input,
    );
    await _replaceProject(project.copyWith(tracks: [...project.tracks, track]));
  }

  Future<void> _replaceProject(TrackProject replacement) async {
    await _persist(_projects
        .map((project) => project.id == replacement.id ? replacement : project)
        .toList(growable: false));
    if (_transportPlaying) {
      try {
        await widget.client.timelineCommand('timeline_tracks', {
          'tracks': replacement.tracks
              .map((t) => {
                    'id': t.id,
                    'volume': t.volume,
                    'pan': t.pan,
                    'muted': t.muted,
                    'solo': t.solo,
                  })
              .toList()
        });
      } catch (error) {
        if (mounted) setState(() => _error = 'Mixer update: $error');
      }
    }
  }

  int _snapTimelineMilliseconds(int value, TrackProject project) {
    if (_timelineSnap == TimelineSnap.off) {
      return value.clamp(0, 1 << 31).toInt();
    }
    final beatMilliseconds = 60000 / project.bpm;
    final grid = _timelineSnap == TimelineSnap.bar
        ? beatMilliseconds * _beatsPerBar(project)
        : beatMilliseconds;
    return (value / grid).round() * grid.round();
  }

  int _beatsPerBar(TrackProject project) =>
      int.tryParse(project.timeSignature.split('/').first) ?? 4;

  void _replaceTimelineClip(TrackLane track, TimelineClip replacement) {
    final project = _project;
    if (project == null) return;
    final updatedTrack = track.copyWith(
      clips: track.timelineClips
          .map((clip) => clip.id == replacement.id ? replacement : clip)
          .toList(growable: false),
    );
    final replacementProject = project.copyWith(
      tracks: project.tracks
          .map((item) => item.id == track.id ? updatedTrack : item)
          .toList(growable: false),
    );
    setState(() {
      _projects = _projects
          .map((item) =>
              item.id == replacementProject.id ? replacementProject : item)
          .toList(growable: false);
    });
    _timelineSaveTimer?.cancel();
    _timelineSaveTimer = Timer(const Duration(milliseconds: 280), () async {
      try {
        await widget.store.save(_projects);
      } catch (error) {
        if (mounted) {
          setState(() => _error = 'Could not save timeline edit: $error');
        }
      }
    });
  }

  void _selectTimelineClip(String trackId, String clipId) => setState(() {
        _selectedTimelineTrackId = trackId;
        _selectedTimelineClipId = clipId;
      });

  (TrackLane, TimelineClip)? _selectedTimelineClip() {
    final project = _project;
    final trackId = _selectedTimelineTrackId;
    final clipId = _selectedTimelineClipId;
    if (project == null || trackId == null || clipId == null) return null;
    for (final track in project.tracks) {
      if (track.id != trackId) continue;
      for (final clip in track.timelineClips) {
        if (clip.id == clipId) return (track, clip);
      }
    }
    return null;
  }

  void _copySelectedClip() {
    final selection = _selectedTimelineClip();
    if (selection == null) return;
    setState(() => _clipClipboard = selection.$2);
  }

  void _cutSelectedClip() {
    _copySelectedClip();
    unawaited(_deleteSelectedClip());
  }

  Future<void> _deleteSelectedClip() async {
    final selection = _selectedTimelineClip();
    if (selection == null) return;
    final (track, clip) = selection;
    _replaceTimelineClipList(
      track,
      track.timelineClips
          .where((item) => item.id != clip.id)
          .toList(growable: false),
    );
    setState(() {
      _selectedTimelineClipId = null;
      _selectedTimelineTrackId = null;
    });
  }

  void _replaceTimelineClipList(TrackLane track, List<TimelineClip> clips) {
    final project = _project;
    if (project == null) return;
    final replacementProject = project.copyWith(
      tracks: project.tracks
          .map((item) =>
              item.id == track.id ? item.copyWith(clips: clips) : item)
          .toList(growable: false),
    );
    setState(() {
      _projects = _projects
          .map((item) =>
              item.id == replacementProject.id ? replacementProject : item)
          .toList(growable: false);
    });
    _timelineSaveTimer?.cancel();
    _timelineSaveTimer = Timer(const Duration(milliseconds: 280), () async {
      try {
        await widget.store.save(_projects);
      } catch (error) {
        if (mounted) {
          setState(() => _error = 'Could not save timeline edit: $error');
        }
      }
    });
  }

  void _pasteClip() {
    final project = _project;
    final source = _clipClipboard;
    if (project == null || source == null) return;
    final track = project.tracks.firstWhere(
      (item) => item.id == _selectedTimelineTrackId,
      orElse: () => project.tracks.first,
    );
    final pasted = source.copyWith(
      id: 'clip-${DateTime.now().microsecondsSinceEpoch}',
      timelineStartMilliseconds: _snapTimelineMilliseconds(
          (_transportPositionSeconds * 1000).round(), project),
    );
    _replaceTimelineClipList(track, [...track.timelineClips, pasted]);
    _selectTimelineClip(track.id, pasted.id);
  }

  void _splitSelectedClip() {
    final selection = _selectedTimelineClip();
    final project = _project;
    if (selection == null || project == null) return;
    final (track, clip) = selection;
    final splitAt = (_transportPositionSeconds * 1000).round();
    if (splitAt <= clip.timelineStartMilliseconds ||
        splitAt >= clip.timelineEndMilliseconds) {
      setState(() =>
          _error = 'Place the playhead inside the selected clip to split it.');
      return;
    }
    final sourceSplit = clip.sourceStartMilliseconds +
        (splitAt - clip.timelineStartMilliseconds);
    final left = clip.copyWith(sourceEndMilliseconds: sourceSplit);
    final right = clip.copyWith(
      id: 'clip-${DateTime.now().microsecondsSinceEpoch}',
      timelineStartMilliseconds: splitAt,
      sourceStartMilliseconds: sourceSplit,
    );
    final clips = track.timelineClips
        .expand((item) => item.id == clip.id ? [left, right] : [item])
        .toList(growable: false);
    _replaceTimelineClipList(track, clips);
    _selectTimelineClip(track.id, right.id);
  }

  Future<void> _editSelectedClipTiming() async {
    final selection = _selectedTimelineClip();
    if (selection == null) return;
    final (track, clip) = selection;
    final position = TextEditingController(
        text: (clip.timelineStartMilliseconds / 1000).toStringAsFixed(3));
    final sourceIn = TextEditingController(
        text: (clip.sourceStartMilliseconds / 1000).toStringAsFixed(3));
    final sourceOut = TextEditingController(
        text: (clip.sourceEndMilliseconds / 1000).toStringAsFixed(3));
    final values = await showDialog<_ClipTiming>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('CLIP TIMING'),
        content: SizedBox(
          width: 320,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text(
                'Enter seconds to three decimal places for millisecond precision.',
                style: TextStyle(color: Color(0xffa2d5f5), fontSize: 11)),
            const SizedBox(height: 10),
            TextField(
                controller: position,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                    labelText: 'Timeline position (sec)')),
            TextField(
                controller: sourceIn,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration:
                    const InputDecoration(labelText: 'Source in (sec)')),
            TextField(
                controller: sourceOut,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration:
                    const InputDecoration(labelText: 'Source out (sec)')),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('CANCEL')),
          FilledButton(
            onPressed: () {
              int milliseconds(TextEditingController controller) =>
                  ((double.tryParse(controller.text.trim()) ?? -1) * 1000)
                      .round();
              final timing = _ClipTiming(milliseconds(position),
                  milliseconds(sourceIn), milliseconds(sourceOut));
              if (timing.position < 0 ||
                  timing.sourceIn < 0 ||
                  timing.sourceOut <= timing.sourceIn ||
                  timing.sourceOut > clip.sourceDurationMilliseconds) {
                return;
              }
              Navigator.pop(context, timing);
            },
            child: const Text('APPLY'),
          ),
        ],
      ),
    );
    position.dispose();
    sourceIn.dispose();
    sourceOut.dispose();
    if (values == null) return;
    _replaceTimelineClip(
        track,
        clip.copyWith(
          timelineStartMilliseconds: values.position,
          sourceStartMilliseconds: values.sourceIn,
          sourceEndMilliseconds: values.sourceOut,
        ));
  }

  Future<void> _changeInput(TrackLane track, TrackInput input) async {
    final project = _project;
    if (project == null) return;
    final tracks = project.tracks
        .map((item) => item.id == track.id ? item.copyWith(input: input) : item)
        .toList(growable: false);
    await _replaceProject(project.copyWith(tracks: tracks));
  }

  Future<void> _updateTrack(TrackLane track, TrackLane replacement) async {
    final project = _project;
    if (project == null) return;
    await _replaceProject(project.copyWith(
      tracks: project.tracks
          .map((item) => item.id == track.id ? replacement : item)
          .toList(growable: false),
    ));
  }

  Future<void> _reampTrack(TrackLane track) async {
    final selected = track.timelineClips
            .where((c) =>
                track.id == _selectedTimelineTrackId &&
                c.id == _selectedTimelineClipId)
            .firstOrNull ??
        track.timelineClips.lastOrNull;
    final cleanPath = selected?.cleanTakePath;
    if (cleanPath == null) {
      setState(() => _error = 'This track has no clean DI source to reamp.');
      return;
    }
    setState(() {
      _busyTrackId = track.id;
      _error = null;
    });
    try {
      final reamped = await widget.client.reampRiff(
        cleanPath: cleanPath,
        name: '${track.name} reamp',
      );
      if (!mounted) return;
      await _updateTrack(
          track,
          track.copyWith(
            cleanTakePath: reamped.cleanPath,
            takePath: reamped.processedPath,
            durationSeconds: reamped.durationSeconds,
            playbackSource: TrackPlaybackSource.rig,
            toneSnapshot: widget.toneSnapshot,
            riffId: reamped.id,
            clips: track.timelineClips
                .map((clip) => clip.cleanTakePath != cleanPath
                    ? clip
                    : clip.copyWith(
                        cleanTakePath: reamped.cleanPath,
                        takePath: reamped.processedPath,
                        sourceDurationMilliseconds:
                            (reamped.durationSeconds * 1000).round(),
                        toneSnapshot: widget.toneSnapshot,
                        riffId: reamped.id,
                      ))
                .toList(growable: false),
          ));
    } catch (error) {
      if (mounted) setState(() => _error = 'Reamp failed: $error');
    } finally {
      if (mounted) setState(() => _busyTrackId = null);
    }
  }

  Future<void> _trimExistingTrack(TrackLane track) async {
    final clips = track.timelineClips;
    final clip = clips.isEmpty
        ? null
        : clips
                .where((c) =>
                    track.id == _selectedTimelineTrackId &&
                    c.id == _selectedTimelineClipId)
                .firstOrNull ??
            clips.last;
    if (clip == null) {
      setState(
          () => _error = 'Save or attach audio before trimming this track.');
      return;
    }
    final sourcePath = track.playbackSource == TrackPlaybackSource.di
        ? clip.cleanTakePath ?? clip.takePath
        : clip.takePath;
    final selection = await showDialog<_TakeRange>(
      context: context,
      builder: (context) => _GuitarTakeTrimDialog(
        availableSeconds: clip.sourceDurationMilliseconds / 1000,
        capacitySeconds: clip.sourceDurationMilliseconds / 1000,
        initialRange: RangeValues(clip.sourceStartMilliseconds / 1000,
            clip.sourceEndMilliseconds / 1000),
        preserveSource: true,
        onPreviewSelection: (startSeconds, endSeconds) =>
            widget.client.renderPreview(
          source: PreviewSource.file,
          path: sourcePath,
          processed: false,
          startSeconds: startSeconds,
          endSeconds: endSeconds,
        ),
        onLoadWaveform: () => widget.client.riffWaveform(sourcePath),
      ),
    );
    if (selection == null) return;
    final sourceStart = (selection.start * 1000).round();
    _replaceTimelineClip(
      track,
      clip.copyWith(
        timelineStartMilliseconds: math.max(
            0,
            clip.timelineStartMilliseconds +
                sourceStart -
                clip.sourceStartMilliseconds),
        sourceStartMilliseconds: sourceStart,
        sourceEndMilliseconds: (selection.end * 1000).round(),
      ),
    );
    _selectTimelineClip(track.id, clip.id);
  }

  Future<void> _attachBackingTrack([TrackLane? source]) async {
    final riffId = source?.riffId;
    final project = _project;
    if (project == null) return;
    setState(() => _busyTrackId = source?.id);
    try {
      // The Studio cache is global: a backing made for an earlier project can
      // be reused here. The riff ID is only required for making a new one.
      final choices = (await widget.catalog.listBackingTracks())
          .where((track) => track.status == 'ready' && track.path != null)
          .toList(growable: false);
      if (!mounted) return;
      var generateNew = false;
      final selected = await showDialog<BackingTrack>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('ADD BACKING TRACK'),
          children: [
            if (riffId != null)
              SimpleDialogOption(
                onPressed: () {
                  generateNew = true;
                  Navigator.pop(context);
                },
                child: const Row(children: [
                  Icon(Icons.auto_awesome, color: LostChrome.lime),
                  SizedBox(width: 10),
                  Expanded(child: Text('GENERATE NEW BACKING')),
                ]),
              )
            else
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 6, 24, 12),
                child: Text(
                    'Save a guitar take first to generate a new backing.',
                    style: TextStyle(color: Color(0xffa2d5f5), fontSize: 11)),
              ),
            if (choices.isNotEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 10, 24, 4),
                child: Text('SAVED BACKINGS',
                    style: TextStyle(
                        color: LostChrome.ice,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1)),
              ),
            ...choices.map((track) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, track),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading:
                        const Icon(Icons.auto_awesome, color: LostChrome.lime),
                    title: Text(track.style),
                    subtitle: Text(
                        '${track.genre} • ${track.bpm} BPM • ${track.durationSeconds} sec'),
                  ),
                )),
            if (choices.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No saved backings yet.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xffa2d5f5))),
              ),
          ],
        ),
      );
      if (generateNew && source != null && riffId != null) {
        await _showStudioBackingGenerator(source, project);
        return;
      }
      if (selected == null || !mounted) return;
      await _addBackingLane(selected);
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Could not attach backing track: $error');
      }
    } finally {
      if (mounted) setState(() => _busyTrackId = null);
    }
  }

  /// A backing track as a new lane of the open project.
  Future<void> _addBackingLane(BackingTrack backing) async {
    final project = _project;
    if (project == null) return;
    final lane = TrackLane(
      id: 'track-${DateTime.now().microsecondsSinceEpoch}',
      name:
          'Backing ${project.tracks.where((track) => track.input == TrackInput.backing).length + 1}',
      input: TrackInput.backing,
      takePath: backing.path,
      durationSeconds: backing.durationSeconds.toDouble(),
      toneSnapshot: '${backing.genre} • ${backing.bpm} BPM • ${backing.style}',
    );
    await _replaceProject(project.copyWith(tracks: [...project.tracks, lane]));
  }

  Future<void> _showStudioBackingGenerator(
      TrackLane source, TrackProject project) async {
    final riffId = source.riffId;
    final cleanPath = source.cleanTakePath;
    if (riffId == null || cleanPath == null) return;
    await showAeroControlBay<void>(
      context,
      title: 'Generate Backing',
      icon: Icons.auto_awesome,
      heightFactor: .86,
      child: BackingTrackSheet(
        catalog: widget.catalog,
        riff: RiffCapture(
          id: riffId,
          name: source.name,
          createdAt: DateTime.now(),
          durationSeconds: source.durationSeconds ?? 0,
          cleanPath: cleanPath,
          processedPath: source.takePath ?? cleanPath,
          preset: source.toneSnapshot ?? widget.toneSnapshot,
        ),
        initialBpm: project.bpm,
        onAdd: (backing) async {
          await _addBackingLane(backing);
          if (mounted) Navigator.pop(context);
        },
        playing: _backingPreview,
        onStop: () => unawaited(_stopTransport()),
        onPlay: (path) async {
          await _playTracks([
            TrackLane(
              id: 'preview-backing',
              name: 'Preview backing',
              input: TrackInput.backing,
              takePath: path,
            ),
          ]);
          if (_transportPlaying) _backingPreview.value = path;
        },
      ),
    );
  }

  Future<void> _openTrackControls(TrackLane track) async {
    var name = track.name;
    var mode = track.recordMode;
    var source = track.playbackSource;
    var volume = track.volume;
    var pan = track.pan;
    final values = await showDialog<_TrackControlValues>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('${track.name.toUpperCase()} CONTROLS'),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextFormField(
                initialValue: name,
                maxLength: 40,
                decoration: const InputDecoration(labelText: 'Track name'),
                onChanged: (value) => name = value.trim(),
              ),
              DropdownButtonFormField<TrackRecordMode>(
                initialValue: mode,
                decoration: const InputDecoration(labelText: 'Record mode'),
                items: const [
                  DropdownMenuItem(
                      value: TrackRecordMode.diAndRig,
                      child: Text('DI + RIG (REAMP READY)')),
                  DropdownMenuItem(
                      value: TrackRecordMode.diOnly, child: Text('DI ONLY')),
                ],
                onChanged: (value) => setDialogState(() => mode = value!),
              ),
              DropdownButtonFormField<TrackPlaybackSource>(
                initialValue: source,
                decoration: const InputDecoration(labelText: 'Monitor source'),
                items: const [
                  DropdownMenuItem(
                      value: TrackPlaybackSource.rig,
                      child: Text('CURRENT RIG TAKE')),
                  DropdownMenuItem(
                      value: TrackPlaybackSource.di, child: Text('CLEAN DI')),
                ],
                onChanged: (value) => setDialogState(() => source = value!),
              ),
              const SizedBox(height: 8),
              Text('VOLUME  ${(volume * 100).round()}%',
                  style: const TextStyle(fontWeight: FontWeight.w900)),
              Slider(
                  value: volume,
                  min: 0,
                  max: 1,
                  activeColor: LostChrome.lime,
                  onChanged: (value) => setDialogState(() => volume = value)),
              Text(
                  'PAN  ${pan == 0 ? 'CENTER' : pan < 0 ? 'LEFT' : 'RIGHT'}',
                  style: const TextStyle(fontWeight: FontWeight.w900)),
              Slider(
                  value: pan,
                  min: -1,
                  max: 1,
                  activeColor: LostChrome.electric,
                  onChanged: (value) => setDialogState(() => pan = value)),
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'MOVE, TRIM, AND SPLIT CLIPS DIRECTLY ON THE TIMELINE.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xffa2d5f5), fontSize: 9),
                ),
              ),
              if (track.toneSnapshot != null)
                Text('RECORDED WITH ${track.toneSnapshot}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Color(0xffa2d5f5), fontSize: 10)),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('CANCEL')),
            FilledButton(
                onPressed: () => Navigator.pop(context,
                    _TrackControlValues(name, mode, source, volume, pan)),
                child: const Text('SAVE')),
          ],
        ),
      ),
    );
    if (values == null) return;
    await _updateTrack(
        track,
        track.copyWith(
          name: values.name.isEmpty ? track.name : values.name,
          recordMode: values.recordMode,
          playbackSource: values.playbackSource,
          volume: values.volume,
          pan: values.pan,
        ));
  }

  Future<void> _removeTrack(TrackLane track) async {
    if (_recordingTrackId == track.id) {
      setState(
          () => _error = 'Stop and save recording before removing this track.');
      return;
    }
    final project = _project;
    if (project == null) return;
    await _replaceProject(project.copyWith(
        tracks: project.tracks
            .where((item) => item.id != track.id)
            .toList(growable: false)));
  }

  Future<void> _duplicateTrack(TrackLane track) async {
    final project = _project;
    if (project == null) return;
    // An exact copy of the arrangement: every clip with its splits, trims and
    // position (each with a new id), not just the lane's original take.
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final duplicate = TrackLane(
      id: 'track-$stamp',
      name: '${track.name} copy',
      input: track.input,
      takePath: track.takePath,
      cleanTakePath: track.cleanTakePath,
      durationSeconds: track.durationSeconds,
      recordMode: track.recordMode,
      playbackSource: track.playbackSource,
      volume: track.volume,
      pan: track.pan,
      clipStartSeconds: track.clipStartSeconds,
      toneSnapshot: track.toneSnapshot,
      riffId: track.riffId,
      clips: [
        for (final (i, clip) in track.timelineClips.indexed)
          clip.copyWith(id: 'clip-$stamp-$i'),
      ],
    );
    await _replaceProject(
        project.copyWith(tracks: [...project.tracks, duplicate]));
  }

  Future<void> _armTrackForCapture(
      TrackLane track, TrackProject project) async {
    final beatsPerBar =
        int.tryParse(project.timeSignature.split('/').first) ?? 4;
    final countInSeconds = project.countInBars * beatsPerBar * 60 / project.bpm;
    final clickWasEnabled = _metronomeEnabled;
    try {
      if (!clickWasEnabled) {
        await widget.client.setMetronome(true, project.bpm);
      }
      if (!mounted) return;
      setState(() {
        _armedTrackId = track.id;
        _countingInTrackId = track.id;
        _error = null;
        _metronomeEnabled = true;
        _metronomeBpm = project.bpm;
      });
      await Future<void>.delayed(
          Duration(milliseconds: (countInSeconds * 1000).round()));
      if (!mounted || _armedTrackId != track.id) return;
      if (!clickWasEnabled) {
        await widget.client.setMetronome(false, project.bpm);
      }
      if (!mounted || _armedTrackId != track.id) return;
      setState(() {
        _countingInTrackId = null;
        _metronomeEnabled = clickWasEnabled;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text(
            'TAKE IS ROLLING — play now, then tap record again to trim and save.'),
      ));
    } catch (error) {
      if (mounted) {
        setState(() {
          _armedTrackId = null;
          _countingInTrackId = null;
          _error = 'Could not start count-in: $error';
        });
      }
    }
  }

  Future<void> _record(TrackLane track) async {
    if (track.input != TrackInput.guitar) {
      setState(() => _error =
          '${track.input.shortLabel} recording is coming in a later audio-engine pass.');
      return;
    }
    final project = _project;
    if (project == null) return;
    if (_armedTrackId != track.id && project.countInBars > 0) {
      await _armTrackForCapture(track, project);
      return;
    }
    if (_armedTrackId == track.id) {
      setState(() {
        _armedTrackId = null;
        _countingInTrackId = null;
      });
    }
    setState(() {
      _busyTrackId = track.id;
      _error = null;
    });
    late RiffBufferStatus buffer;
    try {
      buffer = await widget.client.riffBufferStatus();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busyTrackId = null;
          _error = 'Could not read the guitar take buffer: $error';
        });
      }
      return;
    }
    if (!mounted) return;
    if (buffer.droppedFrames > 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'Recording warning: ${buffer.droppedFrames} frames were lost during this session. Check the take for gaps.'),
        duration: const Duration(seconds: 8),
      ));
    }
    // Freeze the retrospective buffer once. The rolling buffer continues while
    // the user edits; waveform, audition and final clip must share this file.
    late RiffCapture snapshot;
    try {
      snapshot =
          await widget.client.saveRiff('${project.name} • ${track.name}');
    } catch (error) {
      if (mounted) {
        setState(() {
          _busyTrackId = null;
          _error = 'Could not snapshot the take: $error';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busyTrackId = null);
    final selection = await showDialog<_TakeRange>(
      context: context,
      builder: (context) => _GuitarTakeTrimDialog(
        availableSeconds: snapshot.durationSeconds,
        capacitySeconds: snapshot.durationSeconds,
        preserveSource: true,
        onLoadWaveform: () =>
            widget.client.riffWaveform(snapshot.processedPath),
        onPreviewSelection: (start, end) => widget.client.renderPreview(
            source: PreviewSource.file,
            path: snapshot.processedPath,
            processed: false,
            startSeconds: start,
            endSeconds: end),
      ),
    );
    if (selection == null || !mounted) {
      if (mounted) setState(() => _busyTrackId = null);
      return;
    }
    setState(() {
      _busyTrackId = track.id;
      _error = null;
    });
    try {
      final take = snapshot;
      // A new take goes after what is already on the lane; it never replaces
      // earlier takes.
      final existing = track.timelineClips;
      final startMilliseconds = existing.isEmpty
          ? (track.clipStartSeconds * 1000).round()
          : existing
              .map((c) =>
                  c.timelineStartMilliseconds +
                  c.sourceEndMilliseconds -
                  c.sourceStartMilliseconds)
              .reduce(math.max);
      final clip = TimelineClip(
          id: 'clip-${DateTime.now().microsecondsSinceEpoch}',
          takePath: take.processedPath,
          cleanTakePath: take.cleanPath,
          sourceDurationMilliseconds: (take.durationSeconds * 1000).round(),
          timelineStartMilliseconds: startMilliseconds,
          sourceStartMilliseconds: (selection.start * 1000).round(),
          sourceEndMilliseconds: (selection.end * 1000).round(),
          riffId: take.id,
          toneSnapshot: widget.toneSnapshot);
      if (!mounted) return;
      // Tempo is proposed once, from the first saved guitar take. Overdubs
      // intentionally cannot knock an established session off tempo.
      final shouldEstimateTempo = !project.tracks
          .any((item) => item.input == TrackInput.guitar && item.hasTake);
      final updated = project.tracks
          .map((item) => item.id == track.id
              ? item.copyWith(
                  takePath: take.processedPath,
                  cleanTakePath: take.cleanPath,
                  durationSeconds: take.durationSeconds,
                  clips: [...existing, clip]).copyWith(
                  playbackSource: item.recordMode == TrackRecordMode.diOnly
                      ? TrackPlaybackSource.di
                      : TrackPlaybackSource.rig,
                  toneSnapshot: widget.toneSnapshot,
                  riffId: take.id,
                )
              : item)
          .toList(growable: false);
      final updatedProject = project.copyWith(tracks: updated);
      await _replaceProject(updatedProject);
      if (mounted) _selectTimelineClip(track.id, clip.id);
      if (shouldEstimateTempo) {
        try {
          final estimate =
              await widget.client.estimateRiffTempo(take.cleanPath);
          if (!mounted) return;
          await _replaceProject(updatedProject.copyWith(
            detectedBpm: estimate.bpm,
            tempoConfidence: estimate.confidence,
            tempoCandidates: estimate.candidates,
            tempoConfirmed: false,
          ));
        } catch (error) {
          // A lead line or quiet take may not contain a reliable pulse. The
          // take remains valid; the player can still set BPM manually.
          if (mounted) {
            setState(() => _error = 'Tempo estimate unavailable: $error');
          }
        }
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busyTrackId = null);
    }
  }

  Future<void> _showTempoVerify() async {
    if (_transportPlaying) {
      setState(() =>
          _error = 'Stop playback/recording before changing project tempo.');
      return;
    }
    final project = _project;
    if (project == null) return;
    var bpm = project.detectedBpm ?? project.bpm;
    final taps = <DateTime>[];
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Row(children: [
            Icon(Icons.speed_rounded, color: LostChrome.lime),
            SizedBox(width: 9),
            Text('VERIFY PROJECT TEMPO'),
          ]),
          content: SizedBox(
            width: 340,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(
                project.detectedBpm == null
                    ? 'Set the session BPM, or tap along to the guitar.'
                    : 'First guitar take estimated ${project.detectedBpm} BPM at ${(project.tempoConfidence! * 100).round()}% confidence. Confirm or correct it.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xffa2d5f5)),
              ),
              if (project.tracks.any((track) =>
                  track.input == TrackInput.guitar &&
                  track.cleanTakePath != null))
                Padding(
                  padding: const EdgeInsets.only(top: 7),
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      unawaited(_reestimateFirstGuitarTempo());
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('ANALYZE FIRST TAKE AGAIN'),
                  ),
                ),
              if (project.tempoCandidates.length > 1) ...[
                const SizedBox(height: 9),
                const Text('OTHER RHYTHMIC READINGS',
                    style: TextStyle(
                        color: LostChrome.ice,
                        fontSize: 9,
                        fontWeight: FontWeight.w900,
                        letterSpacing: .8)),
                const SizedBox(height: 5),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 6,
                  runSpacing: 5,
                  children: project.tempoCandidates
                      .where(
                          (candidate) => candidate.bpm != project.detectedBpm)
                      .map((candidate) => ChoiceChip(
                            selected: bpm == candidate.bpm,
                            onSelected: (_) =>
                                setDialogState(() => bpm = candidate.bpm),
                            label: Text(
                                '${candidate.bpm} BPM • ${(candidate.confidence * 100).round()}%'),
                            labelStyle: const TextStyle(
                                fontSize: 9, fontWeight: FontWeight.w900),
                            selectedColor: LostChrome.lime,
                            backgroundColor: const Color(0xff103d76),
                          ))
                      .toList(growable: false),
                ),
              ],
              const SizedBox(height: 12),
              Text('$bpm BPM',
                  style: const TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.w900,
                      color: LostChrome.pearl)),
              Slider(
                value: bpm.toDouble(),
                min: 40,
                max: 240,
                divisions: 200,
                label: '$bpm BPM',
                activeColor: LostChrome.lime,
                onChanged: (value) => setDialogState(() => bpm = value.round()),
              ),
              FilledButton.icon(
                onPressed: () {
                  final now = DateTime.now();
                  taps.add(now);
                  if (taps.length > 6) taps.removeAt(0);
                  if (taps.length >= 2) {
                    final intervals = <int>[];
                    for (var index = 1; index < taps.length; index++) {
                      final interval = taps[index]
                          .difference(taps[index - 1])
                          .inMilliseconds;
                      if (interval >= 180 && interval <= 2000) {
                        intervals.add(interval);
                      }
                    }
                    if (intervals.isNotEmpty) {
                      bpm = (60000 *
                              intervals.length /
                              intervals.reduce((a, b) => a + b))
                          .round()
                          .clamp(40, 240)
                          .toInt();
                    }
                  }
                  setDialogState(() {});
                },
                icon: const Icon(Icons.touch_app_rounded),
                label:
                    Text(taps.length < 2 ? 'TAP TEMPO' : 'TAP ${taps.length}'),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('CANCEL')),
            FilledButton(
                onPressed: () => Navigator.pop(context, bpm),
                child: const Text('USE FOR PROJECT')),
          ],
        ),
      ),
    );
    if (selected == null) return;
    try {
      await widget.client.setMetronome(_metronomeEnabled, selected);
      if (!mounted) return;
      setState(() => _metronomeBpm = selected);
      await _replaceProject(project.copyWith(
        bpm: selected,
        detectedBpm: selected,
        tempoConfirmed: true,
      ));
    } catch (error) {
      if (mounted) setState(() => _error = 'Tempo: $error');
    }
  }

  Future<void> _reestimateFirstGuitarTempo() async {
    final project = _project;
    if (project == null) return;
    final source = project.tracks.where((track) =>
        track.input == TrackInput.guitar && track.cleanTakePath != null);
    if (source.isEmpty) {
      setState(() => _error = 'Save a guitar take before analyzing tempo.');
      return;
    }
    try {
      final estimate =
          await widget.client.estimateRiffTempo(source.first.cleanTakePath!);
      if (!mounted) return;
      await _replaceProject(project.copyWith(
        detectedBpm: estimate.bpm,
        tempoConfidence: estimate.confidence,
        tempoCandidates: estimate.candidates,
        tempoConfirmed: false,
      ));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'Tempo read: ${estimate.bpm} BPM • ${(estimate.confidence * 100).round()}% confidence'),
        ));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Tempo estimate unavailable: $error');
      }
    }
  }

  Future<void> _showMetronome() async {
    if (_transportPlaying) {
      setState(() => _error =
          'Stop playback/recording to edit tempo and count-in. Tap the metronome icon to toggle the click while playing.');
      return;
    }
    final project = _project;
    var enabled = _metronomeEnabled;
    var bpm = project?.bpm ?? _metronomeBpm;
    var timeSignature = project?.timeSignature ?? '4/4';
    var countInBars = project?.countInBars ?? 1;
    final chosen = await showDialog<_MetronomeChoice>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Row(children: [
            Icon(Icons.timer_outlined, color: LostChrome.lime),
            SizedBox(width: 9),
            Text('METRONOME'),
          ]),
          content: SizedBox(
            width: 310,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SwitchListTile(
                value: enabled,
                onChanged: (value) => setDialogState(() => enabled = value),
                title: Text(enabled ? 'CLICK ON' : 'CLICK OFF'),
                activeThumbColor: LostChrome.lime,
              ),
              const SizedBox(height: 6),
              Text('$bpm BPM',
                  style: const TextStyle(
                      fontSize: 31,
                      fontWeight: FontWeight.w900,
                      color: LostChrome.pearl)),
              Slider(
                value: bpm.toDouble(),
                min: 30,
                max: 300,
                divisions: 270,
                label: '$bpm BPM',
                activeColor: LostChrome.lime,
                onChanged: (value) => setDialogState(() => bpm = value.round()),
              ),
              Row(children: [
                Expanded(
                    child: DropdownButtonFormField<String>(
                  initialValue: timeSignature,
                  decoration:
                      const InputDecoration(labelText: 'Time signature'),
                  items: const ['4/4', '3/4', '6/8']
                      .map((value) =>
                          DropdownMenuItem(value: value, child: Text(value)))
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => timeSignature = value!),
                )),
                const SizedBox(width: 12),
                Expanded(
                    child: DropdownButtonFormField<int>(
                  initialValue: countInBars,
                  decoration: const InputDecoration(labelText: 'Count-in'),
                  items: const [0, 1, 2]
                      .map((value) => DropdownMenuItem(
                          value: value,
                          child: Text(value == 0 ? 'OFF' : '$value BAR')))
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => countInBars = value!),
                )),
              ]),
              const Text('The click plays through the active audio output.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xffa2d5f5), fontSize: 11)),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('CANCEL')),
            FilledButton(
                onPressed: () => Navigator.pop(context,
                    _MetronomeChoice(enabled, bpm, timeSignature, countInBars)),
                child: const Text('APPLY')),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    try {
      await widget.client.setMetronome(chosen.enabled, chosen.bpm);
      if (mounted) {
        setState(() {
          _metronomeEnabled = chosen.enabled;
          _metronomeBpm = chosen.bpm;
        });
        if (project != null) {
          await _replaceProject(project.copyWith(
            bpm: chosen.bpm,
            timeSignature: chosen.timeSignature,
            countInBars: chosen.countInBars,
          ));
        }
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Metronome: $error');
    }
  }

  Future<void> _toggleMetronome() async {
    final enabled = !_metronomeEnabled;
    final bpm = _project?.bpm ?? _metronomeBpm;
    try {
      if (_transportPlaying) {
        await widget.client
            .timelineCommand('timeline_click', {'enabled': enabled});
      } else {
        await widget.client.setMetronome(enabled, bpm);
      }
      if (mounted) {
        setState(() {
          _metronomeEnabled = enabled;
          _metronomeBpm = bpm;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Metronome: $error');
    }
  }

  Future<void> _openBackingFromProject() async {
    final project = _project;
    if (project == null) return;
    final sources = project.tracks
        .where((track) => track.input == TrackInput.guitar)
        .toList(growable: false);
    // A cached backing is useful before recording: the player can build a
    // play-along session first. A saved guitar take merely unlocks the extra
    // "generate from this riff" choice in the same picker.
    final savedSource = sources.where((track) => track.riffId != null);
    await _attachBackingTrack(savedSource.isEmpty ? null : savedSource.first);
  }

  @override
  Widget build(BuildContext context) {
    final project = _project;
    if (_loading) return const Center(child: CircularProgressIndicator());
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xff105494), Color(0xff0b2a61)],
            ),
            borderRadius: BorderRadius.circular(16),
            border:
                Border.all(color: LostChrome.electric.withValues(alpha: .78)),
            boxShadow: const [
              BoxShadow(color: Color(0x4429b9ff), blurRadius: 12)
            ],
          ),
          child: Row(children: [
            const Icon(Icons.multitrack_audio, color: LostChrome.lime),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('STUDIO // TRACKS',
                      style: TextStyle(
                          fontWeight: FontWeight.w900, letterSpacing: 1.1)),
                  Text(
                    _nativeCountInSeconds > 0
                        ? 'COUNT IN • $_nativeCountInSeconds'
                        : _recordingTrackId != null
                            ? 'RECORDING • ${project?.name ?? ''}'
                            : project?.name ?? 'CREATE A PROJECT TO BEGIN',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Color(0xffa2d5f5),
                        fontSize: 10,
                        fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            ),
            Tooltip(
              message: 'Verify or change project BPM',
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: _showTempoVerify,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xff071d45),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: project?.tempoConfirmed == true
                            ? LostChrome.lime.withValues(alpha: .75)
                            : LostChrome.electric.withValues(alpha: .75),
                      ),
                    ),
                    child: Text(
                      '${project?.tempoConfirmed == true ? '' : '~'}${project?.detectedBpm ?? project?.bpm ?? 100} BPM',
                      style: TextStyle(
                        color: project?.tempoConfirmed == true
                            ? LostChrome.lime
                            : LostChrome.ice,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 3),
            IconButton(
              tooltip:
                  'Record/Stop (R) — hold for recording alignment (3 minute max)',
              onPressed: _recordTimeline,
              onLongPress: _recordingSettings,
              icon: Icon(
                  _recordingTrackId == null
                      ? Icons.fiber_manual_record
                      : Icons.stop,
                  color: const Color(0xffff7892)),
            ),
            IconButton(
              tooltip: _transportPlaying
                  ? 'Stop project (Space)'
                  : 'Play project (Space)',
              onPressed: _transportPlaying
                  ? _stopTransport
                  : () => _playTracks(project?.tracks ?? const []),
              icon: Icon(
                  _transportPlaying
                      ? Icons.stop_circle_outlined
                      : Icons.play_circle_outline,
                  color: _transportPlaying
                      ? const Color(0xffff7892)
                      : LostChrome.lime),
            ),
            IconButton(
              tooltip: _transportLooping
                  ? 'Turn project loop off (L)'
                  : 'Loop project (L)',
              onPressed: _recordingTrackId != null ? null : _toggleLoop,
              icon: Icon(Icons.repeat_rounded,
                  color: _transportLooping ? LostChrome.lime : LostChrome.ice),
            ),
            IconButton(
              tooltip: _metronomeEnabled
                  ? 'Metronome on — tap to turn off, hold for settings'
                  : 'Metronome off — tap to turn on, hold for settings',
              onPressed: _toggleMetronome,
              onLongPress: _showMetronome,
              icon: Icon(Icons.timer_outlined,
                  color: _metronomeEnabled ? LostChrome.lime : LostChrome.ice),
            ),
            IconButton(
                tooltip: 'New project',
                onPressed: _newProject,
                icon: const Icon(Icons.create_new_folder_outlined)),
          ]),
        ),
        // (How recording works is in the Record button's tooltip.)
        const SizedBox(height: 8),
        if (project == null)
          Expanded(child: _TrackEmpty(onNewProject: _newProject))
        else ...[
          _ProjectRail(
            projects: _projects,
            selectedId: project.id,
            onSelected: (id) async {
              if (_transportPlaying || _recordingTrackId != null) {
                await _stopTransport();
                if (_recordingTrackId != null) return;
              }
              if (!mounted) return;
              await _persist([
                for (final p in _projects)
                  p.id == id ? p.copyWith(openedAt: DateTime.now()) : p
              ], selected: id);
            },
          ),
          const SizedBox(height: 8),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error))),
          Expanded(
            child: _ArrangementTimeline(
              controller: _timelineScroll,
              project: project,
              playheadMilliseconds: (_transportPositionSeconds * 1000).round(),
              selectedTrackId: _selectedTimelineTrackId,
              selectedClipId: _selectedTimelineClipId,
              snap: _timelineSnap,
              loadWaveform: widget.client.riffWaveform,
              onPlayheadChanged: (milliseconds) {
                if (_transportPlaying) {
                  unawaited(_playTracks(project.tracks,
                      startAtMilliseconds: milliseconds));
                } else {
                  setState(
                      () => _transportPositionSeconds = milliseconds / 1000);
                }
              },
              onClipSelected: _selectTimelineClip,
              onClipChanged: _replaceTimelineClip,
              trackHeader: (track) {
                Widget header(double liveLevel) => _TrackHeader(
                      key: ValueKey(track.id),
                      track: track,
                      busy: _busyTrackId == track.id,
                      armed: _armedTrackId == track.id,
                      countingIn: _countingInTrackId == track.id,
                      liveLevel: liveLevel,
                      onInputChanged: (input) => _changeInput(track, input),
                      onRecord: () => _record(track),
                      onPlay: () => _playTracks([track]),
                      playing: _transportPlaying && _recordingTrackId == null,
                      onStop: () => unawaited(_stopTransport()),
                      onSettings: () => _openTrackControls(track),
                      onReamp: () => _reampTrack(track),
                      onTabs: () async {
                        if (_recordingTrackId != null) {
                          setState(() => _error =
                              'Stop and save the recording before opening tabs.');
                          return;
                        }
                        await _stopTransport();
                        if (!mounted || !context.mounted) return;
                        await showAeroControlBay<void>(
                          context,
                          title: 'Guitar Tabs',
                          icon: Icons.queue_music_rounded,
                          child: GuitarTranscriptionSheet(
                            catalog: widget.catalog,
                            clips: track.timelineClips,
                            bpm: project.bpm,
                            client: widget.client,
                          ),
                        );
                      },
                      onTrim: () => _trimExistingTrack(track),
                      onBacking: () => _attachBackingTrack(track),
                      onDuplicate: () => _duplicateTrack(track),
                      onMute: () => _updateTrack(
                          track, track.copyWith(muted: !track.muted)),
                      onSolo: () => _updateTrack(
                          track, track.copyWith(solo: !track.solo)),
                      onRemove: () => _removeTrack(track),
                    );
                // The level light follows the input; only guitar
                // headers listen to it.
                return track.input == TrackInput.guitar
                    ? ValueListenableBuilder<double>(
                        key: ValueKey(track.id),
                        valueListenable: _liveInputLevel,
                        builder: (_, level, __) => header(level),
                      )
                    : header(0);
              },
            ),
          ),
          const SizedBox(height: 7),
          Row(children: [
            Expanded(
              child: _TimelineEditBar(
                hasSelection: _selectedTimelineClip() != null,
                hasClipboard: _clipClipboard != null,
                snap: _timelineSnap,
                onCopy: _copySelectedClip,
                onCut: _cutSelectedClip,
                onPaste: _pasteClip,
                onSplit: _splitSelectedClip,
                onEdit: _editSelectedClipTiming,
                onDelete: _deleteSelectedClip,
                onSnapChanged: (snap) => setState(() => _timelineSnap = snap),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _addTrack,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('ADD TRACK'),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              onPressed: _openBackingFromProject,
              icon: const Icon(Icons.auto_awesome, size: 16),
              label: const Text('ADD BACKING'),
              style: FilledButton.styleFrom(backgroundColor: LostChrome.lime),
            ),
          ]),
        ],
      ]),
    );
  }
}

class _TakeRange {
  const _TakeRange(this.start, this.end);
  final double start;
  final double end;
}

class _ClipTiming {
  const _ClipTiming(this.position, this.sourceIn, this.sourceOut);
  final int position;
  final int sourceIn;
  final int sourceOut;
}

class _MetronomeChoice {
  const _MetronomeChoice(
      this.enabled, this.bpm, this.timeSignature, this.countInBars);
  final bool enabled;
  final int bpm;
  final String timeSignature;
  final int countInBars;
}

class _TrackControlValues {
  const _TrackControlValues(
    this.name,
    this.recordMode,
    this.playbackSource,
    this.volume,
    this.pan,
  );
  final String name;
  final TrackRecordMode recordMode;
  final TrackPlaybackSource playbackSource;
  final double volume;
  final double pan;
}

/// Plays one local audio file at a time: starting a clip stops the one
/// before it, so clips never pile up on top of each other. [playing] names
/// what is playing (an owner key, or the path), so any play button can turn
/// into a stop button while its own clip plays.
class LocalPlayback {
  LocalPlayback._();
  static final instance = LocalPlayback._();

  final playing = ValueNotifier<String?>(null);
  Process? _process;
  var _generation = 0;

  bool isPlaying(String owner) => playing.value == owner;

  /// Starts [path] and returns its process; the clip is stopped with [stop]
  /// or by the next [start].
  Future<Process> start(String path, {String? owner}) async {
    stop();
    final generation = ++_generation;
    final process = await _spawn(path);
    if (generation != _generation) {
      // Another clip was started or stopped while this one was launching.
      process.kill();
      return process;
    }
    _process = process;
    playing.value = owner ?? path;
    unawaited(process.exitCode.then((_) {
      if (identical(_process, process)) {
        _process = null;
        playing.value = null;
      }
    }));
    return process;
  }

  /// Starts [path] for a play button keyed [owner]; output is discarded.
  Future<void> play(String path, {String? owner}) async {
    final process = await start(path, owner: owner);
    unawaited(process.stdout.drain());
    unawaited(process.stderr.drain());
  }

  void stop() {
    _generation++;
    _process?.kill();
    _process = null;
    playing.value = null;
  }

  static Future<Process> _spawn(String path) async {
    try {
      return await Process.start('pw-play', [path]);
    } on ProcessException {
      try {
        return await Process.start('aplay', [path]);
      } on ProcessException {
        throw const EngineException(
            'Install PipeWire tools (pw-play) or ALSA utilities (aplay)');
      }
    }
  }
}

Future<Process> _startLocalAudioPlayback(String path) =>
    LocalPlayback.instance.start(path);

/// A play button that shows STOP while its own clip ([owner]) is playing.
class PlayStopButton extends StatelessWidget {
  const PlayStopButton({
    required this.owner,
    required this.tooltip,
    required this.onPlay,
    this.icon = Icons.play_arrow,
    this.color,
    this.playing,
    this.onStop,
    super.key,
  });

  final String owner;
  final String tooltip;
  final VoidCallback? onPlay;
  final IconData icon;
  final Color? color;

  /// What is playing; defaults to [LocalPlayback].
  final ValueListenable<String?>? playing;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
        valueListenable: playing ?? LocalPlayback.instance.playing,
        builder: (context, now, _) {
          final mine = now == owner;
          return IconButton(
            tooltip: mine ? 'Stop' : tooltip,
            onPressed: mine ? (onStop ?? LocalPlayback.instance.stop) : onPlay,
            icon: Icon(mine ? Icons.stop : icon,
                color: mine ? const Color(0xffff7892) : color),
          );
        },
      );
}

/// The most recent playing in a take, from its waveform peaks: back from the
/// last loud point to the last pause of four seconds or more, with half a
/// second either side. Null if the take is silent.
RangeValues? latestPlaying(List<double> peaks, double seconds) {
  if (peaks.isEmpty || seconds <= 0) return null;
  final loudest = peaks.reduce(math.max);
  if (loudest <= .01) return null;
  final threshold = loudest * .08;
  final perPoint = seconds / peaks.length;
  final last = peaks.lastIndexWhere((p) => p > threshold);
  var first = last;
  var quiet = 0.0;
  for (var i = last - 1; i >= 0; i--) {
    if (peaks[i] > threshold) {
      first = i;
      quiet = 0;
    } else {
      quiet += perPoint;
      if (quiet >= 4) break;
    }
  }
  return RangeValues(math.max(0, first * perPoint - .5),
      math.min(seconds, (last + 1) * perPoint + .5));
}

class _GuitarTakeTrimDialog extends StatefulWidget {
  const _GuitarTakeTrimDialog({
    required this.availableSeconds,
    required this.capacitySeconds,
    this.preserveSource = false,
    this.initialRange,
    this.onPreviewSelection,
    this.onLoadWaveform,
  });

  final double availableSeconds;
  final double capacitySeconds;
  final bool preserveSource;
  final RangeValues? initialRange;
  final Future<PreviewAudio> Function(double startSeconds, double endSeconds)?
      onPreviewSelection;
  final Future<List<double>> Function()? onLoadWaveform;

  @override
  State<_GuitarTakeTrimDialog> createState() => _GuitarTakeTrimDialogState();
}

class _GuitarTakeTrimDialogState extends State<_GuitarTakeTrimDialog> {
  late RangeValues _range;
  Process? _previewPlayer;
  bool _previewBusy = false;
  List<double>? _waveform;

  bool get _previewPlaying => _previewPlayer != null;

  @override
  void initState() {
    super.initState();
    _range = widget.initialRange ?? RangeValues(0, widget.availableSeconds);
    _loadWaveform();
  }

  Future<void> _loadWaveform() async {
    final load = widget.onLoadWaveform;
    if (load == null) return;
    try {
      final waveform = await load();
      if (!mounted) return;
      setState(() {
        _waveform = waveform;
        // With no range given, start on the most recent playing rather than
        // the whole buffer, so a short riff needs no dragging.
        if (widget.initialRange == null) {
          final region = latestPlaying(waveform, widget.availableSeconds);
          if (region != null) _range = region;
        }
      });
    } catch (_) {
      // A waveform is helpful context, not a reason to block trimming.
    }
  }

  String _clock(double seconds) {
    final total = seconds.round();
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  void _stopPreview() {
    _previewPlayer?.kill();
    _previewPlayer = null;
    if (mounted) setState(() {});
  }

  Future<void> _togglePreview() async {
    if (_previewPlaying) {
      _stopPreview();
      return;
    }
    final render = widget.onPreviewSelection;
    if (render == null) return;
    setState(() => _previewBusy = true);
    try {
      final preview = await render(_range.start, _range.end);
      final player = await _startLocalAudioPlayback(preview.path);
      if (!mounted) {
        player.kill();
        return;
      }
      setState(() {
        _previewBusy = false;
        _previewPlayer = player;
      });
      unawaited(player.stdout.drain());
      unawaited(player.stderr.drain());
      await player.exitCode;
      if (mounted && identical(_previewPlayer, player)) {
        setState(() => _previewPlayer = null);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _previewBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not audition this take: $error')),
      );
    }
  }

  @override
  void dispose() {
    _previewPlayer?.kill();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final available = widget.availableSeconds;
    final sliderMaximum = math.max(.1, available);
    final selected = _range.end - _range.start;
    return AlertDialog(
      title: Row(children: [
        const Icon(Icons.content_cut_rounded, color: LostChrome.lime),
        const SizedBox(width: 9),
        Text(widget.preserveSource ? 'TRIM TIMELINE CLIP' : 'TRIM GUITAR TAKE'),
      ]),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
            widget.preserveSource
                ? 'Editing the saved source take. Drag either edge to trim or restore audio.'
                : available < widget.capacitySeconds
                    ? 'Only ${_clock(available)} of guitar is available so far. Play longer to fill the three-minute buffer.'
                    : 'The rolling three-minute guitar buffer is full. Choose the section to keep.',
            style: const TextStyle(color: Color(0xffa2d5f5)),
          ),
          const SizedBox(height: 16),
          _TrimTimeline(
            range: _range,
            maximum: available,
            accent: LostChrome.electric,
            waveform: _waveform,
          ),
          RangeSlider(
            values: _range,
            min: 0,
            max: sliderMaximum,
            // Continuous values preserve the exact selection. The timeline's
            // Timing control provides typed millisecond positioning.
            labels: RangeLabels(_clock(_range.start), _clock(_range.end)),
            activeColor: LostChrome.lime,
            onChanged: available < .1
                ? null
                : (range) {
                    if (_previewPlaying) _stopPreview();
                    setState(() => _range = range);
                  },
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('START  ${_clock(_range.start)}',
                style: const TextStyle(
                    fontWeight: FontWeight.w900, color: LostChrome.ice)),
            Text('END  ${_clock(_range.end)}',
                style: const TextStyle(
                    fontWeight: FontWeight.w900, color: LostChrome.ice)),
          ]),
          const SizedBox(height: 9),
          Text(
              widget.preserveSource
                  ? 'KEEPING ${_clock(selected)} • THE SOURCE TAKE IS UNCHANGED'
                  : 'KEEPING ${_clock(selected)} • THE REST WILL BE TRIMMED',
              style: const TextStyle(
                  fontSize: 10,
                  color: LostChrome.lime,
                  fontWeight: FontWeight.w900,
                  letterSpacing: .75)),
        ]),
      ),
      actions: [
        if (widget.onPreviewSelection != null)
          OutlinedButton.icon(
            onPressed: available < .1 || _previewBusy ? null : _togglePreview,
            icon: _previewBusy
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(_previewPlaying
                    ? Icons.stop_circle_outlined
                    : Icons.play_circle_outline),
            label: Text(_previewPlaying ? 'STOP' : 'AUDITION'),
          ),
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('CANCEL')),
        FilledButton.icon(
          onPressed: available < .1 || selected < .1
              ? null
              : () =>
                  Navigator.pop(context, _TakeRange(_range.start, _range.end)),
          icon: const Icon(Icons.save_alt_rounded),
          label: Text(widget.preserveSource ? 'APPLY CLIP EDIT' : 'SAVE TAKE'),
        ),
      ],
    );
  }
}

class _TrimTimeline extends StatelessWidget {
  const _TrimTimeline(
      {required this.range,
      required this.maximum,
      required this.accent,
      this.waveform});
  final RangeValues range;
  final double maximum;
  final Color accent;
  final List<double>? waveform;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 64,
        child: CustomPaint(
          painter: _TrimTimelinePainter(
              range: range,
              maximum: maximum,
              accent: accent,
              waveform: waveform),
          child: const SizedBox.expand(),
        ),
      );
}

class _TrimTimelinePainter extends CustomPainter {
  const _TrimTimelinePainter(
      {required this.range,
      required this.maximum,
      required this.accent,
      this.waveform});
  final RangeValues range;
  final double maximum;
  final Color accent;
  final List<double>? waveform;

  @override
  void paint(Canvas canvas, Size size) {
    final lane = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 9, size.width, size.height - 18),
        const Radius.circular(9));
    canvas.drawRRect(lane, Paint()..color = const Color(0xff061938));
    final selectedStart =
        maximum == 0 ? 0.0 : range.start / maximum * size.width;
    final selectedEnd = maximum == 0 ? 0.0 : range.end / maximum * size.width;
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTRB(selectedStart, 9, selectedEnd, size.height - 9),
            const Radius.circular(9)),
        Paint()..color = accent.withValues(alpha: .72));
    final peaks = waveform;
    if (peaks != null && peaks.isNotEmpty) {
      final peakPaint = Paint()
        ..color = LostChrome.pearl.withValues(alpha: .72)
        ..strokeWidth = math.max(1, size.width / peaks.length * .72)
        ..strokeCap = StrokeCap.round;
      for (var index = 0; index < peaks.length; index++) {
        final x = (index + .5) * size.width / peaks.length;
        final amplitude = peaks[index].clamp(0.0, 1.0).toDouble();
        final height = (amplitude * (size.height - 22))
            .clamp(1.5, size.height - 18)
            .toDouble();
        canvas.drawLine(Offset(x, size.height / 2 - height / 2),
            Offset(x, size.height / 2 + height / 2), peakPaint);
      }
    } else {
      canvas.drawLine(
          Offset(10, size.height / 2),
          Offset(size.width - 10, size.height / 2),
          Paint()
            ..color = LostChrome.pearl.withValues(alpha: .25)
            ..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(covariant _TrimTimelinePainter oldDelegate) =>
      oldDelegate.range != range ||
      oldDelegate.maximum != maximum ||
      oldDelegate.waveform != waveform;
}

class _TrackEmpty extends StatelessWidget {
  const _TrackEmpty({required this.onNewProject});
  final VoidCallback onNewProject;
  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.folder_copy_outlined,
              size: 42, color: LostChrome.electric),
          const SizedBox(height: 10),
          const Text('START A PROJECT',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          const SizedBox(height: 5),
          const Text('Build a guitar session one track at a time.',
              textAlign: TextAlign.center),
          const SizedBox(height: 12),
          FilledButton.icon(
              onPressed: onNewProject,
              icon: const Icon(Icons.add),
              label: const Text('NEW PROJECT')),
        ]),
      );
}

class _ProjectRail extends StatelessWidget {
  const _ProjectRail(
      {required this.projects,
      required this.selectedId,
      required this.onSelected});
  final List<TrackProject> projects;
  final String selectedId;
  final ValueChanged<String> onSelected;
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 39,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: projects.length,
          separatorBuilder: (_, __) => const SizedBox(width: 7),
          itemBuilder: (_, index) {
            final project = projects[index];
            final selected = project.id == selectedId;
            return ChoiceChip(
              selected: selected,
              onSelected: (_) => onSelected(project.id),
              label: Text(project.name, overflow: TextOverflow.ellipsis),
              labelStyle: TextStyle(
                  color: selected ? LostChrome.navy : LostChrome.ice,
                  fontWeight: FontWeight.w800),
              backgroundColor: const Color(0xff123c72),
              selectedColor: LostChrome.lime,
              side: BorderSide(
                  color: selected
                      ? LostChrome.lime
                      : LostChrome.electric.withValues(alpha: .55)),
            );
          },
        ),
      );
}

class _TimelineEditBar extends StatelessWidget {
  const _TimelineEditBar({
    required this.hasSelection,
    required this.hasClipboard,
    required this.snap,
    required this.onCopy,
    required this.onCut,
    required this.onPaste,
    required this.onSplit,
    required this.onEdit,
    required this.onDelete,
    required this.onSnapChanged,
  });

  final bool hasSelection;
  final bool hasClipboard;
  final TimelineSnap snap;
  final VoidCallback onCopy;
  final VoidCallback onCut;
  final VoidCallback onPaste;
  final VoidCallback onSplit;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final ValueChanged<TimelineSnap> onSnapChanged;

  @override
  Widget build(BuildContext context) => Container(
        height: 39,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        decoration: BoxDecoration(
          color: const Color(0xff082554),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: LostChrome.electric.withValues(alpha: .52)),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.edit_note_rounded,
                color: LostChrome.lime, size: 18),
            const SizedBox(width: 5),
            const Text('CLIP EDIT',
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900)),
            const SizedBox(width: 6),
            _TimelineToolButton(
                label: 'COPY',
                icon: Icons.copy_rounded,
                enabled: hasSelection,
                onTap: onCopy),
            _TimelineToolButton(
                label: 'CUT',
                icon: Icons.content_cut_rounded,
                enabled: hasSelection,
                onTap: onCut),
            _TimelineToolButton(
                label: 'PASTE',
                icon: Icons.content_paste_rounded,
                enabled: hasClipboard,
                onTap: onPaste),
            _TimelineToolButton(
                label: 'SPLIT',
                icon: Icons.call_split_rounded,
                enabled: hasSelection,
                onTap: onSplit),
            _TimelineToolButton(
                label: 'TIMING',
                icon: Icons.tune_rounded,
                enabled: hasSelection,
                onTap: onEdit),
            _TimelineToolButton(
                label: 'DELETE',
                icon: Icons.delete_outline_rounded,
                enabled: hasSelection,
                onTap: onDelete),
            const SizedBox(width: 16),
            const Text('SNAP',
                style: TextStyle(
                    color: Color(0xffa2d5f5),
                    fontSize: 9,
                    fontWeight: FontWeight.w900)),
            const SizedBox(width: 5),
            DropdownButtonHideUnderline(
              child: DropdownButton<TimelineSnap>(
                value: snap,
                isDense: true,
                dropdownColor: const Color(0xff103d76),
                style: const TextStyle(
                    color: LostChrome.lime,
                    fontSize: 10,
                    fontWeight: FontWeight.w900),
                items: TimelineSnap.values
                    .map((item) =>
                        DropdownMenuItem(value: item, child: Text(item.label)))
                    .toList(growable: false),
                onChanged: (value) {
                  if (value != null) onSnapChanged(value);
                },
              ),
            ),
          ]),
        ),
      );
}

class _TimelineToolButton extends StatelessWidget {
  const _TimelineToolButton(
      {required this.label,
      required this.icon,
      required this.enabled,
      required this.onTap});
  final String label;
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: enabled ? onTap : null,
        icon: Icon(icon, size: 15),
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor:
              enabled ? LostChrome.ice : LostChrome.ice.withValues(alpha: .3),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          textStyle: const TextStyle(fontSize: 9, fontWeight: FontWeight.w900),
        ),
      );
}

class _ArrangementTimeline extends StatelessWidget {
  const _ArrangementTimeline({
    required this.controller,
    required this.project,
    required this.playheadMilliseconds,
    required this.selectedTrackId,
    required this.selectedClipId,
    required this.snap,
    required this.loadWaveform,
    required this.onPlayheadChanged,
    required this.onClipSelected,
    required this.onClipChanged,
    required this.trackHeader,
  });

  /// Each track's controls, drawn in its row's label column.
  final Widget Function(TrackLane track) trackHeader;
  final TrackProject project;
  final int playheadMilliseconds;
  final String? selectedTrackId;
  final String? selectedClipId;
  final TimelineSnap snap;
  final Future<List<double>> Function(String path) loadWaveform;
  final ValueChanged<int> onPlayheadChanged;
  final void Function(String trackId, String clipId) onClipSelected;
  final void Function(TrackLane track, TimelineClip clip) onClipChanged;

  static const _labelWidth = 176.0;
  final ScrollController controller;
  static const _pixelsPerBeat = 54.0;

  @override
  Widget build(BuildContext context) {
    final beatMilliseconds = 60000 / project.bpm;
    final beatsPerBar =
        int.tryParse(project.timeSignature.split('/').first) ?? 4;
    final pixelsPerSecond = _pixelsPerBeat * project.bpm / 60;
    final latestClipEnd = project.tracks
        .expand((track) => track.timelineClips)
        .fold<int>(0,
            (latest, clip) => math.max(latest, clip.timelineEndMilliseconds));
    final minimumDuration = (beatMilliseconds * beatsPerBar * 8).round();
    final durationMilliseconds = math.max(minimumDuration,
        latestClipEnd + (beatMilliseconds * beatsPerBar * 2).round());
    final timelineWidth =
        math.max(680.0, durationMilliseconds / 1000 * pixelsPerSecond);
    final rowHeight = 66.0;
    // Fills the Studio's height; tracks scroll inside it.
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xff061b40),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: LostChrome.electric.withValues(alpha: .65)),
        boxShadow: const [BoxShadow(color: Color(0x3329b9ff), blurRadius: 9)],
      ),
      child: Scrollbar(
        controller: controller,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: _labelWidth + timelineWidth,
            child: SingleChildScrollView(
              primary: false,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  height: 30,
                  child: Row(children: [
                    Container(
                      width: _labelWidth,
                      padding: const EdgeInsets.only(left: 10),
                      alignment: Alignment.centerLeft,
                      decoration: const BoxDecoration(color: Color(0xff0b315f)),
                      child: Text(
                          '${project.bpm} BPM • ${project.timeSignature}',
                          style: const TextStyle(
                              color: LostChrome.lime,
                              fontSize: 9,
                              fontWeight: FontWeight.w900)),
                    ),
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (details) => onPlayheadChanged(
                            (details.localPosition.dx / pixelsPerSecond * 1000)
                                .round()),
                        child: CustomPaint(
                          painter: _TimelineRulerPainter(
                            beatMilliseconds: beatMilliseconds,
                            beatsPerBar: beatsPerBar,
                            pixelsPerSecond: pixelsPerSecond,
                            playheadMilliseconds: playheadMilliseconds,
                          ),
                        ),
                      ),
                    ),
                  ]),
                ),
                ...project.tracks.map((track) => _TimelineTrackRow(
                      key: ValueKey('timeline-${track.id}'),
                      track: track,
                      width: timelineWidth,
                      height: rowHeight,
                      pixelsPerSecond: pixelsPerSecond,
                      beatMilliseconds: beatMilliseconds,
                      beatsPerBar: beatsPerBar,
                      playheadMilliseconds: playheadMilliseconds,
                      selectedTrackId: selectedTrackId,
                      selectedClipId: selectedClipId,
                      loadWaveform: loadWaveform,
                      snap: snap,
                      onClipSelected: onClipSelected,
                      onClipChanged: onClipChanged,
                      header: trackHeader(track),
                    )),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _TimelineTrackRow extends StatelessWidget {
  const _TimelineTrackRow({
    super.key,
    required this.track,
    required this.width,
    required this.height,
    required this.pixelsPerSecond,
    required this.beatMilliseconds,
    required this.beatsPerBar,
    required this.playheadMilliseconds,
    required this.selectedTrackId,
    required this.selectedClipId,
    required this.loadWaveform,
    required this.snap,
    required this.onClipSelected,
    required this.onClipChanged,
    required this.header,
  });

  final Widget header;
  final TrackLane track;
  final double width;
  final double height;
  final double pixelsPerSecond;
  final double beatMilliseconds;
  final int beatsPerBar;
  final int playheadMilliseconds;
  final String? selectedTrackId;
  final String? selectedClipId;
  final Future<List<double>> Function(String path) loadWaveform;
  final TimelineSnap snap;
  final void Function(String trackId, String clipId) onClipSelected;
  final void Function(TrackLane track, TimelineClip clip) onClipChanged;

  int _snap(int milliseconds) {
    if (snap == TimelineSnap.off) return milliseconds.clamp(0, 1 << 31).toInt();
    final grid = snap == TimelineSnap.bar
        ? beatMilliseconds * beatsPerBar
        : beatMilliseconds;
    return (milliseconds / grid).round() * grid.round();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: Row(children: [
          Container(
            width: _ArrangementTimeline._labelWidth,
            decoration: BoxDecoration(
              color: selectedTrackId == track.id
                  ? track.input.color.withValues(alpha: .22)
                  : const Color(0xff0a2a57),
              border: Border(
                  left: BorderSide(color: track.input.color, width: 3),
                  bottom:
                      BorderSide(color: LostChrome.ice.withValues(alpha: .14))),
            ),
            child: header,
          ),
          Expanded(
            child: Stack(children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _TimelineGridPainter(
                      beatMilliseconds: beatMilliseconds,
                      beatsPerBar: beatsPerBar,
                      pixelsPerSecond: pixelsPerSecond,
                      playheadMilliseconds: playheadMilliseconds),
                ),
              ),
              ...track.timelineClips.map((clip) {
                final left =
                    clip.timelineStartMilliseconds / 1000 * pixelsPerSecond;
                final width = math.max(
                    24.0, clip.durationMilliseconds / 1000 * pixelsPerSecond);
                return Positioned(
                  left: left,
                  top: 5,
                  width: width,
                  height: height - 10,
                  child: _TimelineClipWidget(
                    key: ValueKey(clip.id),
                    track: track,
                    clip: clip,
                    selected: selectedClipId == clip.id &&
                        selectedTrackId == track.id,
                    pixelsPerSecond: pixelsPerSecond,
                    loadWaveform: loadWaveform,
                    snap: _snap,
                    onSelected: () => onClipSelected(track.id, clip.id),
                    onChanged: (replacement) =>
                        onClipChanged(track, replacement),
                  ),
                );
              }),
            ]),
          ),
        ]),
      );
}

class _TimelineClipWidget extends StatefulWidget {
  const _TimelineClipWidget({
    super.key,
    required this.track,
    required this.clip,
    required this.selected,
    required this.pixelsPerSecond,
    required this.loadWaveform,
    required this.snap,
    required this.onSelected,
    required this.onChanged,
  });

  final TrackLane track;
  final TimelineClip clip;
  final bool selected;
  final double pixelsPerSecond;
  final Future<List<double>> Function(String path) loadWaveform;
  final int Function(int milliseconds) snap;
  final VoidCallback onSelected;
  final ValueChanged<TimelineClip> onChanged;

  @override
  State<_TimelineClipWidget> createState() => _TimelineClipWidgetState();
}

class _TimelineClipWidgetState extends State<_TimelineClipWidget> {
  TimelineClip? _gestureOrigin;
  double _gestureDeltaPixels = 0;
  List<double>? _peaks;

  @override
  void initState() {
    super.initState();
    _loadWaveform();
  }

  @override
  void didUpdateWidget(covariant _TimelineClipWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clip.takePath != widget.clip.takePath) _loadWaveform();
  }

  Future<void> _loadWaveform() async {
    try {
      final peaks = await widget.loadWaveform(widget.clip.takePath);
      if (mounted) setState(() => _peaks = peaks);
    } catch (_) {
      if (mounted) setState(() => _peaks = null);
    }
  }

  void _begin() {
    _gestureOrigin = widget.clip;
    _gestureDeltaPixels = 0;
    widget.onSelected();
  }

  int get _deltaMilliseconds =>
      (_gestureDeltaPixels / widget.pixelsPerSecond * 1000).round();

  void _move(DragUpdateDetails details) {
    final origin = _gestureOrigin;
    if (origin == null) return;
    _gestureDeltaPixels += details.delta.dx;
    widget.onChanged(origin.copyWith(
      timelineStartMilliseconds:
          widget.snap(origin.timelineStartMilliseconds + _deltaMilliseconds),
    ));
  }

  void _trimLeft(DragUpdateDetails details) {
    final origin = _gestureOrigin;
    if (origin == null) return;
    _gestureDeltaPixels += details.delta.dx;
    var sourceStart = origin.sourceStartMilliseconds + _deltaMilliseconds;
    sourceStart =
        sourceStart.clamp(0, origin.sourceEndMilliseconds - 1).toInt();
    var timelineStart = origin.timelineStartMilliseconds +
        (sourceStart - origin.sourceStartMilliseconds);
    timelineStart = widget.snap(timelineStart).clamp(0, 1 << 31).toInt();
    sourceStart = (origin.sourceStartMilliseconds +
            (timelineStart - origin.timelineStartMilliseconds))
        .clamp(0, origin.sourceEndMilliseconds - 1)
        .toInt();
    widget.onChanged(origin.copyWith(
      timelineStartMilliseconds: timelineStart,
      sourceStartMilliseconds: sourceStart,
    ));
  }

  void _trimRight(DragUpdateDetails details) {
    final origin = _gestureOrigin;
    if (origin == null) return;
    _gestureDeltaPixels += details.delta.dx;
    final endAt =
        widget.snap(origin.timelineEndMilliseconds + _deltaMilliseconds);
    final sourceEnd = (origin.sourceStartMilliseconds +
            (endAt - origin.timelineStartMilliseconds))
        .clamp(origin.sourceStartMilliseconds + 1,
            origin.sourceDurationMilliseconds)
        .toInt();
    widget.onChanged(origin.copyWith(sourceEndMilliseconds: sourceEnd));
  }

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onSelected,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: widget.track.input.color.withValues(alpha: .27),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: widget.selected
                    ? LostChrome.lime
                    : widget.track.input.color,
                width: widget.selected ? 2 : 1,
              ),
              boxShadow: widget.selected
                  ? [
                      BoxShadow(
                          color: LostChrome.lime.withValues(alpha: .35),
                          blurRadius: 8)
                    ]
                  : null,
            ),
            child: Stack(children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _ClipWaveformPainter(
                    peaks: _peaks,
                    clip: widget.clip,
                    color: widget.track.input.color,
                  ),
                ),
              ),
              Positioned.fill(
                child: Row(children: [
                  _ClipDragHandle(
                    alignment: Alignment.centerLeft,
                    icon: Icons.drag_handle_rounded,
                    onStart: _begin,
                    onUpdate: _trimLeft,
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (_) => _begin(),
                      onHorizontalDragUpdate: _move,
                      child: Center(
                        child: Text(
                          widget.clip.toneSnapshot ??
                              widget.track.name.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: LostChrome.pearl,
                              fontSize: 9,
                              fontWeight: FontWeight.w900),
                        ),
                      ),
                    ),
                  ),
                  _ClipDragHandle(
                    alignment: Alignment.centerRight,
                    icon: Icons.drag_handle_rounded,
                    onStart: _begin,
                    onUpdate: _trimRight,
                  ),
                ]),
              ),
            ]),
          ),
        ),
      );
}

class _ClipDragHandle extends StatelessWidget {
  const _ClipDragHandle(
      {required this.alignment,
      required this.icon,
      required this.onStart,
      required this.onUpdate});
  final Alignment alignment;
  final IconData icon;
  final VoidCallback onStart;
  final GestureDragUpdateCallback onUpdate;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => onStart(),
        onHorizontalDragUpdate: onUpdate,
        child: Container(
          width: 18,
          alignment: alignment,
          color: Colors.transparent,
          child: Icon(icon,
              size: 12, color: LostChrome.pearl.withValues(alpha: .9)),
        ),
      );
}

class _ClipWaveformPainter extends CustomPainter {
  const _ClipWaveformPainter(
      {required this.peaks, required this.clip, required this.color});
  final List<double>? peaks;
  final TimelineClip clip;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final waveform = peaks;
    if (waveform == null ||
        waveform.isEmpty ||
        clip.sourceDurationMilliseconds <= 0) {
      return;
    }
    final start = (clip.sourceStartMilliseconds /
            clip.sourceDurationMilliseconds *
            waveform.length)
        .floor()
        .clamp(0, waveform.length - 1)
        .toInt();
    final end = (clip.sourceEndMilliseconds /
            clip.sourceDurationMilliseconds *
            waveform.length)
        .ceil()
        .clamp(start + 1, waveform.length)
        .toInt();
    final visible = waveform.sublist(start, end);
    final paint = Paint()
      ..color = color.withValues(alpha: .75)
      ..strokeWidth = math.max(1, size.width / visible.length * .78)
      ..strokeCap = StrokeCap.round;
    for (var index = 0; index < visible.length; index++) {
      final x = (index + .5) * size.width / visible.length;
      final height = (visible[index].clamp(0.0, 1.0) * (size.height - 10))
          .clamp(1.5, size.height - 4)
          .toDouble();
      canvas.drawLine(Offset(x, size.height / 2 - height / 2),
          Offset(x, size.height / 2 + height / 2), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ClipWaveformPainter oldDelegate) =>
      oldDelegate.peaks != peaks ||
      oldDelegate.clip != clip ||
      oldDelegate.color != color;
}

class _TimelineRulerPainter extends CustomPainter {
  const _TimelineRulerPainter({
    required this.beatMilliseconds,
    required this.beatsPerBar,
    required this.pixelsPerSecond,
    required this.playheadMilliseconds,
  });
  final double beatMilliseconds;
  final int beatsPerBar;
  final double pixelsPerSecond;
  final int playheadMilliseconds;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xff0b315f));
    final beatWidth = beatMilliseconds / 1000 * pixelsPerSecond;
    for (var beat = 0; beat * beatWidth <= size.width; beat++) {
      final x = beat * beatWidth;
      final bar = beat % beatsPerBar == 0;
      canvas.drawLine(
          Offset(x, bar ? 0 : 14),
          Offset(x, size.height),
          Paint()
            ..color = (bar ? LostChrome.electric : LostChrome.ice)
                .withValues(alpha: bar ? .75 : .22)
            ..strokeWidth = bar ? 1.2 : .7);
      if (bar) {
        final label = TextPainter(
          text: TextSpan(
              text:
                  '${beat ~/ beatsPerBar + 1}  ${(beat * beatMilliseconds / 1000).toStringAsFixed(1)}s',
              style: const TextStyle(
                  color: LostChrome.pearl,
                  fontSize: 9,
                  fontWeight: FontWeight.w900)),
          textDirection: TextDirection.ltr,
        )..layout();
        label.paint(canvas, Offset(x + 4, 2));
      }
    }
    final playheadX = playheadMilliseconds / 1000 * pixelsPerSecond;
    canvas.drawLine(
        Offset(playheadX, 0),
        Offset(playheadX, size.height),
        Paint()
          ..color = LostChrome.lime
          ..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(covariant _TimelineRulerPainter oldDelegate) =>
      oldDelegate.playheadMilliseconds != playheadMilliseconds ||
      oldDelegate.beatMilliseconds != beatMilliseconds;
}

class _TimelineGridPainter extends CustomPainter {
  const _TimelineGridPainter(
      {required this.beatMilliseconds,
      required this.beatsPerBar,
      required this.pixelsPerSecond,
      required this.playheadMilliseconds});
  final double beatMilliseconds;
  final int beatsPerBar;
  final double pixelsPerSecond;
  final int playheadMilliseconds;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xff061a3b));
    final beatWidth = beatMilliseconds / 1000 * pixelsPerSecond;
    for (var beat = 0; beat * beatWidth <= size.width; beat++) {
      final x = beat * beatWidth;
      canvas.drawLine(
          Offset(x, 0),
          Offset(x, size.height),
          Paint()
            ..color = LostChrome.ice
                .withValues(alpha: beat % beatsPerBar == 0 ? .19 : .08));
    }
    final playheadX = playheadMilliseconds / 1000 * pixelsPerSecond;
    canvas.drawLine(
        Offset(playheadX, 0),
        Offset(playheadX, size.height),
        Paint()
          ..color = LostChrome.lime.withValues(alpha: .8)
          ..strokeWidth = 1.2);
  }

  @override
  bool shouldRepaint(covariant _TimelineGridPainter oldDelegate) =>
      oldDelegate.playheadMilliseconds != playheadMilliseconds ||
      oldDelegate.beatMilliseconds != beatMilliseconds ||
      oldDelegate.beatsPerBar != beatsPerBar;
}

/// A track's controls in its timeline row: name and level, mute, solo,
/// record and play, with everything else in the ⋯ menu (or a right-click).
class _TrackHeader extends StatelessWidget {
  const _TrackHeader({
    super.key,
    required this.track,
    required this.busy,
    required this.armed,
    required this.countingIn,
    required this.liveLevel,
    required this.onInputChanged,
    required this.onRecord,
    required this.onPlay,
    this.playing = false,
    this.onStop,
    required this.onSettings,
    required this.onReamp,
    required this.onTabs,
    required this.onTrim,
    required this.onBacking,
    required this.onDuplicate,
    required this.onMute,
    required this.onSolo,
    required this.onRemove,
  });
  final TrackLane track;
  final bool busy;
  final bool armed;
  final bool countingIn;
  final double liveLevel;
  final ValueChanged<TrackInput> onInputChanged;
  final VoidCallback onRecord;
  final VoidCallback onPlay;

  /// The transport is playing; the play button stops it.
  final bool playing;
  final VoidCallback? onStop;
  final VoidCallback onSettings;
  final VoidCallback onReamp;
  final VoidCallback onTabs;
  final VoidCallback onTrim;
  final VoidCallback onBacking;
  final VoidCallback onDuplicate;
  final VoidCallback onMute;
  final VoidCallback onSolo;
  final VoidCallback onRemove;

  bool get _guitar => track.input == TrackInput.guitar;

  /// (label, icon, action) for the ⋯ menu; null actions are hidden.
  List<(String, IconData, VoidCallback?)> get _menu => [
        ('Track controls', Icons.tune_rounded, onSettings),
        if (track.cleanTakePath != null)
          (
            'Reamp clean DI with current rig',
            Icons.bolt_rounded,
            busy ? null : onReamp
          ),
        if (_guitar &&
            track.timelineClips.any(
                (clip) => clip.cleanTakePath != null && clip.riffId != null))
          (
            'Generate guitar tabs',
            Icons.queue_music_rounded,
            busy ? null : onTabs
          ),
        if (track.hasTake)
          (
            'Trim this take again',
            Icons.content_cut_rounded,
            busy ? null : onTrim
          ),
        if (track.riffId != null)
          (
            'Add a finished backing track for this take',
            Icons.auto_awesome_rounded,
            busy ? null : onBacking
          ),
        ('Duplicate this track', Icons.copy_rounded, onDuplicate),
        ('Remove track', Icons.close_rounded, onRemove),
      ];

  List<PopupMenuEntry<Object>> _items() => [
        for (final (label, icon, action) in _menu)
          PopupMenuItem<Object>(
            value: label,
            enabled: action != null,
            height: 36,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 17),
              const SizedBox(width: 10),
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
            ]),
          ),
        const PopupMenuDivider(),
        for (final input in TrackInput.values)
          CheckedPopupMenuItem<Object>(
            value: input,
            checked: input == track.input,
            height: 34,
            child: Text('Input: ${input.label}'),
          ),
      ];

  void _chosen(Object? value) {
    if (value is TrackInput) {
      if (value != track.input) onInputChanged(value);
      return;
    }
    for (final (label, _, action) in _menu) {
      if (label == value) action?.call();
    }
  }

  Future<void> _contextMenu(BuildContext context, Offset at) async {
    final chosen = await showMenu<Object>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: _items(),
    );
    _chosen(chosen);
  }

  @override
  Widget build(BuildContext context) {
    const small = Size.square(26);
    final buttonStyle = IconButton.styleFrom(
      minimumSize: small,
      maximumSize: small,
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) => _contextMenu(context, d.globalPosition),
      child: Tooltip(
        message: track.toneSnapshot == null
            ? track.name
            : '${track.name} • rig: ${track.toneSnapshot}',
        waitDuration: const Duration(milliseconds: 900),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 5, 2, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(children: [
                Icon(track.input.icon, color: track.input.color, size: 15),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(track.name.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: LostChrome.pearl,
                          fontSize: 10,
                          fontWeight: FontWeight.w900)),
                ),
                Text(
                    track.hasTake
                        ? '${track.timelineClips.length} CLIP${track.timelineClips.length == 1 ? '' : 'S'}'
                        : 'EMPTY',
                    style: TextStyle(
                        color: LostChrome.ice.withValues(alpha: .7),
                        fontSize: 8,
                        fontWeight: FontWeight.w900)),
                const SizedBox(width: 4),
              ]),
              IconButtonTheme(
                data: IconButtonThemeData(style: buttonStyle),
                child: Row(children: [
                  _TrackToggle(label: 'M', active: track.muted, onTap: onMute),
                  const SizedBox(width: 3),
                  _TrackToggle(label: 'S', active: track.solo, onTap: onSolo),
                  const SizedBox(width: 2),
                  IconButton(
                    tooltip: _guitar
                        ? armed
                            ? countingIn
                                ? 'Count-in running'
                                : 'Save armed guitar take'
                            : 'Save latest guitar take'
                        : 'Recording coming soon',
                    onPressed: busy ? null : onRecord,
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(
                            armed
                                ? Icons.radio_button_checked
                                : Icons.fiber_manual_record,
                            size: 17,
                            color: _guitar
                                ? armed
                                    ? LostChrome.lime
                                    : const Color(0xffff5b7b)
                                : LostChrome.ice.withValues(alpha: .45)),
                  ),
                  IconButton(
                    tooltip: playing ? 'Stop' : 'Play this track',
                    onPressed:
                        playing ? onStop : (track.hasTake ? onPlay : null),
                    icon: Icon(
                        playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        size: 18,
                        color: playing ? const Color(0xffff7892) : null),
                  ),
                  if (_guitar) ...[
                    const SizedBox(width: 3),
                    SizedBox(
                      height: 18,
                      child: FittedBox(
                        child: _TrackLevelMeter(
                            level: liveLevel, color: track.input.color),
                      ),
                    ),
                  ],
                  const Spacer(),
                  PopupMenuButton<Object>(
                    tooltip: 'Track menu',
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    style: buttonStyle,
                    icon: const Icon(Icons.more_horiz_rounded),
                    itemBuilder: (_) => _items(),
                    onSelected: _chosen,
                  ),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrackToggle extends StatelessWidget {
  const _TrackToggle(
      {required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Container(
          width: 23,
          height: 19,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? LostChrome.lime : const Color(0xff123d70),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
                color: active
                    ? LostChrome.lime
                    : LostChrome.ice.withValues(alpha: .45)),
          ),
          child: Text(label,
              style: TextStyle(
                  color: active ? LostChrome.navy : LostChrome.ice,
                  fontSize: 10,
                  fontWeight: FontWeight.w900)),
        ),
      );
}

/// A deliberately small input activity light.  The engine supplies a single
/// live input meter today, so it is shown on guitar lanes instead of implying
/// that we already have a post-mix meter for every track.
class _TrackLevelMeter extends StatelessWidget {
  const _TrackLevelMeter({required this.level, required this.color});
  final double level;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 7,
        height: 22,
        alignment: Alignment.bottomCenter,
        decoration: BoxDecoration(
          color: const Color(0xff031635),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: color.withValues(alpha: .55)),
        ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 80),
          height: math.max(2, 20 * level.clamp(0.0, 1.0)),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
            boxShadow: [
              BoxShadow(color: color.withValues(alpha: .55), blurRadius: 4)
            ],
          ),
        ),
      );
}

class _TrackWaveform extends StatefulWidget {
  const _TrackWaveform({
    required this.track,
    required this.playheadSeconds,
    required this.loadWaveform,
  });

  final TrackLane track;
  final double playheadSeconds;
  final Future<List<double>> Function(String path) loadWaveform;

  @override
  State<_TrackWaveform> createState() => _TrackWaveformState();
}

class _TrackWaveformState extends State<_TrackWaveform> {
  List<double>? _peaks;
  String? _loadedPath;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _TrackWaveform oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.takePath != widget.track.takePath) {
      _peaks = null;
      _load();
    }
  }

  Future<void> _load() async {
    final path = widget.track.takePath;
    _loadedPath = path;
    if (path == null) {
      if (mounted) setState(() => _peaks = null);
      return;
    }
    try {
      final peaks = await widget.loadWaveform(path);
      if (mounted && _loadedPath == path) setState(() => _peaks = peaks);
    } catch (_) {
      // A waveform must never prevent a track from remaining editable/playable.
      if (mounted && _loadedPath == path) setState(() => _peaks = null);
    }
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _TrackWaveformPainter(
          track: widget.track,
          playheadSeconds: widget.playheadSeconds,
          peaks: _peaks,
        ),
      );
}

class _TrackWaveformPainter extends CustomPainter {
  const _TrackWaveformPainter(
      {required this.track, required this.playheadSeconds, this.peaks});
  final TrackLane track;
  final double playheadSeconds;
  final List<double>? peaks;
  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    canvas.drawLine(Offset.zero.translate(0, mid), Offset(size.width, mid),
        Paint()..color = LostChrome.ice.withValues(alpha: .18));
    final startX = (track.clipStartSeconds.clamp(0, 30) / 30) * size.width;
    final visibleWidth = math.max(20.0, size.width - startX);
    final waveform = peaks;
    if (waveform != null && waveform.isNotEmpty) {
      final paint = Paint()
        ..color = track.input.color.withValues(alpha: .84)
        ..strokeWidth = math.max(1, visibleWidth / waveform.length * .72)
        ..strokeCap = StrokeCap.round;
      for (var index = 0; index < waveform.length; index++) {
        final x = startX + (index + .5) * visibleWidth / waveform.length;
        final amplitude = waveform[index].clamp(0.0, 1.0).toDouble();
        final height = (amplitude * (size.height - 12))
            .clamp(1.5, size.height - 4)
            .toDouble();
        canvas.drawLine(
            Offset(x, mid - height / 2), Offset(x, mid + height / 2), paint);
      }
    }
    if (track.hasTake) {
      final cursorX = (playheadSeconds.clamp(0, 30) / 30) * size.width;
      canvas.drawLine(
          Offset(cursorX, 0),
          Offset(cursorX, size.height),
          Paint()
            ..color = LostChrome.lime.withValues(alpha: .85)
            ..strokeWidth = 1.2);
    }
  }

  @override
  bool shouldRepaint(covariant _TrackWaveformPainter oldDelegate) =>
      oldDelegate.track != track ||
      oldDelegate.playheadSeconds != playheadSeconds ||
      oldDelegate.peaks != peaks;
}

class RiffVaultSheet extends StatefulWidget {
  const RiffVaultSheet(
      {required this.client, required this.catalog, super.key});

  final ControlClient client;
  final CatalogClient catalog;

  @override
  State<RiffVaultSheet> createState() => _RiffVaultSheetState();
}

class _RiffVaultSheetState extends State<RiffVaultSheet> {
  late Future<List<RiffCapture>> _riffs;
  final _name = TextEditingController();
  final _search = TextEditingController();

  /// Riffs saved here, or takes the Studio saved for its tracks.
  bool _studioTakes = false;

  static bool _isStudioTake(RiffCapture riff) =>
      riff.id.startsWith('riff-timeline-') || riff.name.contains(' • ');

  Future<void> _rename(RiffCapture riff) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) =>
          _NameDialog(title: 'Rename riff', initial: riff.name),
    );
    if (name == null || name.trim().isEmpty || name.trim() == riff.name) {
      return;
    }
    try {
      final riffs =
          await widget.client.updateRiff('rename_riff', riff.id, name: name);
      if (mounted) {
        setState(() {
          _riffs = Future.value(riffs);
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  /// Copies the rig recording (and the clean DI beside it) into
  /// ~/Music/Aero DSP, where other apps can use them.
  Future<void> _export(RiffCapture riff) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final folder = await exportRiff(riff);
      messenger.showSnackBar(SnackBar(
        content: Text('Exported “${riff.name}” to $folder'),
        action: SnackBarAction(
          label: 'SHOW',
          onPressed: () => unawaited(Process.run('xdg-open', [folder])
              .catchError((_) => ProcessResult(0, 1, '', ''))),
        ),
      ));
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not export: $error');
    }
  }

  /// No confirmation: UNDO puts it back. Studio clips keep their audio.
  Future<void> _remove(RiffCapture riff) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final riffs = await widget.client.updateRiff('remove_riff', riff.id);
      if (!mounted) return;
      setState(() {
        _riffs = Future.value(riffs);
      });
      messenger.showSnackBar(SnackBar(
        content: Text('Removed “${riff.name}”'),
        action: SnackBarAction(
          label: 'UNDO',
          onPressed: () async {
            final restored =
                await widget.client.updateRiff('restore_riff', riff.id);
            if (mounted) {
              setState(() {
                _riffs = Future.value(restored);
              });
            }
          },
        ),
      ));
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _riffs = widget.client.listRiffs();
  }

  @override
  void dispose() {
    _name.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final typed = _name.text.trim();
      final riff = await widget.client.saveRiff(
          typed.isEmpty ? 'Riff ${timestampName(DateTime.now())}' : typed,
          autoTrim: true);
      _name.clear();
      if (mounted) {
        setState(() {
          _saving = false;
          _riffs = widget.client.listRiffs();
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Saved “${riff.name}” (${shortDuration(riff.durationSeconds)})')));
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$error';
        });
      }
    }
  }

  Future<void> _play(String path) async {
    try {
      await LocalPlayback.instance.play(path);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                    child: TextField(
                        controller: _name,
                        maxLength: 64,
                        decoration: const InputDecoration(
                            counterText: '',
                            labelText: 'Name (optional)',
                            hintText: 'Saves what you just played'))),
                const SizedBox(width: 8),
                FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox.square(
                            dimension: 15,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.save_alt),
                    label: const Text('SAVE')),
              ]),
              if (_error != null)
                Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              const SizedBox(height: 6),
              Row(children: [
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style:
                      const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: false, label: Text('RIFFS')),
                    ButtonSegment(value: true, label: Text('STUDIO TAKES')),
                  ],
                  selected: {_studioTakes},
                  onSelectionChanged: (v) =>
                      setState(() => _studioTakes = v.single),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: const ValueKey('riff-search'),
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search, size: 18),
                        hintText: 'Find a riff'),
                  ),
                ),
              ]),
              Expanded(
                  child: FutureBuilder<List<RiffCapture>>(
                future: _riffs,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final query = _search.text.trim().toLowerCase();
                  final riffs = [
                    for (final riff in snapshot.data ?? const <RiffCapture>[])
                      if (_isStudioTake(riff) == _studioTakes &&
                          (query.isEmpty ||
                              riff.name.toLowerCase().contains(query) ||
                              riff.preset.toLowerCase().contains(query)))
                        riff
                  ];
                  if (riffs.isEmpty && (snapshot.data?.isNotEmpty ?? false)) {
                    return Center(
                        child: Text(
                            query.isEmpty
                                ? (_studioTakes
                                    ? 'No Studio takes yet.'
                                    : 'No riffs saved here yet.')
                                : 'Nothing matches “$query”.',
                            style: const TextStyle(color: Color(0xffa2d5f5))));
                  }
                  if (riffs.isEmpty) {
                    return const Center(
                        child: Text(
                            'Play a riff, then tap SAVE to keep what you just played.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Color(0xffa2d5f5))));
                  }
                  return ListView.separated(
                    itemCount: riffs.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final riff = riffs[index];
                      return ListTile(
                        leading: const Icon(Icons.music_note,
                            color: LostChrome.electric),
                        title: Text(riff.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                            '${relativeDate(riff.createdAt)} • ${shortDuration(riff.durationSeconds)} • ${riff.preset}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        trailing: Wrap(children: [
                          PlayStopButton(
                              owner: riff.cleanPath,
                              tooltip: 'Play clean DI',
                              onPlay: () => _play(riff.cleanPath),
                              icon: Icons.hearing),
                          PlayStopButton(
                              owner: riff.processedPath,
                              tooltip: 'Play processed rig',
                              onPlay: () => _play(riff.processedPath),
                              icon: Icons.graphic_eq),
                          IconButton(
                              tooltip: 'Make backing track',
                              onPressed: () => _showBackingTracks(riff),
                              icon: const Icon(Icons.auto_awesome,
                                  color: LostChrome.lime)),
                          IconButton(
                              tooltip: 'Open in Tone Lab',
                              onPressed: () => _showToneLab(riff),
                              icon: const Icon(Icons.science_outlined,
                                  color: LostChrome.lime)),
                          PopupMenuButton<String>(
                            tooltip: 'More',
                            onSelected: (action) => switch (action) {
                              'rename' => _rename(riff),
                              'export' => _export(riff),
                              _ => _remove(riff),
                            },
                            itemBuilder: (context) => const [
                              PopupMenuItem(
                                  value: 'rename', child: Text('Rename')),
                              PopupMenuItem(
                                  value: 'export',
                                  child: Text('Export WAV to Music')),
                              PopupMenuItem(
                                  value: 'remove',
                                  child: Text('Remove from vault')),
                            ],
                          ),
                        ]),
                      );
                    },
                  );
                },
              )),
            ],
          ),
        ),
      );

  void _showToneLab(RiffCapture riff) {
    showAeroControlBay<void>(
      context,
      title: 'Tone Lab',
      icon: Icons.science_outlined,
      heightFactor: .92,
      child: ToneLabSheet(
        backend: EngineToneLab(widget.client),
        source: ToneLabSource.take(riff.cleanPath, riff.name),
      ),
    );
  }

  void _showBackingTracks(RiffCapture riff) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .78,
        child: BackingTrackSheet(
          catalog: widget.catalog,
          riff: riff,
          estimateTempo: widget.client.estimateRiffTempo,
          onPlay: _play,
        ),
      ),
    );
  }
}

class BackingTrackSheet extends StatefulWidget {
  const BackingTrackSheet({
    required this.catalog,
    required this.riff,
    required this.onPlay,
    this.initialBpm,
    this.playing,
    this.onStop,
    this.onAdd,
    this.estimateTempo,
    super.key,
  });

  /// Without [initialBpm], the riff's tempo is estimated with this.
  final Future<TempoEstimate> Function(String cleanPath)? estimateTempo;

  /// From the Studio: adds a finished backing to the project as a lane.
  final Future<void> Function(BackingTrack backing)? onAdd;

  final CatalogClient catalog;
  final RiffCapture riff;
  final Future<void> Function(String path) onPlay;
  final int? initialBpm;

  /// The path playing now, when [onPlay] does not use [LocalPlayback].
  final ValueListenable<String?>? playing;
  final VoidCallback? onStop;

  @override
  State<BackingTrackSheet> createState() => _BackingTrackSheetState();
}

class _BackingTrackSheetState extends State<BackingTrackSheet> {
  final _style = TextEditingController(
      text: 'Tight drums and bass, energetic alternative rock, no lead guitar');
  final _genre = TextEditingController(text: 'Alternative Rock');
  late Future<BackingTrackStatus> _status;
  late Future<List<BackingTrack>> _tracks;
  Timer? _poller;
  bool _submitting = false;
  String? _error;
  int _duration = 20;
  late int _bpm;

  @override
  void initState() {
    super.initState();
    _status = widget.catalog.backingTrackStatus();
    _tracks = widget.catalog.listBackingTracks(widget.riff.id);
    _bpm = widget.initialBpm ?? 120;
    // From the Riff Vault there is no project tempo: use the riff's own.
    if (widget.initialBpm == null && widget.estimateTempo != null) {
      widget.estimateTempo!(widget.riff.cleanPath).then((estimate) {
        if (mounted && estimate.confidence >= .3) {
          setState(() => _bpm = estimate.bpm);
        }
      }).catchError((_) {});
    }
    _poller = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _style.dispose();
    _genre.dispose();
    _poller?.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() => _tracks = widget.catalog.listBackingTracks(widget.riff.id));
  }

  Future<void> _generate() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.catalog.createBackingTrack(
        riffId: widget.riff.id,
        style: _style.text,
        durationSeconds: _duration,
        genre: _genre.text,
        bpm: _bpm,
      );
      if (mounted) {
        setState(() {
          _submitting = false;
          _tracks = widget.catalog.listBackingTracks(widget.riff.id);
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = '$error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const Icon(Icons.auto_awesome, color: LostChrome.lime),
              const SizedBox(width: 8),
              const Expanded(
                  child: Text('BACKING LAB',
                      style: TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w900))),
              IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close)),
            ]),
            Text(
                'Build a supporting track around “${widget.riff.name}”. Saved results play offline.',
                style: const TextStyle(color: Color(0xffa2d5f5))),
            const SizedBox(height: 12),
            FutureBuilder<BackingTrackStatus>(
              future: _status,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const LinearProgressIndicator();
                }
                if (snapshot.hasError) {
                  return _BackingTrackNotice(text: '${snapshot.error}');
                }
                final available = snapshot.data?.available ?? false;
                if (!available) {
                  return const _BackingTrackNotice(
                      text:
                          'Add PEDAL_STABILITY_API_KEY to deploy/pedal-secrets.env, then restart the catalog service.');
                }
                return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _style,
                        minLines: 2,
                        maxLines: 3,
                        maxLength: 500,
                        decoration: const InputDecoration(
                          labelText: 'Backing style',
                          hintText: 'Drums, bass, mood, energy…',
                        ),
                      ),
                      Row(children: [
                        Expanded(
                          child: TextField(
                            controller: _genre,
                            maxLength: 48,
                            decoration: const InputDecoration(
                                labelText: 'Genre / folder'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 96,
                          child: Column(children: [
                            Text('$_bpm BPM',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w900)),
                            Slider(
                              value: _bpm.toDouble(),
                              min: 40,
                              max: 240,
                              divisions: 200,
                              onChanged: (value) =>
                                  setState(() => _bpm = value.round()),
                            ),
                          ]),
                        ),
                      ]),
                      Row(children: [
                        const Text('LENGTH',
                            style: TextStyle(fontWeight: FontWeight.w800)),
                        const SizedBox(width: 10),
                        ChoiceChip(
                            label: const Text('20 SEC'),
                            selected: _duration == 20,
                            onSelected: (_) => setState(() => _duration = 20)),
                        const SizedBox(width: 6),
                        ChoiceChip(
                            label: const Text('40 SEC'),
                            selected: _duration == 40,
                            onSelected: (_) => setState(() => _duration = 40)),
                        const Spacer(),
                        FilledButton.icon(
                          onPressed: _submitting ? null : _generate,
                          icon: _submitting
                              ? const SizedBox.square(
                                  dimension: 15,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.auto_awesome),
                          label: const Text('GENERATE'),
                        ),
                      ]),
                    ]);
              },
            ),
            if (_error != null) _BackingTrackNotice(text: _error!),
            const SizedBox(height: 10),
            const Text('CACHED BACKINGS',
                style:
                    TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1.1)),
            Expanded(
              child: FutureBuilder<List<BackingTrack>>(
                future: _tracks,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(child: Text('${snapshot.error}'));
                  }
                  final tracks = snapshot.data ?? const [];
                  if (tracks.isEmpty) {
                    return const Center(
                        child: Text('No backing tracks yet.',
                            style: TextStyle(color: Color(0xffa2d5f5))));
                  }
                  return ListView.separated(
                    itemCount: tracks.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final track = tracks[index];
                      final isReady =
                          track.status == 'ready' && track.path != null;
                      final status = switch (track.status) {
                        'queued' => 'WAITING TO START',
                        'rendering' => 'MAKING YOUR TRACK…',
                        'ready' =>
                          '${track.genre} • ${track.bpm} BPM • ${track.durationSeconds} SEC • OFFLINE READY',
                        _ => track.error ?? 'FAILED',
                      };
                      return ListTile(
                        leading: Icon(
                            isReady ? Icons.music_note : Icons.hourglass_top,
                            color: isReady
                                ? LostChrome.electric
                                : LostChrome.lime),
                        title: Text(track.style,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(status,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: isReady
                            ? Wrap(children: [
                                PlayStopButton(
                                    owner: track.path!,
                                    tooltip: 'Play backing track',
                                    onPlay: () => widget.onPlay(track.path!),
                                    playing: widget.playing,
                                    onStop: widget.onStop),
                                if (widget.onAdd != null)
                                  TextButton(
                                    key: ValueKey('add-backing-${track.path}'),
                                    onPressed: () => widget.onAdd!(track),
                                    child: const Text('ADD TO PROJECT'),
                                  ),
                              ])
                            : null,
                      );
                    },
                  );
                },
              ),
            ),
          ]),
        ),
      );
}

class _BackingTrackNotice extends StatelessWidget {
  const _BackingTrackNotice({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xff12386b),
          border: Border.all(color: LostChrome.electric),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Text(text, style: const TextStyle(color: Color(0xffd9f4ff))),
      );
}

/// Named string sets used by the practice tabs.
class _Tuning {
  const _Tuning(this.name, this.notes);

  final String name;
  final List<String> notes;
}

const _tunings = [
  _Tuning('Standard', ['E2', 'A2', 'D3', 'G3', 'B3', 'E4']),
  _Tuning('Drop D', ['D2', 'A2', 'D3', 'G3', 'B3', 'E4']),
  _Tuning('D Standard', ['D2', 'G2', 'C3', 'F♯3', 'A3', 'D4']),
  _Tuning('Drop C', ['C2', 'G2', 'C3', 'F3', 'A3', 'D4']),
  _Tuning('Open G', ['D2', 'G2', 'D3', 'G3', 'B3', 'D4']),
  _Tuning('Open D', ['D2', 'A2', 'D3', 'F♯3', 'A3', 'D4']),
  _Tuning('7-string Standard B', ['B1', 'E2', 'A2', 'D3', 'G3', 'B3', 'E4']),
  _Tuning('7-string Drop A', ['A1', 'E2', 'A2', 'D3', 'G3', 'B3', 'E4']),
];

double _noteFrequency(String note) {
  final normalized = note.replaceAll('♯', '#');
  final octave = int.parse(normalized.substring(normalized.length - 1));
  final pitch = normalized.substring(0, normalized.length - 1);
  const semitones = {
    'C': 0,
    'C#': 1,
    'D': 2,
    'D#': 3,
    'E': 4,
    'F': 5,
    'F#': 6,
    'G': 7,
    'G#': 8,
    'A': 9,
    'A#': 10,
    'B': 11,
  };
  final midi = (octave + 1) * 12 + semitones[pitch]!;
  return 440 * math.pow(2, (midi - 69) / 12).toDouble();
}

class _ControlDefinition {
  const _ControlDefinition(
    this.keyName,
    this.label,
    this.minimum,
    this.maximum,
    this.divisions,
    this.unit, {
    this.percent = false,
    this.logarithmic = false,
    this.labels,
  });

  final String keyName;
  final String label;
  final double minimum;
  final double maximum;
  final int divisions;
  final String unit;
  final bool percent;
  final bool logarithmic;

  /// Names for whole-number steps from [minimum] (key, scale, interval).
  final List<String>? labels;

  double sliderValue(double v) => logarithmic
      ? math.log(v.clamp(minimum, maximum))
      : v.clamp(minimum, maximum);
  double actualValue(double v) =>
      logarithmic ? math.exp(v).clamp(minimum, maximum) : v;

  String format(double value) => labels != null
      ? labels![(value - minimum).round().clamp(0, labels!.length - 1)]
      : percent
          ? '${(value * 100).round()}$unit'
          : '${value >= 0 ? '+' : ''}${value.toStringAsFixed(1)} $unit';
}

class _VerticalControlBank extends StatelessWidget {
  const _VerticalControlBank({
    required this.controls,
    required this.values,
    required this.onChanged,
    required this.onChangeEnd,
    this.onToggle,
  });

  final List<_ControlDefinition> controls;
  final Map<String, double> values;
  final void Function(_ControlDefinition, double) onChanged;
  final Future<void> Function(_ControlDefinition, double) onChangeEnd;
  final void Function(_ControlDefinition)? onToggle;

  @override
  Widget build(BuildContext context) {
    return ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
      children: [
        for (final control in controls)
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: _ControlSlider(
              definition: control,
              value: values[control.keyName]!,
              onChanged: (value) => onChanged(control, value),
              onChangeEnd: (value) => onChangeEnd(control, value),
              onToggle: ((control.keyName.startsWith('cabinet_') &&
                              control.keyName.endsWith('_cut_hz')) ||
                          control.keyName == 'amp_tight_hz') &&
                      onToggle != null
                  ? () => onToggle!(control)
                  : null,
            ),
          ),
      ],
    );
  }
}

class _ControlSlider extends StatelessWidget {
  const _ControlSlider({
    required this.definition,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    this.onToggle,
  });

  final _ControlDefinition definition;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 126,
      decoration: BoxDecoration(
        color: const Color(0xaa061b42),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: LostChrome.electric.withValues(alpha: .78)),
        boxShadow: const [BoxShadow(color: Color(0x6629b9ff), blurRadius: 10)],
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Text(
            definition.label,
            style: const TextStyle(
              fontWeight: FontWeight.w900,
              letterSpacing: .7,
            ),
          ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: LostChrome.electric.withValues(alpha: .18),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              onToggle != null && value == 0 ? 'OFF' : definition.format(value),
              style: const TextStyle(
                color: LostChrome.ice,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: 3,
              child: Slider(
                value: definition.sliderValue(value),
                min: definition.sliderValue(definition.minimum),
                max: definition.sliderValue(definition.maximum),
                divisions: definition.divisions,
                label: onToggle != null && value == 0
                    ? 'OFF'
                    : definition.format(value),
                onChanged: (v) => onChanged(definition.actualValue(v)),
                onChangeEnd: (v) => onChangeEnd(definition.actualValue(v)),
              ),
            ),
          ),
          if (onToggle != null)
            TextButton(
              onPressed: onToggle,
              child: Text(value == 0 ? 'TURN ON' : 'TURN OFF'),
            )
          else
            const Padding(
              padding: EdgeInsets.only(bottom: 11),
              child: Icon(
                Icons.drag_indicator,
                color: LostChrome.ice,
                size: 18,
              ),
            ),
        ],
      ),
    );
  }
}

class ToneMakerSheet extends StatefulWidget {
  const ToneMakerSheet({
    required this.catalog,
    required this.engineConnected,
    required this.onApply,
    super.key,
  });

  final CatalogClient catalog;
  final bool engineConnected;
  final Future<void> Function(AiToneApplication application) onApply;

  @override
  State<ToneMakerSheet> createState() => _ToneMakerSheetState();
}

/// The last prompt and its rigs, so reopening the Tone Maker to try another
/// rig needs no retyping or rescanning.
String _toneMakerPrompt = '';
AiToneRecommendation? _toneMakerResult;

class _ToneMakerSheetState extends State<ToneMakerSheet> {
  late final _prompt = TextEditingController(text: _toneMakerPrompt);
  ToneMakerStatus? _status;
  AiToneRecommendation? _recommendation = _toneMakerResult;
  int _selectedRig = 0;
  String? _error;
  bool _busy = true;
  final _resultsKey = GlobalKey();

  /// The rig tried last (applied, sheet still open), and what applying it
  /// returned, for KEEP.
  int? _triedRig;
  AiToneApplication? _tried;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _toneMakerPrompt = _prompt.text;
    _prompt.dispose();
    super.dispose();
  }

  /// Applies the selected rig and stays open, so the next one is one click
  /// away; UNDO goes back to the tone from before.
  Future<void> _try() async {
    final recommendation = _recommendation;
    if (recommendation == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final application =
          await widget.catalog.applyAiTone(recommendation.id, _selectedRig);
      await widget.onApply(application);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _tried = application;
        _triedRig = _selectedRig;
      });
      showUndoSnackBar(
          context, 'Trying rig ${_selectedRig + 1}: play to hear it');
    } catch (error) {
      if (mounted) setState(() => _setError(error));
    }
  }

  Future<void> _loadStatus() async {
    try {
      final status = await widget.catalog.toneMakerStatus();
      if (!mounted) return;
      setState(() {
        _status = status;
        _busy = false;
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _setError(error));
    }
  }

  Future<void> _recommend() async {
    final prompt = _prompt.text.trim();
    if (prompt.length < 3) {
      setState(() => _error = 'Describe the tone you want first.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _recommendation = null;
    });
    try {
      final recommendation = await widget.catalog.requestAiTone(prompt);
      _toneMakerPrompt = prompt;
      _toneMakerResult = recommendation;
      if (mounted) {
        setState(() {
          _recommendation = recommendation;
          _selectedRig = 0;
          _triedRig = null;
          _tried = null;
          _busy = false;
        });
        // Bring the rigs into view; the prompt fills the top of the sheet.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final results = _resultsKey.currentContext;
          if (results != null && results.mounted) {
            Scrollable.ensureVisible(results,
                duration: const Duration(milliseconds: 250));
          }
        });
      }
    } catch (error) {
      if (mounted) setState(() => _setError(error));
    }
  }

  Future<void> _apply() async {
    final recommendation = _recommendation;
    if (recommendation == null) return;
    // Already applied by TRY: keep it without loading it again.
    if (_tried != null && _triedRig == _selectedRig) {
      Navigator.pop(context, _tried);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final application =
          await widget.catalog.applyAiTone(recommendation.id, _selectedRig);
      await widget.onApply(application);
      if (!mounted) return;
      Navigator.pop(context, application);
    } catch (error) {
      if (mounted) setState(() => _setError(error));
    }
  }

  void _setError(Object error) {
    _error = '$error';
    _busy = false;
  }

  /// An example fills the prompt and scans straight away.
  void _useExample(String value) {
    _prompt.text = value;
    _prompt.selection = TextSelection.collapsed(offset: value.length);
    setState(() => _error = null);
    unawaited(_recommend());
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final recommendation = _recommendation;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _AquaToneConsoleHeader(
              busy: _busy,
              onRefresh: _loadStatus,
            ),
            const SizedBox(height: 9),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            if (_busy)
              Expanded(
                child: _AiToneMatrixLoader(
                  stage: status == null
                      ? 'SYNCING SIGNAL LINKS'
                      : recommendation == null
                          ? 'SCANNING THE TONE ARCHIVE'
                          : 'ASSEMBLING YOUR RIG',
                ),
              )
            else if (status == null)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            else if (!status.available && !status.toneMemoryAvailable)
              Expanded(
                child: _ToneMakerMessage(
                  icon: Icons.key_off,
                  title: 'OpenAI is not configured',
                  detail:
                      'Add PEDAL_OPENAI_API_KEY to deploy/pedal-secrets.env, then restart the catalog service.',
                ),
              )
            else if (!status.tone3000Connected && !status.toneMemoryAvailable)
              Expanded(
                child: _ToneMakerMessage(
                  icon: Icons.cloud_off,
                  title: 'Connect TONE3000 first',
                  detail:
                      'Close this sheet, tap the cloud button in the header, and sign in once. Your downloaded tones will still work offline afterward.',
                ),
              )
            else
              Expanded(
                child: ListView(
                  children: [
                    if (status.toneMemoryAvailable) ...[
                      const _ToneMemoryReadyBanner(),
                      const SizedBox(height: 10),
                    ],
                    _AquaTonePrompt(
                      controller: _prompt,
                      busy: _busy,
                      onPlan: _recommend,
                      onExample: _useExample,
                    ),
                    if (recommendation != null) ...[
                      const SizedBox(height: 14),
                      SizedBox(key: _resultsKey, height: 0),
                      _AiPlanCard(
                        recommendation: recommendation,
                        selectedRig: _selectedRig,
                        onSelectRig: (index) =>
                            setState(() => _selectedRig = index),
                      ),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('tone-maker-try'),
                            onPressed:
                                _busy || !widget.engineConnected ? null : _try,
                            icon: const Icon(Icons.hearing),
                            label: Text(_triedRig == _selectedRig
                                ? 'TRYING RIG ${_selectedRig + 1}'
                                : 'TRY RIG ${_selectedRig + 1}'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _busy || !widget.engineConnected
                                ? null
                                : _apply,
                            icon: const Icon(Icons.download_done),
                            label: const Text('KEEP & CLOSE'),
                          ),
                        ),
                      ]),
                      if (!widget.engineConnected)
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: Text(
                            'Connect the audio engine before applying this recommendation.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The loading view deliberately fills the console rather than leaving a thin
/// platform progress bar stranded at the top.  It is all Canvas work: no image
/// assets, shaders, or per-dot widgets to burden the Pi display.
class _AiToneMatrixLoader extends StatefulWidget {
  const _AiToneMatrixLoader({required this.stage});

  final String stage;

  @override
  State<_AiToneMatrixLoader> createState() => _AiToneMatrixLoaderState();
}

class _AiToneMatrixLoaderState extends State<_AiToneMatrixLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border:
                Border.all(color: LostChrome.electric.withValues(alpha: .8)),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xff124f92), Color(0xff092957), Color(0xff04132e)],
            ),
            boxShadow: const [
              BoxShadow(color: Color(0x5529b9ff), blurRadius: 18),
            ],
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: LostChrome.lime,
                        boxShadow: [
                          BoxShadow(color: LostChrome.lime, blurRadius: 9),
                        ],
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        widget.stage,
                        style: const TextStyle(
                          color: LostChrome.lime,
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.45,
                        ),
                      ),
                    ),
                    const Text(
                      'LIVE',
                      style: TextStyle(
                        color: LostChrome.ice,
                        fontSize: 9,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.1,
                      ),
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Divider(color: Color(0x665fdcff), height: 13),
              ),
              Expanded(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _controller,
                    builder: (context, _) => CustomPaint(
                      painter: _AiToneMatrixPainter(phase: _controller.value),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 3, 16, 15),
                child: Row(
                  children: [
                    Icon(Icons.bolt_rounded,
                        color: LostChrome.electric, size: 16),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'MATCHING HARDWARE, CAPTURES, AND CABINET RESPONSE',
                        style: TextStyle(
                          color: LostChrome.ice,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: .8,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}

class _AiToneMatrixPainter extends CustomPainter {
  const _AiToneMatrixPainter({required this.phase});

  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final columns = (size.width / 30).floor().clamp(10, 22);
    final rows = (size.height / 30).floor().clamp(8, 15);
    final horizontalGap = size.width / (columns + 1);
    final verticalGap = size.height / (rows + 1);
    final baseRadius = math.min(horizontalGap, verticalGap) * .135;

    final haze = Paint()
      ..shader = RadialGradient(
        center: Alignment(phase * 2 - 1, -.15),
        radius: 1.15,
        colors: [
          LostChrome.electric.withValues(alpha: .21),
          LostChrome.electric.withValues(alpha: 0),
        ],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, haze);

    final signalX = (phase * (columns + 5)) - 2.5;
    for (var row = 0; row < rows; row++) {
      for (var column = 0; column < columns; column++) {
        final x = horizontalGap * (column + 1);
        final y = verticalGap * (row + 1);
        final stagger = math.sin(row * 1.65 + phase * math.pi * 2) * .65;
        final distance = (column - signalX - stagger).abs();
        final beam = math.max(0.0, 1 - distance / 3.4);
        final wave =
            (math.sin(column * .78 - phase * math.pi * 4 + row) + 1) / 2;
        final active = math.max(beam, wave * .16);
        final color = Color.lerp(const Color(0xff17477d),
            row.isEven ? LostChrome.electric : LostChrome.lime, active)!;
        if (active > .48) {
          canvas.drawCircle(
            Offset(x, y),
            baseRadius * (2.6 + active * 1.9),
            Paint()
              ..color = color.withValues(alpha: active * .22)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
          );
        }
        canvas.drawCircle(
          Offset(x, y),
          baseRadius * (1 + active * 1.35),
          Paint()..color = color.withValues(alpha: .32 + active * .68),
        );
        if (active > .72) {
          canvas.drawCircle(Offset(x - baseRadius * .35, y - baseRadius * .4),
              baseRadius * .42, Paint()..color = LostChrome.pearl);
        }
      }
    }

    final scanX = (phase * (size.width + 80)) - 40;
    final scan = Paint()
      ..shader = LinearGradient(
        colors: [
          LostChrome.electric.withValues(alpha: 0),
          LostChrome.ice.withValues(alpha: .88),
          LostChrome.electric.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromLTWH(scanX - 15, 0, 30, size.height));
    canvas.drawRect(Rect.fromLTWH(scanX - 15, 0, 30, size.height), scan);
  }

  @override
  bool shouldRepaint(covariant _AiToneMatrixPainter oldDelegate) =>
      phase != oldDelegate.phase;
}

class _AquaToneConsoleHeader extends StatelessWidget {
  const _AquaToneConsoleHeader({
    required this.busy,
    required this.onRefresh,
  });

  final bool busy;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(13, 10, 8, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(17),
          border: Border.all(color: LostChrome.ice.withValues(alpha: .9)),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xff258cd0), Color(0xff104b91), Color(0xff08265b)],
          ),
          boxShadow: const [
            BoxShadow(color: Color(0x5529b9ff), blurRadius: 14),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 39,
              height: 39,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: LostChrome.pearl, width: 1.5),
                gradient: const RadialGradient(
                  center: Alignment(-.3, -.35),
                  colors: [
                    Color(0xff86efff),
                    Color(0xff1b77c8),
                    Color(0xff092d67)
                  ],
                ),
                boxShadow: const [
                  BoxShadow(color: Color(0x9929d8ff), blurRadius: 11)
                ],
              ),
              child: const Icon(Icons.auto_awesome,
                  color: LostChrome.lime, size: 21),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('AQUA SIGNAL CONSOLE',
                      style: TextStyle(
                          color: LostChrome.pearl,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.05)),
                  SizedBox(height: 2),
                  Text('DESCRIBE → DISCOVER → BUILD A RIG',
                      style: TextStyle(
                          color: LostChrome.ice,
                          fontSize: 8,
                          fontWeight: FontWeight.w900,
                          letterSpacing: .8)),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Refresh connection status',
              onPressed: busy ? null : onRefresh,
              icon: const Icon(Icons.refresh_rounded),
              color: LostChrome.pearl,
            ),
          ],
        ),
      );
}

class _AquaTonePrompt extends StatelessWidget {
  const _AquaTonePrompt({
    required this.controller,
    required this.busy,
    required this.onPlan,
    required this.onExample,
  });

  final TextEditingController controller;
  final bool busy;
  final VoidCallback onPlan;
  final ValueChanged<String> onExample;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(17),
          color: const Color(0xaa061b42),
          border: Border.all(color: LostChrome.electric.withValues(alpha: .85)),
          boxShadow: const [
            BoxShadow(color: Color(0x3329b9ff), blurRadius: 12)
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.graphic_eq, color: LostChrome.lime, size: 17),
                SizedBox(width: 7),
                Text('SIGNAL REQUEST',
                    style: TextStyle(
                        color: LostChrome.ice,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.05)),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: controller,
              minLines: 2,
              maxLines: 3,
              // Enter scans; the text still wraps.
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.search,
              onSubmitted: busy ? null : (_) => onPlan(),
              style: const TextStyle(
                  color: LostChrome.pearl, fontWeight: FontWeight.w700),
              decoration: InputDecoration(
                hintText:
                    'Tight high-gain thrash rhythm with a dry, cutting lead…',
                hintStyle:
                    TextStyle(color: LostChrome.ice.withValues(alpha: .55)),
                filled: true,
                fillColor: const Color(0xff061733),
                contentPadding: const EdgeInsets.all(12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xff64d8ff)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xff64d8ff)),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              children: [
                _PromptChip(
                    label: 'THRASH',
                    onTap: () => onExample(
                        'Tight high-gain thrash rhythm with a dry, cutting lead')),
                _PromptChip(
                    label: 'SHOEGAZE',
                    onTap: () => onExample(
                        'Wide shoegaze wall with soft compression and washed ambience')),
                _PromptChip(
                    label: 'CLEAN',
                    onTap: () => onExample(
                        'Warm glassy clean with light breakup and a little space')),
              ],
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: busy ? null : onPlan,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('SCAN FOR RIGS'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                backgroundColor: LostChrome.lime,
                foregroundColor: LostChrome.navy,
                textStyle: const TextStyle(
                    fontWeight: FontWeight.w900, letterSpacing: .85),
              ),
            ),
          ],
        ),
      );
}

class _PromptChip extends StatelessWidget {
  const _PromptChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ActionChip(
        label: Text(label,
            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w900)),
        onPressed: onTap,
        backgroundColor: const Color(0x553876d6),
        side: BorderSide(color: LostChrome.ice.withValues(alpha: .45)),
      );
}

class _ToneMemoryReadyBanner extends StatelessWidget {
  const _ToneMemoryReadyBanner();

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0x3320c9a4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: LostChrome.lime.withValues(alpha: .65)),
        ),
        child: const Row(
          children: [
            Icon(Icons.bookmark_added_outlined,
                color: LostChrome.lime, size: 18),
            SizedBox(width: 7),
            Expanded(
              child: Text(
                'TONE MEMORY READY — matching confirmed rigs can load offline.',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      );
}

class _ToneMakerMessage extends StatelessWidget {
  const _ToneMakerMessage({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: LostChrome.electric, size: 42),
            const SizedBox(height: 10),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 5),
            Text(detail, textAlign: TextAlign.center),
          ],
        ),
      );
}

class _AiPlanCard extends StatelessWidget {
  const _AiPlanCard({
    required this.recommendation,
    required this.selectedRig,
    required this.onSelectRig,
  });

  final AiToneRecommendation recommendation;
  final int selectedRig;
  final ValueChanged<int> onSelectRig;

  @override
  Widget build(BuildContext context) {
    final plan = recommendation.plan;
    final activeRig = recommendation.rigs[selectedRig];
    final enabledEffects = plan.effects.entries
        .where((entry) => entry.value)
        .map((entry) => entry.key.toUpperCase())
        .join(' • ');
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff39b9ef), Color(0xff19599e), Color(0xff071b47)],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: LostChrome.ice, width: 1.7),
        boxShadow: const [
          BoxShadow(color: Color(0x8829c7ff), blurRadius: 23, spreadRadius: 1),
          BoxShadow(
              color: Color(0x88000214), blurRadius: 18, offset: Offset(0, 10)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('✦  SIGNAL LOCKED — PICK A RIG',
              style: TextStyle(
                  color: LostChrome.lime,
                  fontSize: 12,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w900)),
          const SizedBox(height: 7),
          Text(plan.summary,
              style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w800, height: 1.25)),
          const SizedBox(height: 13),
          _AquaSignalChain(rig: activeRig),
          const SizedBox(height: 9),
          _AquaIntentRail(intent: plan.intent),
          const SizedBox(height: 7),
          Text(
            switch (recommendation.rankingProvider) {
              'tone_memory' => 'TONE MEMORY • YOUR CONFIRMED CACHED RIG',
              'jev' => 'JEV RANKING • CATALOG METADATA, NOT AUDIO ANALYSIS',
              _ =>
                'OPENAI FALLBACK • ${(recommendation.rankingNote ?? 'Jev unavailable or uncertain.').toUpperCase()}',
            },
            style: TextStyle(
              color: LostChrome.ice.withValues(alpha: .75),
              fontSize: 8,
              letterSpacing: .55,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 9),
          for (final (index, rig) in recommendation.rigs.indexed) ...[
            _AiRigChoice(
              index: index,
              rig: rig,
              selected: index == selectedRig,
              onTap: () => onSelectRig(index),
            ),
            if (index != recommendation.rigs.length - 1)
              const SizedBox(height: 7),
          ],
          const SizedBox(height: 8),
          Text(
            'ENABLING: ${enabledEffects.isEmpty ? 'NO OPTIONAL EFFECTS' : enabledEffects}',
            style: TextStyle(
              color: LostChrome.ice.withValues(alpha: .8),
              fontSize: 9,
              fontWeight: FontWeight.w800,
              letterSpacing: .5,
            ),
          ),
        ],
      ),
    );
  }
}

class _AquaSignalChain extends StatelessWidget {
  const _AquaSignalChain({required this.rig});

  final AiToneRig rig;

  @override
  Widget build(BuildContext context) {
    final cabLabel = switch (rig.cabinetMode) {
      'selected' => rig.cabinet?.name ?? 'IR CAB',
      'embedded' => 'CAB IN NAM',
      'not_found' => 'NO IR MATCH',
      _ => 'IR OFF',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: LostChrome.ice.withValues(alpha: .74), width: 1.4),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xdd124a88), Color(0xee071d4a)],
        ),
        boxShadow: const [BoxShadow(color: Color(0x333ddcff), blurRadius: 13)],
      ),
      child: Row(
        children: [
          _AquaSignalNode(
              icon: Icons.flash_on_rounded,
              label: 'DRIVE',
              name: rig.pedal?.name ?? 'CLEAN',
              color: LostChrome.electric),
          const _AquaSignalLink(),
          _AquaSignalNode(
              icon: Icons.speaker_rounded,
              label: 'NAM HEAD',
              name: rig.amp.name,
              color: LostChrome.ice),
          const _AquaSignalLink(),
          _AquaSignalNode(
              icon: Icons.graphic_eq_rounded,
              label: 'IR CAB',
              name: cabLabel,
              color: rig.cabinetMode == 'selected'
                  ? LostChrome.lime
                  : LostChrome.ice.withValues(alpha: .65)),
        ],
      ),
    );
  }
}

class _AquaSignalLink extends StatelessWidget {
  const _AquaSignalLink();

  @override
  Widget build(BuildContext context) => Expanded(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              height: 3,
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    LostChrome.electric,
                    LostChrome.lime,
                    LostChrome.electric
                  ],
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              color: const Color(0xff0c3674),
              child: const Icon(Icons.arrow_forward_rounded,
                  size: 19, color: LostChrome.electric),
            ),
          ],
        ),
      );
}

class _AquaSignalNode extends StatelessWidget {
  const _AquaSignalNode({
    required this.icon,
    required this.label,
    required this.name,
    required this.color,
  });

  final IconData icon;
  final String label;
  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 104,
        child: Column(
          children: [
            Container(
              width: 74,
              height: 74,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: color, width: 3),
                gradient: color == LostChrome.lime
                    ? const RadialGradient(
                        center: Alignment(-.3, -.35),
                        colors: [
                          Color(0xffe7ff8d),
                          Color(0xff72bc42),
                          Color(0xff1d5947)
                        ],
                      )
                    : const RadialGradient(
                        center: Alignment(-.3, -.35),
                        colors: [
                          Color(0xff67e6ff),
                          Color(0xff1872c1),
                          Color(0xff09275c)
                        ],
                      ),
                boxShadow: [
                  BoxShadow(color: color.withValues(alpha: .68), blurRadius: 16)
                ],
              ),
              child: Icon(icon, color: LostChrome.pearl, size: 34),
            ),
            const SizedBox(height: 6),
            Text(label,
                style: TextStyle(
                    color: color,
                    fontSize: 9,
                    letterSpacing: .55,
                    fontWeight: FontWeight.w900)),
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 9, fontWeight: FontWeight.w800)),
          ],
        ),
      );
}

class _AquaIntentRail extends StatelessWidget {
  const _AquaIntentRail({required this.intent});

  final Map<String, String> intent;

  @override
  Widget build(BuildContext context) {
    final values = [
      ('GAIN', intent['gain'] ?? 'CUSTOM'),
      ('FEEL', intent['tightness'] ?? 'BALANCED'),
      ('SPACE', intent['space'] ?? 'DRY'),
    ];
    return Row(
      children: [
        for (final (label, value) in values) ...[
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xff226cb1), Color(0xff113f82)],
                ),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: LostChrome.electric, width: 1.2),
                boxShadow: const [
                  BoxShadow(color: Color(0x3329c5ff), blurRadius: 7)
                ],
              ),
              child: Column(
                children: [
                  Text(label,
                      style: const TextStyle(
                          fontSize: 8,
                          fontWeight: FontWeight.w900,
                          letterSpacing: .7)),
                  const SizedBox(height: 2),
                  Text(value.toUpperCase(),
                      style: const TextStyle(
                          color: LostChrome.lime,
                          fontSize: 10,
                          fontWeight: FontWeight.w900)),
                ],
              ),
            ),
          ),
          if (label != values.last.$1) const SizedBox(width: 5),
        ],
      ],
    );
  }
}

class _AiRigChoice extends StatelessWidget {
  const _AiRigChoice({
    required this.index,
    required this.rig,
    required this.selected,
    required this.onTap,
  });

  final int index;
  final AiToneRig rig;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        button: true,
        label: 'Rig ${index + 1}: ${rig.label}',
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              gradient: selected
                  ? const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xff43c7f7), Color(0xff207fc4)],
                    )
                  : const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xff154f91), Color(0xff0a2c62)],
                    ),
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: selected
                    ? LostChrome.lime
                    : LostChrome.ice.withValues(alpha: .38),
                width: selected ? 2 : 1,
              ),
              boxShadow: selected
                  ? const [BoxShadow(color: Color(0x6634c9ff), blurRadius: 13)]
                  : null,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color: selected ? LostChrome.lime : LostChrome.ice,
                  size: 23,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('RIG ${index + 1} • ${rig.label.toUpperCase()}',
                          style: const TextStyle(
                              fontSize: 11,
                              letterSpacing: .75,
                              fontWeight: FontWeight.w900)),
                      const SizedBox(height: 2),
                      Text(
                        '${rig.pedal?.name ?? 'NO DRIVE NAM'}  →  ${rig.amp.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: LostChrome.pearl,
                            fontSize: 15,
                            fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(rig.rationale,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11,
                              color: LostChrome.ice.withValues(alpha: .78))),
                      const SizedBox(height: 2),
                      Text(
                        switch (rig.cabinetMode) {
                          'selected' =>
                            'IR CAB: ${rig.cabinet?.name ?? 'SELECTED'}',
                          'embedded' => 'CAB: INCLUDED IN AMP NAM',
                          'not_found' => 'IR CAB: NO MATCH FOUND',
                          _ => 'IR CAB: MANUAL / OFF',
                        },
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: rig.cabinetMode == 'selected'
                              ? LostChrome.lime
                              : LostChrome.ice.withValues(alpha: .72),
                          fontSize: 9,
                          letterSpacing: .45,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      if (rig.rankingConfidence != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'JEV CONFIDENCE: ${rig.confidenceLabel} '
                          '• ${(rig.rankingConfidence! * 100).round()}%',
                          style: TextStyle(
                            color: rig.rankingConfidence! >= .8
                                ? LostChrome.lime
                                : LostChrome.ice.withValues(alpha: .8),
                            fontSize: 9,
                            letterSpacing: .55,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.connected});

  final bool connected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: connected ? LostChrome.lime : LostChrome.ice,
        boxShadow: [
          BoxShadow(
            color: connected ? LostChrome.lime : LostChrome.ice,
            blurRadius: 8,
          ),
        ],
      ),
    );
  }
}

class _UtilityDeck extends StatefulWidget {
  const _UtilityDeck({
    required this.meters,
    required this.onOpenRiffVault,
    this.controls,
    this.onCloseControls,
    this.controlsFraction,
    this.onControlsDrag,
    this.onControlsDragEnd,
  });

  final ValueListenable<MeterSnapshot> meters;
  final VoidCallback onOpenRiffVault;

  /// The selected pedal's (title, icon, controls): shown where the input
  /// scope is; null shows the scope.
  /// The 4th field: the panel draws its own rail layout (no window chrome).
  final (String, IconData, Widget, bool)? controls;
  final VoidCallback? onCloseControls;

  /// Share of the width for the left panel, set with the grab bar; null
  /// makes the fish tank square.
  final double? controlsFraction;
  final ValueChanged<double?>? onControlsDrag;
  final VoidCallback? onControlsDragEnd;

  @override
  State<_UtilityDeck> createState() => _UtilityDeckState();
}

class _UtilityDeckState extends State<_UtilityDeck> {
  static const _historyLength = 88;
  late final List<double> _inputHistory;
  late final List<double> _outputHistory;
  late double _lastInputDb;
  late double _lastOutputDb;
  var _historyRevision = 0;
  bool _visualsActive = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visualsActive = TickerMode.valuesOf(context).enabled;
  }

  @override
  void initState() {
    super.initState();
    _inputHistory = List<double>.filled(_historyLength, 0, growable: true);
    _outputHistory = List<double>.filled(_historyLength, 0, growable: true);
    _lastInputDb = widget.meters.value.inputDb;
    _lastOutputDb = widget.meters.value.outputDb;
    _appendSnapshot(widget.meters.value);
    widget.meters.addListener(_onMeters);
  }

  @override
  void didUpdateWidget(covariant _UtilityDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.meters != widget.meters) {
      oldWidget.meters.removeListener(_onMeters);
      widget.meters.addListener(_onMeters);
    }
  }

  @override
  void dispose() {
    widget.meters.removeListener(_onMeters);
    super.dispose();
  }

  // The scope's painter listens for itself; nothing else rebuilds.
  void _onMeters() {
    if (!_visualsActive) return;
    final snapshot = widget.meters.value;
    if (snapshot.inputDb != _lastInputDb ||
        snapshot.outputDb != _lastOutputDb) {
      _appendSnapshot(snapshot);
    }
  }

  double _level(double db) => ((db.clamp(-60, 0) + 60) / 60).toDouble();

  void _appendSnapshot(MeterSnapshot snapshot) {
    _lastInputDb = snapshot.inputDb;
    _lastOutputDb = snapshot.outputDb;
    _inputHistory
      ..removeAt(0)
      ..add(_level(snapshot.inputDb));
    _outputHistory
      ..removeAt(0)
      ..add(_level(snapshot.outputDb));
    _historyRevision++;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final fraction = widget.controlsFraction ??
          // Square, but never narrower than its labels need.
          ((box.maxWidth - 14 - math.max(box.maxHeight, 240.0)) /
                  (box.maxWidth - 14))
              .clamp(.3, .8)
              .toDouble();
      final left = (box.maxWidth - 14) * fraction;
      final controls = widget.controls;
      return Row(
        children: [
          SizedBox(
            width: left,
            child: controls == null
                ? _scope()
                : controls.$4
                    ? controls.$3
                    : _ChromeUtilityPanel(
                        key: const ValueKey('deck-controls'),
                        title: controls.$1,
                        detail: 'CONTROLS',
                        icon: controls.$2,
                        accent: LostChrome.electric,
                        action: IconButton(
                          tooltip: 'Close (show the input scope)',
                          onPressed: widget.onCloseControls,
                          constraints: const BoxConstraints.tightFor(
                              width: 25, height: 25),
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.close, size: 16),
                        ),
                        // Pedal panels were laid out for a window; in a short
                        // deck they keep that height and scroll.
                        child: LayoutBuilder(
                          builder: (context, panel) => panel.maxHeight >= 330
                              ? controls.$3
                              : SingleChildScrollView(
                                  child:
                                      SizedBox(height: 330, child: controls.$3),
                                ),
                        ),
                      ),
          ),
          GrabBar(
            key: const ValueKey('deck-grab'),
            vertical: true,
            fraction: fraction,
            extent: box.maxWidth - 14,
            onChanged: (value) => widget.onControlsDrag?.call(value),
            onEnd: () => widget.onControlsDragEnd?.call(),
            onReset: () {
              widget.onControlsDrag?.call(null);
              widget.onControlsDragEnd?.call();
            },
          ),
          Expanded(
              child: KeyedSubtree(
                  key: const ValueKey('deck-tank'),
                  // AERO_NO_FISH=1 swaps the aquarium for a plain panel
                  // (for measuring what the fish cost, or to turn them off).
                  child: Platform.environment['AERO_NO_FISH'] == '1'
                      ? DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xff0a2350),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: const Color(0xff3f7fb8)),
                          ),
                        )
                      : _AeroLagoonTank(pace: widget.meters))),
        ],
      );
    });
  }

  Widget _scope() {
    return _ChromeUtilityPanel(
      title: 'INPUT SCOPE',
      detail: 'LIVE // PRE NAM',
      icon: Icons.graphic_eq,
      accent: LostChrome.electric,
      action: IconButton(
        tooltip: 'Riff Vault',
        onPressed: widget.onOpenRiffVault,
        constraints: const BoxConstraints.tightFor(width: 25, height: 25),
        padding: EdgeInsets.zero,
        icon: const Icon(Icons.bookmark_added_outlined, size: 16),
      ),
      child: RepaintBoundary(
        child: VisualValueListenableBuilder(
          valueListenable: widget.meters,
          builder: (context, meters, _) => CustomPaint(
            painter: _AudioScopePainter(
              inputHistory: _inputHistory,
              outputHistory: _outputHistory,
              clipped: meters.clipped,
              revision: _historyRevision,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

class _ChromeUtilityPanel extends StatelessWidget {
  const _ChromeUtilityPanel({
    super.key,
    required this.title,
    required this.detail,
    required this.icon,
    required this.accent,
    required this.child,
    this.action,
  });

  final String title;
  final String detail;
  final IconData icon;
  final Color accent;
  final Widget child;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            const Color(0xe6113a72),
            const Color(0xe608214c),
            accent.withValues(alpha: .24),
          ],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: LostChrome.ice.withValues(alpha: .8)),
        boxShadow: [
          BoxShadow(color: accent.withValues(alpha: .3), blurRadius: 13),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 13, color: accent),
                const SizedBox(width: 5),
                Text(title,
                    style: const TextStyle(
                      fontSize: 10,
                      letterSpacing: 1.1,
                      fontWeight: FontWeight.w900,
                      color: LostChrome.pearl,
                    )),
                const Spacer(),
                if (action != null) action!,
                if (action != null) const SizedBox(width: 3),
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: accent, blurRadius: 6)],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(detail,
                style: TextStyle(
                    color: LostChrome.pearl.withValues(alpha: .9),
                    fontWeight: FontWeight.w700,
                    letterSpacing: .8,
                    fontSize: 8.5)),
            const SizedBox(height: 4),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

enum _CyberFishShape { glider, prism, byte }

/// Test-only access to the decorative tank and its raster request counts.
@visibleForTesting
@visibleForTesting
class LagoonTestHarness extends StatelessWidget {
  const LagoonTestHarness({this.pace, super.key});

  static ValueChanged<String>? onRasterEvent;
  final Listenable? pace;

  @override
  Widget build(BuildContext context) => _AeroLagoonTank(pace: pace);
}

enum _FishPace { steady, coast, dart, pulse }

class _LagoonFish {
  const _LagoonFish({
    required this.shape,
    required this.color,
    required this.fromLeft,
    required this.lane,
    required this.delay,
    required this.travel,
    required this.scale,
    required this.swimAmplitude,
    required this.swimCycles,
    required this.swimPhase,
    required this.tailBeats,
    required this.pace,
  });

  final _CyberFishShape shape;
  final Color color;
  final bool fromLeft;
  final double lane;
  final double delay;
  final double travel;
  final double scale;
  final double swimAmplitude;
  final double swimCycles;
  final double swimPhase;
  final double tailBeats;
  final _FishPace pace;
}

class _AeroLagoonTank extends StatefulWidget {
  const _AeroLagoonTank({this.pace});

  /// Ticks that already cause a frame (the meters). While they arrive,
  /// new fish frames are shown in those frames instead of adding frames
  /// of their own: every Flutter frame redraws the whole window, so that
  /// is most of what the aquarium costs.
  final Listenable? pace;

  @override
  State<_AeroLagoonTank> createState() => _AeroLagoonTankState();
}

class _AeroLagoonTankState extends State<_AeroLagoonTank>
    with WidgetsBindingObserver {
  static const _pixelWidth = 6.0;
  static const _pixelHeight = 3.0;
  static const _refreshInterval = Duration(milliseconds: 83);

  final _random = math.Random();
  final Stopwatch _clock = Stopwatch();
  late List<_LagoonFish> _fish;
  ui.Image? _pixelFrame;
  ui.Image? _background;
  Size? _backgroundSize;
  Size? _rasterSize;
  Timer? _rasterTimer;
  bool _isRasterizing = false;
  bool _tickerEnabled = false;
  bool _animationsDisabled = false;
  bool _appResumed = true;
  int _generation = 0;
  int _fishCycle = 0;

  /// A finished frame waiting for the next pace tick.
  ui.Image? _readyFrame;
  Timer? _presentTimer;
  final Stopwatch _sincePace = Stopwatch();

  /// The pace source ticked recently, so its next tick is coming.
  bool get _paced =>
      widget.pace != null &&
      _sincePace.isRunning &&
      _sincePace.elapsedMilliseconds < 250;

  void _onPace() {
    _sincePace
      ..reset()
      ..start();
    final ready = _readyFrame;
    if (ready != null && _visible) _present(ready);
  }

  /// Shows [frame] (in the frame the caller is part of, if any) and starts
  /// rendering the next one.
  void _present(ui.Image frame) {
    _readyFrame = null;
    _presentTimer?.cancel();
    _presentTimer = null;
    if (!mounted) {
      frame.dispose();
      return;
    }
    LagoonTestHarness.onRasterEvent?.call('present');
    final previousFrame = _pixelFrame;
    setState(() => _pixelFrame = frame);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => previousFrame?.dispose(),
    );
    if (_animated) _schedulePixelFrame();
  }

  bool get _visible => _tickerEnabled && _appResumed;
  bool get _animated => _visible && !_animationsDisabled;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.pace?.addListener(_onPace);
    _appResumed = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _fish = _spawnFish();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final animationsDisabled = MediaQuery.disableAnimationsOf(context);
    if (_tickerEnabled != tickerEnabled ||
        _animationsDisabled != animationsDisabled) {
      _tickerEnabled = tickerEnabled;
      _animationsDisabled = animationsDisabled;
      _updateActivity();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    _updateActivity();
  }

  void _updateActivity() {
    _generation++;
    _rasterTimer?.cancel();
    _rasterTimer = null;
    if (_animated) {
      _clock.start();
    } else {
      _clock.stop();
    }
    if (_visible) _schedulePixelFrame();
  }

  List<_LagoonFish> _spawnFish() {
    const colors = [Color(0xff2bbdff), Color(0xffff5c70), Color(0xffff963d)];
    final count = 1 + _random.nextInt(2);
    final paceOffset = _random.nextInt(_FishPace.values.length);
    return List.generate(
      count,
      (index) => _LagoonFish(
        shape: _CyberFishShape
            .values[_random.nextInt(_CyberFishShape.values.length)],
        color: colors[_random.nextInt(colors.length)],
        fromLeft: _random.nextBool(),
        lane: .23 + _random.nextDouble() * .48,
        // Every fish finishes offscreen before the next scene is seeded.
        // That keeps the handoff invisible even on a slow display.
        delay: index == 0 ? 0 : .13 + _random.nextDouble() * .12,
        travel: .45 + _random.nextDouble() * .10,
        scale: .72 + _random.nextDouble() * .25,
        // These variations create a mix of slow arcs, tighter figure-eight
        // passes, and differently paced body language without ever reversing
        // a fish's forward travel.
        swimAmplitude: 5 + _random.nextDouble() * 8,
        swimCycles: 1.05 + _random.nextDouble() * 1.15,
        swimPhase: _random.nextDouble() * math.pi * 2,
        tailBeats: 3.5 + _random.nextDouble() * 3.5,
        // Cycle through a shuffled set for each pass, rather than giving
        // every fish the same "slow-fast-slow" easing curve.
        pace: _FishPace.values[(paceOffset + index) % _FishPace.values.length],
      ),
    );
  }

  @override
  void didUpdateWidget(covariant _AeroLagoonTank oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pace != widget.pace) {
      oldWidget.pace?.removeListener(_onPace);
      widget.pace?.addListener(_onPace);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.pace?.removeListener(_onPace);
    _generation++;
    _rasterTimer?.cancel();
    _presentTimer?.cancel();
    _readyFrame?.dispose();
    _pixelFrame?.dispose();
    _background?.dispose();
    super.dispose();
  }

  void _setRasterSize(Size size) {
    if (!size.width.isFinite || !size.height.isFinite || size.isEmpty) return;
    if (_rasterSize == size) return;
    _rasterSize = size;
    _generation++;
    WidgetsBinding.instance.addPostFrameCallback((_) => _schedulePixelFrame());
  }

  void _schedulePixelFrame() {
    if (!mounted ||
        !_visible ||
        _isRasterizing ||
        _rasterSize == null ||
        _rasterTimer != null) {
      return;
    }
    _rasterTimer = Timer(Duration.zero, () {
      _rasterTimer = null;
      _rasterizeLagoon();
    });
  }

  Future<void> _rasterizeLagoon() async {
    final size = _rasterSize;
    if (!mounted || !_visible || _isRasterizing || size == null) return;
    _isRasterizing = true;
    LagoonTestHarness.onRasterEvent?.call('frame');
    final generation = _generation;
    final started = Stopwatch()..start();
    var failed = false;
    final sampleWidth = math.max(1, (size.width / _pixelWidth).ceil());
    final sampleHeight = math.max(1, (size.height / _pixelHeight).ceil());
    try {
      if (_background == null || _backgroundSize != size) {
        LagoonTestHarness.onRasterEvent?.call('background');
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder)
          ..scale(1 / _pixelWidth, 1 / _pixelHeight);
        _AeroLagoonPainter.paintBackground(canvas, size);
        final picture = recorder.endRecording();
        ui.Image background;
        try {
          background = await picture.toImage(sampleWidth, sampleHeight);
        } finally {
          picture.dispose();
        }
        if (!mounted || !_visible || generation != _generation) {
          background.dispose();
          return;
        }
        _background?.dispose();
        _background = background;
        _backgroundSize = size;
      }
      final elapsed = _clock.elapsedMilliseconds;
      final cycle = elapsed ~/ 12000;
      if (cycle != _fishCycle) {
        _fishCycle = cycle;
        _fish = _spawnFish();
      }
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImage(_background!, Offset.zero, Paint());
      canvas.scale(1 / _pixelWidth, 1 / _pixelHeight);
      _AeroLagoonPainter(
        progress: AlwaysStoppedAnimation((elapsed % 12000) / 12000),
        fish: _fish,
      ).paintForeground(canvas, size);
      final picture = recorder.endRecording();
      ui.Image nextFrame;
      try {
        nextFrame = await picture.toImage(sampleWidth, sampleHeight);
      } finally {
        picture.dispose();
      }
      if (!mounted || !_visible || generation != _generation) {
        nextFrame.dispose();
        return;
      }
      if (_paced && _pixelFrame != null) {
        // Shown with the next meter frame; if none comes, shortly anyway.
        _readyFrame?.dispose();
        _readyFrame = nextFrame;
        _presentTimer?.cancel();
        _presentTimer = Timer(const Duration(milliseconds: 150), () {
          _presentTimer = null;
          final ready = _readyFrame;
          if (ready != null) _present(ready);
        });
        return;
      }
      LagoonTestHarness.onRasterEvent?.call('present');
      final previousFrame = _pixelFrame;
      setState(() => _pixelFrame = nextFrame);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => previousFrame?.dispose(),
      );
    } catch (error, stack) {
      failed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'aero lagoon',
        ),
      );
      return;
    } finally {
      _isRasterizing = false;
      if (mounted && _visible && generation != _generation) {
        _schedulePixelFrame();
      } else if (!failed &&
          mounted &&
          _animated &&
          generation == _generation &&
          _readyFrame == null) {
        final remaining = _refreshInterval - started.elapsed;
        _rasterTimer = Timer(
          remaining > Duration.zero ? remaining : Duration.zero,
          () {
            _rasterTimer = null;
            _rasterizeLagoon();
          },
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _setRasterSize(constraints.biggest);
        return RepaintBoundary(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: LostChrome.ice.withValues(alpha: .9)),
                borderRadius: BorderRadius.circular(14),
                boxShadow: const [
                  BoxShadow(color: Color(0x8029b9ff), blurRadius: 15),
                ],
              ),
              child: Stack(
                children: [
                  RepaintBoundary(
                    child: CustomPaint(
                      painter: _pixelFrame == null
                          ? _AeroLagoonPainter(
                              progress: const AlwaysStoppedAnimation(0),
                              fish: _fish,
                            )
                          : _PixelatedLagoonFramePainter(_pixelFrame!),
                      child: const SizedBox.expand(),
                    ),
                  ),
                  IgnorePointer(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xaa073b7e),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(color: LostChrome.ice),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.waves,
                                  size: 11,
                                  color: LostChrome.pearl,
                                ),
                                SizedBox(width: 4),
                                Text(
                                  'AERO LAGOON',
                                  style: TextStyle(
                                    color: LostChrome.pearl,
                                    fontSize: 9,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: .9,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          const _LagoonStatus(),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LagoonStatus extends StatelessWidget {
  const _LagoonStatus();

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xaa073b7e),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: LostChrome.ice.withValues(alpha: .8)),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, color: LostChrome.lime, size: 7),
            SizedBox(width: 3),
            Text('AQUA',
                style: TextStyle(
                  color: LostChrome.pearl,
                  fontSize: 8,
                  letterSpacing: .7,
                  fontWeight: FontWeight.w900,
                )),
          ],
        ),
      );
}

/// Enlarges a low-resolution screenshot with nearest-neighbour sampling.
/// Every visible cell is therefore a real 6 × 3 display pixel, not a grid
/// placed on top of normal vector artwork.
class _PixelatedLagoonFramePainter extends CustomPainter {
  const _PixelatedLagoonFramePainter(this.frame);

  final ui.Image frame;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      frame,
      Rect.fromLTWH(0, 0, frame.width.toDouble(), frame.height.toDouble()),
      Offset.zero & size,
      Paint()
        ..filterQuality = FilterQuality.none
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(covariant _PixelatedLagoonFramePainter oldDelegate) =>
      frame != oldDelegate.frame;
}

class _AeroLagoonPainter extends CustomPainter {
  const _AeroLagoonPainter({required this.progress, required this.fish})
      : super(repaint: progress);

  final Animation<double> progress;
  final List<_LagoonFish> fish;

  @override
  void paint(Canvas canvas, Size size) {
    _paintBackground(canvas, size);
    paintForeground(canvas, size);
  }

  static void paintBackground(Canvas canvas, Size size) {
    const _AeroLagoonPainter(
      progress: AlwaysStoppedAnimation(0),
      fish: [],
    )._paintBackground(canvas, size);
  }

  void _paintBackground(Canvas canvas, Size size) {
    // Keep almost the entire window usable as water, with only a thin sky
    // band above the waterline.
    final waterTop = size.height * .10;
    final sky = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xff79ddff), Color(0xffd9f9ff)],
      ).createShader(Offset.zero & Size(size.width, waterTop));
    canvas.drawRect(Offset.zero & size, sky);

    _cloud(canvas, Offset(size.width * .18, size.height * .16), 1);
    _cloud(canvas, Offset(size.width * .77, size.height * .25), .62);

    final water = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xbb8ce9ff), Color(0xdd1caee0), Color(0xee0870b8)],
      ).createShader(Rect.fromLTWH(0, waterTop, size.width, size.height));
    canvas.drawRect(Rect.fromLTWH(0, waterTop, size.width, size.height), water);
    // Keep the field rooted in the bottom forty percent of the aquarium,
    // like a bright old Windows landscape behind the swimming area.
    _hill(canvas, size, .76, const Color(0xffa8ee62), size.height * .55,
        size.height);
    _hill(canvas, size, .32, const Color(0xff4fc34c), size.height * .66,
        size.height);
    _plants(canvas, size);
    _waterLines(canvas, size, waterTop);
  }

  void paintForeground(Canvas canvas, Size size) {
    final waterTop = size.height * .10;
    _bubbles(canvas, size, waterTop, progress.value);
    for (final swimmer in fish) {
      _drawFish(canvas, size, waterTop, swimmer, progress.value);
    }
    final shine = Paint()
      ..shader = LinearGradient(
        colors: [Colors.white.withValues(alpha: .42), Colors.transparent],
      ).createShader(Rect.fromLTWH(0, 0, size.width * .22, size.height));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height), shine);
  }

  void _cloud(Canvas canvas, Offset center, double scale) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: .72)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
    canvas.drawOval(
        Rect.fromCenter(center: center, width: 48 * scale, height: 14 * scale),
        paint);
    canvas.drawCircle(
        center + Offset(4 * scale, -7 * scale), 10 * scale, paint);
    canvas.drawCircle(
        center + Offset(-11 * scale, -4 * scale), 7 * scale, paint);
  }

  void _hill(
    Canvas canvas,
    Size size,
    double center,
    Color color,
    double top,
    double bottom,
  ) {
    final path = Path()
      ..moveTo(-size.width * .2, bottom)
      ..quadraticBezierTo(size.width * center, top, size.width * 1.2, bottom)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  void _plants(Canvas canvas, Size size) {
    final vinePaint = Paint()
      ..color = const Color(0xff287e46)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    final leafPaint = Paint()..color = const Color(0xff70d95a);
    for (final vine in [(.10, .25), (.82, .20), (.92, .34)]) {
      final x = size.width * vine.$1;
      final end = size.height * vine.$2;
      final path = Path()
        ..moveTo(x, -4)
        ..cubicTo(x - 10, end * .26, x + 13, end * .6, x - 3, end);
      canvas.drawPath(path, vinePaint);
      _leaf(canvas, Offset(x + 3, end * .56), -0.5, leafPaint);
      _leaf(canvas, Offset(x - 4, end * .78), 0.55, leafPaint);
    }

    final stemPaint = Paint()
      ..color = const Color(0xff1d874f)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final plant in [(.16, .77), (.58, .82), (.89, .72)]) {
      final root = Offset(size.width * plant.$1, size.height + 2);
      final tip = Offset(size.width * plant.$1 + 4, size.height * plant.$2);
      final stem = Path()
        ..moveTo(root.dx, root.dy)
        ..quadraticBezierTo(root.dx - 10, tip.dy + 15, tip.dx, tip.dy);
      canvas.drawPath(stem, stemPaint);
      _leaf(canvas, Offset(root.dx - 5, tip.dy + 16), -1.05, leafPaint);
      _leaf(canvas, Offset(root.dx + 4, tip.dy + 9), .65, leafPaint);
      _leaf(canvas, tip, -0.25, leafPaint);
    }
  }

  void _leaf(Canvas canvas, Offset center, double angle, Paint paint) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(angle);
    canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: 11, height: 5), paint);
    canvas.restore();
  }

  void _waterLines(Canvas canvas, Size size, double waterTop) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: .3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (var line = 0; line < 5; line++) {
      final y = waterTop + 7 + line * 12;
      final path = Path()..moveTo(0, y);
      for (var x = 0.0; x <= size.width; x += 10) {
        path.lineTo(x, y + math.sin(x * .09 + line) * 1.5);
      }
      canvas.drawPath(path, paint);
    }
  }

  void _bubbles(Canvas canvas, Size size, double waterTop, double time) {
    const bubbles = [
      (0.13, 4.7, 9.0),
      (0.31, 6.2, 6.0),
      (0.68, 5.4, 11.0),
      (0.85, 7.1, 7.0),
    ];
    for (final bubble in bubbles) {
      // The phase is exactly the same at t=0 and t=1, so controller loops
      // do not create a visible bubble jump.
      final travel = (time + bubble.$1) % 1;
      final radius = bubble.$3 / 2;
      final opacity = math.sin(travel * math.pi).clamp(0.0, 1.0);
      final center = Offset(
        size.width * bubble.$1 + math.sin(travel * math.pi * 2) * 5,
        size.height + radius - travel * (size.height - waterTop + radius * 2),
      );
      final fill = Paint()
        ..shader = RadialGradient(colors: [
          Colors.white.withValues(alpha: .8 * opacity),
          const Color(0xff6ee4ff).withValues(alpha: .34 * opacity),
          const Color(0xff126da8).withValues(alpha: .12 * opacity),
        ]).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, fill);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..color = LostChrome.pearl.withValues(alpha: .8 * opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = .8,
      );
    }
  }

  void _drawFish(
    Canvas canvas,
    Size size,
    double waterTop,
    _LagoonFish swimmer,
    double time,
  ) {
    final phase = (time - swimmer.delay) / swimmer.travel;
    if (phase < 0 || phase > 1) return;
    final position = _swimPosition(size, waterTop, swimmer, phase);
    // Sample the curve just ahead and behind the fish so its nose always
    // leads the route it is actually taking. The horizontal direction stays
    // monotonic; the curve only supplies a gentle pitch into each turn.
    final before =
        _swimPosition(size, waterTop, swimmer, math.max(0, phase - .015));
    final after =
        _swimPosition(size, waterTop, swimmer, math.min(1, phase + .015));
    final path = after - before;
    final pathPitch = math.atan2(path.dy, path.dx.abs()).clamp(-.42, .42);
    canvas.save();
    canvas.translate(position.dx, position.dy);
    // Artwork faces left by default. Rotate first, then flip only for a
    // left-to-right pass, so the eye/nose always faces forward.
    canvas.rotate(swimmer.fromLeft ? pathPitch : -pathPitch);
    if (swimmer.fromLeft) canvas.scale(-1, 1);
    canvas.scale(swimmer.scale);
    _fishBody(
      canvas,
      swimmer.shape,
      swimmer.color,
      phase * swimmer.tailBeats + swimmer.swimPhase / (math.pi * 2),
    );
    canvas.restore();
  }

  Offset _swimPosition(
    Size size,
    double waterTop,
    _LagoonFish swimmer,
    double phase,
  ) {
    final travel = switch (swimmer.pace) {
      // A calm, constant cruise gives the scene a needed visual baseline.
      _FishPace.steady => phase,
      // A quick entry that settles into a leisurely pass.
      _FishPace.coast => Curves.easeOutCubic.transform(phase),
      // A slow approach that turns into a late, decisive dart.
      _FishPace.dart => Curves.easeInCubic.transform(phase),
      // Small, strictly forward speed pulses: derivative stays positive, so
      // the fish never looks as though it reverses direction.
      _FishPace.pulse => phase + math.sin(phase * math.pi * 4) * .035,
    };
    final x = swimmer.fromLeft
        ? -48 + (size.width + 96) * travel
        : size.width + 48 - (size.width + 96) * travel;
    final wave = phase * swimmer.swimCycles * math.pi * 2 + swimmer.swimPhase;
    final y = waterTop +
        (size.height - waterTop) * swimmer.lane +
        math.sin(wave) * swimmer.swimAmplitude +
        math.sin(wave * 2 + .9) * swimmer.swimAmplitude * .28;
    return Offset(x, y);
  }

  void _fishBody(
      Canvas canvas, _CyberFishShape shape, Color color, double swimTime) {
    final light = Color.lerp(color, Colors.white, .58)!;
    final dark = Color.lerp(color, const Color(0xff062766), .55)!;
    final body = switch (shape) {
      _CyberFishShape.glider => Path()
        ..moveTo(-35, 0)
        ..quadraticBezierTo(-23, -20, 19, -17)
        ..quadraticBezierTo(34, -9, 38, 0)
        ..quadraticBezierTo(31, 15, 18, 18)
        ..quadraticBezierTo(-22, 19, -35, 0)
        ..close(),
      _CyberFishShape.prism => Path()
        ..moveTo(-37, 0)
        ..lineTo(-23, -16)
        ..lineTo(20, -18)
        ..lineTo(38, 0)
        ..lineTo(20, 18)
        ..lineTo(-23, 16)
        ..close(),
      _CyberFishShape.byte => Path()
        ..moveTo(-38, 0)
        ..lineTo(-22, -14)
        ..lineTo(22, -14)
        ..lineTo(38, 0)
        ..lineTo(22, 14)
        ..lineTo(-22, 14)
        ..close(),
    };
    final bounds = body.getBounds();
    final paint = Paint()
      ..shader =
          LinearGradient(colors: [light, color, dark]).createShader(bounds);
    canvas.drawPath(body, paint);
    canvas.drawPath(
      body,
      Paint()
        ..color = LostChrome.pearl
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    final tailWag = math.sin(swimTime * math.pi * 2) * 5;
    final tail = Path()
      ..moveTo(31, 0)
      ..lineTo(50, -13 + tailWag)
      ..lineTo(44, 0)
      ..lineTo(50, 13 - tailWag)
      ..close();
    canvas.drawPath(tail, Paint()..color = color);
    canvas.drawPath(
      tail,
      Paint()
        ..color = LostChrome.ice
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    final finLift = math.sin(swimTime * math.pi * 2 + .8) * 3;
    final fin = Path()
      ..moveTo(-2, -13)
      ..lineTo(8, -28 + finLift)
      ..lineTo(17, -13)
      ..close();
    canvas.drawPath(fin, Paint()..color = dark);
    if (shape == _CyberFishShape.prism) {
      for (final x in [-12.0, 4.0, 18.0]) {
        canvas.drawLine(
          Offset(x, -13),
          Offset(x + 8, 13),
          Paint()
            ..color = LostChrome.pearl.withValues(alpha: .55)
            ..strokeWidth = 1.3,
        );
      }
    } else if (shape == _CyberFishShape.byte) {
      canvas.drawLine(
        const Offset(-10, -7),
        const Offset(22, -7),
        Paint()
          ..color = LostChrome.pearl.withValues(alpha: .62)
          ..strokeWidth = 1.2,
      );
      canvas.drawLine(
        const Offset(-10, 1),
        const Offset(24, 1),
        Paint()
          ..color = LostChrome.pearl.withValues(alpha: .45)
          ..strokeWidth = 1.2,
      );
    }
    canvas.drawCircle(
        const Offset(-20, -5), 5, Paint()..color = const Color(0xff062766));
    canvas.drawCircle(
        const Offset(-20, -5), 2.1, Paint()..color = LostChrome.lime);
  }

  @override
  bool shouldRepaint(covariant _AeroLagoonPainter oldDelegate) =>
      fish != oldDelegate.fish;
}

class _AudioScopePainter extends CustomPainter {
  const _AudioScopePainter({
    required this.inputHistory,
    required this.outputHistory,
    required this.clipped,
    required this.revision,
  });

  final List<double> inputHistory;
  final List<double> outputHistory;
  final bool clipped;
  final int revision;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds);

    final laneFill = Paint()
      ..color = LostChrome.electric.withValues(alpha: .035);
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * .08, size.width, size.height * .34),
      laneFill,
    );
    laneFill.color = LostChrome.lime.withValues(alpha: .025);
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * .58, size.width, size.height * .34),
      laneFill,
    );
    final grid = Paint()
      ..color = LostChrome.ice.withValues(alpha: .13)
      ..strokeWidth = 1;
    for (var column = 1; column < 6; column++) {
      final x = size.width * column / 6;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var row = 1; row < 3; row++) {
      final y = size.height * row / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final centerLine = Paint()
      ..color = LostChrome.ice.withValues(alpha: .22)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height * .27),
        Offset(size.width, size.height * .27), centerLine);
    canvas.drawLine(Offset(0, size.height * .73),
        Offset(size.width, size.height * .73), centerLine);

    // New samples arrive on the right and travel left through a fixed frame.
    // The fixed lane height makes the scope legible even when a strong signal
    // arrives; energy changes glow and the trace position, never panel height.
    _trace(
      canvas,
      size,
      inputHistory,
      size.height * .27,
      LostChrome.electric,
      0,
    );
    _trace(
      canvas,
      size,
      outputHistory,
      size.height * .73,
      clipped ? const Color(0xffff6c8c) : LostChrome.lime,
      1,
    );
    _scanMarker(canvas, size);
    canvas.restore();
  }

  void _trace(
    Canvas canvas,
    Size size,
    List<double> history,
    double center,
    Color color,
    int lane,
  ) {
    if (history.isEmpty) return;
    final path = Path();
    final availableHeight = size.height * .17;
    var peak = 0.0;
    Offset? peakPoint;
    for (var index = 0; index < history.length; index++) {
      final progress = index / (history.length - 1);
      final x = size.width * progress;
      final level = history[index].clamp(0.0, 1.0);
      // A restrained carrier gives the level history the recognizable motion of
      // a scope without inventing an audio waveform we do not receive.
      final carrier =
          math.sin((index * .57) + lane * 1.8) * (2.5 + level * 4.5);
      final y = center - (level - .5) * availableHeight + carrier;
      if (index == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
      if (level >= peak) {
        peak = level;
        peakPoint = Offset(x, y);
      }
    }
    final glow = Paint()
      ..color = color.withValues(alpha: .18 + peak * .28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.5
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
    canvas.drawPath(path, glow);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.55;
    canvas.drawPath(path, line);
    if (peakPoint != null && peak > .22) {
      final bloom = Paint()
        ..color = color.withValues(alpha: .20 + peak * .3)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      canvas.drawCircle(peakPoint, 5 + peak * 3, bloom);
      canvas.drawCircle(peakPoint, 1.9, Paint()..color = color);
    }
  }

  void _scanMarker(Canvas canvas, Size size) {
    final x = size.width - 3;
    final sweep = Paint()
      ..shader = LinearGradient(
        colors: [
          LostChrome.electric.withValues(alpha: 0),
          LostChrome.electric.withValues(alpha: .6),
          LostChrome.ice.withValues(alpha: .9),
        ],
      ).createShader(Rect.fromLTWH(size.width - 24, 0, 24, size.height))
      ..strokeWidth = 1.2;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), sweep);
  }

  @override
  bool shouldRepaint(covariant _AudioScopePainter oldDelegate) =>
      revision != oldDelegate.revision || clipped != oldDelegate.clipped;
}

class MeterStrip extends StatelessWidget {
  const MeterStrip({super.key, required this.snapshot});

  final MeterSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final active = snapshot.audioStatus == 'running';
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final levels = Row(
      children: [
        Expanded(
          child: _LevelMeter(label: 'IN', db: snapshot.inputDb),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _LevelMeter(
            label: 'OUT',
            db: snapshot.outputDb,
            clipped: snapshot.clipped,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 2,
          child: Tooltip(
            message: snapshot.audioError ??
                'Audio deadline usage, not total computer CPU. Worst: ${snapshot.worstCpuPercent.round()}%. Missed deadlines: ${snapshot.deadlineMisses}.'
                    '${active && snapshot.audioRealtimePriority <= 0 ? ' Realtime is off. Grant rtprio (systemd LimitRTPRIO or /etc/security/limits.d) to reduce xruns.' : ''}',
            child: Text(
              active
                  ? 'DSP ${snapshot.cpuPercent.round()}% / MAX ${snapshot.worstCpuPercent.round()}%\nXRUN ${snapshot.xruns}\n${snapshot.realtimeLabel}'
                  : 'AUDIO ${snapshot.audioStatus.toUpperCase()}',
              textAlign: TextAlign.right,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: snapshot.audioStatus == 'recovering'
                        ? const Color(0xffff8b9b)
                        : null,
                  ),
            ),
          ),
        ),
      ],
    );
    final reductions = Wrap(
      spacing: 8,
      runSpacing: 3,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          'LIMITER REDUCTION',
          style: Theme.of(context).textTheme.labelSmall,
        ),
        SizedBox(
          width: 120 * scale,
          child: _ReductionMeter(
            label: 'RIG',
            db: active && !snapshot.patchActive
                ? snapshot.rigLimiterReductionDb
                : null,
            inactive: active && snapshot.patchActive,
          ),
        ),
        SizedBox(
          width: 120 * scale,
          child: _ReductionMeter(
            label: 'OUT',
            db: active ? snapshot.outputLimiterReductionDb : null,
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 850 * scale) {
          return Row(
            children: [
              Expanded(child: levels),
              const SizedBox(width: 16),
              reductions,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [levels, const SizedBox(height: 3), reductions],
        );
      },
    );
  }
}

class _ReductionMeter extends StatelessWidget {
  const _ReductionMeter({
    required this.label,
    required this.db,
    this.inactive = false,
  });

  final String label;
  final double? db;
  final bool inactive;

  @override
  Widget build(BuildContext context) {
    final reduction = db == null ? null : (db! <= 0 ? 0.0 : db!);
    final value = reduction == null ? 0.0 : reduction.clamp(0.0, 24.0) / 24.0;
    final color = reduction != null && reduction >= 6
        ? const Color(0xffff657a)
        : reduction != null && reduction >= 3
            ? const Color(0xffffbd59)
            : LostChrome.electric;
    final stage = label == 'RIG' ? 'pedalboard rig' : 'final mix output';
    return Tooltip(
      message: '$label is the $stage limiter attenuation, separate from output '
          'volume. 0 dB means no attenuation. Sustained high reduction means '
          'upstream levels should be turned down.'
          '${inactive ? ' The rig limiter is inactive while a custom patch plays.' : ''}',
      child: Row(
        children: [
          Text(
            '$label ${inactive ? 'OFF' : reduction == null ? '—' : '${reduction.toStringAsFixed(1)} dB'}',
            style: Theme.of(context).textTheme.labelSmall,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: value,
                minHeight: 5,
                color: color,
                backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LevelMeter extends StatelessWidget {
  const _LevelMeter({
    required this.label,
    required this.db,
    this.clipped = false,
  });

  final String label;
  final double db;
  final bool clipped;

  @override
  Widget build(BuildContext context) {
    final level = ((db.clamp(-60, 0) + 60) / 60).toDouble();
    final color = clipped
        ? Theme.of(context).colorScheme.error
        : level > 0.85
            ? LostChrome.lime
            : LostChrome.electric;
    return Row(
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall),
        const SizedBox(width: 5),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: level,
              minHeight: 8,
              color: color,
              backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
            ),
          ),
        ),
      ],
    );
  }
}

class MeterSnapshot {
  final bool patchActive;
  const MeterSnapshot({
    this.patchActive = false,
    this.rigLimiterReductionDb,
    this.outputLimiterReductionDb,
    required this.inputDb,
    required this.outputDb,
    required this.clipped,
    required this.cpuPercent,
    required this.xruns,
    required this.tunerHz,
    required this.tunerConfidence,
    this.audioStatus = 'running',
    this.audioError,
    this.worstCpuPercent = 0,
    this.deadlineMisses = 0,
    this.audioRealtimePriority = 0,
    this.dspWorkerRealtimePriority = 0,
    this.compressorReductionDb = 0,
    this.demudReductionDb = 0,
  });

  const MeterSnapshot.silent()
      : patchActive = false,
        rigLimiterReductionDb = null,
        outputLimiterReductionDb = null,
        inputDb = -120,
        outputDb = -120,
        clipped = false,
        cpuPercent = 0,
        xruns = 0,
        tunerHz = 0,
        tunerConfidence = 0,
        audioStatus = 'disabled',
        audioError = null,
        worstCpuPercent = 0,
        deadlineMisses = 0,
        audioRealtimePriority = 0,
        dspWorkerRealtimePriority = 0,
        compressorReductionDb = 0,
        demudReductionDb = 0;

  factory MeterSnapshot.fromJson(Map<String, dynamic> json) => MeterSnapshot(
        patchActive: json['patch_active'] as bool? ?? false,
        rigLimiterReductionDb:
            (json['rig_limiter_reduction_db'] as num?)?.toDouble(),
        outputLimiterReductionDb:
            (json['output_limiter_reduction_db'] as num?)?.toDouble(),
        inputDb: (json['input_db'] as num?)?.toDouble() ?? -120,
        outputDb: (json['output_db'] as num?)?.toDouble() ?? -120,
        clipped: json['clipped'] as bool? ?? false,
        cpuPercent: (json['cpu_percent'] as num?)?.toDouble() ?? 0,
        xruns: json['xruns'] as int? ?? 0,
        tunerHz: (json['tuner_hz'] as num?)?.toDouble() ?? 0,
        tunerConfidence: (json['tuner_confidence'] as num?)?.toDouble() ?? 0,
        audioStatus: json['audio_status'] as String? ?? 'running',
        audioError: json['audio_error'] as String?,
        worstCpuPercent: (json['worst_cpu_percent'] as num?)?.toDouble() ?? 0,
        deadlineMisses: (json['deadline_misses'] as num?)?.toInt() ?? 0,
        audioRealtimePriority:
            (json['audio_realtime_priority'] as num?)?.toInt() ?? 0,
        dspWorkerRealtimePriority:
            (json['dsp_worker_realtime_priority'] as num?)?.toInt() ?? 0,
        compressorReductionDb:
            (json['compressor_reduction_db'] as num?)?.toDouble() ?? 0,
        demudReductionDb: (json['demud_reduction_db'] as num?)?.toDouble() ?? 0,
      );

  /// Peak compressor gain reduction in dB since the last meter poll (>= 0).
  final double compressorReductionDb;

  /// Deepest DE-MUD low-mid cut in dB since the last meter poll (>= 0).
  final double demudReductionDb;
  final double? rigLimiterReductionDb;
  final double? outputLimiterReductionDb;
  final double inputDb;
  final double outputDb;
  final bool clipped;
  final double cpuPercent;
  final int xruns;
  final double tunerHz;
  final double tunerConfidence;
  final String audioStatus;
  final String? audioError;
  final double worstCpuPercent;
  final int deadlineMisses;
  final int audioRealtimePriority;
  final int dspWorkerRealtimePriority;

  String get realtimeLabel {
    if (audioRealtimePriority <= 0) return 'Realtime: off';
    final workers = dspWorkerRealtimePriority > 0
        ? ' · workers $dspWorkerRealtimePriority'
        : '';
    return 'Realtime: FIFO $audioRealtimePriority$workers';
  }
}

class EngineSnapshot {
  final Map<String, dynamic> audioSettings;
  const EngineSnapshot({
    this.audioSettings = const {},
    this.pedalNormalizeEnabled = false,
    this.ampNormalizeEnabled = false,
    required this.connected,
    required this.bypassed,
    required this.preBypassed,
    required this.ampBypassed,
    required this.preset,
    required this.presetId,
    required this.presetDirty,
    required this.preModel,
    required this.model,
    required this.pedalDriveDb,
    required this.pedalMix,
    required this.pedalLevelDb,
    required this.ampBassDb,
    required this.ampMidDb,
    required this.ampTrebleDb,
    required this.ampVolumeDb,
    required this.ampTightHz,
    required this.cabinetEnabled,
    required this.cabinetIr,
    this.cabinetFolder,
    required this.cabinetGainDb,
    required this.cabinetLowCutHz,
    required this.cabinetHighCutHz,
    required this.gateEnabled,
    required this.gateThresholdDb,
    this.gateHysteresisDb = 12,
    this.gateHoldMs = 20,
    this.gateReleaseMs = 50,
    this.gateRangeDb = 80,
    this.dehissEnabled = false,
    this.dehissVisible = false,
    this.gateVisible = true,
    this.compressorVisible = true,
    this.dehissThresholdDb = -70,
    this.dehissFrequencyHz = 3000,
    this.dehissRangeDb = 24,
    this.demudEnabled = false,
    this.demudVisible = false,
    this.demudThresholdDb = -4,
    this.demudFrequencyHz = 250,
    this.demudRangeDb = 6,
    this.preIncludesCab = false,
    this.ampIncludesCab = false,
    required this.compressorEnabled,
    required this.compressorThresholdDb,
    required this.compressorRatio,
    this.compressorAttackMs = 10,
    this.compressorReleaseMs = 120,
    this.compressorLevelDb = 0,
    this.compressorMix = 1,
    this.compressorAutoMakeup = true,
    required this.eqEnabled,
    required this.eqVisible,
    required this.eqLowDb,
    required this.eqMidDb,
    required this.eqHighDb,
    required this.chorusEnabled,
    required this.chorusVisible,
    required this.chorusRateHz,
    required this.chorusDepth,
    required this.chorusMix,
    required this.flangerEnabled,
    required this.flangerVisible,
    required this.flangerRateHz,
    required this.flangerDepth,
    required this.flangerFeedback,
    required this.flangerMix,
    required this.tremoloEnabled,
    required this.tremoloVisible,
    required this.tremoloRateHz,
    required this.tremoloDepth,
    required this.octaverEnabled,
    required this.octaverVisible,
    required this.octaverMix,
    this.octaverClean = false,
    this.octaverCleanLatencyMs = 0,
    required this.delayEnabled,
    required this.delayVisible,
    required this.delayTimeMs,
    required this.delayFeedback,
    required this.delayMix,
    required this.reverbEnabled,
    required this.reverbVisible,
    required this.reverbDecaySeconds,
    required this.reverbMix,
    this.delayDuck = 0,
    this.reverbDuck = 0,
    this.harmonizerEnabled = false,
    this.harmonizerVisible = false,
    this.harmonizerKey = 4,
    this.harmonizerScale = 0,
    this.harmonizerInterval = 2,
    this.harmonizerMix = .5,
    this.harmonizerLatencyMs = 0,
    required this.looperMode,
    required this.looperVisible,
    required this.looperBpm,
    required this.looperBars,
    required this.tunerEnabled,
    required this.sampleRate,
    required this.bufferFrames,
  });

  const EngineSnapshot.disconnected()
      : audioSettings = const {},
        pedalNormalizeEnabled = false,
        ampNormalizeEnabled = false,
        connected = false,
        bypassed = true,
        preBypassed = true,
        ampBypassed = true,
        preset = 'Waiting for engine',
        presetId = null,
        presetDirty = false,
        preModel = null,
        model = null,
        pedalDriveDb = 0,
        pedalMix = 1,
        pedalLevelDb = 0,
        ampBassDb = 0,
        ampMidDb = 0,
        ampTrebleDb = 0,
        ampVolumeDb = 0,
        ampTightHz = 0,
        cabinetEnabled = false,
        cabinetIr = null,
        cabinetFolder = null,
        cabinetGainDb = 0,
        cabinetLowCutHz = 0,
        cabinetHighCutHz = 0,
        gateEnabled = false,
        gateThresholdDb = -80,
        gateHysteresisDb = 12,
        gateHoldMs = 20,
        gateReleaseMs = 50,
        gateRangeDb = 80,
        dehissEnabled = false,
        dehissVisible = false,
        gateVisible = true,
        compressorVisible = true,
        dehissThresholdDb = -70,
        dehissFrequencyHz = 3000,
        dehissRangeDb = 24,
        demudEnabled = false,
        demudVisible = false,
        demudThresholdDb = -4,
        demudFrequencyHz = 250,
        demudRangeDb = 6,
        preIncludesCab = false,
        ampIncludesCab = false,
        compressorEnabled = false,
        compressorThresholdDb = -18,
        compressorRatio = 3,
        compressorAttackMs = 10,
        compressorReleaseMs = 120,
        compressorLevelDb = 0,
        compressorMix = 1,
        compressorAutoMakeup = true,
        eqEnabled = false,
        eqVisible = false,
        eqLowDb = 0,
        eqMidDb = 0,
        eqHighDb = 0,
        chorusEnabled = false,
        chorusVisible = false,
        chorusRateHz = .8,
        chorusDepth = .5,
        chorusMix = .35,
        flangerEnabled = false,
        flangerVisible = false,
        flangerRateHz = .3,
        flangerDepth = .55,
        flangerFeedback = .25,
        flangerMix = .4,
        tremoloEnabled = false,
        tremoloVisible = false,
        tremoloRateHz = 4,
        tremoloDepth = .55,
        octaverEnabled = false,
        octaverVisible = false,
        octaverMix = .45,
        octaverClean = false,
        octaverCleanLatencyMs = 0,
        delayEnabled = false,
        delayVisible = false,
        delayTimeMs = 360,
        delayFeedback = .35,
        delayMix = .25,
        reverbEnabled = false,
        reverbVisible = false,
        reverbDecaySeconds = 2.5,
        reverbMix = .25,
        delayDuck = 0,
        reverbDuck = 0,
        harmonizerEnabled = false,
        harmonizerVisible = false,
        harmonizerKey = 4,
        harmonizerScale = 0,
        harmonizerInterval = 2,
        harmonizerMix = .5,
        harmonizerLatencyMs = 0,
        looperMode = 'stopped',
        looperVisible = false,
        looperBpm = 100,
        looperBars = 4,
        tunerEnabled = false,
        sampleRate = 48000,
        bufferFrames = 64;

  factory EngineSnapshot.fromJson(Map<String, dynamic> json) {
    return EngineSnapshot(
      audioSettings: Map<String, dynamic>.from(json),
      pedalNormalizeEnabled: json['pedal_normalize_enabled'] as bool? ?? false,
      ampNormalizeEnabled: json['amp_normalize_enabled'] as bool? ?? false,
      connected: true,
      bypassed: json['bypassed'] as bool? ?? true,
      preBypassed: json['pre_bypassed'] as bool? ?? false,
      ampBypassed: json['amp_bypassed'] as bool? ?? false,
      preset: json['preset'] as String? ?? 'Default',
      presetId: json['preset_id'] as String?,
      presetDirty: json['preset_dirty'] as bool? ?? false,
      preModel: json['pre_model'] as String?,
      model: json['model'] as String?,
      pedalDriveDb: (json['pedal_drive_db'] as num?)?.toDouble() ?? 0,
      pedalMix: (json['pedal_mix'] as num?)?.toDouble() ?? 1,
      pedalLevelDb: (json['pedal_level_db'] as num?)?.toDouble() ?? 0,
      ampBassDb: (json['amp_bass_db'] as num?)?.toDouble() ?? 0,
      ampMidDb: (json['amp_mid_db'] as num?)?.toDouble() ?? 0,
      ampTrebleDb: (json['amp_treble_db'] as num?)?.toDouble() ?? 0,
      ampVolumeDb: (json['amp_volume_db'] as num?)?.toDouble() ?? 0,
      ampTightHz: (json['amp_tight_hz'] as num?)?.toDouble() ?? 0,
      cabinetEnabled: json['cabinet_enabled'] as bool? ?? false,
      preIncludesCab: json['pre_includes_cab'] as bool? ?? false,
      ampIncludesCab: json['amp_includes_cab'] as bool? ?? false,
      cabinetIr: json['cabinet_ir'] as String?,
      cabinetFolder: json['cabinet_folder'] as String?,
      cabinetGainDb: (json['cabinet_gain_db'] as num?)?.toDouble() ?? 0,
      cabinetLowCutHz: (json['cabinet_low_cut_hz'] as num?)?.toDouble() ?? 0,
      cabinetHighCutHz: (json['cabinet_high_cut_hz'] as num?)?.toDouble() ?? 0,
      gateEnabled: json['gate_enabled'] as bool? ?? false,
      gateThresholdDb: (json['gate_threshold_db'] as num?)?.toDouble() ?? -80,
      gateHysteresisDb: (json['gate_hysteresis_db'] as num?)?.toDouble() ?? 12,
      gateHoldMs: (json['gate_hold_ms'] as num?)?.toDouble() ?? 20,
      gateReleaseMs: (json['gate_release_ms'] as num?)?.toDouble() ?? 50,
      gateRangeDb: (json['gate_range_db'] as num?)?.toDouble() ?? 80,
      dehissEnabled: json['dehiss_enabled'] as bool? ?? false,
      dehissVisible: json['dehiss_visible'] as bool? ?? false,
      // Older engines always showed the gate and compressor.
      gateVisible: json['gate_visible'] as bool? ?? true,
      compressorVisible: json['compressor_visible'] as bool? ?? true,
      dehissThresholdDb:
          (json['dehiss_threshold_db'] as num?)?.toDouble() ?? -70,
      dehissFrequencyHz:
          (json['dehiss_frequency_hz'] as num?)?.toDouble() ?? 3000,
      dehissRangeDb: (json['dehiss_range_db'] as num?)?.toDouble() ?? 24,
      demudEnabled: json['demud_enabled'] as bool? ?? false,
      demudVisible: json['demud_visible'] as bool? ?? false,
      demudThresholdDb: (json['demud_threshold_db'] as num?)?.toDouble() ?? -4,
      demudFrequencyHz: (json['demud_frequency_hz'] as num?)?.toDouble() ?? 250,
      demudRangeDb: (json['demud_range_db'] as num?)?.toDouble() ?? 6,
      compressorEnabled: json['compressor_enabled'] as bool? ?? false,
      compressorThresholdDb:
          (json['compressor_threshold_db'] as num?)?.toDouble() ?? -18,
      compressorRatio: (json['compressor_ratio'] as num?)?.toDouble() ?? 3,
      compressorAttackMs:
          (json['compressor_attack_ms'] as num?)?.toDouble() ?? 10,
      compressorReleaseMs:
          (json['compressor_release_ms'] as num?)?.toDouble() ?? 120,
      compressorLevelDb: (json['compressor_level_db'] as num?)?.toDouble() ?? 0,
      compressorMix: (json['compressor_mix'] as num?)?.toDouble() ?? 1,
      compressorAutoMakeup: json['compressor_auto_makeup'] as bool? ?? true,
      eqEnabled: json['eq_enabled'] as bool? ?? false,
      eqVisible: json['eq_visible'] as bool? ?? false,
      eqLowDb: (json['eq_low_db'] as num?)?.toDouble() ?? 0,
      eqMidDb: (json['eq_mid_db'] as num?)?.toDouble() ?? 0,
      eqHighDb: (json['eq_high_db'] as num?)?.toDouble() ?? 0,
      chorusEnabled: json['chorus_enabled'] as bool? ?? false,
      chorusVisible: json['chorus_visible'] as bool? ?? false,
      chorusRateHz: (json['chorus_rate_hz'] as num?)?.toDouble() ?? .8,
      chorusDepth: (json['chorus_depth'] as num?)?.toDouble() ?? .5,
      chorusMix: (json['chorus_mix'] as num?)?.toDouble() ?? .35,
      flangerEnabled: json['flanger_enabled'] as bool? ?? false,
      flangerVisible: json['flanger_visible'] as bool? ?? false,
      flangerRateHz: (json['flanger_rate_hz'] as num?)?.toDouble() ?? .3,
      flangerDepth: (json['flanger_depth'] as num?)?.toDouble() ?? .55,
      flangerFeedback: (json['flanger_feedback'] as num?)?.toDouble() ?? .25,
      flangerMix: (json['flanger_mix'] as num?)?.toDouble() ?? .4,
      tremoloEnabled: json['tremolo_enabled'] as bool? ?? false,
      tremoloVisible: json['tremolo_visible'] as bool? ?? false,
      tremoloRateHz: (json['tremolo_rate_hz'] as num?)?.toDouble() ?? 4,
      tremoloDepth: (json['tremolo_depth'] as num?)?.toDouble() ?? .55,
      octaverEnabled: json['octaver_enabled'] as bool? ?? false,
      octaverVisible: json['octaver_visible'] as bool? ?? false,
      octaverMix: (json['octaver_mix'] as num?)?.toDouble() ?? .45,
      octaverClean: json['octaver_clean'] as bool? ?? false,
      octaverCleanLatencyMs:
          (json['octaver_clean_latency_ms'] as num?)?.toDouble() ?? 0,
      delayEnabled: json['delay_enabled'] as bool? ?? false,
      delayVisible: json['delay_visible'] as bool? ?? false,
      delayTimeMs: (json['delay_time_ms'] as num?)?.toDouble() ?? 360,
      delayFeedback: (json['delay_feedback'] as num?)?.toDouble() ?? .35,
      delayMix: (json['delay_mix'] as num?)?.toDouble() ?? .25,
      reverbEnabled: json['reverb_enabled'] as bool? ?? false,
      reverbVisible: json['reverb_visible'] as bool? ?? false,
      reverbDecaySeconds:
          (json['reverb_decay_seconds'] as num?)?.toDouble() ?? 2.5,
      reverbMix: (json['reverb_mix'] as num?)?.toDouble() ?? .25,
      delayDuck: (json['delay_duck'] as num?)?.toDouble() ?? 0,
      reverbDuck: (json['reverb_duck'] as num?)?.toDouble() ?? 0,
      harmonizerEnabled: json['harmonizer_enabled'] as bool? ?? false,
      harmonizerVisible: json['harmonizer_visible'] as bool? ?? false,
      harmonizerKey: (json['harmonizer_key'] as num?)?.toDouble() ?? 4,
      harmonizerScale: (json['harmonizer_scale'] as num?)?.toDouble() ?? 0,
      harmonizerInterval:
          (json['harmonizer_interval'] as num?)?.toDouble() ?? 2,
      harmonizerMix: (json['harmonizer_mix'] as num?)?.toDouble() ?? .5,
      harmonizerLatencyMs:
          (json['harmonizer_latency_ms'] as num?)?.toDouble() ?? 0,
      looperMode: json['looper_mode'] as String? ?? 'stopped',
      looperVisible: json['looper_visible'] as bool? ?? false,
      looperBpm: json['looper_bpm'] as int? ?? 100,
      looperBars: json['looper_bars'] as int? ?? 4,
      tunerEnabled: json['tuner_enabled'] as bool? ?? false,
      sampleRate: json['sample_rate'] as int? ?? 48000,
      bufferFrames: json['buffer_frames'] as int? ?? 64,
    );
  }

  final bool pedalNormalizeEnabled;
  final bool ampNormalizeEnabled;
  final bool connected;
  final bool bypassed;
  final bool preBypassed;
  final bool ampBypassed;
  final String preset;
  final String? presetId;
  final bool presetDirty;
  final String? preModel;
  final String? model;
  final double pedalDriveDb;
  final double pedalMix;
  final double pedalLevelDb;
  final double ampBassDb;
  final double ampMidDb;
  final double ampTrebleDb;
  final double ampVolumeDb;
  final double ampTightHz;
  final bool cabinetEnabled;
  final bool preIncludesCab;
  final bool ampIncludesCab;
  final String? cabinetIr;

  /// Set when a folder is loaded as one cab; its WAVs are the cab's presets.
  final String? cabinetFolder;
  final double cabinetGainDb;
  final double cabinetLowCutHz;
  final double cabinetHighCutHz;
  final bool gateEnabled;
  final double gateThresholdDb;
  final double gateHysteresisDb;
  final double gateHoldMs;
  final double gateReleaseMs;
  final double gateRangeDb;
  final bool dehissEnabled;
  final bool dehissVisible;
  final bool gateVisible;
  final bool compressorVisible;
  final double dehissThresholdDb;
  final double dehissFrequencyHz;
  final double dehissRangeDb;
  final bool demudEnabled;
  final bool demudVisible;
  final double demudThresholdDb;
  final double demudFrequencyHz;
  final double demudRangeDb;
  final bool compressorEnabled;
  final double compressorThresholdDb;
  final double compressorRatio;
  final double compressorAttackMs;
  final double compressorReleaseMs;
  final double compressorLevelDb;
  final double compressorMix;
  final bool compressorAutoMakeup;
  final bool eqEnabled;
  final bool eqVisible;
  final double eqLowDb;
  final double eqMidDb;
  final double eqHighDb;
  final bool chorusEnabled;
  final bool chorusVisible;
  final double chorusRateHz;
  final double chorusDepth;
  final double chorusMix;
  final bool flangerEnabled;
  final bool flangerVisible;
  final double flangerRateHz;
  final double flangerDepth;
  final double flangerFeedback;
  final double flangerMix;
  final bool tremoloEnabled;
  final bool tremoloVisible;
  final double tremoloRateHz;
  final double tremoloDepth;
  final bool octaverEnabled;
  final bool octaverVisible;
  final double octaverMix;
  final bool octaverClean;
  final double octaverCleanLatencyMs;
  final bool delayEnabled;
  final bool delayVisible;
  final double delayTimeMs;
  final double delayFeedback;
  final double delayMix;
  final bool reverbEnabled;
  final bool reverbVisible;
  final double reverbDecaySeconds;
  final double reverbMix;
  final double delayDuck;
  final double reverbDuck;
  final bool harmonizerEnabled;
  final bool harmonizerVisible;
  final double harmonizerKey;
  final double harmonizerScale;
  final double harmonizerInterval;
  final double harmonizerMix;
  final double harmonizerLatencyMs;
  final String looperMode;
  final bool looperVisible;
  final int looperBpm;
  final int looperBars;
  final bool tunerEnabled;
  final int sampleRate;
  final int bufferFrames;

  String get presetTitle => presetDirty ? '$preset *' : preset;

  /// A custom patch (something the board can't express) is the rig.
  bool get customPatch => audioSettings['custom_patch'] == true;

  bool effectEnabled(EffectKind effect) => switch (effect) {
        EffectKind.gate => gateEnabled,
        EffectKind.dehiss => dehissEnabled,
        EffectKind.demud => demudEnabled,
        EffectKind.compressor => compressorEnabled,
        EffectKind.eq => eqEnabled,
        EffectKind.chorus => chorusEnabled,
        EffectKind.flanger => flangerEnabled,
        EffectKind.tremolo => tremoloEnabled,
        EffectKind.octaver => octaverEnabled,
        EffectKind.delay => delayEnabled,
        EffectKind.reverb => reverbEnabled,
        EffectKind.harmonizer => harmonizerEnabled,
      };

  bool pedalVisible(OptionalPedal pedal) => switch (pedal) {
        OptionalPedal.gate => gateVisible,
        OptionalPedal.compressor => compressorVisible,
        OptionalPedal.dehiss => dehissVisible,
        OptionalPedal.demud => demudVisible,
        OptionalPedal.eq => eqVisible,
        OptionalPedal.chorus => chorusVisible,
        OptionalPedal.flanger => flangerVisible,
        OptionalPedal.tremolo => tremoloVisible,
        OptionalPedal.octaver => octaverVisible,
        OptionalPedal.delay => delayVisible,
        OptionalPedal.reverb => reverbVisible,
        OptionalPedal.harmonizer => harmonizerVisible,
        OptionalPedal.looper => looperVisible,
      };

  Map<String, double> effectControls(EffectKind effect) => switch (effect) {
        EffectKind.dehiss => {
            'dehiss_threshold_db': dehissThresholdDb,
            'dehiss_frequency_hz': dehissFrequencyHz,
            'dehiss_range_db': dehissRangeDb,
          },
        EffectKind.demud => {
            'demud_threshold_db': demudThresholdDb,
            'demud_frequency_hz': demudFrequencyHz,
            'demud_range_db': demudRangeDb,
          },
        EffectKind.gate => {
            'gate_threshold_db': gateThresholdDb,
            'gate_hysteresis_db': gateHysteresisDb,
            'gate_hold_ms': gateHoldMs,
            'gate_release_ms': gateReleaseMs,
            'gate_range_db': gateRangeDb,
          },
        EffectKind.compressor => {
            'compressor_threshold_db': compressorThresholdDb,
            'compressor_ratio': compressorRatio,
            'compressor_attack_ms': compressorAttackMs,
            'compressor_release_ms': compressorReleaseMs,
            'compressor_mix': compressorMix,
            'compressor_level_db': compressorLevelDb,
          },
        EffectKind.eq => {
            'eq_low_db': eqLowDb,
            'eq_mid_db': eqMidDb,
            'eq_high_db': eqHighDb,
          },
        EffectKind.chorus => {
            'chorus_rate_hz': chorusRateHz,
            'chorus_depth': chorusDepth,
            'chorus_mix': chorusMix,
          },
        EffectKind.flanger => {
            'flanger_rate_hz': flangerRateHz,
            'flanger_depth': flangerDepth,
            'flanger_feedback': flangerFeedback,
            'flanger_mix': flangerMix,
          },
        EffectKind.tremolo => {
            'tremolo_rate_hz': tremoloRateHz,
            'tremolo_depth': tremoloDepth,
          },
        EffectKind.octaver => {'octaver_mix': octaverMix},
        EffectKind.delay => {
            'delay_time_ms': delayTimeMs,
            'delay_feedback': delayFeedback,
            'delay_mix': delayMix,
            'delay_duck': delayDuck,
          },
        EffectKind.reverb => {
            'reverb_decay_seconds': reverbDecaySeconds,
            'reverb_mix': reverbMix,
            'reverb_duck': reverbDuck,
          },
        EffectKind.harmonizer => {
            'harmonizer_key': harmonizerKey,
            'harmonizer_scale': harmonizerScale,
            'harmonizer_interval': harmonizerInterval,
            'harmonizer_mix': harmonizerMix,
          },
      };

  String get modelName {
    final pre = preModel?.split('/').last;
    final amp = model?.split('/').last;
    if (pre != null && amp != null) return '$pre → $amp';
    if (pre != null) return '$pre → clean output';
    return amp ?? 'No NAM model loaded';
  }
}

enum ModelSlot { pre, amp }

class PresetSummary {
  const PresetSummary({
    required this.id,
    required this.name,
    required this.preModel,
    required this.model,
  });

  factory PresetSummary.fromJson(Map<String, dynamic> json) => PresetSummary(
        id: json['id'] as String,
        name: json['name'] as String,
        preModel: json['pre_model'] as String?,
        model: json['model'] as String?,
      );

  final String id;
  final String name;
  final String? preModel;
  final String? model;

  String get modelSummary {
    final pedal = preModel?.split('/').last;
    final amp = model?.split('/').last;
    if (pedal != null && amp != null) return '$pedal → $amp';
    return pedal ?? amp ?? 'Clean rig';
  }
}

class PreviewAudio {
  const PreviewAudio({required this.path, required this.durationSeconds});

  factory PreviewAudio.fromJson(Map<String, dynamic> json) => PreviewAudio(
        path: json['path'] as String,
        durationSeconds: (json['duration_seconds'] as num).toDouble(),
      );

  final String path;
  final double durationSeconds;
}

class RiffCapture {
  const RiffCapture({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.durationSeconds,
    required this.cleanPath,
    required this.processedPath,
    required this.preset,
  });

  factory RiffCapture.fromJson(Map<String, dynamic> json) => RiffCapture(
        id: json['id'] as String,
        name: json['name'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
            json['created_at_ms'] as int? ?? 0),
        durationSeconds: (json['duration_seconds'] as num?)?.toDouble() ?? 0,
        cleanPath: json['clean_path'] as String,
        processedPath: json['processed_path'] as String,
        preset: json['preset'] as String? ?? 'Default',
      );

  final String id;
  final String name;
  final DateTime createdAt;
  final double durationSeconds;
  final String cleanPath;
  final String processedPath;
  final String preset;
}

class RiffBufferStatus {
  const RiffBufferStatus({
    required this.availableSeconds,
    required this.capacitySeconds,
    this.droppedFrames = 0,
  });

  factory RiffBufferStatus.fromJson(Map<String, dynamic> json) =>
      RiffBufferStatus(
        availableSeconds: (json['available_seconds'] as num?)?.toDouble() ?? 0,
        capacitySeconds: (json['capacity_seconds'] as num?)?.toDouble() ?? 180,
        droppedFrames: (json['dropped_frames'] as num?)?.toInt() ?? 0,
      );

  final double availableSeconds;
  final double capacitySeconds;
  final int droppedFrames;
}

class TempoEstimate {
  const TempoEstimate(
      {required this.bpm, required this.confidence, required this.candidates});

  factory TempoEstimate.fromJson(Map<String, dynamic> json) => TempoEstimate(
        bpm: (json['bpm'] as num?)?.toInt() ?? 100,
        confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
        candidates: (json['candidates'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(TempoCandidate.fromJson)
            .toList(growable: false),
      );

  final int bpm;
  final double confidence;
  final List<TempoCandidate> candidates;
}

class TempoCandidate {
  const TempoCandidate({required this.bpm, required this.confidence});

  factory TempoCandidate.fromJson(Map<String, dynamic> json) => TempoCandidate(
        bpm: (json['bpm'] as num?)?.toInt() ?? 100,
        confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
      );

  final int bpm;
  final double confidence;

  Map<String, dynamic> toJson() => {'bpm': bpm, 'confidence': confidence};
}

class SystemAudioOutput {
  const SystemAudioOutput({
    required this.id,
    required this.name,
    required this.isDefault,
  });

  final int id;
  final String name;
  final bool isDefault;

  bool get isBluetooth =>
      name.toLowerCase().contains('bluetooth') ||
      name.toLowerCase().contains('buds');
}

class SystemAudioService {
  static Future<List<SystemAudioOutput>> listOutputs() async {
    final result = await Process.run('wpctl', ['status']);
    if (result.exitCode != 0) {
      throw const EngineException('Could not read system audio outputs');
    }
    return parseOutputs(result.stdout as String);
  }

  static List<SystemAudioOutput> parseOutputs(String status) {
    final outputs = <SystemAudioOutput>[];
    var inAudioSinks = false;
    final linePattern = RegExp(r'^\s*│\s+(\*)?\s*(\d+)\.\s+(.+?)\s+\[vol:');
    for (final line in const LineSplitter().convert(status)) {
      if (line.contains('Sinks:') && !inAudioSinks && outputs.isEmpty) {
        inAudioSinks = true;
        continue;
      }
      if (inAudioSinks && line.contains('Sources:')) break;
      if (!inAudioSinks) continue;
      final match = linePattern.firstMatch(line);
      if (match == null) continue;
      outputs.add(SystemAudioOutput(
        id: int.parse(match.group(2)!),
        name: match.group(3)!.trim(),
        isDefault: match.group(1) != null,
      ));
    }
    return outputs;
  }

  static Future<void> select(int id) async {
    final selected = await Process.run('wpctl', ['set-default', '$id']);
    if (selected.exitCode != 0) {
      throw const EngineException('The selected output could not be activated');
    }
    await Process.run('wpctl', ['set-mute', '$id', '0']);
  }
}

enum PreviewSource { synthetic, builtIn, file, pickFile }

class PreviewChoice {
  const PreviewChoice(this.source, this.processed, {this.path});

  final PreviewSource source;
  final bool processed;
  final String? path;
}

class ControlClient {
  /// Preparation/rendering uses its own connection so meters and bypass stay responsive.
  Future<Map<String, dynamic>> patchRequest(String type,
      [Map<String, Object?> payload = const {}]) async {
    final socket = await Socket.connect(
        InternetAddress(socketPath, type: InternetAddressType.unix), 0,
        timeout: const Duration(seconds: 2));
    try {
      socket.writeln(jsonEncode(
          {'api': 1, 'id': 'patch-ui', 'type': type, 'payload': payload}));
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(type == 'patch_status' || type == 'rig_document'
              ? const Duration(seconds: 2)
              : const Duration(minutes: 3));
      final response = jsonDecode(line) as Map<String, dynamic>;
      if (response['type'] == 'error') {
        final payload = response['payload'];
        throw EngineException(payload is Map && payload['message'] is String
            ? payload['message'] as String
            : '$payload');
      }
      return response['payload'] as Map<String, dynamic>;
    } finally {
      socket.destroy();
    }
  }

  ControlClient({String? socketPath})
      : socketPath = socketPath ??
            Platform.environment['PEDAL_CONTROL_SOCKET'] ??
            '/tmp/pedal-control.sock';

  final String socketPath;
  final StreamController<EngineSnapshot> _snapshots =
      StreamController.broadcast();
  final StreamController<MeterSnapshot> _meters = StreamController.broadcast();
  Socket? _socket;
  StreamSubscription<String>? _lines;
  Timer? _meterTimer;
  int _requestId = 0;
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};

  Stream<EngineSnapshot> get snapshots => _snapshots.stream;
  String? _lastState;
  String? _lastMeters;
  Stream<MeterSnapshot> get meters => _meters.stream;

  /// Automatic reconnection after the engine goes away: 1 s, 2 s, then
  /// every 5 s, until it is back or the client is disposed.
  Timer? _retry;
  int _retryStep = 0;
  bool _closed = false;

  void _scheduleReconnect() {
    if (_closed) return;
    _retry?.cancel();
    final seconds = const [1, 2, 5][math.min(_retryStep, 2)];
    _retryStep++;
    _retry = Timer(Duration(seconds: seconds), connect);
  }

  Future<void> connect() async {
    _retry?.cancel();
    if (_closed) return;
    _meterTimer?.cancel();
    await _lines?.cancel();
    _socket?.destroy();
    try {
      final address =
          InternetAddress(socketPath, type: InternetAddressType.unix);
      _socket =
          await Socket.connect(address, 0, timeout: const Duration(seconds: 2));
      _lines = _socket!
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_handleLine,
              onDone: _disconnected, onError: (_) => _disconnected());
      _retryStep = 0;
      _send('get_state', const {});
      _send('get_meters', const {});
      _meterTimer = Timer.periodic(
        const Duration(milliseconds: 100),
        (timer) {
          _send('get_meters', const {});
          // The audio thread can advance a count-in into recording or playing
          // between touches, so refresh authoritative state at a modest rate.
          if (timer.tick % 5 == 0) _send('get_state', const {});
        },
      );
    } on SocketException {
      _disconnected();
    }
  }

  void setBypass(bool bypassed) => _send('set_bypass', {'bypassed': bypassed});

  Future<void> setSlotBypass(ModelSlot slot, bool bypassed) => _request(
        'set_slot_bypass',
        {'slot': slot.name, 'bypassed': bypassed},
        timeoutMessage: 'Bypass change timed out',
      );

  Future<void> setCabinetBypass(bool bypassed) => _request(
        'set_cabinet_bypass',
        {'bypassed': bypassed},
        timeoutMessage: 'Cabinet bypass change timed out',
      );

  Future<void> setEffectBypass(EffectKind effect, bool bypassed) => _request(
        'set_effect_bypass',
        {'effect': effect.wireName, 'bypassed': bypassed},
        timeoutMessage: 'Effect bypass change timed out',
      );

  Future<void> setPedalVisible(OptionalPedal pedal, bool visible) => _request(
        'set_pedal_visible',
        {'pedal': pedal.name, 'visible': visible},
        timeoutMessage: 'Adding pedal timed out',
      );

  Future<void> looperAction(String action, {int? bpm, int? bars}) => _request(
        'looper_action',
        {
          'action': action,
          if (bpm != null) 'bpm': bpm,
          if (bars != null) 'bars': bars
        },
        timeoutMessage: 'Looper command timed out',
      );

  Future<void> setTunerEnabled(bool enabled) => _request(
        'set_tuner_enabled',
        {'enabled': enabled},
        timeoutMessage: 'Tuner change timed out',
      );

  Future<void> setMetronome(bool enabled, int bpm) => _request(
        'set_metronome',
        {'enabled': enabled, 'bpm': bpm},
        timeoutMessage: 'Metronome change timed out',
      );

  /// Renames, removes (out of the list, audio kept) or restores a riff;
  /// returns the vault's list afterwards.
  Future<List<RiffCapture>> updateRiff(String type, String id,
      {String? name}) async {
    final response = await _requestRaw(
      type,
      {'id': id, if (name != null) 'name': name},
      timeoutMessage: 'Updating the Riff Vault timed out',
    );
    final payload = response['payload'] as Map<String, dynamic>;
    return (payload['riffs'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(RiffCapture.fromJson)
        .toList(growable: false);
  }

  Future<List<RiffCapture>> listRiffs() async {
    final response = await _requestRaw(
      'list_riffs',
      const {},
      timeoutMessage: 'Riff Vault list timed out',
    );
    final payload = response['payload'] as Map<String, dynamic>;
    return (payload['riffs'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(RiffCapture.fromJson)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> timelineCommand(
      String command, Map<String, Object?> payload) async {
    final response = await _requestRaw(command, payload,
        timeout: const Duration(seconds: 45),
        timeoutMessage: 'Timeline engine timed out');
    return response['payload'] as Map<String, dynamic>;
  }

  Future<RiffBufferStatus> riffBufferStatus() async {
    final response = await _requestRaw(
      'riff_buffer_status',
      const {},
      timeoutMessage: 'Guitar take buffer status timed out',
    );
    return RiffBufferStatus.fromJson(
        response['payload'] as Map<String, dynamic>);
  }

  /// Saves from the rolling buffer. With [autoTrim] and no explicit trim,
  /// the engine keeps only the most recent playing, not the whole buffer.
  Future<RiffCapture> saveRiff(
    String name, {
    double? trimStartSeconds,
    double? trimEndSeconds,
    bool autoTrim = false,
  }) async {
    final response = await _requestRaw(
      'save_riff',
      {
        'name': name,
        if (autoTrim) 'auto_trim': true,
        if (trimStartSeconds != null) 'trim_start_seconds': trimStartSeconds,
        if (trimEndSeconds != null) 'trim_end_seconds': trimEndSeconds,
      },
      timeout: const Duration(seconds: 15),
      timeoutMessage: 'Saving the Riff Vault take timed out',
    );
    return RiffCapture.fromJson(response['payload'] as Map<String, dynamic>);
  }

  Future<RiffCapture> trimRiff({
    required String name,
    required String cleanPath,
    required String processedPath,
    required double startSeconds,
    required double endSeconds,
  }) async {
    final response = await _requestRaw(
      'trim_riff',
      {
        'name': name,
        'clean_path': cleanPath,
        'processed_path': processedPath,
        'trim_start_seconds': startSeconds,
        'trim_end_seconds': endSeconds,
      },
      timeout: const Duration(seconds: 15),
      timeoutMessage: 'Trimming the guitar take timed out',
    );
    return RiffCapture.fromJson(response['payload'] as Map<String, dynamic>);
  }

  Future<RiffCapture> reampRiff({
    required String cleanPath,
    required String name,
  }) async {
    final response = await _requestRaw(
      'reamp_riff',
      {'clean_path': cleanPath, 'name': name},
      timeout: const Duration(minutes: 2),
      timeoutMessage: 'Reamping the guitar take timed out',
    );
    return RiffCapture.fromJson(response['payload'] as Map<String, dynamic>);
  }

  Future<List<double>> riffWaveform(String path) async {
    final response = await _requestRaw(
      'riff_waveform',
      {'path': path, 'points': 192},
      timeoutMessage: 'Guitar waveform analysis timed out',
    );
    final payload = response['payload'] as Map<String, dynamic>;
    return (payload['peaks'] as List<dynamic>? ?? const [])
        .whereType<num>()
        .map((peak) => peak.toDouble())
        .toList(growable: false);
  }

  Future<List<double>> riffBufferWaveform() async {
    final response = await _requestRaw(
      'riff_buffer_waveform',
      const {'points': 192},
      timeoutMessage: 'Guitar take waveform analysis timed out',
    );
    final payload = response['payload'] as Map<String, dynamic>;
    return (payload['peaks'] as List<dynamic>? ?? const [])
        .whereType<num>()
        .map((peak) => peak.toDouble())
        .toList(growable: false);
  }

  Future<TempoEstimate> estimateRiffTempo(String cleanPath) async {
    final response = await _requestRaw(
      'estimate_riff_tempo',
      {'clean_path': cleanPath},
      timeout: const Duration(seconds: 20),
      timeoutMessage: 'Tempo analysis timed out',
    );
    return TempoEstimate.fromJson(response['payload'] as Map<String, dynamic>);
  }

  Future<void> clearModel(ModelSlot slot) => _request(
        'clear_model',
        {'slot': slot.name},
        timeoutMessage: 'Clearing the model timed out',
      );

  Future<void> clearCabinet() => _request(
        'clear_cabinet',
        const {},
        timeoutMessage: 'Clearing the cabinet timed out',
      );

  Future<void> selectCabinet(String path, {String? folder}) => _request(
        'select_cabinet',
        {'path': path, if (folder != null) 'folder': folder},
        timeout: const Duration(seconds: 15),
        timeoutMessage: 'Cabinet IR preparation timed out',
      );

  Future<double> matchRigLevel() async {
    final response = await _requestRaw('match_rig_level', {},
        timeout: const Duration(minutes: 3),
        timeoutMessage: 'Rig level matching timed out');
    return ((response['payload'] as Map)['rig_level_db'] as num).toDouble();
  }

  /// Two-step DEHISS LEARN: start, let the room go quiet for 2 seconds, then
  /// finish. The finish response is a normal state snapshot.
  Future<double> dehissLearn() async {
    await _requestRaw('dehiss_learn', {'phase': 'start'},
        timeoutMessage: 'DEHISS learn could not start');
    await Future<void>.delayed(const Duration(seconds: 2));
    final response = await _requestRaw('dehiss_learn', {'phase': 'finish'},
        timeoutMessage: 'DEHISS learn timed out');
    return ((response['payload'] as Map)['dehiss_threshold_db'] as num)
        .toDouble();
  }

  /// Two-step NOISE FLOOR LEARN: start, stay silent for 2 seconds, then finish.
  /// The finish response is a normal state snapshot.
  Future<({double squelchThresholdDb, double gateThresholdDb})>
      noiseFloorLearn() async {
    await _requestRaw('noise_floor_learn', {'phase': 'start'},
        timeoutMessage: 'Noise floor learn could not start');
    await Future<void>.delayed(const Duration(seconds: 2));
    final response = await _requestRaw('noise_floor_learn', {'phase': 'finish'},
        timeoutMessage: 'Noise floor learn timed out');
    final payload = response['payload'] as Map;
    return (
      squelchThresholdDb: (payload['squelch_threshold_db'] as num).toDouble(),
      gateThresholdDb: (payload['gate_threshold_db'] as num).toDouble(),
    );
  }

  Future<void> setControl(String control, double value) => _request(
        'set_control',
        {'control': control, 'value': value},
        timeoutMessage: 'Control change timed out',
      );

  Future<void> selectModel(CatalogModel model, ModelSlot slot) => _request(
        'select_model',
        {
          'path': model.path,
          'preset': model.name,
          'slot': slot.name,
        },
        timeout: const Duration(seconds: 15),
        timeoutMessage: 'Model preparation timed out',
      );

  Future<PreviewAudio> renderPreview({
    PreviewSource source = PreviewSource.synthetic,
    bool processed = true,
    String? path,
    double? startSeconds,
    double? endSeconds,
  }) async {
    final sourceName = switch (source) {
      PreviewSource.builtIn => 'built_in',
      PreviewSource.file => 'file',
      _ => 'synthetic',
    };
    final response = await _requestRaw(
      'render_preview',
      {
        'source': sourceName,
        'processed': processed,
        if (path != null) 'path': path,
        if (startSeconds != null) 'start_seconds': startSeconds,
        if (endSeconds != null) 'end_seconds': endSeconds,
      },
      timeout: const Duration(minutes: 2),
      timeoutMessage: 'Audio preview rendering timed out',
    );
    return PreviewAudio.fromJson(response['payload'] as Map<String, dynamic>);
  }

  Future<List<PresetSummary>> listPresets() async {
    final response = await _requestRaw(
      'list_presets',
      const {},
      timeoutMessage: 'Preset list timed out',
    );
    final payload = response['payload'] as Map<String, dynamic>;
    final presets = payload['presets'] as List<dynamic>? ?? const [];
    return presets
        .cast<Map<String, dynamic>>()
        .map(PresetSummary.fromJson)
        .toList(growable: false);
  }

  Future<void> savePreset(String name) => _request(
        'save_preset',
        {'name': name},
        timeoutMessage: 'Saving the preset timed out',
      );

  /// Everything a preset stores, plus the preset name, id and dirty flag:
  /// what [restoreRig] needs to undo a change.
  Future<Map<String, dynamic>> rigSnapshot() async =>
      (await _requestRaw('rig_snapshot', const {},
              timeoutMessage: 'Reading the rig timed out'))['payload']
          as Map<String, dynamic>;

  Future<void> restoreRig(Map<String, dynamic> snapshot) => _request(
        'restore_rig',
        snapshot,
        timeout: const Duration(seconds: 15),
        timeoutMessage: 'Restoring the rig timed out',
      );

  /// Saves the current rig over a saved preset (the loaded one by default),
  /// keeping its name.
  Future<void> updatePreset([String? id]) => _request(
        'update_preset',
        {if (id != null) 'id': id},
        timeoutMessage: 'Saving the preset timed out',
      );

  Future<void> newPreset() => _request(
        'new_preset',
        const {},
        timeoutMessage: 'New preset request timed out',
      );

  Future<void> loadPreset(String id) => _request(
        'load_preset',
        {'id': id},
        timeout: const Duration(seconds: 15),
        timeoutMessage: 'Loading the preset timed out',
      );

  Future<void> renamePreset(String id, String name) => _request(
        'rename_preset',
        {'id': id, 'name': name},
        timeoutMessage: 'Renaming the preset timed out',
      );

  Future<void> deletePreset(String id) => _request(
        'delete_preset',
        {'id': id},
        timeoutMessage: 'Deleting the preset timed out',
      );

  Future<void> _request(
    String type,
    Map<String, Object?> payload, {
    Duration timeout = const Duration(seconds: 5),
    required String timeoutMessage,
  }) async {
    await _requestRaw(
      type,
      payload,
      timeout: timeout,
      timeoutMessage: timeoutMessage,
    );
  }

  Future<Map<String, dynamic>> _requestRaw(
    String type,
    Map<String, Object?> payload, {
    Duration timeout = const Duration(seconds: 5),
    required String timeoutMessage,
  }) {
    final socket = _socket;
    if (socket == null) {
      return Future.error(
          const EngineException('Audio engine is not connected'));
    }
    _requestId += 1;
    final id = 'ui-$_requestId';
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    socket.writeln(jsonEncode({
      'api': 1,
      'id': id,
      'type': type,
      'payload': payload,
    }));
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw EngineException(timeoutMessage);
      },
    );
  }

  void _send(String type, Map<String, Object?> payload) {
    final socket = _socket;
    if (socket == null) return;
    _requestId += 1;
    socket.writeln(jsonEncode(
        {'api': 1, 'id': 'ui-$_requestId', 'type': type, 'payload': payload}));
  }

  void _handleLine(String line) {
    final message = jsonDecode(line) as Map<String, dynamic>;
    final id = message['id'] as String?;
    final pending = id == null ? null : _pending.remove(id);
    if (message['type'] == 'state') {
      ingestState(message['payload'] as Map<String, dynamic>);
      pending?.complete(message);
    } else if (message['type'] == 'presets' ||
        message['type'] == 'rig_snapshot') {
      pending?.complete(message);
    } else if (message['type'] == 'preview') {
      pending?.complete(message);
    } else if (message['type'] == 'riff' ||
        message['type'] == 'riffs' ||
        message['type'] == 'riff_buffer_status' ||
        message['type'] == 'tempo_estimate' ||
        message['type'] == 'riff_waveform') {
      pending?.complete(message);
    } else if (message['type'] == 'meters') {
      // An identical reading would only cost a full-window frame.
      final raw = jsonEncode(message['payload']);
      if (raw != _lastMeters) {
        _lastMeters = raw;
        _meters.add(
            MeterSnapshot.fromJson(message['payload'] as Map<String, dynamic>));
      }
    } else if (message['type'] == 'error') {
      final payload = message['payload'] as Map<String, dynamic>;
      pending?.completeError(EngineException(
          payload['message'] as String? ?? 'Engine request failed'));
    }
  }

  /// Publishes an engine state payload as the current snapshot: from the
  /// connection, or one a patch request returned (so the board and header
  /// update without waiting for the next poll).
  void ingestState(Map<String, dynamic> payload) {
    // The UI polls state twice a second; an unchanged state would rebuild
    // the whole screen for nothing.
    final raw = jsonEncode(payload);
    if (raw == _lastState || _snapshots.isClosed) return;
    _lastState = raw;
    _snapshots.add(EngineSnapshot.fromJson(payload));
  }

  void _disconnected() {
    _meterTimer?.cancel();
    _meterTimer = null;
    _socket = null;
    for (final pending in _pending.values) {
      pending.completeError(const EngineException('Audio engine disconnected'));
    }
    _pending.clear();
    if (!_snapshots.isClosed) {
      _lastState = null;
      _lastMeters = null;
      _snapshots.add(const EngineSnapshot.disconnected());
    }
    if (!_meters.isClosed) {
      _meters.add(const MeterSnapshot.silent());
    }
    _scheduleReconnect();
  }

  Future<void> dispose() async {
    _closed = true;
    _retry?.cancel();
    await _lines?.cancel();
    _meterTimer?.cancel();
    _socket?.destroy();
    await _snapshots.close();
    await _meters.close();
  }
}

/// Shown across the top of every workspace while the engine is offline: the
/// app keeps retrying on its own, and this says so.
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.onReconnect});

  final VoidCallback onReconnect;

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('offline-banner'),
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0x33ff8a7a),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xffff8a7a)),
        ),
        child: Row(children: [
          const Icon(Icons.cloud_off, size: 16, color: Color(0xffff8a7a)),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Audio engine offline: reconnecting automatically. Start it with tools/dev.sh if it is not running.',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
          TextButton(
            onPressed: onReconnect,
            child: const Text('RECONNECT NOW'),
          ),
        ]),
      );
}

class EngineException implements Exception {
  const EngineException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Catalog timestamps are ISO-8601 strings; tolerate epoch numbers too so a
/// format change can never crash list parsing.
DateTime? _parseTimestamp(Object? value) => switch (value) {
      final String text => DateTime.tryParse(text),
      final num seconds => DateTime.fromMillisecondsSinceEpoch(
          (seconds * 1000).round(),
          isUtc: true),
      _ => null,
    };

class CatalogModel {
  const CatalogModel({
    required this.name,
    required this.path,
    required this.sizeBytes,
    required this.source,
    required this.favorite,
    this.captureGroup,
    this.captureId,
    this.captureGroupName,
    this.gear,
    this.tags = const [],
    this.gainDb,
    this.includesCab,
    this.kind = 'nam',
    this.lastUsed,
  });

  factory CatalogModel.fromJson(Map<String, dynamic> json) => CatalogModel(
        name: json['name'] as String,
        path: json['path'] as String,
        sizeBytes: json['size_bytes'] as int,
        source: json['source'] as String? ?? 'local',
        favorite: json['favorite'] as bool? ?? false,
        captureGroup: json['capture_group'] as String?,
        captureId: json['capture_id'] as String?,
        captureGroupName: json['capture_group_name'] as String?,
        gear: json['gear'] as String?,
        tags: (json['tags'] is List ? json['tags'] as List : const [])
            .whereType<String>()
            .map((s) => s.trim().toLowerCase())
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList()
          ..sort(),
        gainDb: (json['gain_db'] as num?)?.toDouble(),
        includesCab: json['includes_cab'] as bool?,
        kind: json['kind'] as String? ?? 'nam',
        lastUsed: _parseTimestamp(json['last_used']),
      );

  final String name;
  final String path;
  final int sizeBytes;
  final String source;
  final bool favorite;
  final String? captureGroup;
  final String? captureId;
  final String? captureGroupName;
  final String? gear;
  final List<String> tags;
  final double? gainDb;
  final bool? includesCab;
  final String kind;
  final DateTime? lastUsed;

  CatalogModel withFavorite(bool value) => CatalogModel(
        name: name,
        path: path,
        sizeBytes: sizeBytes,
        source: source,
        favorite: value,
        captureGroup: captureGroup,
        captureId: captureId,
        captureGroupName: captureGroupName,
        gear: gear,
        tags: tags,
        gainDb: gainDb,
        includesCab: includesCab,
        kind: kind,
        lastUsed: lastUsed,
      );

  String get displayName => readableNamName(name);
  String get collectionName {
    final title = captureGroupName;
    return title == null || RegExp(r'^Tone \d+$').hasMatch(title)
        ? displayName
        : readableNamName(title);
  }

  static String readableNamName(String value) => value
      .replaceFirst(RegExp(r'\.(nam|wav)$', caseSensitive: false), '')
      .replaceFirst(RegExp(r'[-_]\d{5,}$'), '')
      .replaceAll(RegExp(r'[_-]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  String get category {
    final type = gear?.toLowerCase();
    if (type == 'pedal') return 'Pedals';
    if (type == 'amp' || type == 'amp-cab') return 'Amps';
    final text = '$name ${captureGroupName ?? ''}'.toLowerCase();
    final pedal = RegExp(
            r'\b(pedal|overdrive|distortion|fuzz|tubescreamer|tube screamer|klon|rat|ds[- ]?1|sd[- ]?1|ts[- ]?808|ts[- ]?9|big muff)\b')
        .hasMatch(text);
    final amp = RegExp(
            r'\b(amp|head|marshall|jcm|jcm[- ]?800|jcm[- ]?900|mesa|rectifier|boogie|peavey|5150|6505|twin|deluxe|champ|ac30|ac15|soldano|engl|roverb|rockerverb)\b')
        .hasMatch(text);
    return pedal == amp
        ? 'Unclassified'
        : pedal
            ? 'Pedals'
            : 'Amps';
  }

  String get sourceLabel =>
      source.startsWith('tone3000:') ? 'TONE3000' : 'LOCAL';

  String get sizeLabel {
    if (sizeBytes >= 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / 1024).toStringAsFixed(0)} KB';
  }
}

class Tone3000Status {
  const Tone3000Status({
    required this.available,
    required this.connected,
    this.authPending = false,
    this.selectedToneId,
    this.deviceAuthPending = false,
  });

  factory Tone3000Status.fromJson(Map<String, dynamic> json) => Tone3000Status(
        available: json['available'] as bool? ?? false,
        connected: json['connected'] as bool? ?? false,
        authPending: json['auth_pending'] as bool? ?? false,
        selectedToneId: json['selected_tone_id'] as String?,
        deviceAuthPending: json['device_auth_pending'] as bool? ?? false,
      );

  final bool available;
  final bool connected;
  final bool authPending;
  final String? selectedToneId;
  final bool deviceAuthPending;
}

class ToneMakerStatus {
  const ToneMakerStatus({
    required this.available,
    required this.tone3000Connected,
    this.toneMemoryAvailable = false,
  });

  factory ToneMakerStatus.fromJson(Map<String, dynamic> json) =>
      ToneMakerStatus(
        available: json['available'] as bool? ?? false,
        tone3000Connected: json['tone3000_connected'] as bool? ?? false,
        toneMemoryAvailable: json['tone_memory_available'] as bool? ?? false,
      );

  final bool available;
  final bool tone3000Connected;
  final bool toneMemoryAvailable;
}

class BackingTrackStatus {
  const BackingTrackStatus({required this.available});

  factory BackingTrackStatus.fromJson(Map<String, dynamic> json) =>
      BackingTrackStatus(available: json['available'] as bool? ?? false);

  final bool available;
}

class BackingTrack {
  const BackingTrack({
    required this.id,
    required this.riffId,
    required this.riffName,
    required this.style,
    required this.createdAt,
    required this.status,
    required this.durationSeconds,
    required this.strength,
    required this.genre,
    required this.bpm,
    this.path,
    this.error,
  });

  factory BackingTrack.fromJson(Map<String, dynamic> json) => BackingTrack(
        id: json['id'] as String,
        riffId: json['riff_id'] as String,
        riffName: json['riff_name'] as String? ?? 'Untitled Riff',
        style: json['style'] as String? ?? 'Backing track',
        createdAt: DateTime.fromMillisecondsSinceEpoch(
            json['created_at_ms'] as int? ?? 0),
        status: json['status'] as String? ?? 'failed',
        durationSeconds: json['duration_seconds'] as int? ?? 20,
        strength: (json['strength'] as num?)?.toDouble() ?? .65,
        genre: json['genre'] as String? ?? 'Unsorted',
        bpm: json['bpm'] as int? ?? 120,
        path: json['path'] as String?,
        error: json['error'] as String?,
      );

  final String id;
  final String riffId;
  final String riffName;
  final String style;
  final DateTime createdAt;
  final String status;
  final int durationSeconds;
  final double strength;
  final String genre;
  final int bpm;
  final String? path;
  final String? error;
}

class AiTonePlan {
  const AiTonePlan({
    required this.summary,
    required this.pedalQuery,
    required this.ampQuery,
    required this.intent,
    required this.controls,
    required this.effects,
  });

  factory AiTonePlan.fromJson(Map<String, dynamic> json) => AiTonePlan(
        summary: json['summary'] as String,
        pedalQuery: json['pedal_query'] as String,
        ampQuery: json['amp_query'] as String,
        intent: (json['intent'] as Map<String, dynamic>? ?? const {}).map(
          (key, value) => MapEntry(key, value.toString()),
        ),
        controls: (json['controls'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(key, (value as num).toDouble()),
        ),
        effects: (json['effects'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(key, value as bool),
        ),
      );

  final String summary;
  final String pedalQuery;
  final String ampQuery;
  final Map<String, String> intent;
  final Map<String, double> controls;
  final Map<String, bool> effects;
}

class AiToneRecommendation {
  const AiToneRecommendation({
    required this.id,
    required this.plan,
    required this.rigs,
    required this.rankingProvider,
    this.rankingNote,
  });

  factory AiToneRecommendation.fromJson(Map<String, dynamic> json) =>
      AiToneRecommendation(
        id: json['recommendation_id'] as String,
        plan: AiTonePlan.fromJson(json['plan'] as Map<String, dynamic>),
        rigs: (json['rigs'] as List<dynamic>? ?? const [])
            .cast<Map<String, dynamic>>()
            .map(AiToneRig.fromJson)
            .toList(growable: false),
        rankingProvider: json['ranking_provider'] as String? ?? 'openai',
        rankingNote: json['ranking_note'] as String?,
      );

  final String id;
  final AiTonePlan plan;
  final List<AiToneRig> rigs;
  final String rankingProvider;
  final String? rankingNote;
}

class AiToneRig {
  const AiToneRig({
    required this.label,
    required this.rationale,
    required this.pedal,
    required this.amp,
    required this.cabinet,
    required this.cabinetMode,
    this.rankingConfidence,
    this.rankingScore,
  });

  factory AiToneRig.fromJson(Map<String, dynamic> json) {
    final pedal = json['pedal'];
    final cabinet = json['cabinet'];
    return AiToneRig(
      label: json['label'] as String,
      rationale: json['rationale'] as String,
      pedal: pedal is Map<String, dynamic> ? RemoteTone.fromJson(pedal) : null,
      amp: RemoteTone.fromJson(json['amp'] as Map<String, dynamic>),
      cabinet:
          cabinet is Map<String, dynamic> ? RemoteTone.fromJson(cabinet) : null,
      cabinetMode: json['cabinet_mode'] as String? ?? 'manual',
      rankingConfidence: (json['ranking_confidence'] as num?)?.toDouble(),
      rankingScore: (json['ranking_score'] as num?)?.toDouble(),
    );
  }

  final String label;
  final String rationale;
  final RemoteTone? pedal;
  final RemoteTone amp;
  final RemoteTone? cabinet;
  final String cabinetMode;
  final double? rankingConfidence;
  final double? rankingScore;

  String get confidenceLabel {
    final confidence = rankingConfidence ?? 0;
    if (confidence >= .8) return 'HIGH';
    if (confidence >= .55) return 'MEDIUM';
    return 'LOW';
  }
}

class CabinetIr {
  const CabinetIr({required this.name, required this.path});

  factory CabinetIr.fromJson(Map<String, dynamic> json) => CabinetIr(
        name: json['name'] as String? ?? 'AI cabinet IR',
        path: json['path'] as String,
      );

  final String name;
  final String path;
}

class AiToneApplication {
  const AiToneApplication({
    required this.summary,
    required this.preModel,
    required this.ampModel,
    required this.cabinetIr,
    required this.controls,
    required this.effects,
    required this.memoryCandidate,
  });

  factory AiToneApplication.fromJson(Map<String, dynamic> json) {
    final preModel = json['pre_model'];
    final cabinetIr = json['cabinet_ir'];
    return AiToneApplication(
      summary: json['summary'] as String,
      preModel: preModel is Map<String, dynamic>
          ? CatalogModel.fromJson(preModel)
          : null,
      ampModel:
          CatalogModel.fromJson(json['amp_model'] as Map<String, dynamic>),
      cabinetIr: cabinetIr is Map<String, dynamic>
          ? CabinetIr.fromJson(cabinetIr)
          : null,
      controls: (json['controls'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(key, (value as num).toDouble()),
      ),
      effects: (json['effects'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(key, value as bool),
      ),
      memoryCandidate: Map<String, dynamic>.from(
          json['tone_memory'] as Map<String, dynamic>),
    );
  }

  final String summary;
  final CatalogModel? preModel;
  final CatalogModel ampModel;
  final CabinetIr? cabinetIr;
  final Map<String, double> controls;
  final Map<String, bool> effects;
  final Map<String, dynamic> memoryCandidate;

  String get memoryQuery => memoryCandidate['query'] as String? ?? summary;
}

class RemoteTone {
  const RemoteTone({
    required this.id,
    required this.name,
    required this.author,
    required this.gear,
  });

  factory RemoteTone.fromJson(Map<String, dynamic> json) => RemoteTone(
        id: json['id'] as String,
        name: json['name'] as String,
        author: json['author'] as String? ?? 'TONE3000',
        gear: json['gear'] as String? ?? 'NAM',
      );

  final String id;
  final String name;
  final String author;
  final String gear;
}

class RemoteModel {
  const RemoteModel(
      {required this.id, required this.toneId, required this.name});

  factory RemoteModel.fromJson(Map<String, dynamic> json) => RemoteModel(
        id: json['id'] as String,
        toneId: json['tone_id'] as String,
        name: json['name'] as String,
      );

  final String id;
  final String toneId;
  final String name;
}

class SelectedTone {
  const SelectedTone({required this.tone, required this.models});

  factory SelectedTone.fromJson(Map<String, dynamic> json) => SelectedTone(
        tone: RemoteTone.fromJson(json['tone'] as Map<String, dynamic>),
        models: (json['models'] as List<dynamic>? ?? const [])
            .cast<Map<String, dynamic>>()
            .map(RemoteModel.fromJson)
            .toList(growable: false),
      );

  final RemoteTone tone;
  final List<RemoteModel> models;
}

class CatalogClient {
  CatalogClient({String? socketPath})
      : socketPath = socketPath ??
            Platform.environment['PEDAL_CATALOG_SOCKET'] ??
            '/tmp/pedal-catalog.sock';

  final String socketPath;
  Future<Map<String, dynamic>> chordCommand(
          String command, Map<String, dynamic> payload) =>
      _payload('chords_$command', payload,
          timeout: const Duration(seconds: 90));
  int _requestId = 0;

  Future<Map<String, dynamic>> transcriptionCommand(
          String command, Map<String, dynamic> payload) =>
      _payload('transcription_$command', payload);

  Future<List<CatalogModel>> listModels() async {
    final response = await _request('list_models', const {});
    if (response['type'] == 'error') {
      final payload = response['payload'] as Map<String, dynamic>;
      throw CatalogException(
          payload['message'] as String? ?? 'Catalog request failed');
    }
    final payload = response['payload'] as Map<String, dynamic>;
    final models = payload['models'] as List<dynamic>? ?? const [];
    return models
        .cast<Map<String, dynamic>>()
        .map(CatalogModel.fromJson)
        .toList(growable: false);
  }

  /// Lists models of one [kind] ('nam' or 'ir'), optionally ordered by
  /// 'name' or 'recent'.
  Future<List<CatalogModel>> listModelsFor({String? kind, String? sort}) async {
    final payload = await _payload('list_models', {
      if (kind != null) 'kind': kind,
      if (sort != null) 'sort': sort,
    });
    return (payload['models'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>()
        .map(CatalogModel.fromJson)
        .toList(growable: false);
  }

  Future<ToneResults> tone3000Search({
    String? query,
    String? gear,
    String? sort,
    String? format,
    bool? verified,
    bool? calibrated,
    int page = 1,
    int pageSize = 12,
  }) async =>
      ToneResults.fromJson(await _payload(
        'tone3000_search',
        {
          if (query != null && query.isNotEmpty) 'query': query,
          if (gear != null) 'gear': gear,
          if (sort != null) 'sort': sort,
          if (format != null) 'format': format,
          if (verified == true) 'verified': true,
          if (calibrated == true) 'calibrated': true,
          'page': page,
          'page_size': pageSize,
        },
        timeout: const Duration(seconds: 20),
      ));

  Future<ToneResults> tone3000Trending({String? gear}) async =>
      ToneResults.fromJson(await _payload(
        'tone3000_trending',
        {if (gear != null) 'gear': gear},
        timeout: const Duration(seconds: 20),
      ));

  Future<ToneResults> tone3000Stream(
    String stream, {
    String? query,
    String? gear,
    int page = 1,
    int pageSize = 12,
  }) async =>
      ToneResults.fromJson(await _payload(
        'tone3000_stream',
        {
          'stream': stream,
          if (query != null && query.isNotEmpty) 'query': query,
          if (gear != null) 'gear': gear,
          'page': page,
          'page_size': pageSize,
        },
        timeout: const Duration(seconds: 20),
      ));

  Future<List<ToneVariant>> tone3000ToneModels(String toneId) async {
    final payload = await _payload('tone3000_tone_models', {'tone_id': toneId});
    return (payload['models'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ToneVariant.fromJson)
        .toList(growable: false);
  }

  Future<ToneLoadResult> tone3000Load(String toneId, {String? modelId}) async =>
      ToneLoadResult.fromJson(await _payload(
        'tone3000_load',
        {'tone_id': toneId, if (modelId != null) 'model_id': modelId},
        timeout: const Duration(seconds: 90),
      ));

  Future<bool> tone3000Favorite(String toneId, bool favorite) async {
    final payload = await _payload(
        'tone3000_favorite', {'tone_id': toneId, 'favorite': favorite});
    return payload['favorited'] as bool? ?? favorite;
  }

  Future<bool> setFavorite(String path, bool favorite) async {
    final payload =
        await _payload('set_favorite', {'path': path, 'favorite': favorite});
    return payload['favorite'] as bool? ?? favorite;
  }

  Future<void> touchModel(String path) async {
    await _payload('touch_model', {'path': path});
  }

  Future<DeviceAuth> beginTone3000DeviceAuth() async => DeviceAuth.fromJson(
      await _payload('tone3000_begin_device_auth', const {}));

  Future<List<CatalogModel>> refreshAndList() async {
    final response = await _request('refresh_models', const {});
    if (response['type'] == 'error') {
      final payload = response['payload'] as Map<String, dynamic>;
      throw CatalogException(
          payload['message'] as String? ?? 'Catalog refresh failed');
    }
    return listModels();
  }

  Future<void> syncToneTags(String toneId) async {
    await _payload('tone3000_sync_tags', {'tone_id': toneId});
  }

  Future<Tone3000Status> tone3000Status() async {
    final payload = await _payload('tone3000_status', const {});
    return Tone3000Status.fromJson(payload);
  }

  Future<ToneMakerStatus> toneMakerStatus() async {
    final payload = await _payload('tone_maker_status', const {});
    return ToneMakerStatus.fromJson(payload);
  }

  Future<BackingTrackStatus> backingTrackStatus() async {
    final payload = await _payload('backing_track_status', const {});
    return BackingTrackStatus.fromJson(payload);
  }

  Future<BackingTrack> createBackingTrack({
    required String riffId,
    required String style,
    required int durationSeconds,
    String genre = 'Unsorted',
    int bpm = 120,
  }) async {
    final payload = await _payload(
      'backing_track_create',
      {
        'riff_id': riffId,
        'style': style,
        'duration_seconds': durationSeconds,
        'strength': .65,
        'genre': genre,
        'bpm': bpm,
      },
      timeout: const Duration(seconds: 10),
    );
    return BackingTrack.fromJson(payload);
  }

  Future<List<BackingTrack>> listBackingTracks([String? riffId]) async {
    final payload = await _payload('backing_track_list', {
      if (riffId != null) 'riff_id': riffId,
    });
    return (payload['tracks'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(BackingTrack.fromJson)
        .toList(growable: false);
  }

  Future<AiToneRecommendation> requestAiTone(String prompt) async {
    final payload = await _payload(
      'tone_maker_recommend',
      {'prompt': prompt},
      timeout: const Duration(seconds: 45),
    );
    return AiToneRecommendation.fromJson(payload);
  }

  Future<AiToneApplication> applyAiTone(
    String recommendationId,
    int rigIndex,
  ) async {
    final payload = await _payload(
      'tone_maker_apply',
      {'recommendation_id': recommendationId, 'rig_index': rigIndex},
      timeout: const Duration(seconds: 75),
    );
    return AiToneApplication.fromJson(payload);
  }

  Future<void> saveToneMemory(
    Map<String, dynamic> candidate,
    String note,
  ) =>
      _payload(
        'tone_memory_save',
        {'candidate': candidate, 'note': note},
      );

  Future<String> beginTone3000Auth() async {
    final payload = await _payload('tone3000_begin_auth', const {});
    return payload['authorize_url'] as String;
  }

  Future<void> disconnectTone3000() async {
    await _payload('tone3000_disconnect', const {});
  }

  Future<SelectedTone> selectedTone3000() async {
    final payload = await _payload('tone3000_selected', const {});
    return SelectedTone.fromJson(payload);
  }

  Future<CatalogModel> downloadTone3000Model(
      String toneId, String modelId) async {
    final payload = await _payload(
      'tone3000_download',
      {'tone_id': toneId, 'model_id': modelId},
      timeout: const Duration(seconds: 60),
    );
    return CatalogModel.fromJson(payload['model'] as Map<String, dynamic>);
  }

  /// Whether the command bar's intent model answers (docs/command-bar-plan.md).
  Future<bool> intentAvailable() async {
    try {
      final status = await _payload('intent_status', const {},
          timeout: const Duration(seconds: 2));
      return status['available'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Asks the intent model what [text] means among the bar's [commands]
  /// and the rig's [controls]; see services/catalog/pedal_catalog/intent.py.
  Future<Map<String, dynamic>> interpret(String text,
          {String screen = '',
          List<Map<String, Object?>> commands = const [],
          List<Map<String, Object?>> controls = const []}) =>
      _payload(
          'intent_interpret',
          {
            'text': text,
            'screen': screen,
            'commands': commands,
            'controls': controls,
          },
          timeout: const Duration(seconds: 10));

  Future<Map<String, dynamic>> _payload(
    String type,
    Map<String, Object?> request, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final response = await _request(type, request, timeout: timeout);
    final payload = response['payload'] as Map<String, dynamic>? ?? const {};
    if (response['type'] == 'error') {
      throw CatalogException(
          payload['message'] as String? ?? 'Catalog request failed',
          code: payload['code'] as String?);
    }
    return payload;
  }

  Future<Map<String, dynamic>> _request(
    String type,
    Map<String, Object?> payload, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    _requestId += 1;
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress(socketPath, type: InternetAddressType.unix),
        0,
        timeout: const Duration(seconds: 2),
      );
      socket.writeln(jsonEncode({
        'api': 1,
        'id': 'catalog-$_requestId',
        'type': type,
        'payload': payload
      }));
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(timeout);
      return jsonDecode(line) as Map<String, dynamic>;
    } on SocketException {
      throw const CatalogException('Local catalog service is not running');
    } on TimeoutException {
      throw const CatalogException('Local catalog did not respond');
    } finally {
      socket?.destroy();
    }
  }
}

class CatalogException implements Exception {
  const CatalogException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

class ToneCard {
  const ToneCard({
    required this.id,
    required this.title,
    required this.format,
    this.gear,
    this.imageUrl,
    this.downloads,
    this.creatorName,
    this.verified = false,
    this.hasA2 = false,
    this.favorited,
    this.localPath,
  });

  factory ToneCard.fromJson(Map<String, dynamic> json) {
    final creator = json['creator'] as Map<String, dynamic>? ?? const {};
    return ToneCard(
      id: '${json['id']}',
      title: json['title'] as String? ?? 'Untitled',
      gear: json['gear'] as String?,
      format: json['format'] as String? ?? 'nam',
      imageUrl: json['image_url'] as String?,
      downloads: (json['downloads'] as num?)?.toInt(),
      creatorName: creator['name'] as String?,
      verified: creator['verified'] as bool? ?? false,
      hasA2: json['has_a2'] as bool? ?? false,
      favorited: json['favorited'] as bool?,
      localPath: json['local_path'] as String?,
    );
  }

  final String id;
  final String title;
  final String? gear;
  final String format;
  final String? imageUrl;
  final int? downloads;
  final String? creatorName;
  final bool verified;
  final bool hasA2;
  final bool? favorited;
  final String? localPath;

  ToneCard copyWith({bool? favorited, String? localPath}) => ToneCard(
        id: id,
        title: title,
        gear: gear,
        format: format,
        imageUrl: imageUrl,
        downloads: downloads,
        creatorName: creatorName,
        verified: verified,
        hasA2: hasA2,
        favorited: favorited ?? this.favorited,
        localPath: localPath ?? this.localPath,
      );
}

class ToneResults {
  const ToneResults({
    required this.tones,
    this.page = 1,
    this.totalPages,
    this.total,
  });

  factory ToneResults.fromJson(Map<String, dynamic> json) => ToneResults(
        tones: (json['tones'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ToneCard.fromJson)
            .toList(growable: false),
        page: (json['page'] as num?)?.toInt() ?? 1,
        totalPages: (json['total_pages'] as num?)?.toInt(),
        total: (json['total'] as num?)?.toInt(),
      );

  final List<ToneCard> tones;
  final int page;
  final int? totalPages;
  final int? total;
}

class ToneVariant {
  const ToneVariant({required this.id, required this.name, this.localPath});

  factory ToneVariant.fromJson(Map<String, dynamic> json) => ToneVariant(
        id: '${json['id']}',
        name: json['name'] as String? ?? '',
        localPath: json['local_path'] as String?,
      );

  final String id;
  final String name;
  final String? localPath;
}

class ToneLoadResult {
  const ToneLoadResult({required this.kind, required this.model});

  factory ToneLoadResult.fromJson(Map<String, dynamic> json) => ToneLoadResult(
        kind: json['kind'] as String? ?? 'nam',
        model: CatalogModel.fromJson(json['model'] as Map<String, dynamic>),
      );

  final String kind;
  final CatalogModel model;
}

class DeviceAuth {
  const DeviceAuth({
    required this.userCode,
    required this.verificationUri,
    this.verificationUriComplete,
    this.expiresIn = 600,
    this.interval = 5,
  });

  factory DeviceAuth.fromJson(Map<String, dynamic> json) => DeviceAuth(
        userCode: json['user_code'] as String? ?? '',
        verificationUri: json['verification_uri'] as String? ?? '',
        verificationUriComplete: json['verification_uri_complete'] as String?,
        expiresIn: (json['expires_in'] as num?)?.toInt() ?? 600,
        interval: (json['interval'] as num?)?.toInt() ?? 5,
      );

  final String userCode;
  final String verificationUri;
  final String? verificationUriComplete;
  final int expiresIn;
  final int interval;
}

/// A pedal's controls, as its panel shows them (the command bar's preview
/// uses the same list).
List<_ControlDefinition> _effectControlDefinitions(EffectKind effect) =>
    switch (effect) {
      EffectKind.gate => const [
          _ControlDefinition(
              'gate_threshold_db', 'THRESHOLD', -120, -10, 110, 'dB'),
          // How far a ringing note may fade below THRESHOLD before closing.
          _ControlDefinition(
              'gate_hysteresis_db', 'HYSTERESIS', 0, 30, 30, 'dB'),
          _ControlDefinition('gate_hold_ms', 'HOLD', 0, 500, 100, 'ms'),
          _ControlDefinition('gate_release_ms', 'RELEASE', 5, 1000, 199, 'ms'),
          _ControlDefinition('gate_range_db', 'REDUCTION', 0, 90, 90, 'dB'),
        ],
      EffectKind.dehiss => const [
          _ControlDefinition(
              'dehiss_threshold_db', 'THRESHOLD', -100, -30, 70, 'dB'),
          _ControlDefinition(
              'dehiss_frequency_hz', 'ABOVE', 1500, 8000, 65, 'Hz',
              logarithmic: true),
          _ControlDefinition('dehiss_range_db', 'REDUCTION', 0, 40, 40, 'dB'),
        ],
      EffectKind.demud => const [
          _ControlDefinition(
              'demud_threshold_db', 'THRESHOLD', -12, 6, 36, 'dB'),
          _ControlDefinition('demud_frequency_hz', 'FREQ', 120, 500, 60, 'Hz',
              logarithmic: true),
          _ControlDefinition('demud_range_db', 'MAX CUT', 0, 12, 12, 'dB'),
        ],
      EffectKind.compressor => const [
          _ControlDefinition(
              'compressor_threshold_db', 'THRESHOLD', -48, 0, 48, 'dB'),
          _ControlDefinition('compressor_ratio', 'RATIO', 1, 20, 38, ':1'),
          _ControlDefinition('compressor_attack_ms', 'ATTACK', .5, 50, 99, 'ms',
              logarithmic: true),
          _ControlDefinition(
              'compressor_release_ms', 'RELEASE', 30, 500, 94, 'ms',
              logarithmic: true),
          _ControlDefinition('compressor_mix', 'MIX', 0, 1, 20, '%',
              percent: true),
          _ControlDefinition('compressor_level_db', 'LEVEL', -12, 24, 36, 'dB'),
        ],
      EffectKind.eq => const [
          _ControlDefinition('eq_low_db', 'LOW', -12, 12, 48, 'dB'),
          _ControlDefinition('eq_mid_db', 'MID', -12, 12, 48, 'dB'),
          _ControlDefinition('eq_high_db', 'HIGH', -12, 12, 48, 'dB'),
        ],
      EffectKind.chorus => const [
          _ControlDefinition('chorus_rate_hz', 'RATE', 0.05, 8, 40, 'Hz'),
          _ControlDefinition('chorus_depth', 'DEPTH', 0, 1, 20, '%',
              percent: true),
          _ControlDefinition('chorus_mix', 'MIX', 0, 1, 20, '%', percent: true),
        ],
      EffectKind.flanger => const [
          _ControlDefinition('flanger_rate_hz', 'RATE', .05, 5, 40, 'Hz'),
          _ControlDefinition('flanger_depth', 'DEPTH', 0, 1, 20, '%',
              percent: true),
          _ControlDefinition('flanger_feedback', 'FEEDBACK', -.85, .85, 34, '%',
              percent: true),
          _ControlDefinition('flanger_mix', 'MIX', 0, 1, 20, '%',
              percent: true),
        ],
      EffectKind.tremolo => const [
          _ControlDefinition('tremolo_rate_hz', 'RATE', .1, 18, 55, 'Hz'),
          _ControlDefinition('tremolo_depth', 'DEPTH', 0, 1, 20, '%',
              percent: true),
        ],
      EffectKind.octaver => const [
          _ControlDefinition('octaver_mix', 'OCTAVE MIX', 0, 1, 20, '%',
              percent: true),
        ],
      EffectKind.delay => const [
          _ControlDefinition('delay_time_ms', 'TIME', 20, 1800, 89, 'ms'),
          _ControlDefinition('delay_feedback', 'FEEDBACK', 0, .92, 23, '%',
              percent: true),
          _ControlDefinition('delay_mix', 'MIX', 0, 1, 20, '%', percent: true),
          _ControlDefinition('delay_duck', 'DUCK', 0, 1, 20, '%',
              percent: true),
        ],
      EffectKind.reverb => const [
          _ControlDefinition('reverb_decay_seconds', 'DECAY', .3, 12, 47, 's'),
          _ControlDefinition('reverb_mix', 'MIX', 0, 1, 20, '%', percent: true),
          _ControlDefinition('reverb_duck', 'DUCK', 0, 1, 20, '%',
              percent: true),
        ],
      EffectKind.harmonizer => const [
          _ControlDefinition('harmonizer_key', 'KEY', 0, 11, 11, '',
              labels: scaleKeyNames),
          _ControlDefinition('harmonizer_scale', 'SCALE', 0, 5, 5, '',
              labels: harmonizerScaleNames),
          _ControlDefinition('harmonizer_interval', 'INTERVAL', -7, 7, 14, '',
              labels: harmonizerIntervalNames),
          _ControlDefinition('harmonizer_mix', 'HARMONY', 0, 1, 20, '%',
              percent: true),
        ],
    };

/// The drive's or amp's controls, as its panel shows them.
List<_ControlDefinition> _slotControlDefinitions(ModelSlot slot) => slot ==
        ModelSlot.pre
    ? const [
        _ControlDefinition('pedal_drive_db', 'DRIVE', -24, 24, 96, 'dB'),
        _ControlDefinition('pedal_mix', 'MIX', 0, 1, 20, '%', percent: true),
        _ControlDefinition('pedal_level_db', 'LEVEL', -24, 24, 96, 'dB'),
      ]
    : const [
        _ControlDefinition('amp_bass_db', 'BASS', -12, 12, 48, 'dB'),
        _ControlDefinition('amp_mid_db', 'MID', -12, 12, 48, 'dB'),
        _ControlDefinition('amp_treble_db', 'TREBLE', -12, 12, 48, 'dB'),
        _ControlDefinition('amp_volume_db', 'VOLUME', -24, 24, 96, 'dB'),
        _ControlDefinition('amp_tight_hz', 'TIGHT', 20, 300, 28, 'Hz'),
      ];
