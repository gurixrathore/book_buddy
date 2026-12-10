import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:shelf/shelf.dart';

/// Immutable per-request tenant context enforced across all repositories,
/// storage paths, and AI settings.
class TenantContext {
  const TenantContext({
    required this.userId,
    this.subscriptionTier = SubscriptionTier.owner,
  });

  static const String requestContextKey = 'book_buddy.tenant_context';

  final String userId;
  final SubscriptionTier subscriptionTier;

  static TenantContext of(Request request) {
    final ctx = request.context[requestContextKey];
    if (ctx is TenantContext) {
      return ctx;
    }
    throw StateError('Missing TenantContext on request ${request.requestedUri}');
  }
}
