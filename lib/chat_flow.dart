part of 'chat.dart';

// Display anchors must not be reused as transport cursors or message ids.
List<Json> chatDisplayRows(List<Json> messages, {required bool group}) {
  final rows = <Json>[];
  for (final message in messages) {
    for (final entry in objects(message['flow'])) {
      rows.add({
        'id': 'event:${entry['key']}',
        'owner': message['id'],
        'senderName': message['senderName'],
        'createdAt': entry['at'],
        'rank': entry['rank'],
        'event': entry['item'],
        'ordinal': rows.length,
      });
    }
    rows.add({
      ...message,
      'ordinal': rows.length,
      'createdAt': message['displayAt'] ?? message['createdAt'],
    });
  }
  int rank(Json row) => (row['rank'] ?? row['sequence'] ?? 0) as int;
  rows.sort((a, b) {
    if (group) {
      final at = DateTime.tryParse(a['createdAt'] ?? ''),
          bt = DateTime.tryParse(b['createdAt'] ?? '');
      if (at != null && bt != null && !at.isAtSameMomentAs(bt)) {
        return at.compareTo(bt);
      }
    }
    final position = rank(a).compareTo(rank(b));
    if (position != 0) return position;
    if ((a['senderId'] == 'user') != (b['senderId'] == 'user')) {
      return a['senderId'] == 'user' ? -1 : 1;
    }
    return (a['ordinal'] as int).compareTo(b['ordinal'] as int);
  });
  return rows;
}

const _operations = {
  'apps.enable': '启用应用',
  'instance.stop': '停止实例',
  'companion.access': '修改伙伴权限',
  'plugin.install': '安装插件',
  'plugin.update': '更新插件',
  'plugin.remove': '卸载插件',
  'plugin.enable': '启用插件',
  'plugin.disable': '停用插件',
  'plugin.configure': '修改插件配置',
  'connector.enable': '启用连接器',
  'connector.disable': '停用连接器',
  'runtime.delete': '删除运行时',
  'instance.purge': '删除实例',
  'terminal.input': '执行终端命令',
  'pack.publish': '发布整合包',
};

String _operation(Json item) => [
  if (item['kind'] != 'question')
    _operations[item['action']] ??
        item['action'] ??
        (item['nativeIntent'] == null ? 'DSH 授权' : 'DSH'),
  item['subject'],
  item['instance'],
  item['tool'] ?? item['text'],
].whereType<String>().where((s) => s.isNotEmpty).join(' · ');

List<Json> _approvalItems(Json live) =>
    _requests(live).where((item) => item['kind'] == 'approval').toList();

extension _ChatFlow on _CompanionWorkspaceState {
  bool get _steering {
    final topic = object(_runtime['topic'])['id'];
    return topic != null &&
        !_isLinked(_directId) &&
        objects(_runtime['running']).any(
          (turn) =>
              turn['topicId'] == topic &&
              !_isLinked(turn['companionId'] as String? ?? ''),
        );
  }

  Widget _eventRow(Json row) {
    final item = object(row['event']);
    final kind = item['kind'];
    final colors = Theme.of(context).colorScheme;
    final actor = row['senderName'] ?? '伙伴';
    if (kind == 'approval') {
      final result = object(item['decision']);
      final pending = _approvalItems(
        _liveChat.value,
      ).where((p) => p['messageId'] == row['owner']);
      // Box approval history uses a display id distinct from the live
      // request id. Never match a decided row or send its display id.
      final prompt = !_online || result.isNotEmpty
          ? null
          : pending.where((p) => p['id'] == item['id']).firstOrNull ??
                pending
                    .where(
                      (p) =>
                          p['action'] != null &&
                          p['action'] == item['action'] &&
                          (item['subject'] == null ||
                              p['subject'] == item['subject']) &&
                          (item['instance'] == null ||
                              p['instance'] == item['instance']),
                    )
                    .singleOrNull;
      final open = prompt != null;
      final label =
          const {
            'allowed': '已允许',
            'declined': '未允许',
            'resolved': '已处理',
            'cancelled': '已取消',
          }[result['outcome']] ??
          (open
              ? item['nativeIntent'] == 'reply'
                    ? '等待回复'
                    : '等待确认'
              : '已结束');
      final via = const {'agent': '自动审批', 'full': '完全访问'}[result['via']];
      final summary = [
        actor,
        _operation(item),
        via,
        label,
      ].whereType<String>().join('  ·  ');
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: prompt != null && _room != null
            ? OutlinedButton.icon(
                icon: const Icon(Icons.shield_outlined, size: 18),
                onPressed: () => _review(_room!, prompt),
                label: Text(
                  '$summary  ·  ${_canDecide(prompt) ? '查看请求' : '电脑处理'}',
                  textAlign: TextAlign.center,
                ),
              )
            : Text(
                summary,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
      );
    }
    final answer = kind == 'answer';
    final notes = objects(item['notes']);
    final label = kind == 'progress'
        ? '进展'
        : answer
        ? '我的回复'
        : item['answered'] == true
        ? '追问 · 已回复'
        : '追问';
    final content = notes.isEmpty ? item['text'] ?? '' : notes.last['text'];
    final activeQuestion = kind != 'question' || item['answered'] == true
        ? null
        : _requests(_liveChat.value)
              .where(
                (a) =>
                    a['kind'] == 'question' &&
                    a['id'] == item['id'] &&
                    a['messageId'] == row['owner'],
              )
              .firstOrNull;
    return Container(
      margin: EdgeInsets.only(left: answer ? 40 : 12, right: answer ? 12 : 16),
      padding: const EdgeInsets.only(left: 14),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: colors.outlineVariant, width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            answer ? label : '$actor · $label',
            style: TextStyle(
              fontSize: 12,
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (notes.length > 1)
            ExpansionTile(
              title: const Text('此前进展', style: TextStyle(fontSize: 13)),
              dense: true,
              tilePadding: EdgeInsets.zero,
              children: [
                for (final note in notes.take(notes.length - 1))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SelectableText(note['text'] ?? ''),
                  ),
              ],
            ),
          const SizedBox(height: 4),
          MarkdownBody(
            data: content,
            selectable: true,
            imageBuilder: (_, _, _) => const Text('[图片链接]'),
          ),
          if (activeQuestion != null && _online)
            TextButton(
              onPressed: () => _openQuestion(activeQuestion),
              child: const Text('回复'),
            ),
        ],
      ),
    );
  }

  Widget _approvalStrip(String room, Json prompt) {
    final colors = Theme.of(context).colorScheme;
    final question = prompt['kind'] == 'question';
    final reply = question || prompt['nativeIntent'] == 'reply';
    final label = reply
        ? '等待回复'
        : prompt['nativeIntent'] == 'plan'
        ? '等待审核'
        : '等待确认';
    final actor = _requestActor(prompt);
    final busy = _submitting.contains(_keyFor(room, prompt));
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Material(
        color: colors.tertiaryContainer,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy
              ? null
              : () {
                  _composerFocus.unfocus();
                  if (question) {
                    _openQuestion(prompt);
                  } else {
                    _review(room, prompt);
                  }
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            child: IconTheme(
              data: IconThemeData(color: colors.onTertiaryContainer, size: 19),
              child: Row(
                children: [
                  Icon(
                    reply ? Icons.chat_bubble_outline : Icons.shield_outlined,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      '$actor $label · ${_operation(prompt)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onTertiaryContainer,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    busy
                        ? '提交中'
                        : question
                        ? '回复'
                        : _canDecide(prompt)
                        ? '查看'
                        : '电脑处理',
                    style: TextStyle(
                      color: colors.onTertiaryContainer,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _review(String room, Json prompt) async {
    final api = _api, generation = _roomGeneration;
    if (api == null) return;
    final key = _keyFor(room, prompt);
    bool live(Json state) =>
        mounted &&
        identical(_api, api) &&
        _roomGeneration == generation &&
        state['room'] == room &&
        _approvalItems(state).any(
          (p) =>
              _keyFor(room, p) == key &&
              p['scope'] == prompt['scope'] &&
              p['remote'] == prompt['remote'] &&
              p['nativeIntent'] == prompt['nativeIntent'] &&
              p['action'] == prompt['action'] &&
              p['subject'] == prompt['subject'] &&
              p['instance'] == prompt['instance'] &&
              p['protected'] == prompt['protected'] &&
              p['details'] == prompt['details'] &&
              p['text'] == prompt['text'],
        );
    if (!live(_liveChat.value) || _submitting.contains(key)) return;
    final scope = prompt['scope'];
    final supported = _canDecide(prompt);
    final warning = switch (prompt['nativeIntent'] ?? scope) {
      'reply' => '请在电脑端打开这条消息对应的 DSH 会话，查看问题和选项后回复。',
      'plan' => '请在电脑端打开这条消息对应的 DSH 会话，阅读并审核计划。',
      'application' => '允许后，伙伴能在本次电脑会话中打开、查看、截屏并操作该应用。',
      'system-input' => '允许后，伙伴能在本次电脑会话中直接输入按键、移动和点击鼠标，可能打断你的操作。',
      _ =>
        !supported
            ? '请在电脑端核对完整请求并处理。'
            : prompt['action'] == 'apps.enable'
            ? '所选应用将在此聊天的所有话题中启用。'
            : prompt['action'] == 'plugin.install'
            ? '插件代码将在目标实例中运行，请确认来源和版本。'
            : '请核对以下操作和目标。',
    };
    final approved = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => ValueListenableBuilder<Json>(
        valueListenable: _liveChat,
        builder: (context, state, _) {
          final current = live(state);
          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    current
                        ? prompt['nativeIntent'] == 'reply'
                              ? '等待回复'
                              : prompt['nativeIntent'] == 'plan'
                              ? '等待审核'
                              : '等待确认'
                        : '请求已结束',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    _operation(prompt),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(current ? warning : '已在其他窗口处理、任务已结束或电脑连接已变化。'),
                  if (current && prompt['protected'] == true)
                    const Text('这是伙伴正在使用或受保护的实例，操作可能影响其他伙伴。'),
                  if (current &&
                      supported &&
                      prompt['details'] is String &&
                      prompt['details'].isNotEmpty)
                    ExpansionTile(
                      title: const Text('操作详情'),
                      tilePadding: EdgeInsets.zero,
                      children: [SelectableText(prompt['details'])],
                    ),
                  const SizedBox(height: 20),
                  if (current && supported)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(sheet, false),
                            child: const Text('拒绝'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton(
                            onPressed: () => Navigator.pop(sheet, true),
                            child: Text(scope != null ? '允许本会话' : '允许本次'),
                          ),
                        ),
                      ],
                    )
                  else
                    FilledButton(
                      onPressed: () => Navigator.pop(sheet),
                      child: const Text('关闭'),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (approved == null || !supported || !mounted || !live(_liveChat.value)) {
      return;
    }
    await _submitRequest(key, approved: approved);
  }

  Widget _traceButton(Json message, List<Json> steps) {
    final colors = Theme.of(context).colorScheme;
    final active = steps.reversed.where((s) => s['active'] == true).firstOrNull;
    final last =
        active ??
        steps.reversed.where((s) => s['type'] != 'reasoning').firstOrNull ??
        steps.last;
    final running = message['status'] == 'running';
    final title = running ? _stepName(last) : '查看执行过程';
    final detail = running ? last['detail'] : null;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Material(
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _trace(message),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.route_outlined, color: colors.primary, size: 17),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    detail is String && detail.isNotEmpty && detail != title
                        ? '$title · $detail'
                        : title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurface,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.keyboard_arrow_up_rounded,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _trace(Json message) async {
    final id = message['id'];
    final api = _api, room = _room;
    Future<Json>? full;
    _composerFocus.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .76,
        child: ValueListenableBuilder<Json>(
          valueListenable: _liveChat,
          builder: (context, state, _) {
            final latest = object(state['messages'])[id] ?? message;
            final execution = object(latest['execution']);
            if (execution['truncated'] == true &&
                api != null &&
                identical(api, _api) &&
                _room == room) {
              full ??= api.request('execution.trace', {
                'conversationId': room,
                'messageId': id,
              });
            }
            final steps = objects(execution['steps']);
            if (full != null) {
              return FutureBuilder<Json>(
                future: full,
                builder: (context, snapshot) {
                  // Prefer the latest streamed status for any overlapping rows.
                  final merged = <String, Json>{
                    for (final step in [
                      ...objects(snapshot.data?['steps']),
                      ...steps,
                    ])
                      step['id'] as String: step,
                  };
                  return _TraceSheet(
                    steps: merged.values.toList(),
                    loading:
                        snapshot.connectionState == ConnectionState.waiting,
                    partial: snapshot.hasError,
                  );
                },
              );
            }
            return _TraceSheet(
              steps: steps,
              partial: execution['truncated'] == true,
            );
          },
        ),
      ),
    );
  }
}

String _stepName(Json step) =>
    step['title'] ??
    (step['type'] == 'reasoning'
        ? '思考'
        : step['summary'] ?? step['toolName'] ?? '处理任务');

class _TraceSheet extends StatefulWidget {
  const _TraceSheet({
    required this.steps,
    this.loading = false,
    this.partial = false,
  });
  final List<Json> steps;
  final bool loading, partial;
  @override
  State<_TraceSheet> createState() => _TraceSheetState();
}

class _TraceSheetState extends State<_TraceSheet> {
  String filter = '概览', query = '';
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final steps = widget.steps;
    final highlights = steps.where((s) => s['highlight'] == true);
    final selected = switch (filter) {
      '概览' =>
        highlights.isEmpty
            ? steps.reversed.take(5).toList().reversed
            : highlights,
      '操作' => steps.where(
        (s) => s['type'] == 'tool_call' || s['type'] == 'tool_result',
      ),
      '异常' => steps.where((s) => s['failed'] == true),
      _ => steps,
    };
    final rows = selected
        .where(
          (s) => "${_stepName(s)} ${s['detail'] ?? ''} ${s['toolName'] ?? ''}"
              .toLowerCase()
              .contains(query),
        )
        .toList();
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: CustomScrollView(
          slivers: [
            SliverList.list(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    '执行过程',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Row(
                    children: [
                      for (final label in ['概览', '操作', '异常', '全部'])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(label),
                            showCheckmark: false,
                            selected: filter == label,
                            onSelected: (_) => setState(() => filter = label),
                          ),
                        ),
                    ],
                  ),
                ),
                if (steps.length > 6)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      onChanged: (text) =>
                          setState(() => query = text.trim().toLowerCase()),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search_rounded),
                        isDense: true,
                        hintText: '搜索当前分类',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.all(Radius.circular(16)),
                        ),
                      ),
                    ),
                  ),
                if (widget.loading) const LinearProgressIndicator(),
                if (widget.partial)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('暂时只显示主要操作和近期记录，请联网后重新打开。'),
                  ),
              ],
            ),
            if (rows.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    query.isNotEmpty
                        ? '没有匹配的操作'
                        : filter == '异常'
                        ? '没有异常记录'
                        : '暂无记录',
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                sliver: SliverList.separated(
                  key: ValueKey((filter, query)),
                  itemCount: rows.length,
                  separatorBuilder: (_, _) =>
                      Divider(color: colors.outlineVariant, height: 1),
                  itemBuilder: (context, index) {
                    final s = rows[index];
                    final failed = s['failed'] == true,
                        active = s['active'] == true;
                    final color = failed
                        ? colors.error
                        : active
                        ? colors.primary
                        : colors.onSurfaceVariant;
                    final title = _stepName(s), detail = s['detail'];
                    final at = DateTime.tryParse(s['at'] ?? '')?.toLocal();
                    final time = at == null
                        ? ''
                        : TimeOfDay.fromDateTime(at).format(context);
                    final icon = failed
                        ? Icons.error_outline
                        : active
                        ? Icons.timelapse_rounded
                        : s['type'] == 'reasoning'
                        ? Icons.auto_awesome_outlined
                        : s['child'] == true
                        ? Icons.account_tree_outlined
                        : Icons.check_circle_outline;
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(icon, size: 19, color: color),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (detail is String &&
                                    detail.isNotEmpty &&
                                    detail != title)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: SelectableText(
                                      detail,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(height: 1.55),
                                    ),
                                  ),
                                const SizedBox(height: 4),
                                Text(
                                  [time, s['label']]
                                      .whereType<String>()
                                      .where((s) => s.isNotEmpty)
                                      .join('  ·  '),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: color,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
