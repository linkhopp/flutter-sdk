import 'linkhopp_link.dart';

/// Outcome of a deferred deep link check.
///
/// "No match" has many causes. This status says which one it was, so the app
/// (and you, while integrating) does not have to guess.
enum DeferredLinkStatus {
  /// Match: [DeferredLinkResult.link] is set.
  matched,

  /// The server answered but does not know the token (expired, already
  /// redeemed, other project).
  noMatch,

  /// There was no LinkHopp token. Android: the install did not come through a
  /// LinkHopp link (organic, sideload, other store). iOS: the app did not
  /// allow clipboard access, or there was no token in the clipboard.
  noToken,

  /// The check already ran on this device up to a final answer. It runs only
  /// once per installation.
  alreadyChecked,

  /// A check is running right now.
  inProgress,

  /// Web and desktop have no install path that LinkHopp can evaluate.
  unsupportedPlatform,

  /// Android: the Play Install Referrer could not be read (Play service
  /// missing or too old, timeout, native plugin side not linked). The attempt
  /// is repeated on the next app launch.
  referrerUnavailable,

  /// The API key was rejected (HTTP 401 or 403).
  unauthorized,

  /// Too many requests (HTTP 429). Retried later.
  rateLimited,

  /// The server answered with an error (HTTP 5xx, unreadable response).
  serverError,

  /// No connection or timeout talking to the server.
  networkError,

  /// Unexpected error inside the SDK (for example local storage unreadable).
  internalError,
}

/// Result of `LinkHopp.checkDeferredLinkResult()`.
class DeferredLinkResult {
  final DeferredLinkStatus status;

  /// Set only for [DeferredLinkStatus.matched].
  final LinkHoppLink? link;

  /// Short, readable reason (English). Meant for logs, not for end users.
  final String message;

  const DeferredLinkResult(this.status, this.message, {this.link});

  bool get matched => status == DeferredLinkStatus.matched && link != null;

  /// `true` if a later attempt can bring a different result (network, server,
  /// Play service). The SDK does not remember such cases as "done".
  bool get canRetry =>
      status == DeferredLinkStatus.referrerUnavailable ||
      status == DeferredLinkStatus.rateLimited ||
      status == DeferredLinkStatus.serverError ||
      status == DeferredLinkStatus.networkError ||
      status == DeferredLinkStatus.internalError ||
      status == DeferredLinkStatus.unauthorized;

  @override
  String toString() => 'DeferredLinkResult(${status.name}: $message)';
}
