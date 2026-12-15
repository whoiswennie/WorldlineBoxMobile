// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:worldlinebox_mobile/app_brand.dart';
import 'package:worldlinebox_mobile/computers.dart';
import 'package:worldlinebox_mobile/profile.dart';

void main() {
  testWidgets(
    'current host stays first, duplicate names are distinct, switching returns the saved identity',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = ProfileStore();
      final online = ValueNotifier<Set<String>>({});
      addTearDown(store.dispose);
      addTearDown(online.dispose);

      HostProfile computer(String id) => HostProfile(
        host: '192.168.1.15',
        sshPort: 47832,
        apiPort: 47831,
        username: 'mobile',
        name: '同名电脑',
        fingerprint: 'SHA256:${id * 43}',
        token: 'saved-token-$id',
      );
      final other = computer('A');
      final active = computer('B');
      await store.pair(other);
      final directory = await store.pair(active);
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: mobileTheme(Brightness.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (_) => ComputersPage(
                        hosts: directory,
                        store: store,
                        online: online,
                        activeOnline: true,
                      ),
                    ),
                  );
                },
                child: const Text('选择'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();
      Finder host(HostProfile p) => find.byKey(ValueKey(p.fingerprint));
      expect(find.text('同名电脑'), findsNWidgets(2));
      expect(
        tester.getTopLeft(host(active)).dy,
        lessThan(tester.getTopLeft(host(other)).dy),
      );
      expect(
        find.text('#${active.discoveryName.substring(4, 12)}'),
        findsOneWidget,
      );
      expect(
        find.text('#${other.discoveryName.substring(4, 12)}'),
        findsOneWidget,
      );
      expect(find.text('在线'), findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
      online.value = {other.fingerprint};
      await tester.pump();
      expect(find.text('在线'), findsNWidgets(2));
      await tester.tap(host(other));
      await tester.pumpAndSettle();
      expect(selected, other.fingerprint);
      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加电脑'));
      await tester.pumpAndSettle();
      expect(selected, '+');
    },
  );
}
