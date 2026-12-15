part of 'chat.dart';

String _stickerName(Json item) {
  final title = (item['name'] as String?)?.trim();
  final raw = title == null || title.isEmpty ? _attachmentName(item) : title;
  final label = raw
      .replaceFirst(
        RegExp(
          r'\.(png|gif|webp|apng|jpe?g|bmp|avif|tiff?|ico|svg)$',
          caseSensitive: false,
        ),
        '',
      )
      .trim();
  return label.isEmpty ? '表情' : label;
}

bool _animated(Json item) =>
    item['animated'] == true ||
    item['animated'] == null && item['mimeType'] == 'image/gif';

bool _nativeSticker(Json item) => const {
  'image/gif',
  'image/webp',
  'image/png',
  'image/jpeg',
  'image/bmp',
}.contains(item['mimeType']);

/// A download belongs to the paired workspace. Dismissing the sheet or
/// changing packs doesn't interrupt it. Pause keeps verified files and offsets.
class _StickerDownloads extends ChangeNotifier {
  _StickerDownloads(this.resources);
  final CompanionResources resources;
  bool active = false;
  bool _stop = false;
  bool _disposed = false;
  String? message;
  int done = 0, total = 0;
  final saved = <String>{};

  void stop() {
    _stop = true;
  }

  void reset() {
    stop();
    saved.clear();
    message = null;
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }

  Future<void> start(String room, List<Json> packs) async {
    if (active || _disposed) return;
    active = true;
    _stop = false;
    done = 0;
    total = packs.fold(0, (sum, p) => sum + (p['count'] as int));
    message = '正在准备下载';
    notifyListeners();
    var failures = 0;
    try {
      for (final pack in packs) {
        if (_stop) break;
        final items = await resources.items(room, pack);
        var index = 0;
        Future<void> worker() async {
          while (!_stop && index < items.length) {
            final item = items[index++];
            try {
              await resources.download(room, item, cancelled: () => _stop);
              if (_stop) return;
              saved.add(item['sha256'] as String);
              done++;
            } catch (_) {
              if (_stop) return;
              failures++;
              if (resources.connection() == null || failures >= 3) {
                _stop = true;
                return;
              }
            }
            message = '下载中  $done / $total';
            if (!_disposed) notifyListeners();
          }
        }

        await Future.wait([worker(), worker()]);
      }
    } catch (_) {
      failures++;
    } finally {
      active = false;
      message = failures > 0
          ? '下载中断，点下载可继续'
          : _stop
          ? '已暂停，点下载可继续'
          : null;
      if (!_disposed) notifyListeners();
    }
  }
}

class _StickerPicker extends StatefulWidget {
  const _StickerPicker({
    required this.resources,
    required this.downloads,
    required this.room,
    required this.index,
    required this.onSelect,
    this.initial,
  });
  final CompanionResources resources;
  final _StickerDownloads downloads;
  final String room;
  final ValueNotifier<List<Json>> index;
  final ValueChanged<String> onSelect;
  final String? initial;
  @override
  State<_StickerPicker> createState() => _StickerPickerState();
}

class _StickerPickerState extends State<_StickerPicker> {
  List<Json> _packs = [];
  List<Json> _items = [];
  final _saved = <String>{};
  Json? _selected;
  Object? _error;
  int _generation = 0;
  bool _loading = true;
  final _tabs = ScrollController();
  final _selectedTab = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.index.addListener(_useIndex);
    _useIndex();
  }

  @override
  void dispose() {
    widget.index.removeListener(_useIndex);
    _tabs.dispose();
    super.dispose();
  }

  void _useIndex() {
    final index = widget.index.value;
    _packs = [
      ...index.where((p) => p['builtin'] != true),
      ...index.where((p) => p['builtin'] == true),
    ];
    final id = _selected?['id'] ?? widget.initial;
    final next =
        _packs.where((p) => p['id'] == id).firstOrNull ?? _packs.firstOrNull;
    if (next == null) {
      _generation++;
      setState(() {
        _selected = null;
        _items = [];
        _loading = false;
      });
      return;
    }
    if (_error == null &&
        next['revision'] == _selected?['revision'] &&
        next['id'] == _selected?['id']) {
      setState(() => _selected = next);
    } else {
      _select(next);
    }
  }

  Future<void> _select(Json pack) async {
    final gen = ++_generation;
    setState(() {
      _selected = pack;
      _loading = true;
      _error = null;
      _items = [];
      _saved.clear();
    });
    widget.onSelect(pack['id'] as String);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _selectedTab.currentContext;
      if (context != null && gen == _generation) {
        Scrollable.ensureVisible(
          context,
          alignment: .5,
          duration: const Duration(milliseconds: 180),
        );
      }
    });
    try {
      final items = await widget.resources.items(widget.room, pack);
      if (!mounted || gen != _generation) return;
      setState(() {
        _loading = false;
        _items = items;
      });
      final found = <String>{};
      for (var start = 0; start < items.length; start += 24) {
        if (!mounted || gen != _generation) return;
        await Future.wait(
          items.skip(start).take(24).map((item) async {
            if (await widget.resources.saved(item) != null) {
              found.add(item['sha256'] as String);
            }
          }),
        );
      }
      if (mounted && gen == _generation) setState(() => _saved.addAll(found));
    } catch (error) {
      if (mounted && gen == _generation) {
        setState(() {
          _loading = false;
          _error = error;
        });
      }
    }
  }

  bool _has(Json item) =>
      _saved.contains(item['sha256']) ||
      widget.downloads.saved.contains(item['sha256']);

  Future<void> _preview(Json item) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => Dialog(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: min(240.0, MediaQuery.sizeOf(context).width * .56),
                child: _StickerArt(
                  resources: widget.resources,
                  room: widget.room,
                  item: item,
                  original: true,
                  pixels: 600,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _stickerName(item),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('返回'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('添加'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || !_items.contains(item)) return;
    if (accepted == true) {
      Navigator.pop(context, item);
      return;
    }
    if (await widget.resources.saved(item) != null && mounted) {
      setState(() => _saved.add(item['sha256'] as String));
    }
  }

  Widget _header(BuildContext context, bool short) {
    final colors = Theme.of(context).colorScheme;
    final jobs = widget.downloads;
    final missing = _items.where((item) => !_has(item)).toList();
    final complete = _items.isNotEmpty && missing.isEmpty;
    final remaining = missing.fold<int>(
      0,
      (sum, item) => sum + (item['size'] as int),
    );
    final total = _packs.fold<int>(
      0,
      (sum, p) => sum + (p['bytes'] as int? ?? 0),
    );
    return Padding(
      padding: const EdgeInsets.only(left: 18, right: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '表情',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (!short)
                  Text(
                    jobs.message ?? '轻点添加，长按预览',
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          if (jobs.active)
            TextButton.icon(
              onPressed: jobs.stop,
              icon: const Icon(Icons.pause_rounded, size: 18),
              label: Text(short ? '${jobs.done}/${jobs.total}' : '暂停'),
            )
          else if (complete)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.offline_pin_outlined,
                  size: 17,
                  color: colors.primary,
                ),
                const SizedBox(width: 4),
                Text(
                  '已下载',
                  style: TextStyle(color: colors.primary, fontSize: 13),
                ),
              ],
            )
          else if (_items.isNotEmpty)
            TextButton.icon(
              style: TextButton.styleFrom(
                backgroundColor: colors.surfaceContainerLow,
                minimumSize: const Size(44, 34),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              onPressed: () => jobs.start(widget.room, [_selected!]),
              icon: const Icon(Icons.download_rounded, size: 18),
              label: Text(
                MediaQuery.textScalerOf(context).scale(12) > 18
                    ? '下载'
                    : '下载 ${_fileSize(remaining)}',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          PopupMenuButton<String>(
            tooltip: '表情包选项',
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (choice) {
              if (choice == 'all') jobs.start(widget.room, _packs);
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'all',
                enabled: !jobs.active && total > 0,
                child: Text('下载此会话全部表情 · ${_fileSize(total)}'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final short = MediaQuery.sizeOf(context).height < 520;
    return SafeArea(
      top: false,
      child: FractionallySizedBox(
        heightFactor: short ? .96 : .65,
        child: ListenableBuilder(
          listenable: widget.downloads,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(context, short),
              SizedBox(height: short ? 3 : 10),
              SingleChildScrollView(
                controller: _tabs,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    for (final pack in _packs)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Material(
                          key: pack == _selected ? _selectedTab : null,
                          color: pack == _selected
                              ? colors.secondaryContainer
                              : colors.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            onTap: () =>
                                pack == _selected ? null : _select(pack),
                            borderRadius: BorderRadius.circular(12),
                            child: Semantics(
                              selected: pack == _selected,
                              button: true,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 13,
                                  vertical: 9,
                                ),
                                child: Text(
                                  pack['name'] as String,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: pack == _selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: pack == _selected
                                        ? colors.onSecondaryContainer
                                        : colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(height: short ? 4 : 10),
              if (widget.downloads.active)
                LinearProgressIndicator(
                  minHeight: 2,
                  value:
                      (widget.downloads.done / max(widget.downloads.total, 1))
                          .clamp(0, 1),
                )
              else
                Divider(height: 2, thickness: .6, color: colors.outlineVariant),
              Expanded(child: _body(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(connectionError(_error!), textAlign: TextAlign.center),
              TextButton(
                onPressed: () => _select(_selected!),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) return const Center(child: Text('这个表情包暂时是空的'));
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, limits) {
        final scale = MediaQuery.textScalerOf(context).scale(12);
        final width = limits.maxWidth - 24;
        final count = (width / max(82, scale * 5)).floor().clamp(2, 8);
        final side = width / count;
        return GridView.builder(
          key: ValueKey(_selected?['id']),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: count,
            mainAxisExtent: side + scale * 1.6 + 10,
          ),
          itemCount: _items.length,
          itemBuilder: (context, i) {
            final item = _items[i];
            final name = _stickerName(item);
            final prefix = '${_selected?['name']} ';
            final caption =
                name.startsWith(prefix) && name.length > prefix.length
                ? name.substring(prefix.length)
                : name;
            return Semantics(
              button: true,
              label: name,
              excludeSemantics: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => Navigator.pop(context, item),
                onLongPress: () => _preview(item),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 5),
                  child: Column(
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(2),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: _StickerArt(
                                  resources: widget.resources,
                                  room: widget.room,
                                  item: item,
                                  pixels: 240,
                                  key: ValueKey((item['id'], _has(item))),
                                ),
                              ),
                            ),
                            if (_animated(item) && !_has(item))
                              Positioned(
                                right: 0,
                                bottom: 0,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: colors.surface.withValues(
                                      alpha: .92,
                                    ),
                                    borderRadius: BorderRadius.circular(5),
                                    border: Border.all(
                                      color: colors.outlineVariant,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 1,
                                    ),
                                    child: Text(
                                      '动图',
                                      style: TextStyle(
                                        fontSize: 9,
                                        fontWeight: FontWeight.w600,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        caption,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: colors.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _StickerArt extends StatefulWidget {
  const _StickerArt({
    super.key,
    required this.resources,
    required this.room,
    required this.item,
    required this.pixels,
    this.original = false,
    this.message,
    this.cached,
  });
  final CompanionResources resources;
  final String room;
  final Json item;
  final int pixels;
  final bool original;
  final Json? message;
  final File? cached;
  @override
  State<_StickerArt> createState() => _StickerArtState();
}

class _StickerArtState extends State<_StickerArt> {
  late Future<File> _image = _load();
  MobileApi? _api;

  @override
  void initState() {
    super.initState();
    _api = widget.resources.connection();
  }

  @override
  void didUpdateWidget(_StickerArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item['sha256'] != widget.item['sha256'] ||
        oldWidget.cached != widget.cached ||
        _api != widget.resources.connection()) {
      _api = widget.resources.connection();
      _image = _load();
    }
  }

  Future<File> _load() async {
    final item = widget.item;
    if (_nativeSticker(item)) {
      final file = widget.cached ?? await widget.resources.saved(item);
      if (file != null) return file;
      if (widget.original || item['previewUrl'] == null) {
        try {
          return await widget.resources.download(
            widget.room,
            item,
            message: widget.message,
          );
        } catch (_) {
          if (item['previewUrl'] == null) rethrow;
        }
      }
    }
    // A message may contain a sticker shared from another pack or removed
    // from the library since it was sent. Its message still grants access.
    if (widget.message case final Json message) {
      return widget.resources.messageThumbnail(
        message,
        item,
        attachmentCacheKey(message, item),
      );
    }
    return widget.resources.poster(widget.room, item);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget failed() => Center(
      child: Icon(Icons.broken_image_outlined, size: 18, color: colors.outline),
    );
    return FutureBuilder<File>(
      future: _image,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return Center(
            child: SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(
                strokeWidth: 1.6,
                color: colors.outline,
              ),
            ),
          );
        }
        if (!snapshot.hasData) return failed();
        return Image.file(
          snapshot.data!,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          cacheWidth: widget.pixels,
          errorBuilder: (_, _, _) => failed(),
        );
      },
    );
  }
}

extension _MessageSticker on _CompanionWorkspaceState {
  Widget _inlineSticker(Json message, Json item) {
    final key = attachmentCacheKey(message, item);
    final cached = _originals.entries[key];
    final room = message['conversationId'] as String;
    final size = min(138.0, MediaQuery.sizeOf(context).width * .34);
    return Semantics(
      label: _stickerName(item),
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _download(message, item, preview: true),
        onLongPress: () => showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          builder: (context) => SafeArea(
            child: ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('保存到手机'),
              subtitle: Text(_stickerName(item)),
              onTap: () {
                Navigator.pop(context);
                _download(message, item);
              },
            ),
          ),
        ),
        child: SizedBox.square(
          dimension: size,
          child: _StickerArt(
            key: ValueKey(key),
            resources: _resources,
            room: room,
            item: item,
            pixels: 360,
            message: message,
            original:
                _animated(item) && (item['size'] as int) <= 8 * 1024 * 1024,
            cached: cached?.file,
          ),
        ),
      ),
    );
  }
}
