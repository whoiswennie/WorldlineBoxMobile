part of 'chat.dart';

class _CallCameraPanel extends StatefulWidget {
  const _CallCameraPanel({
    super.key,
    required this.room,
    required this.api,
    required this.onClose,
  });
  final String room;
  final MobileApi? Function() api;
  final void Function(String? reason) onClose;

  @override
  State<_CallCameraPanel> createState() => _CallCameraPanelState();
}

class _CallCameraPanelState extends State<_CallCameraPanel> {
  CallCameraFeed? feed;
  String _status = '正在开启';
  bool _front = false,
      _flip = false,
      _torch = false,
      _lit = false,
      _large = false;
  double _zoom = 1, _base = 1, _min = 1, _max = 1;
  Offset? _focus;
  Timer? _focusTimer;
  int _epoch = 0;
  bool _stopped = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open(false));
  }

  Future<void> _open(bool front) async {
    final epoch = ++_epoch;
    feed?.close();
    setState(() {
      feed = null;
      _status = '正在开启';
      _zoom = 1;
      _lit = false;
      _focus = null;
    });
    try {
      final info = await callCameraChannel.invokeMapMethod<String, dynamic>(
        'start',
        {'front': front},
      );
      if (!mounted || epoch != _epoch || info == null) return;
      setState(() {
        _front = info['front'] == true;
        _flip = info['flip'] == true;
        _torch = info['torch'] == true;
        _min = (info['minZoom'] as num).toDouble();
        _max = (info['maxZoom'] as num).toDouble();
        _status = '正在同步';
        feed = CallCameraFeed(
          room: widget.room,
          connection: widget.api,
          status: (text) {
            if (mounted && epoch == _epoch && text != _status) {
              setState(() => _status = text);
            }
          },
          fatal: (message) {
            if (mounted && epoch == _epoch) widget.onClose(message);
          },
        );
      });
      feed!.start();
    } on PlatformException catch (error) {
      if (mounted && epoch == _epoch) {
        widget.onClose(error.message ?? '无法开启摄像头。');
      }
    }
  }

  Future<bool> _control(String method, Json data) async {
    try {
      await callCameraChannel.invokeMethod<void>(method, data);
      return true;
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message ?? '相机操作失败')));
      }
      return false;
    }
  }

  void _setZoom(double zoom) {
    final next = zoom.clamp(_min, _max).toDouble();
    if ((next - _zoom).abs() < .01) return;
    setState(() => _zoom = next);
    feed?.refocus();
    unawaited(_control('zoom', {'ratio': next}));
  }

  void stop() {
    if (_stopped) return;
    _stopped = true;
    _epoch++;
    feed?.close();
    feed = null;
    _focusTimer?.cancel();
    unawaited(
      callCameraChannel.invokeMethod<void>('stop').catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
      final ratio = wide ? 4 / 3 : 3 / 4;
      final height = min(
        max(0.0, box.maxHeight - 24),
        min(
          (box.maxWidth - 24) / ratio,
          _large ? box.maxHeight * .78 : (wide ? 155.0 : 204.0),
        ),
      );
      if (height < 1) return const SizedBox.shrink();
      final width = height * ratio;
      return Align(
        alignment: _large ? Alignment.topCenter : Alignment.topRight,
        child: Padding(
          padding: const EdgeInsets.only(top: 6, right: 12, left: 12),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white54, width: 1.5),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x3d000000),
                  blurRadius: 16,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: SizedBox(
                width: width,
                height: height,
                child: Material(
                  color: const Color(0xff1b2122),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const IgnorePointer(
                        child: AndroidView(
                          viewType: 'worldlinebox/camera-preview',
                        ),
                      ),
                      const IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.black54,
                                Colors.transparent,
                                Colors.transparent,
                                Colors.black54,
                              ],
                              stops: [0, .28, .68, 1],
                            ),
                          ),
                        ),
                      ),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onScaleStart: (_) => _base = _zoom,
                        onScaleUpdate: (d) {
                          if (d.pointerCount > 1) _setZoom(_base * d.scale);
                        },
                        onTapUp: (d) {
                          final p = d.localPosition;
                          setState(() => _focus = p);
                          _focusTimer?.cancel();
                          _focusTimer = Timer(
                            const Duration(milliseconds: 850),
                            () {
                              if (mounted) setState(() => _focus = null);
                            },
                          );
                          unawaited(
                            _control('focus', {
                              'x': p.dx / width,
                              'y': p.dy / height,
                            }),
                          );
                          feed?.refocus();
                        },
                      ),
                      if (_focus case final p?)
                        Positioned(
                          left: p.dx - 16,
                          top: p.dy - 16,
                          child: IgnorePointer(
                            child: Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Colors.amberAccent,
                                  width: 1.4,
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                      if (height >= 90)
                        Positioned(
                          top: 0,
                          right: 0,
                          left: 8,
                          child: Row(
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _status.contains('已')
                                      ? const Color(0xff99edd4)
                                      : Colors.amberAccent,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  _status,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                ),
                              ),
                              IconButton(
                                tooltip: _large ? '缩小取景' : '放大取景',
                                color: Colors.white,
                                onPressed: () =>
                                    setState(() => _large = !_large),
                                icon: Icon(
                                  _large
                                      ? Icons.fullscreen_exit
                                      : Icons.fullscreen,
                                  size: 21,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (feed != null)
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_torch)
                                  IconButton(
                                    tooltip: _lit ? '关闭补光' : '打开补光',
                                    color: _lit
                                        ? Colors.amberAccent
                                        : Colors.white,
                                    onPressed: () async {
                                      final epoch = _epoch;
                                      if (await _control('torch', {
                                            'on': !_lit,
                                          }) &&
                                          mounted &&
                                          epoch == _epoch) {
                                        setState(() => _lit = !_lit);
                                      }
                                    },
                                    icon: Icon(
                                      _lit
                                          ? Icons.flash_on_rounded
                                          : Icons.flash_off_rounded,
                                      size: 20,
                                    ),
                                  ),
                                if (_max > _min)
                                  TextButton(
                                    style: TextButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      minimumSize: const Size(46, 44),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                    ),
                                    onPressed: () => _setZoom(
                                      _zoom >= min(2, _max)
                                          ? (_max > 2 && _zoom < min(4, _max)
                                                ? 4
                                                : 1)
                                          : 2,
                                    ),
                                    child: Text(
                                      '${_zoom.toStringAsFixed(1)}×',
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                if (_flip)
                                  IconButton(
                                    tooltip: _front ? '切换后置镜头' : '切换前置镜头',
                                    color: Colors.white,
                                    onPressed: () => _open(!_front),
                                    icon: const Icon(
                                      Icons.cameraswitch_outlined,
                                      size: 21,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
