import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'mobile_api.dart';

const callCameraChannel = MethodChannel('worldlinebox/call-camera');

typedef CameraCapture =
    Future<Uint8List?> Function(int limit, int quality, bool force);
Future<Uint8List?> captureCamera(int limit, int quality, bool force) =>
    callCameraChannel.invokeMethod<Uint8List>('frame', {
      'limit': limit,
      'quality': quality,
      'force': force,
    });

/// Local preview is independent of the uplink. Keep at most one background
/// frame on the wire, with a separate priority path for an explicit question.
class CameraPacing {
  CameraPacing(this.local);
  final bool local;
  double latency = 0;
  int failures = 0;
  int get limit =>
      local ? (latency > 420 ? 640 : 864) : (latency > 1250 ? 384 : 544);
  int get quality => local ? 72 : 58;
  int get intervalMs {
    if (failures > 0) return min(8000, 500 << min(4, failures));
    return local
        ? (latency * 1.3).round().clamp(200, 1800)
        : (latency * 2).round().clamp(1400, 5500);
  }

  void record(int ms) {
    latency = latency == 0 ? ms.toDouble() : latency * .6 + ms * .4;
    failures = 0;
  }
}

class CallCameraFeed {
  CallCameraFeed({
    required this.room,
    required this.connection,
    required this.status,
    required this.fatal,
    this.capture = captureCamera,
  });
  final String room;
  final MobileApi? Function() connection;
  final void Function(String text) status;
  final void Function(String reason) fatal;
  final CameraCapture capture;
  final session = const Uuid().v4();
  final _clock = Stopwatch()..start();
  MobileApi? _route;
  CameraPacing? _pacing;
  int _seq = 0;
  int _detailSeq = 0;
  int _detailTime = -10000;
  Completer<void>? _upload;
  int _stable = 0;
  bool _closed = false;
  bool _asking = false;
  bool _sampling = false;
  bool _force = true;
  Timer? _next;
  Future<Uint8List?>? _reading;

  void start() => unawaited(_poll());
  void refocus() {
    _force = true;
    _detailSeq = 0;
  }

  void _schedule(int delay) {
    _next?.cancel();
    if (!_closed && !_asking) {
      _next = Timer(Duration(milliseconds: delay), start);
    }
  }

  Future<Uint8List?> _read(int limit, int quality, bool force) async {
    final picture = _reading = capture(limit, quality, force);
    try {
      return await picture;
    } finally {
      _reading = null;
    }
  }

  Future<void> _poll() async {
    if (_closed || _asking || _sampling) return;
    final api = connection();
    if (api == null) {
      status('等待重连');
      _schedule(800);
      return;
    }
    if (!api.callCamera) {
      fatal('请更新电脑端后再开启摄像头。');
      return;
    }
    if (!identical(api, _route)) {
      _route = api;
      _pacing = CameraPacing(api.route.local);
      refocus();
    }
    final pace = _pacing!;
    final startTime = _clock.elapsedMilliseconds;
    _sampling = true;
    try {
      // A settled LAN view gets one sharp keyframe. Unchanged scenery
      // thereafter costs only a small on-device luminance comparison.
      final detail = pace.local && _stable >= 2 && _detailSeq == 0;
      final bytes = await _read(
        detail ? 1280 : pace.limit,
        detail ? 84 : pace.quality,
        _force || detail,
      );
      if (_closed || _asking || !identical(api, connection())) return;
      if (bytes == null) {
        _stable++;
        return;
      }
      _stable = 0;
      _force = false;
      _detailSeq = 0;
      final seq = ++_seq;
      final sentAt = _clock.elapsedMilliseconds;
      final upload = _upload = Completer<void>();
      final accepted = await api.sendCameraFrame(
        room,
        session,
        seq,
        bytes,
        cancel: upload.future,
      );
      if (_closed || seq != _seq || _asking || !identical(api, connection())) {
        return;
      }
      if (!accepted) {
        _force = true;
        return;
      }
      final ms = _clock.elapsedMilliseconds - sentAt;
      pace.record(ms);
      if (detail) {
        _detailSeq = seq;
        _detailTime = sentAt;
      }
      status(pace.local ? '画面已同步' : '远程 · 已同步');
    } on PlatformException catch (error) {
      if (!_closed) fatal(error.message ?? '摄像头已关闭。');
    } catch (error) {
      if (_closed || _asking || !identical(api, connection())) return;
      if (error is MobileException &&
          [400, 403, 404, 422].contains(error.status)) {
        fatal(error.message);
        return;
      }
      pace.failures++;
      refocus();
      status('网络慢 · 重试中');
    } finally {
      _upload = null;
      _sampling = false;
      final elapsed = _clock.elapsedMilliseconds - startTime;
      _schedule(
        max(
          pace.failures > 0 ? pace.intervalMs : 50,
          pace.intervalMs - elapsed,
        ),
      );
    }
  }

  /// Never wait for an outstanding network upload. A fresh question and
  /// its image travel together in one request. An unchanged sharp frame
  /// already acknowledged by this computer only needs its reference.
  Future<Json> question({bool finePrint = false}) async {
    _asking = true;
    _next?.cancel();
    final api = connection();
    if (_closed || api == null || !api.callCamera) {
      throw const MobileException('摄像头连接已中断，请重试。');
    }
    // The encoder may already have advanced its motion signature for a
    // background sample which we are about to discard.
    if (_reading != null) refocus();
    await _reading;
    if (_closed) throw const MobileException('摄像头已关闭。');
    final reuse =
        !finePrint &&
        identical(_route, api) &&
        !_force &&
        _detailSeq == _seq &&
        _detailSeq > 0 &&
        _clock.elapsedMilliseconds - _detailTime < 4500;
    final bytes = await _read(
      api.route.local || finePrint ? 1280 : 960,
      finePrint ? 89 : (api.route.local ? 84 : 76),
      !reuse,
    );
    if (_closed || !identical(api, connection())) {
      throw const MobileException('摄像头连接已变化，请重试。');
    }
    if (bytes == null && !reuse) throw const MobileException('尚未拍到画面，请对准后再试。');
    if (bytes != null) {
      _seq++;
      _detailSeq = _seq;
      _detailTime = _clock.elapsedMilliseconds;
    }
    return {
      'session': session,
      'seq': _seq,
      if (bytes != null) 'jpeg': base64Encode(bytes),
    };
  }

  void afterQuestion(bool accepted) {
    if (_closed) return;
    if (!accepted) refocus();
    if (accepted) {
      _force = false;
      status('已随问题发送');
    }
    _asking = false;
    if (!_sampling) _schedule(200);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _upload?.complete();
    _next?.cancel();
    final api = connection() ?? _route;
    if (api != null && _seq > 0) {
      unawaited(
        api
            .sendCameraFrame(room, session, max(1, _seq), null)
            .then<void>((_) {}, onError: (Object _) {}),
      );
    }
  }
}
