part of 'pairing.dart';

String _findInvitation(BarcodeCapture? capture, HostProfile? saved) {
  final barcodes = capture?.barcodes ?? const <Barcode>[];
  MobileException? mismatch;
  for (final code in barcodes) {
    final text = code.rawValue;
    if (text == null || code.format != BarcodeFormat.qrCode) continue;
    try {
      ComputerInvitation.parse(text, '', saved: saved);
      return text;
    } on MobileException catch (error) {
      mismatch = error;
    } on FormatException {
      continue;
    }
  }
  throw mismatch ?? const MobileException('未找到配对二维码，请使用电脑「设置 → 设备连接」里的二维码。');
}

Future<String?> _selectQrImage(HostProfile? saved) async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['png', 'jpg', 'jpeg', 'webp'],
  );
  if (result == null) return null;
  final path = result.files.firstOrNull?.path;
  if (path == null) throw const MobileException('无法打开图片，请选择本机上的二维码截图。');
  final capture = await MobileScannerPlatform.instance.analyzeImage(
    path,
    formats: [BarcodeFormat.qrCode],
  );
  return _findInvitation(capture, saved);
}

class _PairingScanner extends StatefulWidget {
  const _PairingScanner({required this.saved});
  final HostProfile? saved;
  @override
  State<_PairingScanner> createState() => _PairingScannerState();
}

class _PairingScannerState extends State<_PairingScanner> {
  String? _error;
  bool _selecting = false;
  final _camera = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        if (_camera.value.isRunning) unawaited(_camera.stop());
      },
      onResume: () {
        if (_active &&
            !_camera.value.isStarting &&
            _camera.value.hasCameraPermission) {
          unawaited(_camera.start());
        }
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_camera.dispose());
    super.dispose();
  }

  bool get _active => mounted && ModalRoute.of(context)?.isCurrent == true;

  void _detect(BarcodeCapture capture) {
    if (!_active || _selecting) return;
    try {
      final text = _findInvitation(capture, widget.saved);
      Navigator.pop(context, text);
    } on MobileException catch (error) {
      if (_error != error.message) setState(() => _error = error.message);
    }
  }

  Future<void> _album() async {
    if (_selecting) return;
    setState(() {
      _selecting = true;
      _error = null;
    });
    try {
      final text = await _selectQrImage(widget.saved);
      if (mounted && _active && text != null) Navigator.pop(context, text);
    } catch (error) {
      if (_active) {
        _error = error is MobileException
            ? error.message
            : '无法读取二维码图片，请换一张清晰的图片。';
      }
    } finally {
      if (_active) setState(() => _selecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final size = min(MediaQuery.sizeOf(context).height * .49, 390.0);
    return Scaffold(
      appBar: AppBar(title: const Text('扫描二维码')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('对准电脑上的配对二维码', textAlign: TextAlign.center),
                  const SizedBox(height: 6),
                  Text(
                    '设置 → 设备连接 → 显示手机配对二维码',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                  const SizedBox(height: 22),
                  SizedBox.square(
                    dimension: size,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(22),
                      child: MobileScanner(
                        controller: _camera,
                        tapToFocus: true,
                        onDetect: _detect,
                        placeholderBuilder: (_) => ColoredBox(
                          color: colors.surfaceContainerLow,
                          child: const Center(
                            child: CircularProgressIndicator(),
                          ),
                        ),
                        errorBuilder: (_, error) => ColoredBox(
                          color: colors.surfaceContainerLow,
                          child: Center(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                error.errorCode ==
                                        MobileScannerErrorCode.permissionDenied
                                    ? '相机权限未开启。请在系统设置中允许使用相机，或从相册选择二维码。'
                                    : '暂时无法打开相机，请从相册选择二维码。',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  if (_error != null) ConnectionNotice(_error!, error: true),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: _selecting ? null : _album,
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('从相册选择二维码'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
