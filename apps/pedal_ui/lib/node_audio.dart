part of 'main.dart';

/// Keeps Patch Lab's document and the engine's rig one and the same.
///
/// Every edit of [document] goes live: debounced, coalesced (one request in
/// flight, always the latest document), sent with `set_rig_document`. What
/// the engine plays comes back with `rig_document` — on connect, when a
/// snapshot shows the rig changed elsewhere (a board knob, a preset, a
/// capture), and after a refused edit — but never over local edits still on
/// their way, nor within [settle] of the last one.
class RigSync extends ChangeNotifier {
  RigSync(
    this.document,
    this.client, {
    this.debounce = const Duration(milliseconds: 60),
    this.settle = const Duration(milliseconds: 500),
  }) {
    document.addListener(_edited);
    _subscription = client.snapshots.listen(_snapshot);
    unawaited(reload());
  }

  final PatchDocument document;
  final ControlClient client;
  final Duration debounce, settle;
  StreamSubscription<EngineSnapshot>? _subscription;
  Timer? _debounce;

  /// Runs for [settle] after each edit: no reload lands meanwhile.
  Timer? _settle;
  bool _dirty = false, _sending = false, _disposed = false;
  bool _reloadWanted = false;

  /// The document has edits that can't be played (invalid routing, or the
  /// engine refused them); they stay in the editor, and nothing reloads
  /// over them until [revert] or the next edit.
  bool held = false;
  int _edits = 0, _reloadSeq = 0;

  /// Null until the engine has been seen; false while it is offline.
  bool? online;

  /// The rig is a custom patch (the board can't express it).
  bool custom = false;

  /// The document has been loaded from the engine at least once.
  bool loaded = false;

  /// Bumps whenever a load from the engine changed the document, so panels
  /// holding their own copy of values can start again from it.
  int loads = 0;

  /// Why the last edit was not applied.
  String? error;

  final _errors = StreamController<String>.broadcast();

  /// Each refused edit's message, for a snackbar.
  Stream<String> get errors => _errors.stream;

  bool get updating => _dirty || _sending;

  String get status => online == false
      ? 'Offline'
      : error != null
          ? 'Not applied: $error'
          : updating
              ? 'Updating…'
              : 'Live';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _edited() {
    if (_disposed || document.loading) return;
    _edits++;
    _dirty = true;
    held = false;
    error = null;
    _settle?.cancel();
    _settle = Timer(settle, _maybeReload);
    _debounce?.cancel();
    _debounce = Timer(debounce, () {
      _debounce = null;
      unawaited(_flush());
    });
    _notify();
  }

  Future<void> _flush() async {
    if (_disposed || _sending || !_dirty || _debounce != null) return;
    // Offline: kept, and sent when the engine is back.
    if (online == false) return;
    final invalid = document.validate();
    _dirty = false;
    if (invalid != null) {
      held = true;
      error = invalid;
      _notify();
      return;
    }
    final sent = _edits;
    // A snapshot of the document: later edits never change this request.
    final payload = <String, Object?>{
      'document': jsonDecode(jsonEncode(document.data)),
      'directory': document.assetDirectory,
    };
    _sending = true;
    _notify();
    try {
      final response = await client.patchRequest('set_rig_document', payload);
      if (_disposed) return;
      custom = response['custom'] == true;
      final state = response['state'];
      if (state is Map) client.ingestState(state.cast<String, dynamic>());
      if (sent == _edits) error = null;
    } catch (e) {
      if (_disposed) return;
      error = '$e';
      _errors.add(error!);
      // Keep the edit on screen with the reason (UNDO goes back to what
      // plays) rather than wiping it: what played before keeps playing.
      if (sent == _edits) held = true;
    } finally {
      _sending = false;
      if (!_disposed) {
        if (_dirty) unawaited(_flush());
        _maybeReload();
        _notify();
      }
    }
  }

  void _snapshot(EngineSnapshot snapshot) {
    if (_disposed) return;
    if (!snapshot.connected) {
      if (online != false) {
        online = false;
        _notify();
      }
      return;
    }
    final back = online != true;
    online = true;
    if (custom != snapshot.customPatch) custom = snapshot.customPatch;
    if (back && _dirty) {
      unawaited(_flush());
    } else {
      _reloadWanted = true;
      _maybeReload();
    }
    if (back) _notify();
  }

  /// Reloads when asked to, once no local edit is pending or in flight and
  /// the user has paused for [settle].
  void _maybeReload() {
    if (!_reloadWanted ||
        _disposed ||
        _dirty ||
        _sending ||
        held ||
        (_settle?.isActive ?? false)) {
      return;
    }
    _reloadWanted = false;
    unawaited(reload());
  }

  /// Loads what the engine plays into [document]. A later edit, or a newer
  /// reload, makes the answer stale.
  Future<void> reload() async {
    final seq = ++_reloadSeq, edits = _edits;
    try {
      final payload = await client.patchRequest('rig_document');
      final data = payload['document'];
      if (_disposed ||
          seq != _reloadSeq ||
          edits != _edits ||
          _dirty ||
          _sending ||
          data is! Map) {
        return;
      }
      custom = payload['custom'] == true;
      loaded = true;
      final copy = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
      if (document.loadRig(copy, payload['directory'] as String? ?? '/')) {
        loads++;
      }
      _notify();
    } catch (_) {
      // Offline or busy: the next snapshot asks again.
    }
  }

  /// Drops edits that can't be played and shows what plays.
  Future<void> revert() async {
    _debounce?.cancel();
    _debounce = null;
    _dirty = false;
    held = false;
    error = null;
    _edits++;
    _notify();
    await reload();
  }

  /// Back to the pedalboard: drops the custom patch.
  Future<void> backToBoard() async {
    await client.patchRequest('deactivate_patch');
    custom = false;
    await revert();
  }

  /// Makes [data] the rig straight away (an old draft, say); throws when
  /// the engine refuses it, changing nothing.
  Future<void> play(Map<String, dynamic> data, String directory) async {
    final response = await client.patchRequest(
        'set_rig_document', {'document': data, 'directory': directory});
    custom = response['custom'] == true;
    final state = response['state'];
    if (state is Map) client.ingestState(state.cast<String, dynamic>());
    await revert();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _settle?.cancel();
    _subscription?.cancel();
    _errors.close();
    document.removeListener(_edited);
    super.dispose();
  }
}

/// The Patch Lab draft autosaved before the editor became the rig itself.
/// Offered once: opening it plays it; either way it is then renamed.
class LegacyPatchDraft {
  LegacyPatchDraft(this.path, this.draft);
  final String path;
  final Map<String, dynamic> draft;

  static String get defaultPath => PracticeMemory.instance.path
      .replaceFirst('practice-state.json', 'patch-draft.json');

  /// The draft at [path] if it holds more than Input and Output.
  static Future<LegacyPatchDraft?> find(String path) async {
    try {
      final saved = jsonDecode(await File(path).readAsString()) as Map;
      final draft = (saved['draft'] as Map).cast<String, dynamic>();
      final document = draft['document'] as Map;
      final nodes = (document['graph'] as Map)['nodes'] as List;
      return nodes.length > 2 ? LegacyPatchDraft(path, draft) : null;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> get document =>
      (draft['document'] as Map).cast<String, dynamic>();
  String get directory => draft['asset_directory'] as String? ?? '/';

  Map<int, Offset> get positions => {
        for (final entry in ((draft['positions'] as Map?) ?? const {}).entries)
          if (int.tryParse('${entry.key}') case final id?)
            id: Offset(((entry.value as List)[0] as num).toDouble(),
                ((entry.value as List)[1] as num).toDouble()),
      };

  /// Moves the file aside so it is offered only once.
  Future<void> retire() async {
    try {
      await File(path)
          .rename(path.replaceFirst(RegExp(r'\.json$'), '.migrated.json'));
    } catch (_) {
      // Already gone.
    }
  }
}

class PatchAudioControls extends StatefulWidget {
  const PatchAudioControls(
      {super.key, required this.document, required this.client});
  final PatchDocument document;
  final ControlClient client;
  @override
  State<PatchAudioControls> createState() => _PatchAudioControlsState();
}

/// Offline preview of the document on a clip, and where its files live.
/// (Playing it on the guitar needs nothing: the document is the rig.)
class _PatchAudioControlsState extends State<PatchAudioControls> {
  bool _busy = false;
  String? _message;
  Process? _player;

  @override
  void dispose() {
    _player?.kill();
    super.dispose();
  }

  Future<void> preview() async {
    _player?.kill();
    setState(() {
      _busy = true;
      _message = null;
      _player = null;
    });
    // Snapshot the draft before awaiting; later edits never change an in-flight request.
    final payload = <String, Object?>{
      'document': jsonDecode(widget.document.encode()),
      'directory': widget.document.assetDirectory,
      if (widget.document.previewPath.trim().isNotEmpty)
        'path': widget.document.previewPath.trim(),
    };
    try {
      final response =
          await widget.client.patchRequest('render_patch', payload);
      if (!mounted) return;
      final player = await _startLocalAudioPlayback(response['path'] as String);
      if (!mounted) {
        player.kill();
        return;
      }
      setState(() {
        _player = player;
        _busy = false;
        _message =
            'Playing up to 30 seconds + 3-second tail${(response['attenuation_db'] as num? ?? 0) < 0 ? ' • level reduced to prevent clipping' : ''}';
      });
      unawaited(player.stdout.drain());
      unawaited(player.stderr.drain());
      unawaited(player.exitCode.then((exit) {
        if (mounted && identical(_player, player)) {
          setState(() {
            _player = null;
            if (exit != 0) _message = 'Playback stopped or failed ($exit)';
          });
        }
      }));
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> settings() async {
    final root = TextEditingController(text: widget.document.assetDirectory);
    final wav = TextEditingController(text: widget.document.previewPath);
    await showDialog<void>(
        context: context,
        builder: (context) => _OwnsControllers(
            controllers: [root, wav],
            child: AlertDialog(
                  title: const Text('Patch audio files'),
                  content: SingleChildScrollView(
                      child: SizedBox(
                          width: 560,
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            const Text(
                                'Choose the folder containing your NAM and IR files. Node asset paths are relative to this folder.'),
                            TextField(
                                controller: root,
                                decoration: InputDecoration(
                                    labelText: 'Asset folder • absolute path',
                                    suffixIcon: IconButton(
                                        tooltip: 'Choose a folder',
                                        icon: const Icon(Icons.folder_open),
                                        onPressed: () async {
                                          final chosen = await pickSystemFile(
                                              title: 'Choose the asset folder',
                                              directory: true);
                                          if (chosen != null) root.text = chosen;
                                        }))),
                            const SizedBox(height: 16),
                            TextField(
                                controller: wav,
                                decoration: InputDecoration(
                                    labelText: 'Preview WAV • absolute path',
                                    helperText:
                                        'Leave blank for the bundled guitar clip',
                                    suffixIcon: IconButton(
                                        tooltip: 'Choose a WAV',
                                        icon: const Icon(Icons.audio_file),
                                        onPressed: () async {
                                          final chosen = await pickSystemFile(
                                              title: 'Choose a preview WAV',
                                              filter: 'Wave audio | *.wav *.WAV');
                                          if (chosen != null) wav.text = chosen;
                                        }))),
                            const SizedBox(height: 12),
                            const Text(
                                'Preview plays through the system audio output. Live patches use the engine’s selected audio interface. NAMs must match the patch sample rate.'),
                          ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () {
                          setState(() {
                            widget.document.assetDirectory = root.text.trim();
                            widget.document.previewPath = wav.text.trim();
                            widget.document.changed();
                          });
                          Navigator.pop(context);
                        },
                        child: const Text('Save'))
                  ],
                )));
  }

  @override
  Widget build(BuildContext context) {
    final valid = widget.document.validate() == null;
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                    onPressed: _player != null
                        ? () {
                            _player?.kill();
                            setState(() {
                              _player = null;
                              _message = 'Preview stopped';
                            });
                          }
                        : !_busy && valid
                            ? preview
                            : null,
                    icon: Icon(_player != null ? Icons.stop : Icons.play_arrow),
                    label: Text(
                        _player != null ? 'Stop preview' : 'Preview clip')),
                IconButton(
                    tooltip: 'Patch audio files',
                    onPressed: _busy ? null : settings,
                    icon: const Icon(Icons.folder_open)),
                if (_busy)
                  const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2)),
              ]),
          Text(
              'Renders the patch on a clip through your speakers. What you play on the guitar is already this patch.',
              style: TextStyle(color: Aero.c.inkSoft)),
          if (_message != null)
            Text(_message!, maxLines: 3, overflow: TextOverflow.ellipsis),
        ]));
  }
}
