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
      if (!active() ||
          client.auth.currentSession?.accessToken != token ||
          user == null ||
          user.id != owner ||
          user.isAnonymous ||
          user.emailConfirmedAt == null) {
        return null;
      }
      final userEmail = user.email?.toLowerCase();
      final sessionEmail = session.user.email?.toLowerCase();
      final linkedHnuEmails = <String>{
        for (final identity in user.identities ?? const <UserIdentity>[])
          if (identity.provider == 'google' &&
              identity.userId == owner &&
              identity.identityData?['email_verified'] == true &&
              identity.identityData?['email'] is String &&
              (identity.identityData!['email'] as String)
                  .toLowerCase()
                  .endsWith('@hnu.edu.ph'))
            (identity.identityData!['email'] as String).toLowerCase(),
      };
      // Must have exactly one verified Google @hnu.edu.ph identity bound to owner.
      if (linkedHnuEmails.length != 1) return null;
      final googleEmail = linkedHnuEmails.single;
      // When auth.users.email is already @hnu.edu.ph, keep strict equality checks.
      if (userEmail != null &&
          userEmail.endsWith('@hnu.edu.ph') &&
          (userEmail != googleEmail || userEmail != sessionEmail)) {
        return null;
      }
      if (verifiedEmail != null && googleEmail != verifiedEmail) return null;
      verifiedEmail = googleEmail;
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
