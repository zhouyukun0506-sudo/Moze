import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'app/moze_error_boundary.dart';

const mozeLayoutChannel = MethodChannel('com.openmausbot.android/frontend');

const mozeLayoutInventory = <String, Map<String, String>>{
  'home': {
    'status': 'Service status',
    'usage': 'OpenCode Go usage',
    'pinned': 'Pinned board or block',
    'bots': 'Bots',
    'recent': 'Recent conversations',
    'runs': 'Recent task runs',
    'quick': 'Quick access',
  },
  'inbox': {'filters': 'Inbox filters', 'messages': 'Messages'},
  'tasks': {
    'filters': 'Task filters',
    'routines': 'Schedules',
    'runs': 'Recent runs'
  },
  'boards': {'list': 'Board list', 'blocks': 'Board blocks'},
  'boardBlocks': {},
  'more': {
    'workspace': 'Workspace links',
    'tools': 'Tools',
    'app': 'App links'
  },
  'settings': {
    'workspace': 'Workspace settings',
    'account': 'Account settings',
    'tools': 'Tools and data',
    'chat': 'Chat settings',
    'app': 'App settings'
  },
  'advanced': {'mode': 'Advanced mode', 'tools': 'Builder tools'},
  'help': {'content': 'Help content'},
  'features': {'switches': 'Feature switches'},
  'vault': {'credentials': 'Credential vault'},
  'devices': {'device': 'This device', 'connections': 'Connections'},
  'appearance': {'theme': 'Theme', 'language': 'Language', 'motion': 'Motion'},
  'models': {'content': 'Model and provider settings'},
  'chat': {
    'toolbar': 'Chat toolbar',
    'model': 'Model selector',
    'timer': 'Thinking status',
    'messages': 'Conversation',
    'virtualScreens': 'Virtual screen picker',
    'threads': 'Conversation switcher',
    'newThread': 'New conversation action',
    'threadActions': 'Conversation actions',
    'tools': 'Chat tools menu',
    'board': 'Board split action',
    'composer': 'Message composer',
    'composerTools': 'Attachment and options action',
    'composerField': 'Message input field',
    'sendAction': 'Send or stop action',
    'voice': 'Voice input action'
  },
  'navigation': {
    'home': 'Home',
    'inbox': 'Inbox',
    'tasks': 'Tasks',
    'boards': 'Board',
    'more': 'More'
  },
};

class MozeLayoutConfig {
  MozeLayoutConfig(this.pages, {this.density = 'comfortable'});

  final Map<String, List<Map<String, Object?>>> pages;
  final String density;

  factory MozeLayoutConfig.defaults() => MozeLayoutConfig({
        for (final page in mozeLayoutInventory.entries)
          page.key: [
            for (final item in page.value.entries)
              {
                'id': item.key,
                'visible': true,
                'collapsed': false,
                'width': 1.0
              }
          ],
      });

  factory MozeLayoutConfig.parse(Object? raw) {
    final source =
        raw is Map ? Map<String, Object?>.from(raw) : <String, Object?>{};
    final storedPages = source['pages'] is Map
        ? Map<String, Object?>.from(source['pages'] as Map)
        : <String, Object?>{};
    final defaults = MozeLayoutConfig.defaults();
    for (final page in mozeLayoutInventory.entries) {
      final stored = storedPages[page.key];
      final rows = stored is List
          ? stored
              .whereType<Map>()
              .map((row) => Map<String, Object?>.from(row))
              .toList()
          : <Map<String, Object?>>[];
      final byId = {for (final row in rows) '${row['id']}': row};
      defaults.pages[page.key] = [
        ...rows.where((row) => page.value.containsKey('${row['id']}')),
        for (final id in page.value.keys)
          if (!byId.containsKey(id))
            {'id': id, 'visible': true, 'collapsed': false, 'width': 1.0},
      ];
    }
    for (final entry in storedPages.entries) {
      final pageId = entry.key;
      if ((!pageId.startsWith('board:') && !pageId.startsWith('native:')) ||
          defaults.pages.containsKey(pageId)) {
        continue;
      }
      final rows = entry.value is List
          ? (entry.value as List)
              .whereType<Map>()
              .map((row) => Map<String, Object?>.from(row))
              .toList()
          : <Map<String, Object?>>[];
      defaults.pages[pageId] = rows;
    }
    return MozeLayoutConfig(defaults.pages,
        density: source['density'] as String? ?? 'comfortable');
  }

  Map<String, Object?> toJson() =>
      {'version': 1, 'density': density, 'pages': pages};

  MozeLayoutConfig copy() => MozeLayoutConfig.parse(toJson());
}

class MozeLayoutStore {
  MozeLayoutStore._();
  static final shared = MozeLayoutStore._();
  MozeLayoutConfig config = MozeLayoutConfig.defaults();
  List<MozeLayoutConfig> history = [];
  bool loaded = false;

  bool _valid(Object? raw) =>
      raw is Map && raw['version'] == 1 && raw['pages'] is Map;

  Future<void> load() async {
    if (loaded) return;
    try {
      final record = await mozeLayoutChannel
          .invokeMapMethod<String, Object?>('getMozeLayoutConfig');
      final saved = record?['config'];
      history = (record?['history'] as List? ?? const [])
          .where(_valid)
          .map((e) => MozeLayoutConfig.parse(e))
          .toList();
      if (_valid(saved)) {
        config = MozeLayoutConfig.parse(saved);
      } else {
        config = history.isNotEmpty
            ? history.last.copy()
            : MozeLayoutConfig.defaults();
      }
    } catch (_) {
      config = MozeLayoutConfig.defaults();
    }
    loaded = true;
  }

  Future<void> save(MozeLayoutConfig next) async {
    await mozeLayoutChannel
        .invokeMethod<void>('saveMozeLayoutConfig', {'config': next.toJson()});
    if (jsonEncode(config.toJson()) != jsonEncode(next.toJson()))
      history = [...history, config.copy()].take(20).toList();
    config = next.copy();
  }
}

/// Renders app-bar actions in the saved component order with a compact,
/// scrollable strip. The edit action is hosted by the caller and stays outside
/// this widget so layout recovery remains reachable when every item is hidden.
class MozeConfiguredToolbar extends StatefulWidget {
  const MozeConfiguredToolbar({
    required this.pageId,
    required this.actions,
    this.compactWidth = 132,
    this.expandedWidth = 232,
    super.key,
  });

  final String pageId;
  final Map<String, Widget> actions;
  final double compactWidth;
  final double expandedWidth;

  @override
  State<MozeConfiguredToolbar> createState() => _MozeConfiguredToolbarState();
}

class _MozeConfiguredToolbarState extends State<MozeConfiguredToolbar> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final rows = MozeLayoutStore.shared.config.pages[widget.pageId] ?? const [];
    final visible = <String>[];
    for (final row in rows) {
      final id = '${row['id']}';
      if (row['visible'] != false &&
          widget.actions.containsKey(id) &&
          !visible.contains(id)) {
        visible.add(id);
      }
    }
    final configuredIds = rows.map((row) => '${row['id']}').toSet();
    for (final id in widget.actions.keys) {
      if (!configuredIds.contains(id) && !visible.contains(id)) visible.add(id);
    }
    final maxWidth = math.max(0.0, MediaQuery.sizeOf(context).width - 220);
    final width = math.min(
        maxWidth, _expanded ? widget.expandedWidth : widget.compactWidth);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        key: const ValueKey('toolbar-expand'),
        tooltip: _expanded ? 'Collapse toolbar' : 'Expand toolbar',
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
        padding: EdgeInsets.zero,
        onPressed: () => setState(() => _expanded = !_expanded),
        icon: Icon(_expanded ? Icons.chevron_right : Icons.chevron_left),
      ),
      SizedBox(
        width: width,
        height: kToolbarHeight,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final id in visible)
              KeyedSubtree(
                key: ValueKey('toolbar:$id'),
                child: widget.actions[id]!,
              ),
          ]),
        ),
      ),
    ]);
  }
}

class MozeLayoutEditorPage extends StatefulWidget {
  const MozeLayoutEditorPage({
    required this.pageId,
    this.onSaved,
    this.componentLabels = const {},
    this.collapsibleIds = const {},
    this.resizableIds = const {},
    this.lockedIds = const {},
    super.key,
  });
  final String pageId;
  final VoidCallback? onSaved;
  final Map<String, String> componentLabels;
  final Set<String> collapsibleIds;
  final Set<String> resizableIds;
  final Set<String> lockedIds;
  @override
  State<MozeLayoutEditorPage> createState() => _MozeLayoutEditorPageState();
}

class _MozeLayoutEditorPageState extends State<MozeLayoutEditorPage> {
  final _store = MozeLayoutStore.shared;
  late MozeLayoutConfig _draft;
  final List<MozeLayoutConfig> _undo = [];
  final List<MozeLayoutConfig> _redo = [];
  bool _ready = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _draft = _store.config.copy();
    _load();
  }

  Future<void> _load() async {
    await _store.load();
    if (!mounted) return;
    setState(() {
      _draft = _store.config.copy();
      _ready = true;
    });
  }

  List<Map<String, Object?>> get _items => _draft.pages[widget.pageId] ?? [];
  void _checkpoint() {
    _undo.add(_draft.copy());
    _redo.clear();
  }

  void _undoChange() {
    if (_undo.isEmpty) return;
    _redo.add(_draft.copy());
    setState(() => _draft = _undo.removeLast());
  }

  void _redoChange() {
    if (_redo.isEmpty) return;
    _undo.add(_draft.copy());
    setState(() => _draft = _redo.removeLast());
  }

  void _move(int from, int to) {
    _checkpoint();
    setState(() {
      final rows = _items;
      final row = rows.removeAt(from);
      rows.insert(to, row);
    });
  }

  void _toggle(int index, String key) {
    _checkpoint();
    setState(() => _items[index][key] = !(_items[index][key] == true));
  }

  void _resetPage() {
    _checkpoint();
    final defaults = MozeLayoutConfig.defaults();
    final inventory = defaults.pages[widget.pageId];
    setState(() => _draft.pages[widget.pageId] = inventory ??
        [
          for (final entry in widget.componentLabels.entries)
            {
              'id': entry.key,
              'visible': true,
              'collapsed': false,
              'width': 1.0,
            }
        ]);
  }

  void _resetAll() {
    _checkpoint();
    setState(() => _draft = MozeLayoutConfig.defaults());
  }

  Future<void> _restoreHistory() async {
    final history = _store.history.reversed.toList();
    if (history.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No saved layout history yet.')));
      return;
    }
    final selected = await showModalBottomSheet<MozeLayoutConfig>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Restore a saved layout')),
          for (var i = 0; i < history.length; i++)
            ListTile(
              leading: const Icon(Icons.history),
              title: Text('Saved layout ${history.length - i}'),
              subtitle: Text(
                  '${history[i].pages.length} pages · ${history[i].density} density'),
              onTap: () => Navigator.pop(context, history[i]),
            ),
        ]),
      ),
    );
    if (selected == null || !mounted) return;
    _checkpoint();
    setState(() => _draft = selected.copy());
  }

  Future<void> _editNavigation() async {
    await Navigator.of(context).push<bool>(MozePageRoute(
        builder: (_) => const MozeLayoutEditorPage(pageId: 'navigation')));
    if (mounted) setState(() => _draft = _store.config.copy());
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await _store.save(_draft);
      widget.onSaved?.call();
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not save layout: $error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.pageId[0].toUpperCase() + widget.pageId.substring(1);
    return Scaffold(
      appBar: AppBar(title: Text('Edit $title page'), actions: [
        if (widget.pageId != 'navigation')
          IconButton(
              tooltip: 'Edit bottom navigation',
              onPressed: _editNavigation,
              icon: const Icon(Icons.dock)),
        IconButton(
            tooltip: 'Restore history',
            onPressed: _restoreHistory,
            icon: const Icon(Icons.history)),
        IconButton(
            tooltip: 'Undo',
            onPressed: _undo.isEmpty ? null : _undoChange,
            icon: const Icon(Icons.undo)),
        IconButton(
            tooltip: 'Redo',
            onPressed: _redo.isEmpty ? null : _redoChange,
            icon: const Icon(Icons.redo)),
      ]),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : ReorderableListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              onReorderItem: _move,
              children: [for (var i = 0; i < _items.length; i++) _item(i)],
            ),
      bottomNavigationBar: SafeArea(
          child: Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(spacing: 8, alignment: WrapAlignment.end, children: [
                DropdownButton<String>(
                    value: _draft.density,
                    onChanged: (value) {
                      if (value == null) return;
                      _checkpoint();
                      setState(() => _draft =
                          MozeLayoutConfig(_draft.pages, density: value));
                    },
                    items: const [
                      DropdownMenuItem(
                          value: 'compact', child: Text('Compact')),
                      DropdownMenuItem(
                          value: 'comfortable', child: Text('Comfortable')),
                      DropdownMenuItem(
                          value: 'spacious', child: Text('Spacious')),
                    ]),
                TextButton(
                    onPressed: _resetPage, child: const Text('Reset page')),
                TextButton(
                    onPressed: _resetAll, child: const Text('Global defaults')),
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: _busy ? null : _save,
                    child: Text(_busy ? 'Saving…' : 'Save layout')),
              ]))),
    );
  }

  Widget _item(int index) {
    final row = _items[index];
    final id = '${row['id']}';
    final title = widget.componentLabels[id] ??
        mozeLayoutInventory[widget.pageId]?[id] ??
        id;
    return Card(
        key: ValueKey(id),
        child: ListTile(
          leading: ReorderableDragStartListener(
              index: index, child: const Icon(Icons.drag_handle)),
          title: Text(title),
          subtitle: Text(id),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Switch(
                value: row['visible'] != false,
                onChanged: widget.lockedIds.contains(id)
                    ? null
                    : (_) => _toggle(index, 'visible')),
            if (widget.collapsibleIds.contains(id) ||
                widget.resizableIds.contains(id))
              PopupMenuButton<String>(
                tooltip: 'Component options',
                onSelected: (value) {
                  if (value == 'collapse') _toggle(index, 'collapsed');
                  if (value.startsWith('width:')) {
                    _checkpoint();
                    setState(() => row['width'] =
                        double.tryParse(value.substring(6)) ?? 1.0);
                  }
                },
                itemBuilder: (context) => [
                  if (widget.collapsibleIds.contains(id))
                    CheckedPopupMenuItem(
                        value: 'collapse',
                        checked: row['collapsed'] == true,
                        child: const Text('Collapsed')),
                  if (widget.resizableIds.contains(id)) ...[
                    for (final fraction in const [1.0, 0.75, 0.5])
                      CheckedPopupMenuItem(
                          value: 'width:$fraction',
                          checked: (row['width'] as num? ?? 1).toDouble() ==
                              fraction,
                          child: Text('${(fraction * 100).round()}% width')),
                  ],
                ],
              ),
          ]),
        ));
  }
}
