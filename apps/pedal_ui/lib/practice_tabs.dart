part of 'main.dart';

/// Positions use sixteenth-note ticks; tempo belongs to a practice run only.
class PracticeTabNote {
  const PracticeTabNote(this.tick, this.string, this.fret);
  final int tick;
  final int string;
  final int fret;
  Map<String, dynamic> toJson() =>
      {'tick': tick, 'string': string, 'fret': fret};
}

class PracticeTab {
  const PracticeTab(
      {required this.id,
      required this.name,
      this.bars = 4,
      this.tuning = 'Standard',
      this.notes = const []});
  final String id;
  final String name;
  final int bars;
  final String tuning;
  final List<PracticeTabNote> notes;

  factory PracticeTab.fromJson(Map<String, dynamic> json) {
    final tab = PracticeTab(
        id: json['id'] as String,
        name: json['name'] as String,
        bars: json['bars'] as int,
        tuning: json['tuning'] as String,
        notes: (json['notes'] as List)
            .map((n) => PracticeTabNote(
                n['tick'] as int, n['string'] as int, n['fret'] as int))
            .toList());
    if (tab.bars < 1 ||
        tab.bars > 64 ||
        tab.name.trim().isEmpty ||
        !_tunings.any((t) => t.name == tab.tuning) ||
        tab.notes.map((n) => n.tick).toSet().length != tab.notes.length ||
        tab.notes.any((n) =>
            n.tick < 0 ||
            n.tick >= tab.bars * 16 ||
            n.string < 1 ||
            n.string > 6 ||
            n.fret < 0 ||
            n.fret > 24)) {
      throw const FormatException('Invalid practice tab');
    }
    return tab;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'bars': bars,
        'tuning': tuning,
        'notes': notes.map((n) => n.toJson()).toList()
      };

  DailyLesson lesson(int bpm) {
    final strings = _tunings.firstWhere((t) => t.name == tuning).notes;
    final sorted = [...notes]..sort((a, b) => a.tick.compareTo(b.tick));
    const names = [
      'C',
      'C#',
      'D',
      'D#',
      'E',
      'F',
      'F#',
      'G',
      'G#',
      'A',
      'A#',
      'B'
    ];
    return DailyLesson(
        title: name,
        subtitle: '$tuning // 4/4 // $bars BARS',
        coaching: 'Play each note as it reaches the fixed marker.',
        bpm: bpm,
        lengthBeats: bars * 4.0,
        stringLabels:
            strings.reversed.map((n) => n.substring(0, n.length - 1)).toList(),
        events: sorted.map((n) {
          final midi = (69 +
                      12 *
                          math.log(
                              _noteFrequency(strings[6 - n.string]) / 440) /
                          math.ln2)
                  .round() +
              n.fret;
          return DailyLessonEvent(
              '${names[midi % 12]}${midi ~/ 12 - 1}', '${n.string} / ${n.fret}',
              beat: n.tick / 4);
        }).toList());
  }
}

class PracticeTabStore {
  PracticeTabStore({String? path})
      : path = path ??
            '${File(PracticeHistoryStore._defaultPath()).parent.path}/practice-tabs.json';
  final String path;

  Future<List<PracticeTab>> load() async {
    final file = File(path);
    if (!await file.exists()) return [];
    return (jsonDecode(await file.readAsString()) as List)
        .map((j) => PracticeTab.fromJson(j as Map<String, dynamic>))
        .toList();
  }

  Future<void> save(List<PracticeTab> tabs) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final temp = File('$path.new');
    await temp.writeAsString(jsonEncode(tabs.map((t) => t.toJson()).toList()),
        flush: true);
    await temp.rename(path);
  }
}

class PracticeTabLibrary extends StatefulWidget {
  const PracticeTabLibrary(
      {required this.meters, this.onMetronomeChanged, this.store, super.key});
  final Stream<MeterSnapshot> meters;
  final Future<void> Function(bool, int)? onMetronomeChanged;
  final PracticeTabStore? store;
  @override
  State<PracticeTabLibrary> createState() => _PracticeTabLibraryState();
}

class _PracticeTabLibraryState extends State<PracticeTabLibrary> {
  late final _store = widget.store ?? PracticeTabStore();
  List<PracticeTab>? _tabs;
  String? _error;
  bool _busy = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final tabs = await _store.load();
      if (mounted) {
        setState(() {
          _tabs = tabs;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load tabs: $e');
    }
  }

  Future<void> _edit([PracticeTab? tab]) async {
    await showAeroControlBay<PracticeTab>(context,
        title: tab == null ? 'New practice tab' : 'Edit practice tab',
        icon: Icons.edit_note,
        heightFactor: .94,
        child: PracticeTabEditor(
            onSave: (result) async {
              final tabs = [..._tabs!.where((t) => t.id != result.id), result];
              await _store.save(tabs);
              if (mounted) {
                setState(() {
                  _tabs = tabs;
                  _error = null;
                });
              }
            },
            tab: tab ??
                PracticeTab(
                    id: DateTime.now().microsecondsSinceEpoch.toString(),
                    name: '')));
  }

  Future<void> _persist(List<PracticeTab> tabs) async {
    setState(() => _busy = true);
    try {
      await _store.save(tabs);
      if (mounted) {
        setState(() {
          _tabs = tabs;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() =>
            _error = 'Could not save tabs: $e. Your library was not changed.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play(PracticeTab tab) async {
    // No setup dialog: this tab's tempo and passes from last time,
    // changeable inside the practice sheet.
    final memory = PracticeMemory.instance;
    await memory.load();
    final key = 'bpm:tab:${tab.id}';
    if (!mounted) return;
    await showAeroControlBay<void>(context,
        title: 'Practice',
        icon: Icons.music_note,
        heightFactor: .92,
        child: DailyLessonSheet(
            meters: widget.meters,
            lesson: tab.lesson(memory.intOr(key, 80)),
            repeatCount: memory.intOr('practice:repeats', 2),
            customPractice: true,
            onTempoChanged: (bpm) => memory.set(key, bpm),
            onRepeatsChanged: (n) => memory.set('practice:repeats', n),
            onMetronomeChanged: widget.onMetronomeChanged));
  }

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FilledButton.icon(
            onPressed: _tabs == null || _busy ? null : () => _edit(),
            icon: const Icon(Icons.add),
            label: const Text('NEW PRACTICE TAB')),
        const SizedBox(height: 8),
        const Text(
            'Saved on this device • choose BPM and repeats when you play • no history entries'),
        if (_error != null)
          Text(_error!, style: const TextStyle(color: Color(0xffffb3bf))),
        if (_tabs == null && _error != null)
          TextButton(onPressed: _load, child: const Text('Retry')),
        Expanded(
            child: _tabs == null
                ? (_error == null
                    ? const Center(child: CircularProgressIndicator())
                    : const SizedBox())
                : _tabs!.isEmpty
                    ? const Center(
                        child: Text(
                            'Your practice library is empty. Create your first tab.'))
                    : ListView(children: [
                        for (final tab in _tabs!)
                          Card(
                              child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(tab.name,
                                            style: const TextStyle(
                                                fontSize: 21,
                                                fontWeight: FontWeight.w800)),
                                        Text(
                                            '${tab.tuning} • ${tab.bars} bars • ${tab.notes.length} notes'),
                                        Wrap(spacing: 8, children: [
                                          FilledButton.icon(
                                              onPressed:
                                                  _busy || tab.notes.isEmpty
                                                      ? null
                                                      : () => _play(tab),
                                              icon:
                                                  const Icon(Icons.play_arrow),
                                              label: const Text('Practice')),
                                          OutlinedButton.icon(
                                              onPressed: _busy
                                                  ? null
                                                  : () => _edit(tab),
                                              icon: const Icon(Icons.edit),
                                              label: const Text('Edit')),
                                          IconButton(
                                              tooltip: 'Delete ${tab.name}',
                                              icon: const Icon(
                                                  Icons.delete_outline),
                                              onPressed: _busy
                                                  ? null
                                                  : () async {
                                                      final yes = await showDialog<
                                                              bool>(
                                                          context: context,
                                                          builder: (c) =>
                                                              AlertDialog(
                                                                  title: Text(
                                                                      'Delete ${tab.name}?'),
                                                                  content:
                                                                      const Text(
                                                                          'This removes the saved practice tab.'),
                                                                  actions: [
                                                                    TextButton(
                                                                        onPressed: () => Navigator.pop(
                                                                            c,
                                                                            false),
                                                                        child: const Text(
                                                                            'Cancel')),
                                                                    FilledButton(
                                                                        onPressed: () => Navigator.pop(
                                                                            c,
                                                                            true),
                                                                        child: const Text(
                                                                            'Delete'))
                                                                  ]));
                                                      if (yes == true &&
                                                          mounted) {
                                                        await _persist(_tabs!
                                                            .where((t) =>
                                                                t.id != tab.id)
                                                            .toList());
                                                      }
                                                    }),
                                        ]),
                                      ])))
                      ])),
      ]));
}

class PracticeTabEditor extends StatefulWidget {
  const PracticeTabEditor({required this.tab, this.onSave, super.key});
  final PracticeTab tab;
  final Future<void> Function(PracticeTab)? onSave;
  @override
  State<PracticeTabEditor> createState() => _PracticeTabEditorState();
}

class _PracticeTabEditorState extends State<PracticeTabEditor> {
  late final _name = TextEditingController(text: widget.tab.name);
  late int _bars = widget.tab.bars;
  late String _tuning = widget.tab.tuning;
  late final List<PracticeTabNote> _notes = [...widget.tab.notes];
  int _grid = 4;
  bool _dirty = false, _allowClose = false;
  bool _saving = false;
  String? _error;
  final _scroll = ScrollController();
  @override
  void dispose() {
    _name.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
          context: context,
          builder: (c) =>
              AlertDialog(title: Text(title), content: Text(message), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('Continue'))
              ])) ??
      false;

  // Cursor: selected cell. String 1 is the top row (high e).
  int _curTick = 0, _curString = 1;
  final _focus = FocusNode();
  DateTime? _lastDigitAt;
  DateTime? _lastTapAt;
  (int, int)? _lastTapCell;
  List<int> _ticks = const [0];

  List<int> _visibleTicks() => {
        for (int t = 0; t < _bars * 16; t += _grid) t,
        ..._notes.map((n) => n.tick)
      }.toList()
        ..sort();

  PracticeTabNote? _noteAt(int tick, int string) =>
      _notes.where((n) => n.tick == tick && n.string == string).firstOrNull;

  void _setFret(int tick, int string, int fret) {
    _notes.removeWhere((n) => n.tick == tick);
    _notes.add(PracticeTabNote(tick, string, fret));
    _dirty = true;
  }

  void _removeAt(int tick, int string) {
    if (_noteAt(tick, string) == null) return;
    _notes.removeWhere((n) => n.tick == tick && n.string == string);
    _dirty = true;
  }

  void _moveCursor({int dTick = 0, int dString = 0}) {
    final ticks = _ticks;
    var i = ticks.indexOf(_curTick);
    if (i < 0) {
      i = ticks.lastIndexWhere((t) => t <= _curTick).clamp(0, ticks.length - 1);
    }
    final ni = (i + dTick).clamp(0, ticks.length - 1);
    setState(() {
      _curTick = ticks[ni];
      _curString = (_curString + dString).clamp(1, 6);
      _lastDigitAt = null;
    });
    _scrollToTick(ni);
  }

  void _scrollToTick(int index) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final left = index * 52.0, right = left + 52;
    if (left < pos.pixels) {
      _scroll.jumpTo(left.clamp(0.0, pos.maxScrollExtent));
    } else if (right > pos.pixels + pos.viewportDimension) {
      _scroll.jumpTo(
          (right - pos.viewportDimension).clamp(0.0, pos.maxScrollExtent));
    }
  }

  static const _digitKeys = [
    LogicalKeyboardKey.digit0,
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9
  ];
  static const _padKeys = [
    LogicalKeyboardKey.numpad0,
    LogicalKeyboardKey.numpad1,
    LogicalKeyboardKey.numpad2,
    LogicalKeyboardKey.numpad3,
    LogicalKeyboardKey.numpad4,
    LogicalKeyboardKey.numpad5,
    LogicalKeyboardKey.numpad6,
    LogicalKeyboardKey.numpad7,
    LogicalKeyboardKey.numpad8,
    LogicalKeyboardKey.numpad9
  ];

  KeyEventResult _onKey(KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    var d = _digitKeys.indexOf(k);
    if (d < 0) d = _padKeys.indexOf(k);
    if (d >= 0) {
      final now = DateTime.now();
      final prev = _noteAt(_curTick, _curString);
      var fret = d;
      final last = _lastDigitAt;
      if (e is KeyDownEvent &&
          prev != null &&
          last != null &&
          now.difference(last) < const Duration(milliseconds: 900) &&
          prev.fret * 10 + d <= 24) {
        fret = prev.fret * 10 + d;
      }
      setState(() => _setFret(_curTick, _curString, fret));
      _lastDigitAt = now;
    } else if (k == LogicalKeyboardKey.backspace ||
        k == LogicalKeyboardKey.delete) {
      setState(() {
        _removeAt(_curTick, _curString);
        _lastDigitAt = null;
      });
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _moveCursor(dTick: -1);
    } else if (k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.tab) {
      _moveCursor(dTick: 1);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      _moveCursor(dString: -1);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _moveCursor(dString: 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _tapCell(int tick, int string) {
    final now = DateTime.now();
    final isDouble = _lastTapCell == (tick, string) &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 350);
    _lastTapCell = (tick, string);
    _lastTapAt = isDouble ? null : now;
    setState(() {
      _curTick = tick;
      _curString = string;
      _lastDigitAt = null;
    });
    _focus.requestFocus();
    if (isDouble) _note(tick, string);
  }

  /// Fallback: type a fret in a dialog (double-click a cell).
  Future<void> _note(int tick, int string) async {
    final atTick = _notes.where((n) => n.tick == tick).firstOrNull;
    final result = await showDialog<int>(
        context: context,
        builder: (_) => _PracticeFretDialog(note: atTick, string: string));
    if (result == null || !mounted) return;
    setState(() {
      _notes.removeWhere((n) => n.tick == tick);
      if (result >= 0) _notes.add(PracticeTabNote(tick, string, result));
      _dirty = true;
    });
    _focus.requestFocus();
  }

  Widget _cell(int tick, int string) {
    final note = _noteAt(tick, string);
    final selected = tick == _curTick && string == _curString;
    final tint = LostChrome.lime.withValues(alpha: .18);
    return SizedBox(
        height: 48,
        child: Semantics(
            label: 'Bar ${tick ~/ 16 + 1}, tick ${tick % 16}, string $string',
            button: true,
            selected: selected,
            child: InkWell(
                canRequestFocus: false,
                onTap: () => _tapCell(tick, string),
                onSecondaryTap: () {
                  if (note == null) return;
                  setState(() => _removeAt(tick, string));
                },
                child: Container(
                    margin: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                        color: selected ? tint : null,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color:
                                selected ? LostChrome.lime : Colors.transparent,
                            width: 2)),
                    child: Stack(alignment: Alignment.center, children: [
                      Divider(color: LostChrome.ice.withValues(alpha: .4)),
                      if (note != null)
                        Container(
                            color: selected
                                ? Color.alphaBlend(tint, LostChrome.midnight)
                                : LostChrome.midnight,
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            child: Text('${note.fret}',
                                style: const TextStyle(
                                    fontSize: 20,
                                    color: LostChrome.pearl,
                                    fontWeight: FontWeight.w800))),
                    ])))));
  }

  @override
  Widget build(BuildContext context) {
    final strings =
        _tunings.firstWhere((t) => t.name == _tuning).notes.reversed.toList();
    // Include off-grid notes so switching to a coarser grid never hides data.
    final ticks = _ticks = _visibleTicks();
    return PopScope(
        canPop: !_saving && (!_dirty || _allowClose),
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop || !_dirty || _saving) return;
          if (await _confirm('Discard unsaved changes?',
                  'Save the tab to keep your edits.') &&
              mounted) {
            setState(() => _allowClose = true);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) Navigator.pop(context);
            });
          }
        },
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                      controller: _name,
                      maxLength: 80,
                      decoration:
                          const InputDecoration(labelText: 'Practice tab name'),
                      onChanged: (_) => setState(() => _dirty = true)),
                  Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        DropdownButton<String>(
                            value: _tuning,
                            items: [
                              for (final t in _tunings)
                                DropdownMenuItem(
                                    value: t.name, child: Text(t.name))
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                setState(() {
                                  _tuning = v;
                                  _dirty = true;
                                });
                              }
                            }),
                        Text('4/4 • $_bars bars'),
                        OutlinedButton.icon(
                            onPressed: _bars >= 64
                                ? null
                                : () => setState(() {
                                      _bars++;
                                      _dirty = true;
                                    }),
                            icon: const Icon(Icons.add),
                            label: const Text('Add bar')),
                        OutlinedButton.icon(
                            onPressed: _bars <= 1
                                ? null
                                : () async {
                                    final hasNotes = _notes
                                        .any((n) => n.tick >= (_bars - 1) * 16);
                                    if (hasNotes &&
                                        !await _confirm('Remove last bar?',
                                            'Notes in the last bar will be removed.')) {
                                      return;
                                    }
                                    if (mounted) {
                                      setState(() {
                                        _bars--;
                                        _notes.removeWhere(
                                            (n) => n.tick >= _bars * 16);
                                        _dirty = true;
                                      });
                                    }
                                  },
                            icon: const Icon(Icons.remove),
                            label: const Text('Remove bar')),
                      ]),
                  const SizedBox(height: 8),
                  const Text('PLACEMENT GRID',
                      style: TextStyle(
                          color: LostChrome.ice, fontWeight: FontWeight.w900)),
                  Wrap(spacing: 6, children: [
                    for (final entry in {
                      16: 'Whole',
                      8: 'Half',
                      4: 'Quarter',
                      2: 'Eighth',
                      1: 'Sixteenth'
                    }.entries)
                      ChoiceChip(
                          label: Text(entry.value),
                          selected: _grid == entry.key,
                          onSelected: (_) => setState(() => _grid = entry.key))
                  ]),
                  const SizedBox(height: 8),
                  const Text(
                      'Click a spot, then type the fret (0–24). Arrows move, Backspace deletes, right-click removes. One note per position; empty positions are rests.'),
                  const SizedBox(height: 12),
                  Focus(
                      focusNode: _focus,
                      onKeyEvent: (_, e) => _onKey(e),
                      child: Container(
                          decoration: BoxDecoration(
                              color: LostChrome.midnight,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: LostChrome.ice)),
                          clipBehavior: Clip.antiAlias,
                          child: Row(children: [
                            Column(children: [
                              const SizedBox(height: 40),
                              for (final label in strings)
                                SizedBox(
                                    width: 38,
                                    height: 48,
                                    child: Center(
                                        child: Text(label,
                                            style: const TextStyle(
                                                color: LostChrome.ice))))
                            ]),
                            Expanded(
                                child: Scrollbar(
                                    controller: _scroll,
                                    thumbVisibility: true,
                                    child: SingleChildScrollView(
                                        controller: _scroll,
                                        scrollDirection: Axis.horizontal,
                                        child: Row(children: [
                                          for (final tick in ticks)
                                            SizedBox(
                                                width: 52,
                                                child: Column(children: [
                                                  SizedBox(
                                                      height: 40,
                                                      child: Center(
                                                          child: Text(
                                                              '${tick ~/ 16 + 1}:${(tick % 16 / 4 + 1).toStringAsFixed(tick % 4 == 0 ? 0 : 2)}',
                                                              style: TextStyle(
                                                                  color: tick %
                                                                              16 ==
                                                                          0
                                                                      ? LostChrome
                                                                          .lime
                                                                      : LostChrome
                                                                          .ice,
                                                                  fontSize:
                                                                      11)))),
                                                  for (int string = 1;
                                                      string <= 6;
                                                      string++)
                                                    _cell(tick, string),
                                                ]))
                                        ])))),
                          ]))),
                  const SizedBox(height: 16),
                  if (_error != null)
                    Text(_error!,
                        style: const TextStyle(color: Color(0xffffb3bf))),
                  FilledButton.icon(
                      icon: const Icon(Icons.save),
                      label: const Text('SAVE TAB'),
                      onPressed: _saving
                          ? null
                          : () async {
                              if (_name.text.trim().isEmpty) {
                                setState(
                                    () => _error = 'Give your tab a name.');
                                return;
                              }
                              final result = PracticeTab(
                                  id: widget.tab.id,
                                  name: _name.text.trim(),
                                  bars: _bars,
                                  tuning: _tuning,
                                  notes: [..._notes]
                                    ..sort((a, b) => a.tick.compareTo(b.tick)));
                              setState(() => _saving = true);
                              try {
                                await widget.onSave?.call(result);
                              } catch (e) {
                                if (mounted) {
                                  setState(() {
                                    _saving = false;
                                    _error =
                                        'Could not save: $e. Your edits are still here.';
                                  });
                                }
                                return;
                              }
                              if (!mounted) return;
                              setState(() {
                                _saving = false;
                                _allowClose = true;
                              });
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted) Navigator.pop(context, result);
                              });
                            }),
                ])));
  }
}

class _PracticeFretDialog extends StatefulWidget {
  const _PracticeFretDialog({required this.note, required this.string});
  final PracticeTabNote? note;
  final int string;
  @override
  State<_PracticeFretDialog> createState() => _PracticeFretDialogState();
}

class _PracticeFretDialogState extends State<_PracticeFretDialog> {
  final _form = GlobalKey<FormState>();
  late final _fret = TextEditingController(text: '${widget.note?.fret ?? 0}');
  @override
  void dispose() {
    _fret.dispose();
    super.dispose();
  }

  void _save() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, int.parse(_fret.text));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text('String ${widget.string}'),
          content: Form(
              key: _form,
              child: TextFormField(
                  controller: _fret,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Fret (0–24)'),
                  onFieldSubmitted: (_) => _save(),
                  validator: (v) {
                    final n = int.tryParse(v ?? '');
                    return n == null || n < 0 || n > 24
                        ? 'Choose a fret from 0 to 24'
                        : null;
                  })),
          actions: [
            if (widget.note != null)
              TextButton(
                  onPressed: () => Navigator.pop(context, -1),
                  child: const Text('Delete note')),
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(onPressed: _save, child: const Text('Set note'))
          ]);
}
