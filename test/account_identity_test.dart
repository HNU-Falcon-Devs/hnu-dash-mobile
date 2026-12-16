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
  test('unlinked verified account retains affiliations', () {
    final value = AccountIdentity.parse(
      projection(ownerA, 'officer@hnu.edu.ph'),
      ownerA,
    );
    expect(value.studentName, isNull);
    expect(value.affiliations.map((r) => r.organizationId), [orgA, orgB]);
    expect(value.affiliations.map((r) => r.role), ['staff', 'leader']);
    final other = projection(ownerB, 'other@hnu.edu.ph');
    expect(() => AccountIdentity.parse(other, ownerA), throwsFormatException);
    final denied = projection(ownerA, 'officer@hnu.edu.ph');
    denied['verified_email'] = null;
    expect(() => AccountIdentity.parse(denied, ownerA), throwsFormatException);
    final bad = projection(ownerA, 'officer@hnu.edu.ph');
    bad['organization_roles'] = [
      {'organization_id': orgA, 'role': 'admin'},
    ];
    expect(() => AccountIdentity.parse(bad, ownerA), throwsFormatException);
  });

  test(
    'organization labels use only requested IDs and pinned bearer',
    () async {
      var calls = 0;
      final client = SupabaseClient(
        'https://project.example',
        'sb_publishable_synthetic_test',
        accessToken: () async => 'other-token',
        httpClient: MockClient((request) async {
          calls++;
          expect(request.headers['authorization'], 'Bearer owner-token');
          expect(request.url.path, '/rest/v1/organizations');
          expect(request.url.queryParameters['select'], 'id,name');
          expect(request.url.queryParameters['id'], contains(orgA));
          expect(request.url.queryParameters['id'], contains(orgB));
          return http.Response(
            jsonEncode([
              {'id': orgA, 'name': 'Engineering'},
            ]),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      final names = await readOrganizationNames(
        client: client,
        ids: {orgA, orgB},
        bearer: 'owner-token',
        current: () => true,
      );
      expect(names, {orgA: 'Engineering'});
      expect(organizationLabel(orgA, names), 'Engineering');
      expect(organizationLabel(orgB, names), contains('unavailable'));
      expect(calls, 1);
    },
  );

  test(
    'late organization labels are rejected across account changes',
    () async {
      final dispatched = Completer<void>();
      final release = Completer<void>();
      var current = true;
      final client = SupabaseClient(
        'https://project.example',
        'sb_publishable_synthetic_test',
        accessToken: () async => 'other-token',
        httpClient: MockClient((request) async {
          dispatched.complete();
          await release.future;
          return http.Response(
            jsonEncode([
              {'id': orgA, 'name': 'Old organization'},
            ]),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      final read = readOrganizationNames(
        client: client,
        ids: {orgA},
        bearer: 'owner-token',
        current: () => current,
      );
      final assertion = expectLater(read, throwsStateError);
      await dispatched.future.timeout(const Duration(seconds: 5));
      current = false;
      release.complete();
      await assertion;
    },
  );

  test('unexpected organization labels are not exposed', () async {
    final client = SupabaseClient(
      'https://project.example',
      'sb_publishable_synthetic_test',
      accessToken: () async => 'other-token',
      httpClient: MockClient((request) async {
        return http.Response(
          jsonEncode([
            {'id': orgB, 'name': 'Foreign organization'},
          ]),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    addTearDown(client.dispose);
    final names = await readOrganizationNames(
      client: client,
      ids: {orgA},
      bearer: 'owner-token',
      current: () => true,
    );
    expect(names, isEmpty);
  });

  test('projection pins bearer and rejects late response', () async {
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
    await dispatched.future.timeout(const Duration(seconds: 5));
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
    expect(find.text('BSIT Assembly'), findsOneWidget);
    await tester.tap(find.byKey(const Key('root-account')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('new@hnu.edu.ph'), findsOneWidget);
    expect(find.text('stale@hnu.edu.ph'), findsNothing);
    expect(find.text('other@hnu.edu.ph'), findsNothing);
    await tester.tap(find.byKey(const Key('root-events')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byTooltip('Refresh assignments'));
    await tester.pump(const Duration(milliseconds: 500));
    gateway.requests.last.completeError(StateError('synthetic denial'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('BSIT Assembly'), findsOneWidget);
    await tester.tap(find.byKey(const Key('root-account')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('new@hnu.edu.ph'), findsNothing);
    expect(
      find.textContaining('Online account context unavailable'),
      findsWidgets,
    );
  });
}
