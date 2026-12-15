import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'computer_widgets.dart';
import 'mobile_api.dart';
import 'profile.dart';
import 'websocket_ssh.dart';

class ComputersPage extends StatefulWidget {
  const ComputersPage({
    super.key,
    required this.hosts,
    required this.store,
    required this.online,
    required this.activeOnline,
  });
  final ValueListenable<Set<String>> online;
  final bool activeOnline;
  final HostDirectory hosts;
  final ProfileStore store;
  @override
  State<ComputersPage> createState() => _ComputersPageState();
}

class _ComputersPageState extends State<ComputersPage> {
  late HostDirectory hosts = widget.hosts;
  late final StreamSubscription<HostDirectory> _updates;
  bool _checking = false;
  bool _saving = false;
  int _checkVersion = 0;
  String? _status;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _updates = widget.store.changes.listen((directory) {
      if (mounted) setState(() => hosts = directory);
    });
    unawaited(
      widget.store.read().then(
        (directory) {
          if (mounted) setState(() => hosts = directory);
        },
        onError: (Object _) {
          if (mounted) {
            setState(() {
              _status = '暂时无法刷新电脑列表，正在显示已有记录。';
              _failed = true;
            });
          }
        },
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_updates.cancel());
    super.dispose();
  }

  void _cancelCheck() {
    if (_saving) return;
    _checkVersion++;
    setState(() {
      _status = null;
      _checking = false;
    });
  }

  Future<void> _clean() async {
    if (_checking) return;
    final version = ++_checkVersion;
    bool isActive() => mounted && _checkVersion == version;
    setState(() {
      _checking = true;
      _failed = false;
      _status = '正在检查已配对电脑…';
    });
    final changes = <HostProfile, HostProfile?>{};
    var unknown = 0;
    final profiles = hosts.profiles.values.toList();
    Future<void> check(HostProfile p) async {
      MobileApi? api;
      try {
        api = await MobileApi.connect(p);
        if (!isActive()) return;
        if (api.profile.remoteHost != p.remoteHost ||
            api.profile.addressRecovery != p.addressRecovery) {
          changes[p] = api.profile;
        } else if (api.route.local &&
            p.remoteHost != null &&
            await api.currentRemoteHost() == null &&
            await WebSocketSsh.expiredTemporaryAddress(p.remoteHost!)) {
          changes[p] = api.profile.withRoutes(clearRemote: true);
        } else if (api.profile.name != p.name) {
          changes[p] = api.profile;
        }
      } catch (_) {
        if (!isActive()) return;
        if (await MobileApi.confirmedRemoved(p)) {
          changes[p] = null;
        } else if (p.remoteHost != null &&
            await WebSocketSsh.expiredTemporaryAddress(p.remoteHost!)) {
          changes[p] = p.withRoutes(clearRemote: true);
        } else {
          unknown++;
        }
      } finally {
        await api?.close();
      }
    }

    try {
      for (var i = 0; i < profiles.length; i += 4) {
        await Future.wait(profiles.skip(i).take(4).map(check));
        if (!isActive()) return;
      }
      final removals = changes.values
          .where((profile) => profile == null)
          .length;
      if (removals > 0 && mounted) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('移除已失效的配对？'),
            content: Text('有 $removals 台电脑已确认取消这部手机的授权。清理后需要重新配对，暂时离线的电脑会保留。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认清理'),
              ),
            ],
          ),
        );
        if (!isActive()) return;
        if (confirmed != true) {
          _cancelCheck();
          return;
        }
      }
      if (changes.isNotEmpty) {
        setState(() {
          _saving = true;
          _status = '正在保存连接记录…';
        });
        final next = await widget.store.clean(changes);
        if (!isActive()) return;
        hosts = next;
      }
      final kept = unknown == 0 ? '' : '$unknown 台电脑暂时无法确认，已保留配对。';
      _status = changes.isEmpty
          ? (unknown == 0 ? '未发现失效连接。' : kept)
          : '已清理或更新 ${changes.length} 条记录。$kept';
    } catch (_) {
      if (isActive()) {
        _status = '未能完成检查，请稍后重试。';
        _failed = true;
      }
    } finally {
      if (isActive()) {
        setState(() {
          _checking = false;
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = hosts.current;
    final others = hosts.profiles.values
        .where((p) => p.fingerprint != hosts.active)
        .toList();
    final names = <String, int>{};
    for (final p in hosts.profiles.values) {
      names.update(p.displayName, (count) => count + 1, ifAbsent: () => 1);
    }
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: const Text('我的电脑')),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: ValueListenableBuilder<Set<String>>(
                valueListenable: widget.online,
                builder: (_, live, _) {
                  Widget tile(HostProfile profile) {
                    final id = profile.fingerprint;
                    final isActive = profile == active;
                    final online =
                        live.contains(id) ||
                        widget.hosts.active == id && widget.activeOnline;
                    return ComputerTile(
                      key: ValueKey(id),
                      name: profile.displayName,
                      identifier: names[profile.displayName]! > 1
                          ? '#${profile.discoveryName.substring(4, 12)}'
                          : null,
                      online: online,
                      current: isActive,
                      onTap: _checking
                          ? null
                          : () => Navigator.pop(context, id),
                    );
                  }

                  Widget heading(String text) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      text,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  );
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                    children: [
                      if (active != null) ...[
                        heading('当前电脑'),
                        tile(active),
                        const SizedBox(height: 22),
                      ],
                      if (others.isNotEmpty) ...[
                        heading('切换电脑'),
                        for (final profile in others)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: tile(profile),
                          ),
                        Text(
                          '切换后，聊天记录和待发送消息会按电脑分开保存。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 22),
                      ],
                      if (hosts.profiles.isEmpty) ...[
                        const SizedBox(height: 36),
                        Icon(
                          Icons.devices_rounded,
                          size: 44,
                          color: colors.primary,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '暂无已配对的电脑',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 24),
                      ],
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.primaryContainer,
                          foregroundColor: colors.onPrimaryContainer,
                          minimumSize: const Size(0, 52),
                        ),
                        onPressed: _checking
                            ? null
                            : () => Navigator.pop(context, '+'),
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('添加电脑'),
                      ),
                      const SizedBox(height: 8),
                      if (hosts.profiles.isNotEmpty && !_checking)
                        TextButton.icon(
                          onPressed: _clean,
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: const Text('清理失效连接'),
                        ),
                      if (_checking) ...[
                        const SizedBox(height: 14),
                        const LinearProgressIndicator(),
                        const SizedBox(height: 14),
                      ],
                      if (_status != null)
                        ConnectionNotice(_status!, error: _failed),
                      if (_checking && !_saving)
                        TextButton(
                          onPressed: _cancelCheck,
                          child: const Text('停止检查'),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
