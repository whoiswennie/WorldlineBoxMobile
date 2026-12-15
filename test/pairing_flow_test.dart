import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:worldlinebox_mobile/app_brand.dart';
import 'package:worldlinebox_mobile/pairing.dart';

class _Camera extends MobileScannerPlatform {
  final captures = StreamController<BarcodeCapture>.broadcast();
  bool denied = false;
  int disposals = 0;

  @override
  Stream<BarcodeCapture?> get barcodesStream => captures.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    if (denied) {
      throw const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      );
    }
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.off,
      size: Size(320, 320),
    );
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    disposals++;
  }
}

void main() {
  const channel = MethodChannel('worldlinebox/local-computers');
  final service = {
    'name': '客厅电脑',
    'host': '192.168.1.5',
    'port': 47832,
    'fingerprint': 'SHA256:${'A' * 43}',
  };

  late _Camera camera;
  late Completer<String> device;
  late List<dynamic>? records;

  setUp(() {
    final previous = MobileScannerPlatform.instance;
    MobileScannerPlatform.instance = camera = _Camera();
    records = [service];
    device = Completer<String>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => records);
    messenger.setMockMethodCallHandler(
      messageChannel,
      (call) async => call.method == 'deviceName' ? device.future : '0.1.9',
    );
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(messageChannel, null);
      MobileScannerPlatform.instance = previous;
      await camera.captures.close();
    });
  });

  Future<void> open(WidgetTester tester, {double scale = 1}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: mobileTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: PairingPage(
          onSave: (_, _) {
            fail('Cancelled pairing must not be saved');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'back returns from camera and releases it after denied permission or invalid QR',
    (tester) async {
      await open(tester);
      for (final denied in [false, true]) {
        camera.denied = denied;
        await tester.tap(find.text('扫描二维码'));
        await tester.pumpAndSettle();
        expect(find.text('从相册选择二维码'), findsOneWidget);
        if (denied) {
          expect(find.textContaining('相机权限未开启'), findsOneWidget);
        } else {
          camera.captures.add(
            const BarcodeCapture(
              barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: '{}')],
            ),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('未找到配对二维码'), findsOneWidget);
        }
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('客厅电脑'), findsOneWidget);
        expect(find.textContaining('未找到配对二维码'), findsNothing);
      }
      expect(camera.disposals, 2);
      expect(camera.captures.hasListener, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'valid second QR wins over unrelated codes and connection can be cancelled',
    (tester) async {
      await open(tester);
      await tester.tap(find.text('扫描二维码'));
      await tester.pumpAndSettle();
      camera.captures.add(
        BarcodeCapture(
          barcodes: [
            const Barcode(format: BarcodeFormat.qrCode, rawValue: 'other'),
            Barcode(
              format: BarcodeFormat.qrCode,
              rawValue: jsonEncode({
                ...service,
                'protocol': 2,
                'code': 'c' * 64,
                'sshPort': 47832,
                'apiPort': 47831,
              }),
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('正在连接电脑'), findsOneWidget);
      expect(find.text('192.168.1.5'), findsOneWidget);
      await tester.tap(find.text('取消连接'));
      await tester.pumpAndSettle();
      device.complete('测试设备');
      await tester.pumpAndSettle();
      expect(find.text('客厅电脑'), findsOneWidget);
      expect(find.text('重新连接'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'system back cancels nearby pairing and no LAN clears stale discoveries',
    (tester) async {
      await open(tester);
      await tester.tap(find.text('客厅电脑'));
      await tester.pump();
      expect(find.text('取消连接'), findsOneWidget);
      await tester.binding.handlePopRoute();
      device.complete('测试设备');
      await tester.pumpAndSettle();
      expect(find.text('客厅电脑'), findsOneWidget);
      records = null;
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(find.text('客厅电脑'), findsNothing);
      expect(find.textContaining('连接 Wi-Fi'), findsOneWidget);
      expect(find.text('扫描二维码'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('narrow large-text layout keeps QR actions reachable', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 540);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester, scale: 1.65);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('从相册选择二维码'), 150);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
