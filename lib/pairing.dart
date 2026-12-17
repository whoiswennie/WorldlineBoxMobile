import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter/services.dart';

import 'app_brand.dart';
import 'computer_widgets.dart';
import 'mobile_api.dart';
import 'profile.dart';

part 'pairing_scanner.dart';

class ComputerInvitation {
  ComputerInvitation._(this.code, this.computer);
  final String code;
  final HostProfile computer;

  factory ComputerInvitation.parse(
    String text,
    String token, {
    HostProfile? saved,
  }) {
    final data = object(jsonDecode(text));
    final code = data['code'];
    final fingerprint = data['fingerprint'];
    final host = data['host'];
    final port = data['sshPort'];
    final transport = data['transport'];
    if (data['protocol'] != 2 ||
        data['apiPort'] != 47831 ||
        code is! String ||
        fingerprint is! String ||
        host is! String ||
        port is! int ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(code) ||
        !RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$').hasMatch(fingerprint) ||
        !(transport == 'wss' && port == 443 && validRemoteHost(host) ||
            transport == null && validPort(port) && validLanHost(host))) {
      throw const FormatException();
    }
    if (saved != null && saved.fingerprint != fingerprint) {
      throw MobileException('这是另一台电脑的二维码。请在「${saved.displayName}」上显示配对二维码。');
    }
    final lan = object(data['lan']);
    final hints = <LanEndpoint>[
      if (validPort(lan['port']) && lan['hosts'] is List)
        for (final ip
            in (lan['hosts'] as List)
                .whereType<String>()
                .where(validLanHost)
                .take(8))
          (host: ip, port: lan['port'] as int),
      if (transport == null) (host: host, port: port),
    ];
    final profile =
        saved ??
        HostProfile(
          host: host,
          sshPort: port,
          username: 'mobile',
          fingerprint: fingerprint,
          apiPort: 47831,
          token: token,
          separatePairingCache: true,
          transport: transport as String?,
        );
    return ComputerInvitation._(
      code,
      profile.withRoutes(
        remote: transport == 'wss' ? host : null,
        local: hints,
      ),
    );
  }
}

String connectionError(Object error) {
  if (error is MobileException) return error.message;
  if (error is SocketException || error is TimeoutException) {
    return '暂时连不上电脑，请确认电脑端正在运行并已允许设备连接。';
  }
  return '操作失败，请检查电脑端状态后重试。';
}

typedef NearbyComputer = ({
  String fingerprint,
  String name,
  Set<LanEndpoint> routes,
});

List<NearbyComputer> nearbyComputers(Iterable<dynamic> records) {
  final hosts = <String, NearbyComputer>{};
  for (final entry in records.whereType<Map>()) {
    final id = entry['fingerprint'], name = entry['name'];
    if (id is! String ||
        !RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$').hasMatch(id) ||
        name is! String ||
        name.trim().isEmpty ||
        !validLanHost(entry['host']) ||
        !validPort(entry['port'])) {
      continue;
    }
    final pc = hosts.putIfAbsent(
      id,
      () => (fingerprint: id, name: name.trim(), routes: <LanEndpoint>{}),
    );
    if (pc.routes.length < 8) {
      pc.routes.add((
        host: entry['host'] as String,
        port: entry['port'] as int,
      ));
    }
  }
  return hosts.values.toList();
}

class PairingPage extends StatefulWidget {
  const PairingPage({
    super.key,
    required this.onSave,
    this.initialError,
    this.saved,
    this.known = const {},
  });
  final HostProfile? saved;
  final Map<String, HostProfile> known;
  final Future<void> Function(HostProfile, MobileApi) onSave;
  final String? initialError;

  @override
  State<PairingPage> createState() => _PairingPageState();
}

class _PairingPageState extends State<PairingPage> {
  late String? _error = widget.initialError;
  VoidCallback? _retry;
  bool _readingQr = false;
  List<NearbyComputer> _nearby = [];
  final _sightings = <String, ({NearbyComputer host, int seen})>{};
  int _scanNumber = 0;
  final _attempts = <String, HostProfile>{};
  String? _lastQr;
  String? _qrToken;
  Timer? _refresh;
  AppLifecycleListener? _lifecycle;
  bool _searching = false;
  String? _networkStatus;
  final _scroll = ScrollController(keepScrollOffset: false);

  // Each operation retains its own cancellation signal. A late response must
  // never save a pairing or dismiss a newer attempt after the user goes back.
  Completer<void>? _pending;
  bool _saving = false;
  String? _target;
  String? _approvalCode;
  bool get _busy => _pending != null || _readingQr;

  @override
  void initState() {
    super.initState();
    if (widget.saved == null) {
      unawaited(_discover());
      _refresh = Timer.periodic(const Duration(seconds: 10), (_) {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          _refreshIfVisible();
        }
      });
      _lifecycle = AppLifecycleListener(onResume: _refreshIfVisible);
    }
  }

  void _refreshIfVisible() {
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_discover());
    }
  }

  @override
  void dispose() {
    _pending?.complete();
    _refresh?.cancel();
    _lifecycle?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _discover() async {
    if (_searching || _busy || widget.saved != null) return;
    setState(() => _searching = true);
    try {
      final found = await const MethodChannel('worldlinebox/local-computers')
          .invokeListMethod<dynamic>('nearby')
          .timeout(const Duration(seconds: 11));
      if (!mounted) return;
      final hosts = nearbyComputers(found ?? const []);
      _scanNumber++;
      if (found == null) _sightings.clear();
      for (final host in hosts) {
        _sightings[host.fingerprint] = (host: host, seen: _scanNumber);
      }
      // Keep a computer through one incomplete DNS-SD scan.
      _sightings.removeWhere((_, entry) => _scanNumber - entry.seen > 1);
      _nearby = _sightings.values.map((entry) => entry.host).toList()
        ..sort((a, b) {
          final byName = a.name.compareTo(b.name);
          return byName != 0 ? byName : a.fingerprint.compareTo(b.fingerprint);
        });
      _networkStatus = found == null
          ? '连接 Wi-Fi 后可发现附近电脑。'
          : '保持电脑端运行，也可以直接扫码连接。';
    } catch (_) {
      _networkStatus = '暂时找不到附近的电脑，请刷新或扫码连接。';
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  String _newToken() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<String> _deviceName() async =>
      await messageChannel
          .invokeMethod<String>('deviceName')
          .catchError((_) => null) ??
      'Android 手机';

  Future<void> _connectNearby(NearbyComputer host) => _connect(
    target: host.name,
    retry: () => _connectNearby(host),
    start: (cancel) async {
      final fingerprint = host.fingerprint;
      final addresses = host.routes.toList();
      final route = addresses.first;
      try {
        final saved = widget.known[fingerprint];
        final known = (saved ?? _attempts[fingerprint])?.withRoutes(
          local: addresses,
        );
        if (known != null) {
          try {
            return await MobileApi.connect(
              known,
              localOnly: true,
              nearby: addresses,
            );
          } catch (_) {
            if (cancel.isCompleted) return null;
            if (saved != null &&
                !await MobileApi.confirmedRemoved(known, nearby: addresses)) {
              rethrow;
            }
          }
        }
        if (cancel.isCompleted) return null;
        final token = _attempts[fingerprint]?.token ?? _newToken();
        final profile = HostProfile(
          host: route.host,
          sshPort: route.port,
          apiPort: 47831,
          username: 'mobile',
          fingerprint: fingerprint,
          name: host.name,
          token: token,
          separatePairingCache: true,
          lanEndpoints: addresses,
        );
        final code = sha256
            .convert(utf8.encode(fingerprint + token))
            .toString()
            .substring(0, 10)
            .toUpperCase();
        final model = await _deviceName();
        if (cancel.isCompleted) return null;
        _attempts[fingerprint] = profile;
        return await MobileApi.pairNearby(
          profile,
          model,
          cancel.future,
          onRequest: () {
            if (!cancel.isCompleted) setState(() => _approvalCode = code);
          },
        );
      } on SocketException {
        throw MobileApi.nearbyUnreachable(addresses);
      } on TimeoutException {
        throw MobileApi.nearbyUnreachable(addresses);
      }
    },
  );

  Future<void> _readQr({bool album = false}) async {
    if (_busy) return;
    setState(() {
      _readingQr = true;
      _error = null;
      _retry = null;
    });
    String? text;
    try {
      text = album
          ? await _selectQrImage(widget.saved)
          : await Navigator.of(context).push<String>(
              MaterialPageRoute(
                builder: (_) => _PairingScanner(saved: widget.saved),
              ),
            );
    } catch (error) {
      if (mounted) {
        _error = error is MobileException
            ? error.message
            : '无法读取二维码图片，请换一张清晰的图片。';
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    } finally {
      if (mounted) setState(() => _readingQr = false);
    }
    if (!mounted || text == null || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    await _pair(text);
  }

  Future<void> _pair(String text) async {
    if (_busy) return;
    if (_lastQr != text) {
      _lastQr = text;
      _qrToken = _newToken();
    }
    final token = _qrToken!;
    final saved =
        widget.saved ?? widget.known[object(jsonDecode(text))['fingerprint']];
    final invitation = ComputerInvitation.parse(text, token, saved: saved);
    await _connect(
      target: invitation.computer.displayName,
      retry: () => _pair(text),
      start: (cancel) async {
        var profile = invitation.computer;
        if (saved != null) {
          try {
            return await MobileApi.connect(profile);
          } catch (_) {
            if (cancel.isCompleted) return null;
            if (!await MobileApi.confirmedRemoved(profile)) rethrow;
            profile = ComputerInvitation.parse(text, token).computer;
          }
        }
        if (cancel.isCompleted) return null;
        final model = await _deviceName();
        if (cancel.isCompleted) return null;
        return MobileApi.connect(
          profile,
          pairingCode: invitation.code,
          deviceName: model,
        );
      },
    );
  }

  Future<void> _connect({
    required String target,
    required VoidCallback retry,
    required Future<MobileApi?> Function(Completer<void>) start,
  }) async {
    if (_busy) return;
    final cancel = Completer<void>();
    setState(() {
      _pending = cancel;
      _target = target;
      _approvalCode = null;
      _error = null;
      _retry = null;
    });
    MobileApi? api;
    try {
      api = await start(cancel);
      if (cancel.isCompleted ||
          api == null ||
          !mounted ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      setState(() => _saving = true);
      await widget.onSave(api.profile, api);
      api = null;
    } catch (error) {
      if (!cancel.isCompleted) {
        _error = _saving ? '连接成功，但无法保存配对。请重试。' : connectionError(error);
        _retry = retry;
      }
    } finally {
      if (!cancel.isCompleted) {
        cancel.complete();
        setState(() {
          _pending = null;
          _saving = false;
        });
      }
      await api?.close();
    }
  }

  void _cancel() {
    if (_pending == null || _saving) return;
    _pending!.complete();
    setState(() => _pending = null);
  }

  @override
  Widget build(BuildContext context) {
    final saved = widget.saved;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pending = _pending != null;
    return PopScope(
      canPop: !pending,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _cancel();
      },
      child: Scaffold(
        appBar: AppBar(title: const BrandTitle()),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: pending
                  ? _connectionProgress(context)
                  : RefreshIndicator(
                      notificationPredicate: (n) =>
                          saved == null && n.depth == 0,
                      onRefresh: _discover,
                      child: ListView(
                        controller: _scroll,
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                        children: [
                          Text(
                            saved == null ? '连接电脑' : '修复连接',
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            saved == null
                                ? '在电脑端打开「设置 → 设备连接」。选中附近的电脑或扫码配对，以后会自动重连。'
                                : '扫描「${saved.displayName}」的新二维码，保留已有配对。',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                              height: 1.6,
                            ),
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 16),
                            ConnectionNotice(
                              _error!,
                              error: true,
                              retry: _retry,
                            ),
                          ],
                          if (saved == null) ...[
                            const SizedBox(height: 20),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '附近的电脑',
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.bold),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '刷新',
                                  onPressed: _busy || _searching
                                      ? null
                                      : _discover,
                                  icon: _searching
                                      ? const SizedBox.square(
                                          dimension: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.refresh),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            if (_nearby.isEmpty)
                              _DiscoveryPlaceholder(
                                message: _networkStatus,
                                searching: _searching,
                              )
                            else ...[
                              for (final host in _nearby)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: ComputerTile(
                                    key: ValueKey(host.fingerprint),
                                    name: host.name,
                                    address: host.routes.first.host,
                                    badge:
                                        widget.known.containsKey(
                                          host.fingerprint,
                                        )
                                        ? '已配对'
                                        : null,
                                    onTap: _busy
                                        ? null
                                        : () => _connectNearby(host),
                                  ),
                                ),
                              Text(
                                '首次连接时，在电脑上核对连接码并同意。',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                          const SizedBox(height: 28),
                          Text(
                            '用二维码连接',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '在电脑上点「显示手机配对二维码」，5 分钟内有效。',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 52),
                              backgroundColor: colors.primaryContainer,
                              foregroundColor: colors.onPrimaryContainer,
                            ),
                            onPressed: _busy ? null : () => _readQr(),
                            icon: const Icon(Icons.qr_code_scanner),
                            label: const Text('扫描二维码'),
                          ),
                          const SizedBox(height: 8),
                          TextButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _readQr(album: true),
                            icon: const Icon(
                              Icons.photo_library_outlined,
                              size: 20,
                            ),
                            label: const Text('从相册选择二维码'),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _connectionProgress(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final approval = !_saving && _approvalCode != null;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Semantics(
          liveRegion: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (approval)
                Icon(Icons.devices_rounded, size: 44, color: colors.primary)
              else
                const CircularProgressIndicator(strokeWidth: 3),
              const SizedBox(height: 22),
              Text(
                _saving
                    ? '正在保存配对'
                    : approval
                    ? '在电脑上确认连接'
                    : '正在连接电脑',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                _target!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
              if (approval) ...[
                const SizedBox(height: 24),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 16,
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _approvalCode!,
                        style: theme.textTheme.headlineMedium?.copyWith(
                          letterSpacing: 3,
                          fontWeight: FontWeight.bold,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  '核对两端的连接码，一致后在电脑上点「同意连接」。',
                  textAlign: TextAlign.center,
                ),
              ],
              if (!_saving) ...[
                const SizedBox(height: 24),
                TextButton(onPressed: _cancel, child: const Text('取消连接')),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DiscoveryPlaceholder extends StatelessWidget {
  const _DiscoveryPlaceholder({required this.message, required this.searching});
  final String? message;
  final bool searching;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Icon(Icons.wifi_find_rounded, size: 34, color: colors.primary),
            const SizedBox(height: 12),
            Text(
              searching && message == null ? '正在查找附近的电脑…' : '暂未发现电脑',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              message ?? '确保手机和电脑连接同一网络。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
