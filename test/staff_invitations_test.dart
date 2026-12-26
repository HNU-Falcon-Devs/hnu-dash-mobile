import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/staff_invitations.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_fixture.dart';
import 'offline_workspace_test.dart' show OfflineWidgetGateway;
import 'widget_test.dart' show FakeGateway;

const ok = {
  'status': 'ok',
  'activated': 0,
  'failed': 0,
  'expired': 0,
  'more': false,
};
const user = {
  'id': staffA,
  'email': 'synthetic@hnu.edu.ph',
  'email_confirmed_at': '2026-01-01T00:00:00Z',
  'identities': [
    {
      'provider': 'google',
      'id': 'synthetic',
      'user_id': staffA,
      'identity_data': {
        'email': 'synthetic@hnu.edu.ph',
        'email_verified': true,
      },
    },
  ],
};

class LifecycleGateway extends FakeGateway implements InvitationGateway {
  LifecycleGateway([super.account]);
  final calls = <String>[];
  final reads = <String>[];
  final checks = <Completer<InvitationCheck>>[];
  @override
  Future<InvitationCheck> activateInvitations(
    String owner,
    bool Function() current,
  ) {
    calls.add(owner);
    final check = Completer<InvitationCheck>();
    checks.add(check);
    return check.future;
  }

  @override
  Future<List<StaffEvent>> events() async {
    reads.add(account!);
    return [];
  }
}

void main() {
  group('authenticated activation transport', () {
    late SupabaseClient client;
    late List<http.Request> requests;
    late Map<String, Object?> verified;
    late Future<Object> Function() respond;
    setUp(() async {
      requests = [];
      verified = {...user};
      client = SupabaseClient(
        'https://synthetic.example',
        'sb_publishable_synthetic',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          requests.add(request);
          final data = request.url.path == '/auth/v1/user'
              ? verified
              : await respond();
          return http.Response(
            jsonEncode(data),
            data is Map && data.containsKey('code') ? 409 : 200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      await client.auth.setInitialSession(
        jsonEncode({
          'access_token': 'owner-token',
          'token_type': 'bearer',
          'user': user,
        }),
      );
    });
    tearDown(() async {
      await client.dispose();
    });
    Future<InvitationCheck> run() =>
        checkStaffInvitations(client, staffA, () => true);

    test(
      'restored verified caller rechecked and pinned for each bounded page',
      () async {
        respond = () async => {...ok, 'more': true};
        expect(await run(), InvitationCheck.retryLater);
        expect(requests, hasLength(6));
        for (final request in requests) {
          expect(request.headers['authorization'], 'Bearer owner-token');
        }
        for (var index = 0; index < 6; index += 2) {
          expect(requests[index].url.path, '/auth/v1/user');
          final rpc = requests[index + 1];
          expect(rpc.url.path, '/rest/v1/rpc/activate_staff_invitations');
          expect(rpc.method, 'POST');
          expect(jsonDecode(rpc.body), isEmpty);
        }
      },
    );
    test(
      'unconfirmed, wrong owner and missing Google identity skip RPC',
      () async {
        for (final change in [
          {'email_confirmed_at': null},
          {'id': staffB},
          {'identities': []},
          {
            'identities': [
              {
                'provider': 'google',
                'id': 'fake',
                'user_id': staffA,
                'identity_data': {
                  'email': 'different@hnu.edu.ph',
                  'email_verified': true,
                },
              },
            ],
          },
        ]) {
          verified = {...user, ...change};
          expect(await run(), InvitationCheck.retryLater);
        }
        expect(requests.map((r) => r.url.path), everyElement('/auth/v1/user'));
      },
    );
    test('obsolete page cannot request another batch', () async {
      var current = true;
      respond = () async {
        current = false;
        return {...ok, 'more': true};
      };
      expect(
        await checkStaffInvitations(client, staffA, () => current),
        InvitationCheck.retryLater,
      );
      expect(requests, hasLength(2));
    });
    test('persistent contention shares the three call budget', () async {
      respond = () async => {'status': 'busy'};
      expect(await run(), InvitationCheck.retryLater);
      expect(requests, hasLength(6));
    });
    for (final code in ['55P03', '40P01', 'busy', 'lost']) {
      test('retries $code then accepts zero-change replay', () async {
        var count = 0;
        respond = () async {
          if (++count > 1) return ok;
          if (code == 'lost') throw http.ClientException('lost');
          if (code == 'busy') return {'status': 'busy'};
          return {'code': code, 'message': 'contention'};
        };
        expect(await run(), InvitationCheck.complete);
        expect(count, 2);
      });
    }
    test(
      'terminal failure count stops, malformed and unavailable defer',
      () async {
        for (final data in [
          {...ok, 'failed': 1},
          {'status': 'ok'},
          {'code': 'PGRST202', 'message': 'missing'},
        ]) {
          respond = () async => data;
          expect(
            await run(),
            data['failed'] == 1
                ? InvitationCheck.complete
                : InvitationCheck.retryLater,
          );
        }
        expect(requests, hasLength(6));
      },
    );
    test('hung RPC times out and retries with a fresh check', () async {
      final hung = Completer<Object>();
      var count = 0;
      respond = () async => ++count == 1 ? hung.future : ok;
      expect(await run(), InvitationCheck.complete);
      hung.complete({...ok, 'more': true});
      expect(count, 2);
    });
  });

  testWidgets(
    'sign-in, duplicate auth, switch, sign-out and same owner return',
    (tester) async {
      final gateway = LifecycleGateway();
      addTearDown(gateway.close);
      await tester.pumpWidget(
        MaterialApp(home: StaffWorkspace(gateway: gateway)),
      );
      for (final id in [staffA, staffA, staffB, null, staffA]) {
        gateway.setAccount(id);
        await tester.pump();
      }
      expect(gateway.calls, [staffA, staffB]);
      gateway.checks[1].complete(InvitationCheck.retryLater);
      gateway.checks[0].complete(InvitationCheck.complete);
      await tester.pump();
      expect(gateway.calls, [staffA, staffB, staffA]);
      expect(gateway.reads, isEmpty);
      gateway.checks.last.complete(InvitationCheck.complete);
      await tester.pumpAndSettle();
      gateway.setAccount(staffA);
      await tester.pumpAndSettle();
      expect(gateway.calls, hasLength(3));
      expect(gateway.reads, [staffA]);
      expect(find.byKey(const Key('invitation-retry-banner')), findsNothing);
    },
  );

  testWidgets(
    'offline restore keeps queued evidence and retries on refresh only until complete',
    (tester) async {
      final gateway = LifecycleGateway(staffA);
      addTearDown(gateway.close);
      final scans = OfflineWidgetGateway(OfflineFixture(DateTime.utc(2026)))
        ..saved = 2;
      await tester.pumpWidget(
        MaterialApp(
          home: StaffWorkspace(gateway: gateway, scanGateway: scans),
        ),
      );
      await tester.pump();
      expect(scans.openedAccounts, [staffA]);
      gateway.checks.single.completeError(TimeoutException('offline'));
      await tester.pumpAndSettle();
      expect(gateway.reads, [staffA]);
      expect(find.byKey(const Key('invitation-retry-banner')), findsOneWidget);
      gateway.setAccount(staffA);
      await tester.pumpAndSettle();
      expect(gateway.calls, [staffA]);
      await tester.tap(find.byTooltip('Refresh assignments'));
      await tester.pump();
      gateway.checks.last.complete(InvitationCheck.complete);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Refresh assignments'));
      await tester.pumpAndSettle();
      expect(gateway.calls, [staffA, staffA]);
      expect(gateway.reads, hasLength(3));
      expect(scans.saved, 2);
      expect(scans.syncCalls, 0);
      expect(scans.openedAccounts, [staffA]);
      expect(find.byKey(const Key('invitation-retry-banner')), findsNothing);
    },
  );
}
