import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/account_identity.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'widget_test.dart' show FakeGateway, buildApp, sampleEvent;

const ownerA = '10000000-0000-4000-8000-000000000001';
const ownerB = '10000000-0000-4000-8000-000000000002';
const orgA = '20000000-0000-4000-8000-000000000001';
const orgB = '20000000-0000-4000-8000-000000000002';

Map<String, dynamic> projection(String owner, String email) => {
  'user_id': owner,
  'verified_email': email,
  'student': null,
  'organization_roles': [
    {'organization_id': orgA, 'role': 'staff'},
    {'organization_id': orgB, 'role': 'leader'},
  ],
  'platform_admin': false,
};

class IdentityGateway extends FakeGateway implements AccountIdentityGateway {
  IdentityGateway(super.account);

  final requests = <Completer<AccountIdentity>>[];

  @override
  Future<AccountIdentity> accountIdentity(
    String owner,
    bool Function() current,
  ) {
    final request = Completer<AccountIdentity>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  test('own verified identity includes affiliations without student link', () {
    final value = AccountIdentity.parse(
      projection(ownerA, 'officer@hnu.edu.ph'),
      ownerA,
    );
    expect(value.studentName, isNull);
    expect(value.affiliations.map((item) => item.organizationId), [orgA, orgB]);
    expect(value.affiliations.map((item) => item.role), ['staff', 'leader']);
    expect(
      () => AccountIdentity.parse(
        projection(ownerB, 'other@hnu.edu.ph'),
        ownerA,
      ),
      throwsFormatException,
    );
    expect(
      () => AccountIdentity.parse({
        ...projection(ownerA, 'officer@hnu.edu.ph'),
        'verified_email': null,
      }, ownerA),
      throwsFormatException,
    );
    expect(
      () => AccountIdentity.parse({
        ...projection(ownerA, 'officer@hnu.edu.ph'),
        'organization_roles': [
          {'organization_id': orgA, 'role': 'admin'},
        ],
      }, ownerA),
      throwsFormatException,
    );
  });

  test('account projection pins bearer and discards late response', () async {
    final dispatched = Completer<void>();
    final release = Completer<void>();
    var current = true;
    var requests = 0;
    final client = SupabaseClient(
      'https://project.example',
      'sb_publishable_synthetic_test',
      accessToken: () async => 'other-token',
      httpClient: MockClient((request) async {
        requests++;
        expect(request.url.path, '/rest/v1/rpc/my_account_identity');
        expect(request.headers['authorization'], 'Bearer owner-token');
        dispatched.complete();
        await release.future;
        return http.Response(
          jsonEncode(projection(ownerA, 'officer@hnu.edu.ph')),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    addTearDown(client.dispose);
    Future<AccountIdentity> read() => readAccountIdentity(
      client: client,
      owner: ownerA,
      current: () => current,
      session: () async => const StaffScanSession(
        staffUserId: ownerA,
        accessToken: 'owner-token',
      ),
    );
    final result = read();
    final assertion = expectLater(result, throwsStateError);
    await dispatched.future;
    current = false;
    release.complete();
    await assertion;
    await expectLater(read(), throwsStateError);
    expect(requests, 1);
  });

  testWidgets('account changes fence identity without blocking assignments', (
    tester,
  ) async {
    final gateway = IdentityGateway(ownerA)..assigned = [sampleEvent];
    addTearDown(gateway.close);
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(buildApp(gateway));
    await tester.pumpAndSettle();
    final first = gateway.requests.single;
    gateway.setAccount(ownerB);
    await tester.pumpAndSettle();
    gateway.setAccount(ownerA);
    await tester.pumpAndSettle();
    expect(gateway.requests.length, 3);
    gateway.requests.last.complete(
      AccountIdentity.parse(projection(ownerA, 'new@hnu.edu.ph'), ownerA),
    );
    first.complete(
      AccountIdentity.parse(projection(ownerA, 'stale@hnu.edu.ph'), ownerA),
    );
    gateway.requests[1].complete(
      AccountIdentity.parse(projection(ownerB, 'other@hnu.edu.ph'), ownerB),
    );
    await tester.pumpAndSettle();
    expect(find.text('new@hnu.edu.ph'), findsOneWidget);
    expect(find.text('stale@hnu.edu.ph'), findsNothing);
    expect(find.text('other@hnu.edu.ph'), findsNothing);
    await tester.tap(find.byTooltip('Refresh assignments'));
    await tester.pumpAndSettle();
    gateway.requests.last.completeError(StateError('synthetic denial'));
    await tester.pumpAndSettle();
    expect(find.text('new@hnu.edu.ph'), findsNothing);
    expect(
      find.textContaining('Online account context unavailable'),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(find.text('BSIT Assembly'), 100);
    expect(find.text('BSIT Assembly'), findsOneWidget);
  });
}
