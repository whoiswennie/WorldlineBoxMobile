part of 'chat.dart';

class _DeviceChat extends StatefulWidget {
  const _DeviceChat({required this.api, required this.name});
  final MobileApi? Function() api;
  final String name;

  @override
  State<_DeviceChat> createState() => _DeviceChatState();
}

class _DeviceChatState extends State<_DeviceChat> {
  final _text = TextEditingController();
  final _messages = <int, Json>{};
  final _files = <PlatformFile>[];
  Timer? _timer;
  bool _more = false, _busy = false, _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_refresh()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _text.dispose();
    super.dispose();
  }

  MobileApi get api =>
      widget.api() ?? (throw const MobileException('已离线，等待电脑重连。'));

  Future<void> _refresh({bool earlier = false}) async {
    if (_loading || !mounted) return;
    _loading = true;
    try {
      final data = await api.deviceMessages(
        before: earlier && _messages.isNotEmpty
            ? _messages.keys.reduce(min)
            : null,
      );
      if (!mounted) return;
      setState(() {
        _error = null;
        if (earlier || _messages.isEmpty) _more = data['more'] == true;
        for (final m in objects(data['messages'])) {
          _messages[m['seq'] as int] = m;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      _loading = false;
    }
  }

  Future<void> _action(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (!mounted || result == null) return;
    final files = [..._files, ...result.files];
    if (files.length > 8 ||
        files.fold<int>(0, (n, f) => n + f.size) > 16 * 1024 * 1024) {
      throw const MobileException('最多 8 个文件，合计 16 MB。');
    }
    if (files.any((f) => f.path == null)) {
      throw const MobileException('无法读取文件，请重新选择。');
    }
    setState(() => _files.addAll(result.files));
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty && _files.isEmpty) return;
    final files = <Json>[];
    for (final f in _files) {
      final file = File(f.path!);
      if (await file.length() != f.size) {
        throw const MobileException('文件已变化，请重新选择。');
      }
      files.add({
        'name': f.name,
        'data': base64Encode(await file.readAsBytes()),
      });
    }
    if (!mounted) return;
    await api.sendDeviceMessage(text, files);
    if (!mounted) return;
    setState(() {
      _text.clear();
      _files.clear();
    });
    await _refresh();
  }

  Widget _message(Json m) {
    final mine = m['side'] == 'remote';
    final colors = Theme.of(context).colorScheme;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * .84,
        ),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: mine ? colors.primaryContainer : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              mine ? '本机' : widget.name,
              style: Theme.of(context).textTheme.labelSmall,
            ),
            if (m['content'] != '') SelectableText(m['content'] as String),
            for (final f in objects(m['files']))
              TextButton.icon(
                icon: const Icon(Icons.download_rounded),
                label: Text(f['name'] as String),
                onPressed: _busy
                    ? null
                    : () => _action(() async {
                        final bytes = await api.deviceFile(f['id'] as String);
                        if (!mounted) return;
                        await FilePicker.platform.saveFile(
                          fileName: f['name'] as String,
                          bytes: bytes,
                        );
                      }),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final keys = _messages.keys.toList()..sort((a, b) => b.compareTo(a));
    return Scaffold(
      appBar: AppBar(
        title: Text('设备互传 · ${widget.name}', overflow: TextOverflow.ellipsis),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_error != null) Text(_error!, maxLines: 2),
            Expanded(
              child: keys.isEmpty
                  ? const Center(child: Text('直接互传消息和文件，不调用伙伴'))
                  : ListView.builder(
                      reverse: true,
                      padding: const EdgeInsets.all(12),
                      itemCount: keys.length + (_more ? 1 : 0),
                      itemBuilder: (_, i) => i == keys.length
                          ? TextButton(
                              onPressed: () => _refresh(earlier: true),
                              child: const Text('更早消息'),
                            )
                          : _message(_messages[keys[i]]!),
                    ),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_files.isNotEmpty)
              SizedBox(
                height: 54,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final f in _files)
                      InputChip(
                        label: Text(f.name),
                        onDeleted: _busy
                            ? null
                            : () => setState(() => _files.remove(f)),
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                IconButton(
                  tooltip: '添加文件',
                  icon: const Icon(Icons.attach_file),
                  onPressed: _busy ? null : () => _action(_pick),
                ),
                Expanded(
                  child: TextField(
                    controller: _text,
                    enabled: !_busy,
                    minLines: 1,
                    maxLines: 3,
                    maxLength: 16000,
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: '消息或文件 · 共 16 MB',
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '发送',
                  icon: const Icon(Icons.send_rounded),
                  onPressed: _busy ? null : () => _action(_send),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
