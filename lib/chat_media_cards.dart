part of 'chat.dart';

const _topicApps = {
  'box': (
    name: '盒子',
    icon: Icons.inventory_2_outlined,
    hint: '管理启动器、插件、伙伴、消息、网络、外观与截图录屏',
  ),
  'browser': (name: '浏览器', icon: Icons.language_rounded, hint: '选择电脑上已打开的网页'),
  'asset-manager': (
    name: '资产库',
    icon: Icons.grid_view_rounded,
    hint: '让伙伴查找电脑资产库中的文件',
  ),
  'music': (name: '音乐', icon: Icons.music_note_outlined, hint: '在聊天中分享和播放音乐'),
  'video': (
    name: '视频',
    icon: Icons.ondemand_video_rounded,
    hint: '在聊天中观看哔哩哔哩视频',
  ),
};
final _topicAppNames = _topicApps.map((id, app) => MapEntry(id, app.name));

// Older desktops and cached messages can refer to retired apps. Apply the
// same allowlist to the picker, title badge, message chips and media cards.
Set<String> _supportedApps(dynamic apps) => apps is List
    ? apps.whereType<String>().where(_topicAppNames.containsKey).toSet()
    : const {};

bool _isMediaCard(Json card) =>
    card['kind'] == 'music' || card['kind'] == 'video';

extension _TopicAppPicker on _CompanionWorkspaceState {
  Future<void> _chooseApp(String room) async {
    final pending = <String>{};
    String? notice;
    final api = _api;
    if (api == null || !api.supportsTopicApps || room != _room) return;
    final generation = _roomGeneration;
    bool isCurrent() =>
        mounted && generation == _roomGeneration && identical(_api, api);
    FocusScope.of(context).unfocus();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => ValueListenableBuilder<Json>(
          valueListenable: _appState,
          builder: (_, runtime, _) {
            final colors = Theme.of(context).colorScheme;
            final apps = _supportedApps(runtime['apps']);
            final topic = object(runtime['topic'])['id'];
            Future<void> toggle(String id, bool enable) async {
              if (pending.contains(id) || !_topicApps.containsKey(id)) return;
              if (!isCurrent()) {
                update(() => notice = '电脑连接已变化，请重新打开聊天应用。');
                return;
              }
              update(() {
                pending.add(id);
                notice = null;
              });
              try {
                final fields = <String, dynamic>{
                  'conversationId': room,
                  'topicId': ?topic,
                };
                late Json response;
                if (id == 'browser' && enable) {
                  final tabs = objects((await api.browserTabs(room))['tabs']);
                  if (tabs.isEmpty) {
                    throw const MobileException('请先在电脑的内置浏览器打开需要连接的网页。');
                  }
                  if (!sheet.mounted || !isCurrent()) return;
                  final tab = await showDialog<String>(
                    context: sheet,
                    builder: (dialog) => SimpleDialog(
                      title: const Text('选择电脑标签页'),
                      children: [
                        for (final tab in tabs)
                          ListTile(
                            leading: const Icon(Icons.public_rounded),
                            title: Text(
                              tab['title'] as String,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              tab['host'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () =>
                                Navigator.pop(dialog, tab['id'] as String),
                          ),
                      ],
                    ),
                  );
                  if (tab == null || !sheet.mounted || !isCurrent()) return;
                  final ref = await api.browserTabs(room, tabId: tab);
                  if (!sheet.mounted || !isCurrent()) return;
                  if (object(_runtime['topic'])['id'] != topic) {
                    throw const MobileException('当前话题已切换，请重新选择网页。');
                  }
                  response = await api.request('app.browser', {
                    ...fields,
                    'referenceId': ref['referenceId'],
                  });
                } else {
                  response = await api.request(
                    enable ? 'app.connect' : 'app.detach',
                    {...fields, 'appId': id},
                  );
                }
                if (!isCurrent()) return;
                await _refresh();
                if (id == 'video' &&
                    enable &&
                    object(response['app'])['login'] == 'guest') {
                  notice = '已连接视频。需要登录时，请在电脑的内置浏览器登录哔哩哔哩。';
                }
              } catch (error) {
                notice = connectionError(error);
              } finally {
                if (context.mounted) update(() => pending.remove(id));
              }
            }

            return SafeArea(
              top: false,
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                children: [
                  ListTile(
                    title: Text(
                      '聊天应用',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: const Text('对本会话的所有话题生效，与电脑同步。'),
                    trailing: IconButton(
                      tooltip: '关闭',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(sheet),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (!isCurrent() || notice != null)
                    Container(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 8,
                      ),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        !isCurrent() ? '电脑连接已变化，请重新打开聊天应用。' : notice!,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  for (final entry in _topicApps.entries)
                    SwitchListTile(
                      key: ValueKey('app-${entry.key}'),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        vertical: 3,
                        horizontal: 12,
                      ),
                      secondary: CircleAvatar(
                        backgroundColor: apps.contains(entry.key)
                            ? colors.primaryContainer
                            : colors.surfaceContainer,
                        foregroundColor: apps.contains(entry.key)
                            ? colors.onPrimaryContainer
                            : colors.onSurfaceVariant,
                        child: pending.contains(entry.key)
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(entry.value.icon, size: 21),
                      ),
                      title: Text(entry.value.name),
                      subtitle: Text(entry.value.hint),
                      value: apps.contains(entry.key),
                      onChanged: pending.contains(entry.key) || !isCurrent()
                          ? null
                          : (value) => toggle(entry.key, value),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ChatMediaCard extends StatefulWidget {
  const _ChatMediaCard({
    super.key,
    required this.card,
    required this.api,
    required this.room,
    required this.message,
    required this.active,
    required this.select,
  });
  final Json card;
  final MobileApi? api;
  final String room, message;
  final bool active;
  final ValueChanged<bool> select;
  @override
  State<_ChatMediaCard> createState() => _ChatMediaCardState();
}

class _ChatMediaCardState extends State<_ChatMediaCard>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.active;
  List<Json> _tracks = [];
  int _index = 0, _generation = 0;
  String? _stream, _error;
  bool get _music => widget.card['kind'] == 'music';
  String get _id => widget.card['id'] as String;
  @override
  void initState() {
    super.initState();
    if (widget.active && _music) unawaited(_loadTrack(0));
  }

  @override
  void didUpdateWidget(_ChatMediaCard old) {
    super.didUpdateWidget(old);
    updateKeepAlive();
    if (widget.active != old.active || widget.api != old.api) {
      _generation++;
      _stream = null;
      _error = null;
      if (widget.active && _music) unawaited(_loadTrack(_index));
    }
  }

  Future<void> _loadTrack(int index) async {
    final revision = ++_generation;
    final api = widget.api;
    if (api == null) return;
    setState(() {
      _stream = null;
      _error = null;
    });
    try {
      if (_tracks.isEmpty) {
        final result = await api.cardMusic(widget.room, widget.message, _id);
        if (!mounted || revision != _generation) return;
        _tracks = objects(result['tracks']);
      }
      if (_tracks.isEmpty) throw const MobileException('这个歌单暂时没有可播放的歌曲。');
      _index = index.clamp(0, _tracks.length - 1);
      final result = await api.cardMusic(
        widget.room,
        widget.message,
        _id,
        track: _tracks[_index]['id'] as String,
      );
      if (mounted && revision == _generation) {
        setState(() => _stream = object(result['stream'])['url'] as String);
      }
    } catch (error) {
      if (mounted && revision == _generation) {
        setState(() => _error = '无法播放这首歌，请检查网络或重试。');
      }
    }
  }

  Future<void> _openBilibili() async {
    try {
      final opened = await const MethodChannel('worldlinebox/bilibili')
          .invokeMethod<bool>('open', {
            'videoId': widget.card['videoId'],
            'page': widget.card['page'] ?? 1,
          });
      if (!mounted || opened == true) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未找到可打开此视频的哔哩哔哩客户端，可以继续在卡片中观看。')),
      );
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('打开哔哩哔哩失败。')));
      }
    }
  }

  void _finished() {
    if (!mounted || !widget.active || _tracks.isEmpty) return;
    final mode = widget.card['mode'];
    if (mode == 'once' && _index + 1 == _tracks.length) {
      widget.select(false);
      return;
    }
    final next = mode == 'single'
        ? _index
        : mode == 'shuffle' && _tracks.length > 1
        ? (_index + 1 + Random().nextInt(_tracks.length - 1)) % _tracks.length
        : (_index + 1) % _tracks.length;
    unawaited(_loadTrack(next));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final card = widget.card;
    final track = _tracks.isEmpty ? <String, dynamic>{} : _tracks[_index];
    final url = _music ? _stream : card['player'] as String?;
    final cover = (_music ? track['coverUrl'] : card['cover']) as String?;
    final title =
        (_music ? track['name'] : null) as String? ??
        card['title'] as String? ??
        '';
    final subtitle = _music
        ? (track['artists'] as List? ?? card['preview'] as List? ?? []).join(
            ' · ',
          )
        : card['author'] as String? ?? '';
    final player = widget.active && url != null && _error == null;
    Widget coverImage() => cover == null || !cover.startsWith('https://')
        ? Icon(_music ? Icons.music_note : Icons.movie_outlined)
        : Image.network(
            cover,
            fit: BoxFit.cover,
            width: double.infinity,
            headers: _music
                ? null
                : const {'Referer': 'https://www.bilibili.com/'},
            errorBuilder: (_, _, _) =>
                Icon(_music ? Icons.music_note : Icons.movie_outlined),
          );
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!_music && !player)
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Semantics(
                label: '播放视频',
                button: true,
                child: InkWell(
                  onTap: widget.api == null ? null : () => widget.select(true),
                  child: Stack(
                    fit: StackFit.expand,
                    alignment: Alignment.center,
                    children: [
                      coverImage(),
                      const Center(
                        child: CircleAvatar(
                          backgroundColor: Colors.black54,
                          child: Icon(Icons.play_arrow, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (player)
            SizedBox(
              height: _music ? 52 : null,
              child: AspectRatio(
                aspectRatio: _music ? 5 : 16 / 9,
                child: _InlinePlayer(
                  key: ValueKey('$_generation:$url'),
                  url: url,
                  music: _music,
                  onEnded: _finished,
                  onError: () {
                    if (mounted && widget.active) {
                      setState(() => _error = '媒体暂时无法播放，请检查网络或平台播放权限。');
                    }
                  },
                ),
              ),
            ),
          ListTile(
            dense: true,
            leading: _music
                ? SizedBox.square(dimension: 42, child: coverImage())
                : null,
            title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: subtitle.isEmpty
                ? null
                : Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: widget.active || _music
                ? IconButton(
                    tooltip: widget.active ? '收起播放器' : '播放音乐',
                    onPressed: widget.api == null
                        ? null
                        : () => widget.select(!widget.active),
                    icon: Icon(widget.active ? Icons.close : Icons.play_arrow),
                  )
                : null,
          ),
          if (!_music)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _openBilibili,
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('用哔哩哔哩打开'),
              ),
            ),
          if (widget.active && _music && _stream == null && _error == null)
            const LinearProgressIndicator(),
          if (widget.active && _music && _tracks.length > 1)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: '上一首',
                  icon: const Icon(Icons.skip_previous),
                  onPressed: () => _loadTrack((_index - 1) % _tracks.length),
                ),
                TextButton(
                  child: Text('${_index + 1} / ${_tracks.length}'),
                  onPressed: () async {
                    final index = await showModalBottomSheet<int>(
                      context: context,
                      builder: (sheet) => SafeArea(
                        child: ListView.builder(
                          itemCount: _tracks.length,
                          itemBuilder: (_, i) => ListTile(
                            title: Text(_tracks[i]['name'] as String),
                            selected: i == _index,
                            onTap: () => Navigator.pop(sheet, i),
                          ),
                        ),
                      ),
                    );
                    if (mounted && widget.active && index != null) {
                      await _loadTrack(index);
                    }
                  },
                ),
                IconButton(
                  tooltip: '下一首',
                  icon: const Icon(Icons.skip_next),
                  onPressed: () => _loadTrack((_index + 1) % _tracks.length),
                ),
              ],
            ),
          if (_error != null)
            TextButton(
              onPressed: () {
                if (_music) {
                  unawaited(_loadTrack(_index));
                } else {
                  setState(() {
                    _generation++;
                    _error = null;
                  });
                }
              },
              child: Text('$_error 重试'),
            ),
        ],
      ),
    );
  }
}

class _InlinePlayer extends StatefulWidget {
  const _InlinePlayer({
    super.key,
    required this.url,
    required this.music,
    required this.onEnded,
    required this.onError,
  });
  final String url;
  final bool music;
  final VoidCallback onEnded, onError;
  @override
  State<_InlinePlayer> createState() => _InlinePlayerState();
}

class _InlinePlayerState extends State<_InlinePlayer> {
  MethodChannel? _channel;
  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AndroidView(
    viewType: 'worldlinebox/chat-media',
    creationParams: {'url': widget.url, 'music': widget.music},
    creationParamsCodec: const StandardMessageCodec(),
    gestureRecognizers: {
      Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
    },
    onPlatformViewCreated: (id) {
      if (!mounted) return;
      _channel = MethodChannel('worldlinebox/chat-media/$id')
        ..setMethodCallHandler((call) async {
          if (call.method == 'ended') widget.onEnded();
          if (call.method == 'error') widget.onError();
        });
    },
  );
}
