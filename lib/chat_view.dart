part of 'chat.dart';

extension _WorkspaceView on _CompanionWorkspaceState {
  Future<void> _stickers() async {
    final room = _room;
    if (room == null) return;
    if (_packIndex.value.isEmpty) {
      _show(
        !_online
            ? '这次会话还没有缓存表情，请先连接电脑。'
            : _api!.companionResources
            ? '电脑上还没有可用的表情包。'
            : '请启动新版电脑端，以同步表情和伙伴头像。',
      );
      return;
    }
    if (_remainingAttachments(room) <= 0) {
      _show('每条消息最多 16 个附件。');
      return;
    }
    _composerFocus.unfocus();
    final sticker = await showModalBottomSheet<Json>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => _StickerPicker(
        resources: _resources,
        downloads: _stickerDownloads,
        room: room,
        index: _packIndex,
        initial: _lastPack[room],
        onSelect: (id) => _lastPack[room] = id,
      ),
    );
    if (!mounted || sticker == null || room != _room) return;
    final files = _attachments.putIfAbsent(room, () => []);
    if (files.any((file) => file['id'] == sticker['id'])) {
      _show('这个表情已在待发送列表中。');
    } else if (_remainingAttachments(room) <= 0) {
      _show('每条消息最多 16 个附件。');
    } else {
      _update(() => files.add(sticker));
      _scheduleCache();
    }
  }

  Future<void> _answer(Json message, Json question) async {
    final api = _api, generation = _roomGeneration;
    bool active(Json state) =>
        mounted &&
        identical(api, _api) &&
        api != null &&
        generation == _roomGeneration &&
        (state['pendingActions'] == null ||
            objects(state['pendingActions']).any(
              (a) =>
                  a['kind'] == 'question' &&
                  a['id'] == question['id'] &&
                  a['messageId'] == message['id'],
            ));
    final answer = await showDialog<String>(
      context: context,
      builder: (dialog) => ValueListenableBuilder<Json>(
        valueListenable: _liveChat,
        builder: (_, state, _) => active(state)
            ? AnswerDialog(question['text'] as String)
            : AlertDialog(
                title: const Text('问题已结束'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('关闭'),
                  ),
                ],
              ),
      ),
    );
    if (!active(_liveChat.value) || answer == null || answer.isEmpty) return;
    await _action('execution.answer', {
      'messageId': message['id'],
      'questionId': question['id'],
      'text': answer,
    });
  }

  Future<void> _forget() async {
    if (_forgetting) return;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        return AlertDialog(
          scrollable: true,
          title: const Text('取消与这台电脑的配对？'),
          content: Text(
            '这会删除「${_profile.displayName}」在本机的连接凭据、草稿、待发消息、未完成的上传和缓存。电脑上的聊天记录和已另存的文件会保留。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('保留配对'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.errorContainer,
                foregroundColor: colors.onErrorContainer,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('取消配对'),
            ),
          ],
        );
      },
    );
    if (agreed == true && mounted) await _forgetPairing();
  }

  String _roomAvatar(Json? room) {
    if (room?['kind'] != 'direct') return '';
    return (room?['memberIds'] as List?)
            ?.whereType<String>()
            .where((id) => id != 'user')
            .firstOrNull ??
        '';
  }

  Widget _chatView(String room, String title, String avatarId, Json? current) {
    final files = _attachments[room] ?? const <Json>[];
    final queued = objects(_runtime['queued']);
    final prompts = [
      ..._approvalItems(_liveChat.value),
      ...objects(
        _liveChat.value['pendingActions'],
      ).where((a) => a['kind'] == 'question'),
    ];
    final members = (current?['memberIds'] as List?)?.toSet() ?? {};
    return LayoutBuilder(
      builder: (context, limits) {
        final compact = limits.maxHeight < 340;
        final inline =
            limits.maxHeight < 200 || (compact && limits.maxWidth > 500);
        // Keep the composer and its focus mounted when the keyboard resizes the
        // page. On a short landscape screen the extra tools can scroll up.
        final maxDock = min(
          limits.maxHeight,
          max(150.0, limits.maxHeight * .58),
        );
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: Column(
              children: [
                Expanded(child: _timeline(room, title, avatarId)),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxDock),
                  child: SingleChildScrollView(
                    primary: false,
                    reverse: true,
                    padding: EdgeInsets.fromLTRB(12, 0, 12, inline ? 0 : 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (queued.isNotEmpty)
                          _chipStrip([
                            for (final item in queued)
                              ActionChip(
                                avatar: const Icon(Icons.schedule, size: 17),
                                label: _clipLabel(_queuedLabel(item)),
                                onPressed:
                                    _online &&
                                        (item['state'] ?? 'queued') == 'queued'
                                    ? () => _queuedActions(room, item)
                                    : null,
                              ),
                          ]),
                        if (prompts.isNotEmpty && _online)
                          SizedBox(
                            height: min(
                              104.0,
                              30 +
                                  MediaQuery.textScalerOf(context).scale(13) *
                                      3,
                            ),
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: prompts.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (_, i) => SizedBox(
                                width:
                                    (min(800.0, limits.maxWidth) - 24) *
                                    (prompts.length == 1 ? 1 : .87),
                                child: _approvalStrip(room, prompts[i]),
                              ),
                            ),
                          ),
                        _TopicBar(
                          key: ValueKey('topic:$room'),
                          room: room,
                          api: _api,
                          runtime: _runtime,
                          members: objects(_directory['companions'])
                              .where(
                                (item) =>
                                    members.contains(item['id']) &&
                                    !_isLinked(item['id'] as String),
                              )
                              .toList(),
                          onNotice: _show,
                          onRouting: (busy) =>
                              _update(() => _changingTopic = busy),
                          onChanged: (topic) async {
                            if (_room != room) return;
                            if (topic.isNotEmpty) {
                              _playingCard = null;
                              _update(
                                () => _snapshot = {
                                  ..._snapshot,
                                  'chatRuntime': {..._runtime, 'topic': topic},
                                },
                              );
                            }
                            await _refresh();
                          },
                        ),
                        _composerPanel(
                          room,
                          files,
                          compact: compact,
                          inline: inline,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _clipLabel(String label) => ConstrainedBox(
    constraints: BoxConstraints(
      maxWidth: min(200.0, MediaQuery.sizeOf(context).width * .5),
    ),
    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
  );

  Widget _chipStrip(List<Widget> chips) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        for (final chip in chips)
          Padding(padding: const EdgeInsets.only(right: 6), child: chip),
      ],
    ),
  );

  Widget _composerPanel(
    String room,
    List<Json> files, {
    required bool compact,
    required bool inline,
  }) {
    final colors = Theme.of(context).colorScheme;
    final recording = _recordingRoom == room;
    final upload = _uploads[_uploadId];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: recording ? colors.error : colors.outlineVariant,
        ),
        boxShadow: [
          BoxShadow(
            color: colors.shadow.withValues(alpha: .035),
            offset: const Offset(0, 3),
            blurRadius: 14,
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (files.isNotEmpty)
              _chipStrip([
                for (final file in files)
                  InputChip(
                    avatar: file['kind'] == 'sticker' && file['sha256'] != null
                        ? _StickerArt(
                            resources: _resources,
                            room: room,
                            item: file,
                            pixels: 88,
                          )
                        : const Icon(Icons.attach_file_rounded, size: 16),
                    label: _clipLabel(
                      file['kind'] == 'sticker'
                          ? _stickerName(file)
                          : _attachmentName(file),
                    ),
                    deleteButtonTooltipMessage:
                        '移除${file['kind'] == 'sticker' ? _stickerName(file) : _attachmentName(file)}',
                    onDeleted: _sending
                        ? null
                        : () {
                            _update(() => files.remove(file));
                            _scheduleCache();
                          },
                  ),
              ]),
            if (_roomUploading && _pickingRoom != room)
              _uploadStatus(upload?['room'] == room ? upload : null),
            Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: TextField(
                      controller: _composer,
                      focusNode: _composerFocus,
                      minLines: 1,
                      maxLines: inline
                          ? 1
                          : compact
                          ? 2
                          : 5,
                      maxLength: 64000,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      style: TextStyle(
                        fontSize: 16,
                        height: 1.45,
                        color: colors.onSurface,
                      ),
                      decoration: InputDecoration(
                        hintText: recording
                            ? '正在录音，点停止转成文字'
                            : !_online
                            ? '恢复连接后自动发送'
                            : _steering
                            ? '补充要求，发送后将引导当前任务…'
                            : '发消息给伙伴…',
                        hintMaxLines: 1,
                        counterText: '',
                        filled: false,
                        isDense: true,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        border: InputBorder.none,
                        contentPadding: inline
                            ? EdgeInsets.zero
                            : const EdgeInsets.only(top: 9, bottom: 7),
                      ),
                    ),
                  ),
                ),
                if (inline)
                  Flexible(child: _draftTools(room, files, inline: true)),
              ],
            ),
            if (!inline) _draftTools(room, files, inline: false),
          ],
        ),
      ),
    );
  }

  Widget _draftTools(String room, List<Json> files, {required bool inline}) {
    final colors = Theme.of(context).colorScheme;
    final recording = _recordingRoom == room;
    final ready =
        !_sending &&
        !_roomUploading &&
        !_changingTopic &&
        (!_online || _snapshot.isNotEmpty);
    final enabled = ready && _online;
    final running = _steering;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _composer,
      builder: (context, draft, _) {
        final hasContent = files.isNotEmpty || draft.text.trim().isNotEmpty;
        final canSend = ready && hasContent && !recording && !_dictating;
        return IconTheme(
          data: IconThemeData(color: colors.onSurfaceVariant, size: 22),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: '添加附件',
                        onPressed: enabled && !_uploading
                            ? () {
                                _composerFocus.unfocus();
                                _pickFiles();
                              }
                            : null,
                        icon: const Icon(Icons.add_circle_outline_rounded),
                      ),
                      IconButton(
                        tooltip: '表情',
                        onPressed: ready || _packIndex.value.isNotEmpty
                            ? _stickers
                            : null,
                        icon: const Icon(
                          Icons.sentiment_satisfied_alt_outlined,
                        ),
                      ),
                      IconButton(
                        tooltip: recording ? '结束录音并转文字' : '录音转文字',
                        onPressed: _dictating || (!_online && !recording)
                            ? null
                            : () => _dictate(room),
                        style: recording
                            ? IconButton.styleFrom(
                                backgroundColor: colors.errorContainer,
                                foregroundColor: colors.onErrorContainer,
                              )
                            : null,
                        icon: _dictating
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                recording
                                    ? Icons.stop_circle_outlined
                                    : Icons.mic_none_outlined,
                              ),
                      ),
                      if (!inline && (recording || _dictating))
                        Text(
                          recording ? '录音中' : '处理中…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: recording
                                ? colors.error
                                : colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (running)
                IconButton(
                  tooltip: '排队发送，等当前回复结束',
                  onPressed: canSend && _online
                      ? () => _send(delivery: 'queue')
                      : null,
                  icon: const Icon(Icons.schedule_send_outlined),
                ),
              IconButton.filled(
                tooltip: '发送',
                style: IconButton.styleFrom(
                  backgroundColor: colors.primaryContainer,
                  foregroundColor: colors.onPrimaryContainer,
                  disabledBackgroundColor: colors.surfaceContainer,
                  disabledForegroundColor: colors.onSurface.withValues(
                    alpha: .38,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: canSend ? _send : null,
                icon: const Icon(Icons.arrow_upward_rounded),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _uploadStatus(Json? upload) {
    final percent = upload == null ? null : _uploadProgress?.clamp(0.0, 1.0);
    final status = upload == null
        ? (_online ? '准备上传…' : '恢复连接后继续上传')
        : _uploadWaiting
        ? '等待网络，恢复后继续'
        : '正在上传';
    return Padding(
      padding: const EdgeInsets.only(left: 10, top: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (upload != null)
                  Text(
                    _attachmentName(upload),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: percent,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 4),
                Text(
                  percent == null
                      ? status
                      : '$status · ${(percent * 100).floor()}%',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          if (upload != null)
            IconButton(
              tooltip: '取消上传',
              onPressed: _cancelUpload,
              icon: const Icon(Icons.close),
            ),
        ],
      ),
    );
  }

  String _queuedLabel(Json item) {
    final status = switch (item['state']) {
      'guiding' => '正在发往原话题',
      'attention' => '投递待确认，消息已保留',
      _ => switch (item['waitingFor']) {
        'other-chat' => '伙伴正在处理其他会话',
        'other-topic' => '等待上一话题结束',
        _ => '排队中',
      },
    };
    final text = (item['content'] as String?)?.trim() ?? '';
    return '$status · ${text.isEmpty ? '附件消息' : text}';
  }

  Future<void> _queuedActions(String room, Json item) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            if (item['canGuide'] != false &&
                _steering &&
                (item['topic'] == null ||
                    object(item['topic'])['id'] ==
                        object(_runtime['topic'])['id']))
              ListTile(
                leading: const Icon(Icons.bolt),
                title: const Text('引导当前回复'),
                onTap: () => Navigator.pop(context, 'message.guide'),
              ),
            ListTile(
              leading: const Icon(Icons.remove_circle_outline),
              title: const Text('从队列移除'),
              onTap: () => Navigator.pop(context, 'message.dequeue'),
            ),
          ],
        ),
      ),
    );
    if (mounted && room == _room && action != null) {
      await _action(action, {
        'conversationId': room,
        'messageId': item['messageId'],
      });
    }
  }
}
