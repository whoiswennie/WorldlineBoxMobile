part of 'chat.dart';

enum _DirectoryTab { chats, unread, people }

typedef _ContactSection = ({String name, bool remote});

extension _ConversationDirectory on _CompanionWorkspaceState {
  _DirectoryTab get _directoryTab => _contacts
      ? _DirectoryTab.people
      : _unreadOnly
      ? _DirectoryTab.unread
      : _DirectoryTab.chats;

  void _chooseDirectoryTab(_DirectoryTab tab) {
    FocusScope.of(context).unfocus();
    _update(() {
      _contacts = tab == _DirectoryTab.people;
      _unreadOnly = tab == _DirectoryTab.unread;
    });
  }

  _ContactSection _sectionOf(Json person) {
    final remote = _isLinked(person['id'] as String);
    final name = remote
        ? object(person['linked'])['device'] as String? ?? '其他设备'
        : person['contactGroup'] as String? ?? '好友';
    return (name: name, remote: remote);
  }

  Widget _contactHeader(_ContactSection section, int count, bool searching) {
    final colors = Theme.of(context).colorScheme;
    final folded = !searching && _foldedContacts.contains(section);
    return SliverToBoxAdapter(
      child: InkWell(
        onTap: searching
            ? null
            : () => _update(() {
                if (!_foldedContacts.add(section)) {
                  _foldedContacts.remove(section);
                }
              }),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
          child: Row(
            children: [
              Icon(
                section.remote
                    ? Icons.computer_rounded
                    : Icons.people_outline_rounded,
                size: 19,
                color: colors.primary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  section.name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              Text('$count', style: TextStyle(color: colors.onSurfaceVariant)),
              const SizedBox(width: 8),
              if (!searching)
                Icon(
                  folded
                      ? Icons.expand_more_rounded
                      : Icons.expand_less_rounded,
                  size: 20,
                  color: colors.onSurfaceVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _directoryView(List<Json> rooms) {
    final query = _search.text.trim().toLowerCase();
    final colors = Theme.of(context).colorScheme;
    final people = {
      for (final person in objects(_directory['companions']))
        if (person['enabled'] != false ||
            object(person['linked'])['available'] == true)
          person['id'] as String: person,
    };
    final count = rooms.fold(
      0,
      (sum, r) => sum + (_inbox.unread[r['id']] ?? 0),
    );
    final items = (_contacts ? people.values : rooms).where((item) {
      if (_unreadOnly && (_inbox.unread[item['id']] ?? 0) == 0) return false;
      if (query.isEmpty) return true;
      bool matches(dynamic name) =>
          name is String && name.toLowerCase().contains(query);
      if (matches(item['title']) ||
          matches(item['name']) ||
          (_contacts && matches(_sectionOf(item).name)) ||
          matches(item['summary']) ||
          matches(item['work'])) {
        return true;
      }
      return (item['memberIds'] as List? ?? []).any(
        (id) => matches(people[id]?['name']),
      );
    }).toList();
    final showDevice =
        _contacts &&
        _api?.deviceChat == true &&
        (query.isEmpty ||
            _profile.displayName.toLowerCase().contains(query) ||
            '消息与文件 设备互传'.contains(query));
    final sections = <_ContactSection, List<Json>>{};
    if (_contacts) {
      for (final person in items) {
        sections.putIfAbsent(_sectionOf(person), () => []).add(person);
      }
    }
    Widget segment(_DirectoryTab tab, String label) {
      final selected = _directoryTab == tab;
      return Expanded(
        child: Semantics(
          selected: selected,
          button: true,
          child: Material(
            color: selected ? colors.surface : Colors.transparent,
            elevation: selected ? 1 : 0,
            shadowColor: const Color(0x22000000),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              onTap: () => _chooseDirectoryTab(tab),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                constraints: const BoxConstraints(minHeight: 42),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: selected
                              ? colors.onSurface
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (tab == _DirectoryTab.unread && count > 0) ...[
                      const SizedBox(width: 5),
                      _unreadBadge(count),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: RefreshIndicator(
          onRefresh: _online ? _refresh : _connect,
          child: CustomScrollView(
            key: PageStorageKey('directory-${_directoryTab.name}'),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    children: [
                      TextField(
                        controller: _search,
                        onChanged: (_) => _update(() {}),
                        onTapOutside: (_) => FocusScope.of(context).unfocus(),
                        textInputAction: TextInputAction.search,
                        maxLines: 1,
                        style: const TextStyle(fontSize: 15),
                        decoration: InputDecoration(
                          hintText: '搜索伙伴或会话',
                          isDense: true,
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 21,
                          ),
                          fillColor: colors.surfaceContainerLow,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 12,
                            horizontal: 12,
                          ),
                          suffixIcon: _search.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: '清除搜索',
                                  icon: const Icon(
                                    Icons.cancel_outlined,
                                    size: 18,
                                  ),
                                  onPressed: () => _update(_search.clear),
                                ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaceContainer,
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Row(
                            children: [
                              segment(_DirectoryTab.chats, '消息'),
                              segment(_DirectoryTab.unread, '未读'),
                              segment(_DirectoryTab.people, '联系人'),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                    ],
                  ),
                ),
              ),
              if (showDevice)
                SliverToBoxAdapter(
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 18),
                    leading: Badge(
                      isLabelVisible: _deviceUnread,
                      child: CircleAvatar(
                        backgroundColor: colors.primaryContainer,
                        foregroundColor: colors.onPrimaryContainer,
                        child: const Icon(Icons.swap_horiz_rounded),
                      ),
                    ),
                    title: const Text('消息与文件'),
                    subtitle: Text(
                      _profile.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                    onTap: _openDeviceChat,
                  ),
                ),
              if (items.isEmpty && !showDevice)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _emptyDirectory(query),
                )
              else if (_contacts)
                for (final section in sections.entries) ...[
                  _contactHeader(
                    section.key,
                    section.value.length,
                    query.isNotEmpty,
                  ),
                  if (query.isNotEmpty ||
                      !_foldedContacts.contains(section.key))
                    SliverList.builder(
                      itemCount: section.value.length,
                      itemBuilder: (_, index) =>
                          _directoryRow(section.value[index], people),
                    ),
                ]
              else
                SliverList.builder(
                  itemCount: items.length,
                  itemBuilder: (_, index) =>
                      _directoryRow(items[index], people),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _directoryRow(Json item, Map<String, Json> people) {
    final colors = Theme.of(context).colorScheme;
    final label = _contacts ? object(item['linked'])['label'] : null;
    final name = (label ?? item['title'] ?? item['name']) as String? ?? '伙伴';
    final id = item['id'] as String;
    final avatar = _contacts ? id : _roomAvatar(item);
    final activity = object(item['activity']);
    final unread = _contacts ? 0 : _inbox.unread[id] ?? 0;
    final time = _contacts
        ? null
        : _messageTime(activity['updatedAt'] as String?);
    final draft = _drafts[id]?.trim() ?? '';
    final queued =
        !_contacts && _outbox.values.any((e) => e['conversationId'] == id);
    final fileCount = _attachments[id]?.length ?? 0;
    final person = people[avatar];
    final group = !_contacts && item['kind'] == 'group';
    final hint = _contactStatus(person);
    final waiting = !_contacts && _online ? item['waiting'] : null;
    final pending =
        !_contacts &&
        (waiting != null || queued || draft.isNotEmpty || fileCount > 0);
    final preview = _contacts
        ? [
            if (person?['linked'] != null || person?['summary'] == null) hint,
            if (person?['summary'] case final String summary) summary,
          ].join(' · ')
        : waiting == 'approval'
        ? '等待确认 · 点开查看操作请求'
        : waiting == 'question'
        ? '等待回答 · 伙伴有问题想问你'
        : queued
        ? '有消息待发送'
        : draft.isNotEmpty
        ? '草稿 · $draft'
        : fileCount > 0
        ? '草稿 · $fileCount 个附件'
        : (activity['preview'] as String?)?.trim().replaceAll(
                RegExp(r'\s+'),
                ' ',
              ) ??
              '';
    return InkWell(
      key: ValueKey('entry-$id'),
      onTap: () {
        FocusScope.of(context).unfocus();
        if (_contacts) {
          unawaited(_openCompanion(item));
        } else {
          _selectRoom(id);
        }
      },
      child: Padding(
        padding: const EdgeInsets.only(left: 18, right: 18),
        child: Row(
          children: [
            if (group)
              CircleAvatar(
                radius: 24,
                backgroundColor: colors.surfaceContainer,
                foregroundColor: colors.onSurfaceVariant,
                child: const Icon(Icons.people_outline_rounded),
              )
            else
              _avatar(id: avatar, name: name, size: 48),
            const SizedBox(width: 13),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 15),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: colors.outlineVariant, width: .6),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: unread > 0
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                            ),
                          ),
                        ),
                        if (item['pinned'] == true)
                          Padding(
                            padding: const EdgeInsets.only(left: 4, right: 6),
                            child: Icon(
                              Icons.push_pin_rounded,
                              color: colors.onSurfaceVariant,
                              size: 14,
                              semanticLabel: '已置顶',
                            ),
                          ),
                        if (time != null)
                          Text(
                            time,
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            preview.isEmpty ? (group ? '群聊' : hint) : preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.45,
                              color: pending
                                  ? colors.primary
                                  : unread > 0
                                  ? colors.onSurface
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (unread > 0) ...[
                          const SizedBox(width: 8),
                          _unreadBadge(unread),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (_contacts)
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: colors.outline,
              ),
          ],
        ),
      ),
    );
  }

  Widget _emptyDirectory(String query) {
    final colors = Theme.of(context).colorScheme;
    final searching = query.isNotEmpty;
    final waiting =
        !_directory.containsKey('conversations') && (_online || _connecting);
    final (icon, title, action, callback) = switch ((
      searching,
      _directoryTab,
    )) {
      (true, _) => (
        Icons.search_off_outlined,
        '没有匹配的结果',
        '清除搜索',
        () => _update(_search.clear),
      ),
      (_, _DirectoryTab.unread) => (
        Icons.done_all_rounded,
        '消息都读完了',
        '查看全部消息',
        () => _chooseDirectoryTab(_DirectoryTab.chats),
      ),
      _ when !_online => (
        Icons.devices_outlined,
        '连接电脑后查看伙伴',
        '管理电脑',
        _manageHosts,
      ),
      (_, _DirectoryTab.chats) => (
        Icons.forum_outlined,
        '还没有会话',
        '从联系人发起聊天',
        () => _chooseDirectoryTab(_DirectoryTab.people),
      ),
      _ => (Icons.person_outline, '请先在电脑端添加或启用伙伴', '刷新联系人', _refresh),
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (waiting) ...[
              Icon(
                Icons.sync_rounded,
                color: colors.onSurfaceVariant,
                size: 30,
              ),
              const SizedBox(height: 12),
              Text(_online ? '正在同步会话…' : '正在连接电脑…'),
            ] else ...[
              CircleAvatar(
                radius: 30,
                backgroundColor: colors.surfaceContainerLow,
                foregroundColor: colors.onSurfaceVariant,
                child: Icon(icon, size: 28),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: callback, child: Text(action)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _unreadBadge(int count) => Badge(
    backgroundColor: Theme.of(context).colorScheme.error,
    textColor: Theme.of(context).colorScheme.onError,
    label: Text(count > 99 ? '99+' : '$count'),
  );

  String? _messageTime(String? stamp) {
    final date = DateTime.tryParse(stamp ?? '')?.toLocal();
    if (date == null) return null;
    final now = DateTime.now();
    if (DateUtils.isSameDay(date, now)) {
      return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    }
    if (DateUtils.isSameDay(date, DateTime(now.year, now.month, now.day - 1))) {
      return '昨天';
    }
    return '${date.month}/${date.day}';
  }
}
