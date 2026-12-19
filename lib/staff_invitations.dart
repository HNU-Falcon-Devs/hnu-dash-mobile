import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

enum InvitationCheck { complete, retryLater }

abstract interface class InvitationGateway {
  Future<InvitationCheck> activateInvitations(
    String owner,
    bool Function() current,
  );
}

/// One shared budget for contention, ambiguous delivery and additional pages.
/// Counts describe this call only. Even zero changes requires fresh reads.
Future<InvitationCheck> checkStaffInvitations(
  SupabaseClient client,
  String owner,
  bool Function() current,
) async {
  const retry = InvitationCheck.retryLater;
  String? verifiedEmail;
  for (var attempt = 0; attempt < 3 && current(); attempt++) {
    final abort = Completer<void>();
    bool active() => !abort.isCompleted && current();
    Future<dynamic> dispatch() async {
      final session = await client.auth.getSession();
      if (!active() || session == null || session.user.id != owner) return null;
      final token = session.accessToken;
      final user = (await client.auth.getUser(token)).user;
      final email = user?.email?.toLowerCase();
      if (!active() ||
          client.auth.currentSession?.accessToken != token ||
          user == null ||
          user.id != owner ||
          user.isAnonymous ||
          user.emailConfirmedAt == null ||
          email == null ||
          !email.endsWith('@hnu.edu.ph') ||
          email != session.user.email?.toLowerCase() ||
          (verifiedEmail != null && email != verifiedEmail) ||
          user.identities?.any((identity) {
                final data = identity.identityData;
                final address = data?['email'];
                return identity.provider == 'google' &&
                    identity.userId == owner &&
                    address is String &&
                    address.toLowerCase() == email &&
                    data?['email_verified'] == true;
              }) !=
              true) {
        return null;
      }
      verifiedEmail = email;
      return client
          .rpc('activate_staff_invitations', params: {})
          .setHeader('Authorization', 'Bearer $token')
          .retry(enabled: false)
          .abortSignal(abort.future);
    }

    try {
      final result = await dispatch().timeout(const Duration(seconds: 2));
      if (!current() || result is! Map) return retry;
      if (result['status'] == 'ok') {
        if (result['more'] is! bool ||
            !['activated', 'failed', 'expired'].every((key) {
              final value = result[key];
              return value is int && value >= 0 && value <= 10;
            })) {
          return retry;
        }
        if (result['more'] == false) return InvitationCheck.complete;
        continue;
      }
      if (result['status'] != 'busy') return retry;
    } on PostgrestException catch (error) {
      final code = error.code;
      final status = int.tryParse(code ?? '') ?? 0;
      if (code != '55P03' &&
          code != '40P01' &&
          code != '408' &&
          code != '429' &&
          (status < 500 || status >= 600)) {
        return retry;
      }
    } on AuthException {
      return retry;
    } catch (_) {
      // Transport ambiguity. A replay may report zero after a committed call.
    } finally {
      abort.complete();
    }
    if (attempt < 2 && current()) {
      await Future<void>.delayed(Duration(milliseconds: 100 * (attempt + 1)));
    }
  }
  return retry;
}
