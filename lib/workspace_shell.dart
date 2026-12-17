part of 'chat.dart';

enum _WorkspaceAction {
  computers,
  updateAddress,
  identity,
  notifications,
  clearCache,
  unpair,
}

extension _WorkspaceShell on _CompanionWorkspaceState {
  String get _connectionLabel => _online
      ? '已连接'
      : _connecting
      ? '连接中'
      : '离线';

  Future<void> _openDeviceChat() async {
    if (_deviceVisible || _api?.deviceChat != true) return;
    final id = _profile.fingerprint;
    _update(() {
      _deviceVisible = true;
      _deviceUnread = false;
    });
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _DeviceChat(
            name: _profile.displayName,
            api: () => mounted && _profile.fingerprint == id ? _api : null,
          ),
        ),
      );
    } finally {
      _deviceVisible = false;
    }
  }

  Widget _workspace(BuildContext context) {
    final room = _room;
    final rooms = objects(_directory['conversations']);
    final current = rooms.where((item) => item['id'] == room).firstOrNull;
    final title = current?['title'] as String? ?? '伙伴';
    final directId = _roomAvatar(current);
    final linked = _isLinked(directId);
    final colors = Theme.of(context).colorScheme;
    final expandedText = MediaQuery.textScalerOf(context).scale(18) > 23;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final activeApps = _supportedApps(_runtime['apps']);
    final showConnection =
        !_online && !keyboard && MediaQuery.sizeOf(context).height >= 460;
    return PopScope(
      canPop: room == null && _search.text.isEmpty && !_unreadOnly,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        FocusScope.of(context).unfocus();
        if (room != null) {
          _selectRoom(null);
        } else if (_search.text.isNotEmpty) {
          _update(_search.clear);
        } else if (_unreadOnly) {
          _update(() => _unreadOnly = false);
        }
      },
      child: Scaffold(
        backgroundColor: room == null ? colors.surface : null,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leadingWidth: 48,
          leading: room == null
              ? null
              : IconButton(
                  tooltip: '返回伙伴',
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    _selectRoom(null);
                  },
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
          titleSpacing: room == null ? 18 : 0,
          toolbarHeight: room != null
              ? 60
              : expandedText
              ? 82
              : 68,
          title: room == null
              ? BrandTitle(
                  subtitle: Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 7,
                        color: _online ? colors.primary : colors.outline,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          '$_connectionLabel · ${_profile.displayName}',
                        ),
                      ),
                    ],
                  ),
                )
              : InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: current?['kind'] == 'direct'
                      ? () => _showCompanion(_roomAvatar(current))
                      : null,
                  child: Row(
                    children: [
                      if (!expandedText ||
                          MediaQuery.sizeOf(context).width >= 360) ...[
                        _avatar(
                          id: _roomAvatar(current),
                          name: title,
                          size: 35,
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (linked &&
                          _online &&
                          _people[directId]?['linked'] is Map)
                        Text(
                          _contactStatus(_people[directId]),
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      if (!_online && !showConnection)
                        Icon(
                          Icons.cloud_off_outlined,
                          size: 16,
                          color: colors.onSurfaceVariant,
                          semanticLabel: '电脑离线',
                        ),
                    ],
                  ),
                ),
          actions: [
            if (room == null) ...[
              if (_api?.deviceChat == true)
                IconButton(
                  tooltip: '设备互传',
                  onPressed: _openDeviceChat,
                  icon: Badge(
                    isLabelVisible: _deviceUnread,
                    child: const Icon(Icons.swap_horiz_rounded),
                  ),
                ),
              IconButton(
                tooltip: '切换电脑',
                onPressed: _manageHosts,
                icon: const Icon(Icons.devices_rounded, size: 22),
              ),
              IconButton(
                tooltip: '设置',
                onPressed: _workspaceSettings,
                icon: const Icon(Icons.settings_outlined, size: 22),
              ),
            ] else ...[
              if (!linked && _api?.supportsTopicApps == true)
                IconButton(
                  tooltip: '聊天应用',
                  icon: Badge(
                    backgroundColor: colors.primaryContainer,
                    textColor: colors.onPrimaryContainer,
                    isLabelVisible: activeApps.isNotEmpty,
                    label: Text('${activeApps.length}'),
                    child: const Icon(Icons.grid_view_rounded, size: 21),
                  ),
                  onPressed: _changingTopic || _snapshot.isEmpty
                      ? null
                      : () => _chooseApp(room),
                ),
              if (!linked && current?['kind'] == 'direct')
                IconButton(
                  tooltip: '桌宠视频通话',
                  onPressed: _online
                      ? () => _openPetCall(room, title, _roomAvatar(current))
                      : null,
                  icon: const Icon(Icons.videocam_outlined),
                ),
            ],
            const SizedBox(width: 6),
          ],
          bottom: room == null
              ? null
              : const PreferredSize(
                  preferredSize: Size.fromHeight(1),
                  child: Divider(height: 1),
                ),
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              if (showConnection) _offlineNotice(),
              Expanded(
                child: room == null
                    ? _directoryView(rooms)
                    : _chatView(room, title, _roomAvatar(current), current),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showCompanion(String id) {
    final person = _people[id];
    if (person == null) return;
    final name = person['name'] as String;
    final status = _contactStatus(person);
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(28, 0, 28, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: _avatar(
                  id: id,
                  name: name,
                  size: 96,
                  fullResolution: true,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                name,
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 5),
              Text(
                [
                  if (person['work'] case final String work) work,
                  status,
                ].join(' · '),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (person['summary'] case final String summary) ...[
                const SizedBox(height: 20),
                Text(
                  summary,
                  style: const TextStyle(fontSize: 15, height: 1.65),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _offlineNotice() {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(
          children: [
            Icon(
              _connecting ? Icons.sync : Icons.cloud_off_outlined,
              size: 19,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _connecting ? '正在连接 ${_profile.displayName}' : '电脑离线，将自动重连',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ),
            if (!_connecting)
              TextButton(onPressed: _connect, child: const Text('重试')),
            IconButton(
              tooltip: '连接详情',
              icon: const Icon(Icons.info_outline, size: 20),
              onPressed: _workspaceSettings,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _workspaceSettings() async {
    FocusScope.of(context).unfocus();
    final action = await showModalBottomSheet<_WorkspaceAction>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) {
        final colors = Theme.of(sheet).colorScheme;
        Widget item(
          _WorkspaceAction value,
          IconData icon,
          String label, {
          String? description,
          bool enabled = true,
          bool danger = false,
        }) {
          final tone = danger ? colors.error : null;
          return ListTile(
            enabled: enabled,
            leading: Icon(icon, color: tone, size: 22),
            title: Text(
              label,
              style: TextStyle(color: tone, fontWeight: FontWeight.w500),
            ),
            subtitle: description == null ? null : Text(description),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: () => Navigator.pop(sheet, value),
          );
        }

        return SafeArea(
          top: false,
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '设置',
                        style: Theme.of(sheet).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const AppVersion(),
                    IconButton(
                      tooltip: '关闭',
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () => Navigator.pop(sheet),
                    ),
                  ],
                ),
              ),
              Material(
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                color: colors.surfaceContainerLow,
                child: Column(
                  children: [
                    item(
                      _WorkspaceAction.computers,
                      Icons.devices_outlined,
                      _profile.displayName,
                      description: '$_connectionLabel · 管理电脑',
                    ),
                    if (!_online && _error != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(
                          _error!,
                          style: TextStyle(fontSize: 13, color: colors.error),
                        ),
                      ),
                    item(
                      _WorkspaceAction.updateAddress,
                      Icons.qr_code_scanner,
                      '扫码修复连接',
                      description: '长时间无法连接时使用，保留原配对',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              item(
                _WorkspaceAction.identity,
                Icons.person_outline_rounded,
                '我的资料',
                description: !_online ? '连接电脑后可编辑' : null,
                enabled: _online,
              ),
              item(
                _WorkspaceAction.notifications,
                Icons.notifications_none_rounded,
                '系统通知设置',
                description: _pushEnabled ? '当前电脑已开启消息推送' : '在电脑的设备连接设置中开启消息推送',
              ),
              item(
                _WorkspaceAction.clearCache,
                Icons.cleaning_services_outlined,
                '清理本地缓存',
              ),
              const Divider(indent: 16, endIndent: 16, height: 20),
              item(
                _WorkspaceAction.unpair,
                Icons.link_off_rounded,
                '取消配对',
                danger: true,
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _WorkspaceAction.computers:
        await _manageHosts();
      case _WorkspaceAction.updateAddress:
        await _scanAddress();
      case _WorkspaceAction.identity:
        await _editIdentity();
      case _WorkspaceAction.notifications:
        try {
          await messageChannel.invokeMethod<void>('settings');
        } on PlatformException {
          _show('请在手机的系统设置中打开世界线盒子的通知权限。');
        } on MissingPluginException {
          _show('请在手机的系统设置中打开世界线盒子的通知权限。');
        }
      case _WorkspaceAction.clearCache:
        await _confirmClearCache();
      case _WorkspaceAction.unpair:
        await _forget();
    }
  }
}
