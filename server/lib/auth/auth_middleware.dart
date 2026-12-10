import 'dart:convert';

import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:shelf/shelf.dart';

import 'tenant_context.dart';

/// Auth middleware seam.
///
/// In v1 personal mode, resolves requests to [UserAccount.localOwnerId] without
/// requiring a login screen. When commercializing as a multi-tenant SaaS, swap
/// this middleware with a JWT verifier (Firebase Auth / OIDC) mapping `sub` ->
/// `users.external_auth_sub` without changing any downstream route or SQL query.
Middleware createAuthMiddleware({bool allowTestTenantHeader = false}) {
  final uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  return (Handler innerHandler) {
    return (Request request) async {
      var resolvedUserId = UserAccount.localOwnerId;

      if (allowTestTenantHeader) {
        final headerTenant = request.headers['x-test-user-id']?.trim();
        if (headerTenant != null && headerTenant.isNotEmpty) {
          if (!uuidRegex.hasMatch(headerTenant)) {
            return Response(
              400,
              headers: {'content-type': 'application/json'},
              body: jsonEncode({'error': 'Invalid x-test-user-id UUID format'}),
            );
          }
          resolvedUserId = headerTenant.toLowerCase();
        }
      }

      final tenant = TenantContext(
        userId: resolvedUserId,
        subscriptionTier: resolvedUserId == UserAccount.localOwnerId
            ? SubscriptionTier.owner
            : SubscriptionTier.pro,
      );

      final updated = request.change(
        context: {TenantContext.requestContextKey: tenant},
      );
      return innerHandler(updated);
    };
  };
}
