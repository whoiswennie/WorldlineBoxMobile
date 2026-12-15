part of 'chat.dart';

extension _ChatTimeline on _CompanionWorkspaceState {
  Widget _timeline(String room, String title, String avatarId) {
    final messages = chatDisplayRows(
      _messages,
      group: objects(
        _directory['conversations'],
      ).any((r) => r['id'] == room && r['kind'] == 'group'),
    );
    final pending = _outbox.entries
        .where((entry) => entry.value['conversationId'] == room)
        .toList();
    final colors = Theme.of(context).colorScheme;
    if (messages.isEmpty && pending.isEmpty) {
      final loading = _snapshot.isEmpty && _online;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _avatar(id: avatarId, name: title, size: 72),
              const SizedBox(height: 14),
              Text(
                loading ? '正在读取会话…' : title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (!loading)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _online ? '从第一条消息开始聊天' : '暂时没有缓存的消息，联网后会自动同步',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    // Reverse the *rows* as well as the viewport. Row zero stays pinned when
    // a late image or a streaming reply changes height, and keyed media keep
    // their existing player when a pending bubble becomes a sent message.
    final messageRows = <Key, int>{
      for (var i = 0; i < messages.length; i++)
        ValueKey(messages[i]['id'] as String):
            pending.length + messages.length - 1 - i,
      for (var i = 0; i < pending.length; i++)
        ValueKey('pending:${pending[i].key}'): pending.length - 1 - i,
    };
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _composerFocus.unfocus,
          child: ListView.builder(
            key: ValueKey(room),
            controller: _scroll,
            reverse: true,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 4),
            itemCount:
                messages.length + pending.length + (_moreHistory ? 1 : 0),
            findChildIndexCallback: (key) => messageRows[key],
            itemBuilder: (context, row) {
              if (row < pending.length) {
                return _pendingBubble(pending[pending.length - 1 - row]);
              }
              final index = pending.length + messages.length - 1 - row;
              if (index < 0) {
                return TextButton(
                  onPressed: !_online || _loadingHistory ? null : _loadEarlier,
                  child: Text(
                    _loadingHistory
                        ? '正在读取…'
                        : _online
                        ? '查看更早的消息'
                        : '连接电脑后可查看更早的消息',
                  ),
                );
              }
              return _message(
                messages[index],
                index > 0 ? messages[index - 1] : null,
              );
            },
          ),
        ),
        Positioned(
          right: 12,
          bottom: 8,
          child: ListenableBuilder(
            listenable: _scroll,
            builder: (context, _) {
              if (_scroll.positions.length != 1 ||
                  !_scroll.position.hasContentDimensions ||
                  _nearBottom) {
                return const SizedBox.shrink();
              }
              return Material(
                color: colors.surface,
                shadowColor: colors.shadow.withValues(alpha: .22),
                elevation: 4,
                shape: CircleBorder(
                  side: BorderSide(color: colors.outlineVariant),
                ),
                child: IconButton(
                  onPressed: _jumpToLatest,
                  tooltip: '回到最新',
                  color: colors.onSurface,
                  icon: const Icon(Icons.arrow_downward_rounded, size: 21),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _pendingBubble(MapEntry<String, Json> entry) {
    final colors = Theme.of(context).colorScheme;
    final error = entry.value['error'] as String?;
    final text = (entry.value['content'] as String?)?.trim() ?? '';
    final attachments = (entry.value['attachmentIds'] as List?)?.length ?? 0;
    final status = error ?? (_online ? '正在发送' : '联网后自动发送');
    return Padding(
      key: ValueKey('pending:${entry.key}'),
      padding: const EdgeInsets.only(bottom: 14),
      child: Align(
        alignment: Alignment.centerRight,
        child: Container(
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border.all(
              color: error == null ? colors.outlineVariant : colors.error,
            ),
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (text.isNotEmpty) Text(text),
                    if (attachments > 0) Text('$attachments 个附件'),
                    const SizedBox(height: 4),
                    Text(
                      status,
                      style: TextStyle(
                        color: error == null
                            ? colors.onSurfaceVariant
                            : colors.error,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (error == null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(
                    Icons.schedule_rounded,
                    size: 17,
                    color: colors.onSurfaceVariant,
                  ),
                )
              else
                PopupMenuButton<bool>(
                  tooltip: '处理发送失败的消息',
                  onSelected: (retry) =>
                      _managePending(entry.key, retry: retry),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: true, child: Text('重试')),
                    PopupMenuItem(value: false, child: Text('移除')),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dayLabel(DateTime date) {
    final now = DateTime.now();
    final label = DateUtils.isSameDay(date, now)
        ? '今天'
        : DateUtils.isSameDay(date, DateTime(now.year, now.month, now.day - 1))
        ? '昨天'
        : '${date.year == now.year ? '' : '${date.year}年'}${date.month}月${date.day}日';
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 16),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _message(Json message, Json? previous) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final apps = _supportedApps(message['apps']);
    final enabledApps = _supportedApps(_runtime['apps']);
    final own = message['senderId'] == 'user';
    final id = message['id'] as String;
    final sender = message['senderName'] as String? ?? (own ? '我' : '伙伴');
    final active = ['queued', 'running'].contains(message['status']);
    final content =
        (active
                ? _streaming[id] ??
                      message['displayContent'] ??
                      message['content']
                : message['displayContent'] ?? message['content'])
            as String? ??
        '';
    final execution = object(message['execution']);
    final progress = _liveProgress[id] ?? object(message['progress']);
    final activity = object(progress['activity']);
    final question = object(execution['question']);
    final needsReply = objects(_liveChat.value['pendingActions']).any(
      (p) =>
          p['messageId'] == id &&
          (p['kind'] == 'question' || p['nativeIntent'] == 'reply'),
    );
    final waiting =
        needsReply ||
        _approvalItems(_liveChat.value).any((p) => p['messageId'] == id) ||
        progress['phase'] == 'waiting-approval';
    final asked = objects(message['flow']).any(
      (entry) =>
          object(entry['item'])['kind'] == 'question' &&
          object(entry['item'])['id'] == question['id'],
    );
    final steps = objects(execution['steps']);
    final attachments = objects(message['attachments']);
    final date = DateTime.tryParse(
      message['createdAt'] as String? ?? '',
    )?.toLocal();
    final time = date == null
        ? ''
        : '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    final previousDate = DateTime.tryParse(
      previous?['createdAt'] as String? ?? '',
    )?.toLocal();
    final body = TextStyle(fontSize: 16, height: 1.55, color: colors.onSurface);
    return Padding(
      key: ValueKey(id),
      padding: EdgeInsets.only(bottom: message['event'] != null ? 9 : 14),
      child: Column(
        children: [
          if (date != null && !DateUtils.isSameDay(date, previousDate))
            _dayLabel(date),
          if (message['event'] != null)
            _eventRow(message)
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              textDirection: own ? TextDirection.rtl : TextDirection.ltr,
              children: [
                _avatar(
                  id: message['senderId'] as String,
                  name: own ? '我' : sender,
                  size: 32,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    crossAxisAlignment: own
                        ? CrossAxisAlignment.end
                        : CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!own)
                            Flexible(
                              child: Text(
                                sender,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          if (!own && time.isNotEmpty) const SizedBox(width: 7),
                          if (message['guidance'] == true)
                            Text(
                              '补充  ',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          if (time.isNotEmpty)
                            Text(
                              time,
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      if (content.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: own
                                ? Color.alphaBlend(
                                    colors.onSurface.withValues(alpha: .055),
                                    colors.surface,
                                  )
                                : colors.surface,
                            border: Border.all(
                              color: colors.outlineVariant.withValues(
                                alpha: .62,
                              ),
                            ),
                            borderRadius: BorderRadius.only(
                              topLeft: Radius.circular(own ? 16 : 5),
                              topRight: Radius.circular(own ? 5 : 16),
                              bottomLeft: const Radius.circular(16),
                              bottomRight: const Radius.circular(16),
                            ),
                          ),
                          child: own
                              ? SelectableText(content, style: body)
                              : MarkdownBody(
                                  data: content,
                                  selectable: true,
                                  fitContent: true,
                                  styleSheet: MarkdownStyleSheet.fromTheme(
                                    theme,
                                  ).copyWith(p: body, blockSpacing: 10),
                                  imageBuilder: (_, _, _) =>
                                      const Text('[图片链接]'),
                                ),
                        ),
                      if (own && apps.isNotEmpty)
                        Wrap(
                          spacing: 5,
                          children: [
                            for (final app in apps)
                              if (_topicAppNames[app] case final String name)
                                Chip(label: Text(name)),
                          ],
                        ),
                      ...attachments
                          .where(
                            (file) =>
                                file['kind'] != 'sticker' ||
                                file['sha256'] == null,
                          )
                          .map((file) => _fileCard(message, file)),
                      if (attachments.any(
                        (file) =>
                            file['kind'] == 'sticker' && file['sha256'] != null,
                      ))
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            alignment: own
                                ? WrapAlignment.end
                                : WrapAlignment.start,
                            children: [
                              for (final item in attachments.where(
                                (file) =>
                                    file['kind'] == 'sticker' &&
                                    file['sha256'] != null,
                              ))
                                _inlineSticker(message, item),
                            ],
                          ),
                        ),
                      for (final card in objects(
                        message['cards'],
                      ).where(_isMediaCard))
                        if (_api == null || !enabledApps.contains(card['kind']))
                          ListTile(
                            dense: true,
                            title: Text(card['title'] as String? ?? ''),
                            subtitle: Text(
                              _api == null
                                  ? '连接电脑后即可查看此卡片的播放状态。'
                                  : '${_topicAppNames[card['kind']]}应用已关闭，在聊天应用中启用后可播放。',
                            ),
                          )
                        else
                          _ChatMediaCard(
                            key: ValueKey(card['id']),
                            card: card,
                            api: _api,
                            room: message['conversationId'] as String,
                            message: id,
                            active:
                                _playingCard?.id == card['id'] && _api != null,
                            select: (play) {
                              if (play) {
                                _update(
                                  () => _playingCard = (
                                    id: card['id'] as String,
                                    kind: card['kind'] as String,
                                  ),
                                );
                              } else if (_playingCard?.id == card['id']) {
                                _update(() => _playingCard = null);
                              }
                            },
                          ),
                      if (!own &&
                          message['status'] == 'sent' &&
                          content.trim().isNotEmpty)
                        Wrap(
                          children: [
                            IconButton(
                              tooltip: '复制',
                              color: colors.onSurfaceVariant,
                              visualDensity: VisualDensity.compact,
                              iconSize: 17,
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: content),
                                );
                                if (mounted) _show('已复制');
                              },
                              icon: const Icon(Icons.copy_outlined),
                            ),
                            IconButton(
                              tooltip: _readingMessage == id ? '停止朗读' : '朗读',
                              color: colors.onSurfaceVariant,
                              visualDensity: VisualDensity.compact,
                              iconSize: 18,
                              onPressed: _online || _readingMessage == id
                                  ? _readingMessage == id
                                        ? () => _speech.stop()
                                        : () => _readMessage(
                                            message['conversationId'] as String,
                                            id,
                                          )
                                  : null,
                              icon: Icon(
                                _readingMessage == id
                                    ? Icons.stop_outlined
                                    : Icons.volume_up_outlined,
                              ),
                            ),
                          ],
                        ),
                      if (message['error'] case final String error)
                        Text(
                          error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      if (active ||
                          message['status'] == 'failed' ||
                          message['status'] == 'cancelled')
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 4,
                          children: [
                            if (active && !waiting && question.isEmpty)
                              const SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            Text(
                              active
                                  ? needsReply
                                        ? '等待回复'
                                        : waiting
                                        ? '等待确认'
                                        : question.isNotEmpty
                                        ? '等待回答'
                                        : progress['label'] ??
                                              _progressLabel(
                                                progress['phase'] as String?,
                                              )
                                  : message['status'] == 'failed'
                                  ? '执行失败'
                                  : '已停止',
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                            if (active &&
                                !waiting &&
                                steps.isEmpty &&
                                activity['summary'] is String)
                              Text(
                                activity['summary'] as String,
                                style: const TextStyle(fontSize: 12),
                              ),
                            if (active && !own)
                              TextButton(
                                onPressed: _online
                                    ? () => _action('reply.cancel', {
                                        'messageId': id,
                                      })
                                    : null,
                                child: const Text('停止'),
                              ),
                            if (!active &&
                                (execution['continuation'] != null ||
                                    object(
                                          execution['interruption'],
                                        )['state'] ==
                                        'ready'))
                              TextButton(
                                onPressed: _online
                                    ? () => _action('execution.continue', {
                                        'messageId': id,
                                        'requestId': _uuid.v4(),
                                      })
                                    : null,
                                child: const Text('继续执行'),
                              ),
                          ],
                        ),
                      if (active && question.isNotEmpty && !asked)
                        OutlinedButton.icon(
                          onPressed: _online
                              ? () => _answer(message, question)
                              : null,
                          icon: const Icon(Icons.help_outline, size: 16),
                          label: const Text('回答伙伴的问题'),
                        ),
                      if (steps.isNotEmpty) _traceButton(message, steps),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _fileCard(Json message, Json file) {
    final key = attachmentCacheKey(message, file);
    final cached = _originals.entries[key];
    final name = _attachmentName(file);
    final size = file['size'] as int? ?? 0;
    final kind = _attachmentKind(file);
    final readable =
        cached != null ||
        _online && (file['storage'] != 'external' || _api!.downloadsOriginal);
    final busy = _downloading.contains(key);
    final preview = readable && !busy
        ? () => _download(message, file, preview: true)
        : null;
    final thumbnail =
        kind == '图片' &&
        cached == null &&
        (readable && _online && size <= 4 * 1024 * 1024 ||
            (_api?.attachmentThumbnails ?? true) && file['previewUrl'] != null);
    return Card(
      margin: const EdgeInsets.only(top: 8),
      color: Theme.of(context).colorScheme.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (kind == '图片' && cached != null)
              InkWell(
                onTap: preview,
                child: Image.file(
                  cached.file,
                  width: double.infinity,
                  height: 150,
                  cacheWidth: 640,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            if (thumbnail)
              FutureBuilder<Uint8List>(
                key: ValueKey(key),
                future: _imageCache.putIfAbsent(key, () {
                  if (_imageCache.length >= 12) {
                    _imageCache.remove(_imageCache.keys.first);
                  }
                  return _loadImage(message, file);
                }),
                builder: (_, snapshot) => snapshot.hasData
                    ? InkWell(
                        onTap: preview,
                        child: Image.memory(
                          snapshot.data!,
                          width: double.infinity,
                          height: 150,
                          cacheWidth: 640,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              onTap: preview,
              leading: Icon(
                kind == '图片'
                    ? Icons.image_outlined
                    : Icons.insert_drive_file_outlined,
              ),
              title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                busy
                    ? '下载中 · ${_downloadPercent[key] ?? 0}%'
                    : '$kind · ${_fileSize(size)} · ${cached != null
                          ? '已缓存'
                          : readable
                          ? '点按查看'
                          : '暂不可用'}',
              ),
              trailing: IconButton(
                tooltip: busy ? '取消传输' : '保存到手机',
                onPressed: busy
                    ? () => _update(() => _cancelledDownloads.add(key))
                    : readable
                    ? () => _download(message, file)
                    : null,
                icon: Icon(busy ? Icons.close : Icons.download_outlined),
              ),
            ),
            if (busy)
              LinearProgressIndicator(
                value: (_downloadPercent[key] ?? 0) / 100,
              ),
          ],
        ),
      ),
    );
  }
}
