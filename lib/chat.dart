import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart'
    show EagerGestureRecognizer, OneSequenceGestureRecognizer;
// Keep compatibility with the Flutter material widgets used by the app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:uuid/uuid.dart';

import 'mobile_api.dart';
import 'call_camera.dart';
import 'app_brand.dart';
import 'message_inbox.dart';
import 'resumable_upload.dart';
import 'mobile_speech.dart';
import 'pet_call_bubble.dart';
import 'attachment_cache.dart';
import 'chat_attachment_picker.dart';
import 'chat_cache.dart';
import 'companion_resources.dart';
import 'pairing.dart';
import 'profile.dart';

part 'chat_view.dart';
part 'chat_timeline.dart';
part 'chat_flow.dart';
part 'chat_requests.dart';
part 'workspace_shell.dart';
part 'device_chat.dart';
part 'conversation_directory.dart';
part 'attachment_preview.dart';
part 'chat_media_cards.dart';
part 'chat_controls.dart';
part 'sticker_picker.dart';
part 'chat_alerts.dart';
part 'pet_call.dart';
part 'call_camera_view.dart';

const _uuid = Uuid();

class CompanionWorkspace extends StatefulWidget {
  const CompanionWorkspace({
    super.key,
    required this.profile,
    required this.onForget,
    required this.replacePairing,
    required this.manageHosts,
    required this.switchFromNotification,
    this.initialNotification,
    required this.saveProfile,
    this.initialConnection,
  });
  final HostProfile profile;
  final Future<void> Function(bool online) manageHosts;
  final Future<void> Function(Json) switchFromNotification;
  final Json? initialNotification;
  final Future<void> Function() onForget;
  final Future<void> Function(HostProfile, MobileApi) replacePairing;
  final Future<void> Function(HostProfile) saveProfile;
  final MobileApi? initialConnection;

  @override
  State<CompanionWorkspace> createState() => _CompanionWorkspaceState();
}

class _CompanionWorkspaceState extends State<CompanionWorkspace>
    with WidgetsBindingObserver, RouteAware {
  final _composer = TextEditingController();
  final _composerFocus = FocusNode();
  final _answerFocus = FocusNode();
  final _speech = MobileSpeech();
  String? _readingMessage;
  String? _recordingRoom;
  bool _dictating = false;
  final _search = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _drafts = <String, String>{};
  final _attachments = <String, List<Json>>{};
  final _outbox = <String, Json>{};
  final _streaming = <String, String>{};
  final _liveProgress = <String, Json>{};
  final _downloading = <String>{};
  final _downloadPercent = <String, int>{};
  final _cancelledDownloads = <String>{};
  final _imageCache = <String, Future<Uint8List>>{};
  late final _resources = CompanionResources(
    widget.profile.fingerprint,
    widget.profile.token,
    () => _api,
  );
  late final _stickerDownloads = _StickerDownloads(_resources);
  final _portraits = <String, Uint8List>{};
  final _portraitRequests = <String>{};
  final _people = <String, Json>{};
  final _foldedContacts = <_ContactSection>{};
  final _packIndex = ValueNotifier<List<Json>>([]);
  final _lastPack = <String, String>{};
  MobileApi? _api;
  bool _deviceUnread = false;
  bool _deviceVisible = false;
  late HostProfile _profile = widget.profile;
  int _connectionVersion = 0;
  final _inbox = MessageInbox();
  late final Future<void> _cacheReady;
  bool _pushEnabled = false;
  Future<void>? _refreshing;
  bool _refreshAgain = false;
  bool _refreshJump = false;
  String? _activeCallRoom;
  Map<String, dynamic>? _pendingChat;
  ModalRoute<dynamic>? _observedRoute;
  bool _editingAddress = false;
  bool _forgetting = false;
  bool _checkingRoute = false;
  bool _routeChangedAgain = false;
  StreamSubscription<Json>? _events;
  Timer? _retry;
  static const _network = MethodChannel('worldlinebox/local-computers');
  Timer? _networkDebounce;
  int _reconnectFailures = 0;
  Timer? _refreshTimer;
  Timer? _poll;
  Json _directory = {};
  Json _snapshot = {};
  Json _identity = {};
  late final _originals = AttachmentCache(
    widget.profile.fingerprint,
    widget.profile.token,
  );
  final _openingAttachments = <String>{};
  late final _cache = ChatCache(widget.profile.cacheIdentity);
  final _own = <String, List<Json>>{};
  final _recent = <String, Map<String, Json>>{};
  final _cursor = <String, int>{};
  Timer? _cacheWrite;
  Timer? _outboxRetry;
  int _outboxBackoff = 0;
  MobileApi? _drainOwner;
  bool get _draining => _drainOwner != null && identical(_drainOwner, _api);
  String? _room;
  ({String id, String kind})? _playingCard;
  final _olderMessages = <String, Json>{};
  bool _moreHistory = false;
  bool _loadingHistory = false;
  final _appState = ValueNotifier<Json>({});
  final _liveChat = ValueNotifier<Json>({});
  _RequestKey? _selectedQuestion;
  final _answerDrafts = <_RequestKey, String>{};
  final _answerErrors = <_RequestKey, String>{};
  final _submitting = <_RequestKey>{};
  final _submitted = <_RequestKey>{};
  String? _error;
  bool _contacts = false;
  bool _unreadOnly = false;
  bool _connecting = false;
  String? _stagingMessage;
  bool get _sending => _stagingMessage != null;
  bool _uploading = false;
  bool _changingTopic = false;
  double? _uploadProgress;
  final _uploads = <String, Json>{};
  final _freshUploads = <String>{};
  String? _pickingRoom;
  Json? _pendingCapture;
  String? _uploadId;
  bool _uploadWaiting = false;
  Completer<void>? _uploadDelay;
  int _roomGeneration = 0;
  int _refreshGeneration = 0;
  int _openGeneration = 0;

  void _update(VoidCallback change) => setState(change);

  bool get _roomUploading =>
      _room != null &&
      (_pickingRoom == _room ||
          _pendingCapture?['room'] == _room ||
          _uploads.values.any((job) => job['room'] == _room));

  bool get _online => _api != null;
  Json get _runtime => object(_snapshot['chatRuntime']);

  String get _directId => _roomAvatar(
    objects(
      _directory['conversations'],
    ).where((room) => room['id'] == _room).firstOrNull,
  );

  // Older desktops used the same opaque linked IDs without sending device state.
  bool _isLinked(String id) =>
      id.startsWith('linked-') || _people[id]?['linked'] is Map;

  String? _blockedDevice(Json? person) {
    final link = object(person?['linked']);
    if (link['available'] == false) return '伙伴已不可用';
    if (link['paused'] == true) return '设备已暂停连接';
    if (link['online'] == false) return '对方电脑离线';
    return null;
  }

  String _contactStatus(Json? person) {
    if (!_online) return '电脑离线';
    if (person?['linked'] is Map) return _blockedDevice(person) ?? '在线';
    final status = _presenceLabel(person?['presence'] as String?);
    return status == '伙伴' ? '待命' : status;
  }

  List<Json> get _messages {
    final hidden = (_runtime['hiddenMessageIds'] as List?)?.toSet() ?? {};
    final byId = <String, Json>{
      for (final message in [
        ...?_own[_room],
        if (!_online) ..._originals.offlineMessages(_room),
        ..._olderMessages.values,
        ...?_recent[_room]?.values,
      ])
        message['id'] as String: message,
    };
    return byId.values
        .where(
          (m) =>
              !hidden.contains(m['id']) &&
              m['senderId'] != 'task-service' &&
              (m['status'] != 'sent' ||
                  m['content'] != '' ||
                  objects(m['attachments']).isNotEmpty ||
                  objects(m['cards']).any(_isMediaCard) ||
                  m['execution'] != null),
        )
        .toList()
      ..sort((a, b) => (a['sequence'] as int).compareTo(b['sequence'] as int));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _composer.addListener(_saveDraft);
    _pendingChat = widget.initialNotification;
    _cacheReady = _restoreCache();
    _network.setMethodCallHandler((call) async {
      if (call.method != 'networkChanged' || _forgetting || !mounted) return;
      _networkDebounce?.cancel();
      _networkDebounce = Timer(const Duration(milliseconds: 600), () {
        if (!mounted || _editingAddress || _forgetting) return;
        _reconnectFailures = 0;
        if (_online) {
          unawaited(_checkRoute(networkChanged: true));
        } else {
          unawaited(_connect());
        }
      });
    });
    messageChannel.setMethodCallHandler((call) async {
      if (call.method == 'open') await _takeChat();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_takeChat()));
    // The event stream has its own heartbeat and reconnect timeout. A slow
    // reconciliation is enough while idle, even on a metered connection.
    _poll = Timer.periodic(const Duration(seconds: 45), (timer) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      if (_online && timer.tick.isEven) unawaited(_refresh());
      unawaited(_checkRoute());
    });
    if (widget.initialConnection case final MobileApi api) {
      _api = api;
      _watchRoom();
      unawaited(_loadIdentity());
      unawaited(_refresh());
    } else {
      unawaited(_connect());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_forgetting) return;
    if (state == AppLifecycleState.paused && _cacheWrite != null) {
      _cacheWrite?.cancel();
      _cacheWrite = null;
      unawaited(_saveCache());
    }
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.detached) &&
        _playingCard != null) {
      setState(() => _playingCard = null);
    }
    if (state == AppLifecycleState.resumed) {
      unawaited(_takeChat());
      if (_online) {
        if (!_api!.route.local) unawaited(_checkRoute());
        unawaited(_refresh());
        unawaited(_flushOutbox());
      } else {
        unawaited(_connect());
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _observedRoute) {
      workspaceRoutes.unsubscribe(this);
      _observedRoute = route;
      workspaceRoutes.subscribe(this, route);
    }
  }

  @override
  void didPopNext() => _markVisible();

  @override
  void dispose() {
    workspaceRoutes.unsubscribe(this);
    messageChannel.setMethodCallHandler(null);
    _network.setMethodCallHandler(null);
    _networkDebounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _refreshTimer?.cancel();
    _poll?.cancel();
    _stickerDownloads.dispose();
    _resources.dispose();
    _packIndex.dispose();
    if (_cacheWrite != null) {
      _cacheWrite?.cancel();
      unawaited(_saveCache());
    }
    _outboxRetry?.cancel();
    _wakeUpload();
    unawaited(_events?.cancel());
    unawaited(_api?.close());
    _appState.dispose();
    _liveChat.dispose();
    _composer.removeListener(_saveDraft);
    _composer.dispose();
    _composerFocus.dispose();
    _answerFocus.dispose();
    unawaited(_speech.stop());
    if (_recordingRoom != null) {
      unawaited(MobileSpeech.channel.invokeMethod<void>('record.cancel'));
    }
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_connecting || _online || _editingAddress || !mounted) return;
    final version = _connectionVersion;
    _retry?.cancel();
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      final api = await MobileApi.connect(_profile);
      if (!mounted || version != _connectionVersion) {
        await api.close();
        return;
      }
      await _useConnection(api);
    } catch (error) {
      if (!mounted || version != _connectionVersion) return;
      setState(() => _error = connectionError(error));
      _scheduleReconnect();
    } finally {
      if (mounted) setState(() => _connecting = false);
      if (mounted &&
          version != _connectionVersion &&
          !_editingAddress &&
          !_online) {
        _scheduleReconnect();
      }
    }
  }

  Future<void> _remember(HostProfile next) async {
    if (jsonEncode(_profile.toJson()) == jsonEncode(next.toJson())) return;
    await widget.saveProfile(next);
    if (mounted) setState(() => _profile = next);
  }

  Future<void> _useConnection(MobileApi api) async {
    final version = _connectionVersion;
    try {
      await _remember(api.profile);
    } catch (_) {
      await api.close();
      rethrow;
    }
    if (!mounted || version != _connectionVersion) {
      await api.close();
      return;
    }
    final previous = _api;
    _retry?.cancel();
    setState(() {
      _api = api;
      _liveChat.value = {};
      // Let an open picker retry resources with the new connection.
      _packIndex.value = List.of(_packIndex.value);
      _playingCard = null;
      _reconnectFailures = 0;
      _error = null;
      _imageCache.clear();
    });
    _watchRoom();
    unawaited(previous?.close());
    _wakeUpload();
    unawaited(_resumeUploads());
    unawaited(_loadIdentity());
    unawaited(_refresh());
    unawaited(_flushOutbox());
  }

  bool get _canSwitchRoute =>
      !_editingAddress &&
      !_sending &&
      !_uploading &&
      !_draining &&
      _downloading.isEmpty &&
      _readingMessage == null &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<void> _checkRoute({
    bool tryLocal = true,
    bool networkChanged = false,
  }) async {
    final active = _api;
    if (_checkingRoute && networkChanged) _routeChangedAgain = true;
    if (active == null ||
        _checkingRoute ||
        _editingAddress ||
        (!networkChanged &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      return;
    }
    _checkingRoute = true;
    try {
      // An existing remote socket can still be alive on Wi-Fi. Authenticate
      // the LAN replacement first, without waiting on a remote round trip.
      if (tryLocal && !active.route.local && _canSwitchRoute) {
        try {
          final local = await MobileApi.connect(_profile, localOnly: true);
          if (!mounted || !identical(_api, active) || !_canSwitchRoute) {
            await local.close();
            return;
          }
          await _useConnection(local);
          return;
        } catch (_) {
          // Keep using the authenticated remote route when discovery fails.
        }
      }
      if (!mounted || !identical(_api, active) || _editingAddress) return;
      HostProfile? next;
      try {
        final check = active.readHostProfile(base: _profile);
        next = await (networkChanged
            ? check.timeout(const Duration(seconds: 5))
            : check);
      } on TimeoutException {
        _lost(active);
        return;
      } catch (_) {
        if (networkChanged) {
          _lost(active);
          return;
        }
      }
      if (!mounted || !identical(_api, active) || _editingAddress) return;
      if (next != null) await _remember(next);
    } catch (_) {
      // The active route remains usable while another route is unavailable.
    } finally {
      _checkingRoute = false;
      if (mounted && _routeChangedAgain) {
        _routeChangedAgain = false;
        unawaited(_checkRoute(networkChanged: true));
      }
    }
  }

  Future<void> _manageHosts() async {
    if (_forgetting) return;
    try {
      await _cacheReady;
      if (!mounted) return;
      await _saveCache(requireDisk: true);
      if (mounted) {
        unawaited(_checkRoute(tryLocal: false));
        await widget.manageHosts(_online);
      }
    } catch (_) {
      if (mounted) _show('无法保存连接或聊天缓存，请重试。');
    }
  }

  Future<void> _forgetPairing() async {
    if (_forgetting) return;
    _forgetting = _editingAddress = true;
    _connectionVersion++;
    _openGeneration++;
    _roomGeneration++;
    _wakeUpload();
    _retry?.cancel();
    _outboxRetry?.cancel();
    _cacheWrite?.cancel();
    _cacheWrite = null;
    _cancelledDownloads.addAll(_downloading);
    final api = _api;
    setState(() => _api = null);
    try {
      unawaited(_events?.cancel());
      if (api != null) {
        try {
          await api.releasePairing().timeout(const Duration(seconds: 6));
        } catch (_) {
          // Local removal must also work if the host has gone offline.
        } finally {
          await api.close();
        }
      }
      await _cacheReady;
      for (final room in _inbox.unread.keys.toList()) {
        await _nativeAlert('clear', '${_profile.fingerprint}/$room');
      }
      await _nativeAlert('configure', false);
      await _originals.clear();
      _stickerDownloads.reset();
      await _resources.clear();
      // ChatCache serializes this deletion behind any writes already in flight.
      await _cache.clear();
      if (mounted) await widget.onForget();
    } catch (error) {
      _forgetting = _editingAddress = false;
      if (mounted) {
        _show(connectionError(error));
        _scheduleReconnect();
      }
    }
  }

  Future<void> _scanAddress() async {
    if (_editingAddress) return;
    _editingAddress = true;
    _connectionVersion++;
    _retry?.cancel();
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (page) => PairingPage(
            saved: _profile,
            onSave: (profile, api) async {
              if (!mounted || !page.mounted) {
                await api.close();
                return;
              }
              if (profile.token != _profile.token) {
                await widget.replacePairing(profile, api);
              } else {
                await _useConnection(api);
              }
              if (page.mounted) Navigator.pop(page);
            },
          ),
        ),
      );
    } finally {
      _editingAddress = false;
      if (mounted && !_online) _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_forgetting || !mounted) return;
    _retry?.cancel();
    final delay = 1 << _reconnectFailures.clamp(0, 5);
    _reconnectFailures++;
    _retry = Timer(Duration(seconds: delay), () => unawaited(_connect()));
  }

  void _lost(MobileApi api) {
    if (!mounted || _forgetting || !identical(api, _api)) return;
    setState(() {
      _api = null;
      _liveChat.value = {};
      _error = '电脑连接已断开，正在尝试重连。';
    });
    unawaited(api.close());
    _scheduleReconnect();
  }

  void _watchRoom() {
    // A slow old route must not block loading the newly selected room.
    _refreshGeneration++;
    _refreshing = null;
    _refreshJump = _refreshAgain = false;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    unawaited(_events?.cancel());
    final api = _api;
    final room = _room;
    if (api == null || _forgetting) return;
    final generation = _roomGeneration;
    void disconnected() {
      if (generation == _roomGeneration) _lost(api);
    }

    _events = api
        .events(room, inbox: api.supportsInbox)
        .listen(
          (event) {
            if (!mounted ||
                !identical(api, _api) ||
                generation != _roomGeneration) {
              return;
            }
            if (event['type'] == 'ready') return;
            if (event['type'] == 'device-message') {
              if (!_deviceVisible) setState(() => _deviceUnread = true);
              return;
            }
            if (event['type'] == 'text') {
              final follow = _nearBottom;
              setState(
                () => _streaming[event['messageId'] as String] =
                    event['text'] as String,
              );
              if (follow) _jumpToLatest();
              return;
            } else if (event['type'] == 'music-present' ||
                event['type'] == 'video-present') {
              if (event['surface'] == 'chat' &&
                  room != null &&
                  _visibleRoom == room &&
                  event['conversationId'] == room &&
                  event['cardId'] is String) {
                final kind = event['type'] == 'music-present'
                    ? 'music'
                    : 'video';
                setState(
                  () => _playingCard = (
                    id: event['cardId'] as String,
                    kind: kind,
                  ),
                );
                unawaited(_refresh(jump: true));
              }
              return;
            } else if (event['type'] == 'progress') {
              final id = event['messageId'] as String;
              final progress = object(event['progress']);
              final previous = _liveProgress[id]?['phase'];
              setState(() => _liveProgress[id] = progress);
              const waiting = {'waiting-answer', 'waiting-approval'};
              if (previous == progress['phase'] ||
                  !waiting.contains(progress['phase']) &&
                      !waiting.contains(previous)) {
                return;
              }
            }
            _refreshTimer ??= Timer(const Duration(milliseconds: 180), () {
              _refreshTimer = null;
              unawaited(_refresh());
            });
          },
          onError: (Object error) {
            if (!_unavailableRoom(error, api, generation)) disconnected();
          },
          onDone: disconnected,
          cancelOnError: true,
        );
  }

  // An archived or deleted room refuses both its event stream and its
  // snapshot. Reconnecting to that same room would loop forever.
  bool _unavailableRoom(Object error, MobileApi api, int generation) {
    if (!mounted ||
        _forgetting ||
        !identical(api, _api) ||
        generation != _roomGeneration ||
        _room == null ||
        error is! MobileException ||
        !const {403, 404}.contains(error.status)) {
      return false;
    }
    _selectRoom(null);
    _show('这个会话已无法访问，已返回会话列表。');
    return true;
  }

  Future<void> _refresh({bool jump = false}) async {
    if (_forgetting || !mounted) return;
    _refreshAgain = true;
    _refreshJump |= jump;
    return _refreshing ??= _runRefresh(_refreshGeneration);
  }

  Future<void> _runRefresh(int generation) async {
    try {
      await _cacheReady;
      while (mounted &&
          !_forgetting &&
          generation == _refreshGeneration &&
          _refreshAgain) {
        final follow = _refreshJump;
        _refreshJump = _refreshAgain = false;
        await _refreshOnce(jump: follow);
      }
    } finally {
      if (generation == _refreshGeneration) _refreshing = null;
    }
  }

  Future<void> _refreshOnce({required bool jump}) async {
    final api = _api;
    if (api == null) return;
    final room = _room;
    final generation = _roomGeneration;
    bool current() =>
        mounted &&
        !_forgetting &&
        identical(api, _api) &&
        generation == _roomGeneration;
    try {
      final value = await api.request('state', {
        'conversationId': ?room,
        'after': ?_cursor[room],
        if (room != null && _cursor[room] == null && api.supportsTopicApps)
          'history': true,
        if (api.supportsInbox) 'inboxAfter': _inbox.cursor ?? -1,
        if (room != null)
          'tracked': (_recent[room]?.values ?? const <Json>[])
              .where((item) => ['running', 'queued'].contains(item['status']))
              .map((item) => item['id'])
              .take(20)
              .toList(),
      });
      if (!current()) return;
      final state = object(value['snapshot']);
      final rooms = objects(state['conversations']);
      final page = object(state['inbox']);
      final legacy = api.supportsInbox
          ? null
          : await _inbox.readLegacy(
              rooms,
              objects(
                state['companions'],
              ).map((c) => c['id'] as String).toSet(),
              (id, before) async => object(
                (await api.request('state', {
                  'conversationId': id,
                  'history': true,
                  'before': ?before,
                }))['snapshot'],
              ),
            );
      if (!current()) return;
      _markVisible();
      final visible = _visibleRoom;
      final alerts = legacy != null
          ? _inbox.applyLegacy(legacy.heads, legacy.messages, visible)
          : _inbox.apply(
              page,
              rooms.map((r) => r['id'] as String).toSet(),
              visible,
            );
      final pushAfter = page['pushAfter'] as int?;
      final wasEnabled = _pushEnabled;
      _pushEnabled = pushAfter != null;
      if (_pushEnabled != wasEnabled) {
        await _nativeAlert('configure', _pushEnabled);
      }
      if (!current()) return;
      if (room != null && (jump || _nearBottom)) _jumpToLatest();
      setState(() {
        final previous = {
          for (final r in objects(_directory['conversations'])) r['id']: r,
        };
        for (final r in rooms) {
          final index = r['id'] == room ? state['stickerPacks'] : null;
          final packs = index ?? previous[r['id']]?['stickerPacks'];
          if (packs != null) r['stickerPacks'] = packs;
          if (r['id'] == room &&
              index != null &&
              state['packsVersion'] != _snapshot['packsVersion']) {
            _packIndex.value = objects(index);
          }
        }
        _directory = {
          'companions': state['companions'],
          'conversations': rooms,
        };
        _syncPortraits();
        if (room != null) {
          if (state['hasMore'] case final bool more) _moreHistory = more;
          final runtime = object(state['chatRuntime']);
          final apps = runtime['apps'] as List?;
          if (apps != null &&
              _playingCard != null &&
              !apps.contains(_playingCard!.kind)) {
            _playingCard = null;
          }
          _snapshot = {
            ...state,
            'chatRuntime': {
              if (state['chatRuntime'] == null) ..._runtime,
              if (apps == null && _runtime.containsKey('apps'))
                'apps': _runtime['apps'],
              ...runtime,
            },
          };
          _appState.value = _runtime;
          final messages = _recent.putIfAbsent(room, () => {});
          for (final message in objects(state['messages'])) {
            messages[message['id'] as String] = message;
            final id = message['id'] as String;
            if (message['flow'] != null &&
                objects(message['flow']).any(
                  (row) => objects(
                    object(row['item'])['notes'],
                  ).any((note) => note['text'] == _streaming[id]),
                )) {
              _streaming.remove(id);
            }
            if (message['progress'] != null) _liveProgress.remove(id);
          }
          _syncRequests(room, state, messages);
          final activeCard = _playingCard;
          final playingMessage = activeCard == null
              ? null
              : messages.values
                    .where(
                      (message) => objects(
                        message['cards'],
                      ).any((card) => card['id'] == activeCard.id),
                    )
                    .firstOrNull;
          final ordered = messages.values.toList()
            ..sort(
              (a, b) => (b['sequence'] as int).compareTo(a['sequence'] as int),
            );
          _recent.remove(room);
          final recent = _recent[room] = {
            for (final message in ordered.take(70))
              message['id'] as String: message,
          };
          // Keep the playing native view mounted when its row ages out of the recent page.
          if (playingMessage != null) {
            recent[playingMessage['id'] as String] = playingMessage;
          }
          while (_recent.length > 8) {
            final old = _recent.keys.first;
            _recent.remove(old);
            _cursor.remove(old);
          }
          if (state['cursor'] case final int latest) _cursor[room] = latest;
          final active = messages.values
              .where((item) => ['queued', 'running'].contains(item['status']))
              .map((item) => item['id'])
              .toSet();
          _streaming.removeWhere((key, _) => !active.contains(key));
          _liveProgress.removeWhere((key, _) => !active.contains(key));
        }
      });
      _openPendingChat();
      _markVisible();
      for (final alert in alerts.entries) {
        _presentMessage(alert.key, alert.value, pushAfter);
      }
      if (page['more'] == true && current()) _refreshAgain = true;
      if (alerts.isNotEmpty || _pushEnabled != wasEnabled) {
        await _saveCache();
      } else {
        _scheduleCache();
      }
    } catch (error) {
      if (!current() || _unavailableRoom(error, api, generation)) return;
      if (error is MobileException && error.status != null) {
        _show(error.message);
      } else {
        _lost(api);
      }
    }
  }

  Future<void> _loadEarlier() async {
    final room = _room, api = _api;
    if (room == null || api == null || _loadingHistory) return;
    final loaded = [..._olderMessages.values, ...?_recent[room]?.values];
    if (loaded.isEmpty) return;
    final before = loaded.map((m) => m['sequence'] as int).reduce(min);
    final generation = _roomGeneration;
    setState(() => _loadingHistory = true);
    try {
      final result = await api.request('state', {
        'conversationId': room,
        'history': true,
        'before': before,
      });
      if (!mounted || generation != _roomGeneration || !identical(api, _api)) {
        return;
      }
      final state = object(result['snapshot']);
      final page = objects(state['messages']);
      setState(() {
        for (final message in page) {
          _olderMessages[message['id'] as String] = message;
        }
        _moreHistory = page.isNotEmpty && state['hasMore'] == true;
      });
    } catch (error) {
      if (mounted && generation == _roomGeneration) _show(error.toString());
    } finally {
      if (mounted && generation == _roomGeneration) {
        setState(() => _loadingHistory = false);
      }
    }
  }

  bool get _nearBottom =>
      _scroll.positions.length != 1 ||
      !_scroll.position.hasContentDimensions ||
      _scroll.position.extentBefore < 100;

  void _jumpToLatest() {
    if (_scroll.positions.length != 1) return;
    final position = _scroll.position;
    if (position.hasContentDimensions &&
        position.pixels != position.minScrollExtent) {
      position.jumpTo(position.minScrollExtent);
    }
  }

  void _selectRoom(String? room) {
    if (_forgetting) return;
    _openGeneration++;
    if (_room == room) {
      if (room != null) _jumpToLatest();
      _markVisible();
      return;
    }
    unawaited(_speech.stop());
    if (_recordingRoom != null) {
      _recordingRoom = null;
      unawaited(MobileSpeech.channel.invokeMethod<void>('record.cancel'));
    }
    _roomGeneration++;
    setState(() {
      _room = room;
      _selectedQuestion = null;
      _olderMessages.clear();
      _moreHistory = _recent[room]?.isNotEmpty == true;
      _loadingHistory = false;
      _packIndex.value = objects(
        objects(
          _directory['conversations'],
        ).where((r) => r['id'] == room).firstOrNull?['stickerPacks'],
      );
      _playingCard = null;
      _snapshot = {};
      _appState.value = {};
      _liveChat.value = {};
      _streaming.clear();
      _liveProgress.clear();
      _imageCache.clear();
      _changingTopic = false;
    });
    _markVisible();
    _composer.text = _drafts[room] ?? '';
    _watchRoom();
    unawaited(_refresh());
  }

  void _show(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _action(String type, Json fields) async {
    final api = _api;
    if (api == null) return;
    try {
      await api.request(type, fields);
      await _refresh();
    } catch (error) {
      _show(connectionError(error));
    }
  }

  Future<void> _openCompanion(Json person) async {
    if (_forgetting) return;
    final request = ++_openGeneration;
    final existing = objects(_directory['conversations'])
        .where(
          (item) =>
              item['kind'] == 'direct' &&
              (item['memberIds'] as List?)?.contains(person['id']) == true,
        )
        .firstOrNull;
    if (existing != null) {
      _selectRoom(existing['id'] as String);
      return;
    }
    final api = _api;
    if (api == null) {
      _show('连接电脑后才能新建会话。');
      return;
    }
    if (_blockedDevice(person) case final String reason) {
      _show('$reason，暂时无法新建会话。');
      return;
    }
    try {
      final response = await api.request('conversation.open', {
        'companionId': person['id'],
      });
      if (mounted && request == _openGeneration && identical(_api, api)) {
        _selectRoom(response['conversationId'] as String);
      }
    } catch (error) {
      if (request == _openGeneration) _show(connectionError(error));
    }
  }

  void _saveDraft() {
    final room = _room;
    if (room == null || _forgetting) return;
    final value = _composer.text;
    if ((_drafts[room] ?? '') == value) return;
    if (value.isEmpty) {
      _drafts.remove(room);
    } else {
      _drafts[room] = value;
    }
    _scheduleCache();
  }

  Future<void> _send({String delivery = 'steer'}) async {
    final room = _room;
    if (room == null ||
        _forgetting ||
        _sending ||
        _roomUploading ||
        _changingTopic) {
      return;
    }
    final text = _composer.text.trim();
    final ids = (_attachments[room] ?? []).map((file) => file['id']).toList();
    if (text.isEmpty && ids.isEmpty) return;
    final directId = _directId;
    final blocked = _blockedDevice(_people[directId]);
    if (_online && blocked != null) {
      _show('$blocked，请连接后发送。草稿已保留。');
      return;
    }
    final fields = <String, dynamic>{
      'conversationId': room,
      'content': text,
      'attachmentIds': ids,
      'delivery': _isLinked(directId) ? 'queue' : delivery,
      if (object(_runtime['topic'])['id'] case final String topic)
        'topicId': topic,
    };
    if (_outbox.length >= 12) {
      _show('已有 12 条本机消息等待发送，请先连接电脑。');
      return;
    }
    final requestId = _uuid.v4();
    _outbox[requestId] = {...fields, 'requestId': requestId};
    final stagedFiles = _attachments.remove(room);
    final stagedText = _composer.text;
    // Store the outbox entry and consume the draft in the same disk write.
    // A running drain must not send this entry before that write succeeds.
    _drafts.remove(room);
    setState(() => _stagingMessage = requestId);
    try {
      await _saveCache(requireDisk: true);
      if (!mounted || _forgetting) return;
      setState(() {
        _stagingMessage = null;
        if (_room == room && _composer.text == stagedText) _composer.clear();
      });
      if (_room == room) _jumpToLatest();
      unawaited(_flushOutbox());
    } catch (_) {
      _outbox.remove(requestId);
      if (stagedText.isNotEmpty) _drafts.putIfAbsent(room, () => stagedText);
      if (stagedFiles != null) {
        _attachments[room] = [...stagedFiles, ...?_attachments[room]];
      }
      _show('无法保存待发送消息，请清理手机存储后重试。');
    } finally {
      if (mounted && _stagingMessage != null) {
        setState(() => _stagingMessage = null);
      }
    }
  }

  Future<void> _readMessage(String room, String id) async {
    final api = _api;
    if (api == null) return;
    if (_readingMessage == id) {
      await _speech.stop();
      return;
    }
    setState(() => _readingMessage = id);
    try {
      await _speech.play(api, room, id);
    } catch (error) {
      if (mounted) _show(connectionError(error));
    } finally {
      if (mounted && _readingMessage == id) {
        setState(() => _readingMessage = null);
      }
    }
  }

  Future<void> _dictate(String room) async {
    final api = _api;
    if (_dictating || (api == null && _recordingRoom == null)) return;
    if (_recordingRoom != null && _recordingRoom != room) return;
    setState(() => _dictating = true);
    try {
      if (_recordingRoom == null) {
        await _speech.stop();
        await MobileSpeech.channel.invokeMethod<void>('record');
        if (!mounted || _room != room) {
          await MobileSpeech.channel.invokeMethod<void>('record.cancel');
          return;
        }
        setState(() => _recordingRoom = room);
      } else {
        setState(() => _recordingRoom = null);
        final bytes = await MobileSpeech.channel.invokeMethod<Uint8List>(
          'record.stop',
        );
        if (bytes == null || bytes.length <= 44) return;
        if (api == null) {
          _show('电脑连接已断开，暂时无法转写。');
          return;
        }
        final text = await api.transcribe(room, bytes);
        if (!mounted) return;
        if (text.isEmpty) {
          _show('没有识别到文字。');
          return;
        }
        final existing = _room == room ? _composer.text : _drafts[room] ?? '';
        final draft = existing.isEmpty ? text : '$existing $text';
        if (_room == room) {
          _composer.value = TextEditingValue(
            text: draft,
            selection: TextSelection.collapsed(offset: draft.length),
          );
          _composerFocus.requestFocus();
        } else {
          _drafts[room] = draft;
          _scheduleCache();
        }
      }
    } catch (error) {
      if (mounted) _show(connectionError(error));
    } finally {
      if (mounted) setState(() => _dictating = false);
    }
  }

  Future<void> _flushOutbox() async {
    final api = _api;
    if (api == null ||
        _draining ||
        _forgetting ||
        _outbox.isEmpty ||
        !mounted) {
      return;
    }
    _outboxRetry?.cancel();
    _drainOwner = api;
    bool current() => mounted && !_forgetting && identical(_api, api);
    try {
      final handled = <String>{};
      while (current()) {
        final entry = _outbox.entries
            .where(
              (entry) =>
                  entry.key != _stagingMessage &&
                  entry.value['error'] == null &&
                  !handled.contains(entry.key),
            )
            .firstOrNull;
        if (entry == null) return;
        handled.add(entry.key);
        try {
          final receipt = await api.request(
            'message.send',
            {...entry.value}..remove('error'),
          );
          if (!current()) return;
          final room = entry.value['conversationId'] as String;
          final message = object(receipt['message']);
          setState(() {
            _outbox.remove(entry.key);
            if (message['id'] is String && message['sequence'] is int) {
              final entries = _own.putIfAbsent(room, () => []);
              entries.removeWhere((item) => item['id'] == message['id']);
              entries.add(message);
              if (entries.length > 60) entries.removeAt(0);
              while (_own.length > 16) {
                _own.remove(_own.keys.firstWhere((key) => key != room));
              }
            }
          });
          _outboxBackoff = 0;
          await _saveCache();
          if (_room == room) unawaited(_refresh(jump: true));
        } catch (error) {
          if (!current()) return;
          if (error is MobileException && error.status == 401) {
            _lost(api);
            return;
          }
          if (error is MobileException &&
              !error.retryable &&
              [400, 403, 404, 409, 413].contains(error.status)) {
            setState(() => entry.value['error'] = error.message);
            await _saveCache();
            continue;
          }
          _outboxBackoff = min(_outboxBackoff + 1, 5);
          _outboxRetry = Timer(
            Duration(seconds: 1 << _outboxBackoff),
            () => unawaited(_flushOutbox()),
          );
          return;
        }
      }
    } finally {
      if (identical(_drainOwner, api)) _drainOwner = null;
    }
  }

  Future<void> _managePending(String id, {required bool retry}) async {
    final entry = _outbox[id];
    if (entry == null || _draining) return;
    setState(() {
      if (retry) {
        entry.remove('error');
      } else {
        _outbox.remove(id);
      }
    });
    await _saveCache();
    if (retry) unawaited(_flushOutbox());
  }

  Future<void> _pickFiles() async {
    final api = _api;
    final room = _room;
    if (api == null || room == null || _uploading || _sending) return;
    await _cacheReady;
    if (!mounted || room != _room || _uploading || _sending) return;
    final limit = _remainingAttachments(room);
    if (limit <= 0) {
      _show('每条消息最多 16 个附件。');
      return;
    }
    setState(() {
      _pickingRoom = room;
      _uploading = true;
    });
    try {
      var original = false;
      final source = await chooseAttachmentSource(
        context,
        onOriginal: (value) => original = value,
      );
      if (source == null || !mounted || _room != room) return;
      if (source.isCamera) {
        _pendingCapture = {
          'id': _uuid.v4(),
          'room': room,
          'video': source == ChatAttachmentSource.movie,
          'original': original,
          'time': DateTime.now().millisecondsSinceEpoch,
          'limit': api.maxUploadBytes,
        };
        await _saveCache(requireDisk: true);
        if (mounted) await _finishCapture(recover: false);
      } else {
        final files = await pickChatFiles(context, source, limit);
        for (final file in files) {
          if (!mounted) return;
          if (_remainingAttachments(room) <= 0) {
            _show('每条消息最多 16 个附件。');
            break;
          }
          await _stageAttachment(room, _uuid.v4(), file, api.maxUploadBytes);
        }
      }
    } catch (error) {
      _showAttachmentError(error);
    } finally {
      if (mounted) {
        _pendingCapture = null;
        try {
          await _saveCache(requireDisk: true);
        } on FileSystemException {
          _show('手机空间不足，退出应用前请等待附件上传完成。');
        }
        if (mounted) {
          setState(() {
            _pickingRoom = null;
            _uploading = false;
          });
          unawaited(_resumeUploads());
        }
      }
    }
  }

  int _remainingAttachments(String room) =>
      16 -
      (_attachments[room]?.length ?? 0) -
      _uploads.values.where((job) => job['room'] == room).length;

  void _showAttachmentError(Object error) {
    _show(switch (error) {
      MobileException() => error.message,
      PlatformException(code: 'camera_access_denied') => '请在手机设置中允许使用相机，再重新拍摄。',
      PlatformException(code: 'no_available_camera') => '手机上没有可用的相机应用。',
      FileSystemException() => '无法读写附件，请检查可用空间后重试。',
      _ => '未能读取附件，请重新选择或拍摄。',
    });
  }

  Future<bool> _stageAttachment(
    String room,
    String id,
    PickedAttachment file,
    int maxBytes, {
    bool camera = false,
  }) async {
    final path = file.path;
    final stat = path == null ? null : await File(path).stat();
    if (!mounted) return false;
    if (stat == null || stat.type != FileSystemEntityType.file) {
      _show('${file.name} · 无法读取文件');
      return false;
    }
    if (stat.size > maxBytes) {
      _show('${file.name} · 单个文件最多 ${maxBytes ~/ 1048576} MiB');
      return false;
    }
    _freshUploads.add(id);
    _uploads[id] = {
      'room': room,
      'name': file.name,
      'path': path,
      'size': stat.size,
      'modified': stat.modified.millisecondsSinceEpoch,
      if (camera) 'camera': true,
    };
    return true;
  }

  Future<void> _finishCapture({required bool recover}) async {
    final capture = _pendingCapture!;
    final id = capture['id'] as String;
    final video = capture['video'] as bool;
    final room = capture['room'] as String;
    final file = recover
        ? await ChatCamera.recover(id)
        : await ChatCamera.capture(
            id,
            video,
            original: capture['original'] == true,
            local: _api?.route.local == true,
          );
    if (!mounted || file == null) return;
    final name = ChatCamera.name(file, video, capture['time'] as int);
    final staged = await _stageAttachment(
      room,
      id,
      (name: name, path: file.path),
      capture['limit'] as int,
      camera: true,
    );
    if (!mounted) return;
    if (recover && staged && _room == null) _pendingChat ??= {'room': room};
    if (!staged) {
      await ChatCamera.discardTempFile(file.path);
    }
  }

  Future<void> _resumeUploads() async {
    if (!mounted || _forgetting || _uploading || _uploads.isEmpty) return;
    setState(() => _uploading = true);
    try {
      while (mounted && !_forgetting && _uploads.isNotEmpty) {
        final entry = _uploads.entries.first;
        final job = entry.value,
            id = entry.key,
            room = job['room'] as String,
            size = job['size'] as int;
        setState(() {
          _uploadId = id;
          _uploadWaiting = false;
          _uploadProgress = 0;
        });
        try {
          final attachment = await resumeUpload(
            fresh: _freshUploads.remove(id),
            id: id,
            room: room,
            name: job['name'] as String,
            file: File(job['path'] as String),
            size: size,
            modified: job['modified'] as int,
            connection: () => _api,
            cancelled: () =>
                !mounted || _forgetting || !_uploads.containsKey(id),
            wait: (duration) async {
              final paused = _uploadDelay = Completer<void>();
              await paused.future.timeout(duration, onTimeout: () {});
              _uploadDelay = null;
            },
            progress: (done, waiting) {
              if (mounted) {
                setState(() {
                  _uploadProgress = size == 0 ? 1 : done / size;
                  _uploadWaiting = waiting;
                });
              }
            },
          );
          if (!mounted) return;
          if (attachment != null && _uploads.containsKey(id)) {
            final draft = _attachments.putIfAbsent(room, () => []);
            if (!draft.any((a) => a['id'] == attachment['id'])) {
              draft.add(attachment);
            }
          }
        } catch (error) {
          if (mounted) _show('${job['name']} · ${connectionError(error)}');
        }
        if (!mounted || _forgetting) return;
        _uploads.remove(id);
        await _saveCache();
        if (job['camera'] == true) {
          await ChatCamera.discardTempFile(job['path'] as String);
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
          _uploadId = null;
          _uploadProgress = null;
        });
      }
    }
  }

  void _wakeUpload() {
    final paused = _uploadDelay;
    if (paused != null && !paused.isCompleted) paused.complete();
  }

  Future<void> _cancelUpload() async {
    final id = _uploadId, job = _uploads[_uploadId];
    if (id == null || job == null || job['room'] != _room) return;
    setState(() => _uploads.remove(id));
    _wakeUpload();
    await _saveCache();
    try {
      await _api?.cancelUpload(job['room'] as String, id);
    } catch (_) {
      /* Abandoned parts expire on the desktop. */
    }
  }

  Future<Uint8List> _loadImage(Json message, Json attachment) async {
    final api = _api;
    final thumbnail =
        (api?.attachmentThumbnails ?? true) && attachment['previewUrl'] != null;
    if (!thumbnail) {
      final original = await _originals.obtain(
        message,
        attachment,
        (file) => _fetchOriginal(message, attachment, file),
      );
      return original.file.readAsBytes();
    }
    final file = await _resources.messageThumbnail(
      message,
      attachment,
      attachmentCacheKey(message, attachment),
    );
    return file.readAsBytes();
  }

  Future<void> _fetchOriginal(Json message, Json attachment, File file) async {
    final api = _api;
    if (api == null) throw const MobileException('请先连接电脑以获取附件原件。');
    final messageId = message['id'] as String, id = attachment['id'] as String;
    final key = attachmentCacheKey(message, attachment);
    final size = attachment['size'] as int;
    if (size == 0) {
      final response = await api.download(
        message['conversationId'] as String,
        messageId,
        id,
      );
      await for (final bytes in response.timeout(const Duration(seconds: 60))) {
        if (bytes.isNotEmpty) throw const MobileException('文件大小校验失败。');
      }
    }
    int failures = 0;
    while (mounted &&
        !_cancelledDownloads.contains(key) &&
        await file.length() < size) {
      final offset = await file.length();
      try {
        final active = _api;
        if (active == null) throw const SocketException('offline');
        final response = await active.download(
          message['conversationId'] as String,
          messageId,
          id,
          offset: offset,
        );
        if (response.statusCode == 206 &&
            response.headers.value(HttpHeaders.contentRangeHeader) !=
                'bytes $offset-${size - 1}/$size') {
          throw const MobileException('下载分段与原文件不一致。', status: 400);
        }
        final append = response.statusCode == 206;
        final output = await file.open(
          mode: append ? FileMode.append : FileMode.write,
        );
        var written = append ? offset : 0;
        final pending = BytesBuilder(copy: false);
        try {
          await for (final bytes in response.timeout(
            const Duration(seconds: 60),
          )) {
            if (!mounted || _cancelledDownloads.contains(key)) {
              throw const MobileException('附件传输已取消。');
            }
            written += bytes.length;
            if (written > size) {
              throw const MobileException('文件大小校验失败。', status: 400);
            }
            pending.add(bytes);
            if (pending.length >= 256 * 1024 || written == size) {
              await output.writeFrom(pending.takeBytes());
            }
            final percent = written * 100 ~/ size;
            if (mounted &&
                _downloading.contains(key) &&
                _downloadPercent[key] != percent) {
              setState(() => _downloadPercent[key] = percent);
            }
          }
        } finally {
          await output.close();
        }
        if (written != size) {
          throw const SocketException('incomplete transfer');
        }
      } catch (error) {
        if (!mounted ||
            _cancelledDownloads.contains(key) ||
            error is FileSystemException ||
            error is MobileException &&
                error.status != null &&
                error.status! < 500) {
          rethrow;
        }
        if (await file.length() > offset) failures = 0;
        if (++failures >= 4) throw const MobileException('附件传输中断，请在电脑恢复连接后重试。');
        await Future<void>.delayed(Duration(seconds: min(15, failures)));
      }
    }
    if (!mounted || _cancelledDownloads.contains(key)) {
      throw const MobileException('附件传输已取消。');
    }
  }

  Future<void> _download(
    Json message,
    Json attachment, {
    bool preview = false,
  }) async {
    final key = attachmentCacheKey(message, attachment);
    if (!_openingAttachments.add(key)) return;
    _originals.pin(key);
    try {
      final cached = _originals.entries.containsKey(key);
      if (!cached) setState(() => _downloading.add(key));
      final original = await _originals.obtain(message, attachment, (
        file,
      ) async {
        if (mounted) setState(() => _downloading.add(key));
        if (attachment['kind'] == 'sticker' && attachment['sha256'] != null) {
          final sticker = await _resources.saved(attachment);
          if (sticker != null) {
            await sticker.copy(file.path);
            return;
          }
        }
        await _fetchOriginal(message, attachment, file);
      });
      if (!mounted || _cancelledDownloads.contains(key)) return;
      setState(() => _downloading.remove(key));
      final file = original.file;
      final name = _attachmentName(
        attachment,
      ).replaceAll(RegExp(r'[/\\<>:"|?*\x00-\x1f]'), '_');
      if (!cached) await _saveCache();
      final args = <String, dynamic>{
        'name': name,
        'path': file.path,
        'mimeType': attachment['mimeType'],
      };
      if (preview) {
        if (!mounted) return;
        await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => _AttachmentPreview(file: file, args: args),
          ),
        );
      } else {
        final location = await _saveAttachment(args);
        if (mounted && location != null) _show(location);
      }
    } catch (error) {
      _show(connectionError(error));
    } finally {
      _originals.unpin(key);
      _openingAttachments.remove(key);
      _downloadPercent.remove(key);
      _cancelledDownloads.remove(key);
      if (mounted) setState(() => _downloading.remove(key));
    }
  }

  Future<void> _restoreCache() async {
    final saved = await _cache.read();
    try {
      await _originals.ready;
    } on IOException {
      /* Chat history can still open. */
    }
    if (!mounted) return;
    setState(() {
      final inbox = object(saved['inbox']);
      _inbox.restore(inbox);
      final transfers = object(saved['transfers']);
      _pendingCapture = transfers['camera'] is Map
          ? object(transfers['camera'])
          : null;
      if (_pendingCapture != null) _uploading = true;
      for (final entry in object(transfers['textDrafts']).entries) {
        if (entry.value is String) {
          _drafts.putIfAbsent(entry.key, () => entry.value as String);
        }
      }
      for (final entry in object(transfers['pending']).entries) {
        _uploads[entry.key] = object(entry.value);
      }
      for (final entry in object(transfers['drafts']).entries) {
        _attachments[entry.key] = objects(entry.value);
      }
      _pushEnabled = inbox['pushEnabled'] == true;
      if (_directory.isEmpty) _directory = object(saved['directory']);
      _syncPortraits();
      for (final entry in object(saved['own']).entries) {
        _own.putIfAbsent(entry.key, () => objects(entry.value));
      }
      for (final entry in object(saved['outbox']).entries) {
        final pending = object(entry.value);
        if (pending['requestId'] == entry.key &&
            pending['conversationId'] is String) {
          _outbox.putIfAbsent(entry.key, () => pending);
        }
      }
    });
    if (_pendingCapture != null) {
      try {
        await _finishCapture(recover: true);
      } catch (error) {
        _showAttachmentError(error);
      } finally {
        if (mounted) {
          _pendingCapture = null;
          await _saveCache();
          if (mounted) setState(() => _uploading = false);
        }
      }
    }
    if (!mounted) return;
    await _nativeAlert('configure', _pushEnabled);
    _openPendingChat();
    unawaited(_resumeUploads());
    unawaited(_flushOutbox());
  }

  void _syncPortraits() {
    _people.clear();
    final needed = <String>{};
    for (final person in objects(_directory['companions'])) {
      final id = person['id'] as String;
      _people[id] = person;
      final hash = person['avatarHash'];
      if (hash is! String) continue;
      needed.add(hash);
      if (_portraits.containsKey(hash) || !_portraitRequests.add(hash)) {
        continue;
      }
      unawaited(_syncPortrait(id, hash));
    }
    _portraits.removeWhere((hash, _) => !needed.contains(hash));
  }

  Future<void> _syncPortrait(String id, String hash) async {
    final api = _api;
    try {
      final bytes = await _resources.avatar(id, hash);
      if (mounted && !_forgetting && _people[id]?['avatarHash'] == hash) {
        setState(() => _portraits[hash] = bytes);
      }
    } catch (_) {
      // A failed portrait must not disrupt the message stream.
    } finally {
      _portraitRequests.remove(hash);
      if (mounted &&
          !_forgetting &&
          _online &&
          api != _api &&
          !_portraits.containsKey(hash) &&
          _people[id]?['avatarHash'] == hash) {
        _syncPortraits();
      }
    }
  }

  CompanionAvatar _avatar({
    required String id,
    required String name,
    double size = 42,
    bool fullResolution = false,
  }) {
    final person = _people[id];
    return CompanionAvatar(
      id: person?['portraitId'] as String? ?? id,
      name: name,
      size: size,
      fullResolution: fullResolution,
      bytes: _portraits[person?['avatarHash']],
    );
  }

  Future<void> _loadIdentity() async {
    final api = _api;
    if (api == null) return;
    try {
      final identity = await api.request('user.identity');
      if (mounted && identical(api, _api)) setState(() => _identity = identity);
    } catch (_) {
      // The desktop may be offline while the workspace displays cached chat.
    }
  }

  Future<void> _editIdentity() async {
    final api = _api;
    if (api == null) return;
    await _loadIdentity();
    if (!mounted) return;
    final edited = await showDialog<(String, String)>(
      context: context,
      builder: (_) => _IdentityDialog(
        name: _identity['userName'] as String? ?? '',
        bio: _identity['userBio'] as String? ?? '',
      ),
    );
    if (edited == null || !mounted) return;
    try {
      final saved = await api.request('user.identity', {
        'name': edited.$1,
        'bio': edited.$2,
      });
      if (mounted) setState(() => _identity = saved);
    } catch (error) {
      _show(connectionError(error));
    }
  }

  void _scheduleCache() {
    if (!mounted || _forgetting) return;
    _cacheWrite ??= Timer(const Duration(seconds: 1), () {
      _cacheWrite = null;
      unawaited(_saveCache());
    });
  }

  Json get _transferJournal => {
    'camera': ?_pendingCapture,
    'textDrafts': Map.of(_drafts),
    'pending': Map.of(_uploads),
    'drafts': {
      for (final e in _attachments.entries)
        if (e.value.isNotEmpty) e.key: List.of(e.value),
    },
  };

  Future<void> _saveCache({bool requireDisk = false}) async {
    if (_forgetting) return;
    try {
      await _cache.write(
        {
          'companions': objects(_directory['companions']),
          'conversations': objects(
            _directory['conversations'],
          ).map((item) => {...item}..remove('activity')).toList(),
        },
        _own.map(
          (key, items) => MapEntry(
            key,
            items
                .map(
                  (item) => {
                    ...item,
                    'content': (item['content'] as String? ?? '').characters
                        .take(900)
                        .toString(),
                  },
                )
                .toList(),
          ),
        ),
        outbox: _outbox,
        transfers: _transferJournal,
        inbox: {..._inbox.toJson(), 'pushEnabled': _pushEnabled},
      );
    } on FileSystemException {
      if (requireDisk) rethrow;
      /* Live chat remains usable if storage is full. */
    }
  }

  Future<void> _clearCache() async {
    await _cacheReady;
    if (!mounted || _forgetting) return;
    _cacheWrite?.cancel();
    _cacheWrite = null;
    try {
      _cancelledDownloads.addAll(_downloading);
      await _originals.clear();
      _stickerDownloads.reset();
      await _resources.clear();
      if (!mounted || _forgetting) return;
      // Keep the delivery journal durable while clearing display data.
      await _cache.write(
        {},
        {},
        outbox: _outbox,
        transfers: _transferJournal,
        inbox: {..._inbox.toJson(), 'pushEnabled': _pushEnabled},
      );
      if (!mounted) return;
      setState(() {
        _own.clear();
        _recent.clear();
        _cursor.clear();
        _imageCache.clear();
        _people.clear();
        _portraits.clear();
        _packIndex.value = [];
        _directory = {};
      });
      _show('已清理此电脑的本地缓存。');
      if (_online) unawaited(_refresh());
    } catch (_) {
      _show('无法清理本地缓存，请重试。');
    }
  }

  Future<void> _confirmClearCache() async {
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理本地缓存'),
        content: const Text(
          '删除此电脑在手机上的头像、已下载的表情包、附件缓存、伙伴目录和发送记录。待发送消息、配对、电脑上的消息和已另存的附件会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (clear == true && mounted) await _clearCache();
  }

  @override
  Widget build(BuildContext context) => _workspace(context);
}
