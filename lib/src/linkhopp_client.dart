import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'deferred_result.dart';
import 'linkhopp_link.dart';

/// LinkHopp — Deep Linking SDK
///
/// Initialize with `LinkHopp.init(apiKey: 'YOUR_KEY')` at app start.
class LinkHopp {
  static String _apiKey = '';
  static String _baseUrl = 'https://linkhopp.com';
  static AppLinks? _appLinks;
  static bool _initialized = false;
  static StreamSubscription<String>? _linkSubscription;

  static _DirectLinks _directLinks = _DirectLinks();
  static const _directDuplicateWindow = Duration(seconds: 2);
  static final _linkHoppUrl = RegExp(
    r'^https://(?:[a-z0-9-]+\.)?linkhopp\.com/',
    caseSensitive: false,
  );
  static bool _deferredCheckInProgress = false;

  static const String _prefsKeyChecked = 'linkhopp_deferred_checked';
  static const MethodChannel _referrerChannel =
      MethodChannel('com.linkhopp/install_referrer');

  /// Valid tokens: the worker generates 16 characters from A-Z, a-z, 0-9.
  static final RegExp _tokenPattern = RegExp(r'^[A-Za-z0-9]{8,64}$');

  /// Tests only: custom HTTP client.
  @visibleForTesting
  static http.Client? httpClient;

  /// Initialize LinkHopp.
  ///
  /// [apiKey] — your project's app key from the dashboard
  /// [baseUrl] — optional: custom worker URL (default: https://linkhopp.com)
  static Future<void> init({
    required String apiKey,
    String? baseUrl,
  }) async {
    if (apiKey.isEmpty) {
      throw ArgumentError('LinkHopp: apiKey must not be empty');
    }
    var endpoint = _baseUrl;
    if (baseUrl != null && baseUrl.isNotEmpty) {
      endpoint = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
    }
    if (_apiKey != apiKey || _baseUrl != endpoint) {
      _directLinks = _DirectLinks();
    }
    _apiKey = apiKey;
    _baseUrl = endpoint;
    _initialized = true;
  }

  /// Checks for a deferred deep link (after app installation), with a reason.
  ///
  /// Runs only once per installation, up to a final answer. The return value
  /// always says why there was a match or not (see [DeferredLinkStatus]).
  /// Nothing is swallowed silently.
  ///
  /// [allowClipboard] applies to iOS only. There, the SDK reads the clipboard
  /// only if you pass `true`. Do this only after an explicit user action (for
  /// example a tap on "Accept invitation"). iOS may show a paste prompt of its
  /// own. On Android the parameter has no effect: there the token comes from
  /// the Play Install Referrer, without the clipboard.
  static Future<DeferredLinkResult> checkDeferredLinkResult({
    bool allowClipboard = false,
  }) async {
    _requireInitialized();

    // Prevent a race condition
    if (_deferredCheckInProgress) {
      return const DeferredLinkResult(
          DeferredLinkStatus.inProgress, 'A check is already running.');
    }
    _deferredCheckInProgress = true;

    try {
      final result = await _runDeferredCheck(allowClipboard);
      if (!result.matched) {
        debugPrint('LinkHopp: no deferred link — $result');
      }
      return result;
    } catch (e) {
      debugPrint('LinkHopp: deferred check failed: $e');
      return DeferredLinkResult(
          DeferredLinkStatus.internalError, 'Unexpected error: $e');
    } finally {
      _deferredCheckInProgress = false;
    }
  }

  /// Like [checkDeferredLinkResult], but returns only the link or `null`.
  ///
  /// `null` means "no link" but does not say why. If you need the reason (and
  /// you do while integrating), use [checkDeferredLinkResult].
  static Future<LinkHoppLink?> checkDeferredLink({
    bool allowClipboard = false,
  }) async {
    final result =
        await checkDeferredLinkResult(allowClipboard: allowClipboard);
    return result.link;
  }

  /// Registers a listener for successfully resolved LinkHopp links.
  ///
  /// Called when the app is opened through a Universal Link / App Link. A
  /// previous listener is removed automatically.
  static void handleLink(void Function(LinkHoppLink link) callback) {
    _requireInitialized();

    // Clean up the previous listener (no memory leak)
    _linkSubscription?.cancel();

    final subscribedAt = DateTime.now();
    var first = true;
    late final StreamSubscription<String> subscription;
    subscription = (_appLinks ??= AppLinks()).stringLinkStream.listen(
      (url) {
        final startupEvent = first &&
            DateTime.now().difference(subscribedAt) < _directDuplicateWindow;
        first = false;
        unawaited(_resolveForDelivery(
          url,
          startupEvent
              ? _DirectLinkSource.startupEvent
              : _DirectLinkSource.event,
          listenerIsCurrent: () => _linkSubscription == subscription,
          onLink: (link) {
            try {
              callback(link);
            } catch (_) {
              debugPrint('LinkHopp: handleLink callback failed');
            }
          },
        ));
      },
      onError: (Object _) => debugPrint('LinkHopp: Link stream failed'),
    );
    _linkSubscription = subscription;
  }

  /// Resolves the initial link. Returns null if it is unavailable, cannot
  /// be resolved or was already delivered through [handleLink].
  static Future<LinkHoppLink?> getInitialLink() async {
    _requireInitialized();

    final state = _directLinks;
    try {
      final url = await (_appLinks ??= AppLinks())
          .getInitialLinkString()
          .timeout(const Duration(seconds: 5));
      if (url != null && identical(_directLinks, state)) {
        return await _resolveForDelivery(url, _DirectLinkSource.initial);
      }
    } on TimeoutException {
      debugPrint('LinkHopp: getInitialLink timed out');
    } catch (_) {
      debugPrint('LinkHopp: getInitialLink failed');
    }
    return null;
  }

  /// Resolves a LinkHopp short URL without triggering the listener.
  /// Returns null if the link cannot be resolved. A later call can retry.
  static Future<LinkHoppLink?> resolveLink(String url) async {
    _requireInitialized();
    if (!_linkHoppUrl.hasMatch(url)) {
      debugPrint('LinkHopp: expected a LinkHopp HTTPS link');
      return null;
    }

    // The OS can report one URL through several entry points while HTTP is pending.
    final pending = _directLinks.pending;
    return pending.putIfAbsent(
      url,
      () => _requestDirectLink(url).whenComplete(() {
        pending.remove(url);
      }),
    );
  }

  /// Cleans up listeners (e.g. in dispose()).
  static void dispose() {
    _linkSubscription?.cancel();
    _linkSubscription = null;
  }

  /// Resets the deferred-check flag (for tests).
  static Future<void> resetDeferredCheck() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKeyChecked);
  }

  /// Tests only: resets the SDK state.
  @visibleForTesting
  static void debugReset() {
    _linkSubscription?.cancel();
    _linkSubscription = null;
    _appLinks = null;
    _directLinks = _DirectLinks();
    _initialized = false;
    _deferredCheckInProgress = false;
    _apiKey = '';
    _baseUrl = 'https://linkhopp.com';
    httpClient = null;
  }

  // ==========================================
  // Private helpers
  // ==========================================

  static Future<LinkHoppLink?> _resolveForDelivery(
    String url,
    _DirectLinkSource source, {
    bool Function()? listenerIsCurrent,
    void Function(LinkHoppLink)? onLink,
  }) async {
    final state = _directLinks;

    bool suppressDuplicate() {
      final deliveredAt = state.recent[url];
      final recent = deliveredAt != null &&
          DateTime.now().difference(deliveredAt) < _directDuplicateWindow;
      if (source == _DirectLinkSource.initial &&
          (state.startupEventUrl == url || recent)) {
        state.initialUrl = url;
      }
      return (source != _DirectLinkSource.event && state.initialUrl == url) ||
          recent;
    }

    if (listenerIsCurrent?.call() == false || suppressDuplicate()) return null;
    final link = await resolveLink(url);
    if (link == null ||
        !identical(_directLinks, state) ||
        listenerIsCurrent?.call() == false ||
        suppressDuplicate()) {
      return null;
    }

    final now = DateTime.now();
    state.recent.removeWhere(
      (_, at) => now.difference(at) >= _directDuplicateWindow,
    );
    state.recent[url] = now;
    if (source == _DirectLinkSource.initial) state.initialUrl = url;
    if (source == _DirectLinkSource.startupEvent) state.startupEventUrl = url;
    onLink?.call(link);
    return link;
  }

  static Future<LinkHoppLink?> _requestDirectLink(String url) async {
    final injectedClient = httpClient;
    final client = injectedClient ?? http.Client();
    try {
      final request =
          http.Request('POST', Uri.parse('$_baseUrl/api/v1/resolve'))
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json'
            ..headers['X-API-Key'] = _apiKey
            ..body = jsonEncode({'url': url});
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        debugPrint(
            'LinkHopp: resolve request failed with status ${response.statusCode}');
        return null;
      }

      try {
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is Map<String, dynamic>) {
          if (data['resolved'] == false &&
              data.containsKey('link') &&
              data['link'] == null) {
            debugPrint('LinkHopp: direct link was not resolved');
            return null;
          }
          final link = data['link'];
          if (data['resolved'] == true && link is Map<String, dynamic>) {
            final destination = link['destination_url'];
            if (destination is String && destination.trim().isNotEmpty) {
              return LinkHoppLink.fromJson({'link': link, 'method': 'direct'});
            }
          }
        }
      } catch (_) {
        // Malformed payloads keep the link eligible for a later attempt.
      }
      debugPrint('LinkHopp: resolve response was invalid');
      return null;
    } on TimeoutException {
      debugPrint('LinkHopp: resolve request timed out');
      return null;
    } catch (_) {
      debugPrint('LinkHopp: resolve request failed');
      return null;
    } finally {
      if (injectedClient == null) client.close();
    }
  }

  /// Throws an error in release builds too (not only assert).
  static void _requireInitialized() {
    if (!_initialized) {
      throw StateError(
          'LinkHopp.init() must be called before all other methods');
    }
  }

  static Future<DeferredLinkResult> _runDeferredCheck(
      bool allowClipboard) async {
    final platform = defaultTargetPlatform;
    final isAndroid = !kIsWeb && platform == TargetPlatform.android;
    final isIOS = !kIsWeb && platform == TargetPlatform.iOS;
    if (!isAndroid && !isIOS) {
      return const DeferredLinkResult(
        DeferredLinkStatus.unsupportedPlatform,
        'Deferred deep links exist only on Android and iOS.',
      );
    }

    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_prefsKeyChecked) == true) {
      return const DeferredLinkResult(
        DeferredLinkStatus.alreadyChecked,
        'The check has already completed on this device.',
      );
    }

    // --- Get the token ----------------------------------------------------
    String? token;
    if (isAndroid) {
      final referrer = await _readInstallReferrer();
      if (referrer.failure != null) {
        // The device never supports the referrer: do not ask again on every launch.
        if (referrer.permanent) await prefs.setBool(_prefsKeyChecked, true);
        return referrer.failure!;
      }
      token = _tokenFromReferrer(referrer.value ?? '');
      if (token == null) {
        // Final: the referrer does not change after installation.
        await prefs.setBool(_prefsKeyChecked, true);
        return DeferredLinkResult(
          DeferredLinkStatus.noToken,
          (referrer.value ?? '').isEmpty
              ? 'Play delivered no Install Referrer (install did not come through a Play Store link).'
              : 'The Install Referrer contains no LinkHopp token (install did not come through a LinkHopp link).',
        );
      }
    } else {
      if (!allowClipboard) {
        return const DeferredLinkResult(
          DeferredLinkStatus.noToken,
          'iOS: clipboard not read because allowClipboard is not set. '
          'Call the check with allowClipboard: true after an explicit user action.',
        );
      }
      final clip = await _readClipboardToken();
      token = clip.token;
      if (token == null) {
        return DeferredLinkResult(
          DeferredLinkStatus.noToken,
          'iOS: no LinkHopp token in the clipboard. ${clip.reason}',
        );
      }
    }

    // --- Ask the server -------------------------------------------------------
    final client = httpClient ?? http.Client();
    final http.Response response;
    try {
      response = await client
          .post(
            Uri.parse('$_baseUrl/api/v1/match'),
            headers: {
              'Content-Type': 'application/json',
              'X-API-Key': _apiKey,
            },
            // iOS: send with prefix. The server recognizes the origin
            // "clipboard" from it and strips it itself.
            body: jsonEncode({'token': isIOS ? 'linkhopp:$token' : token}),
          )
          .timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return const DeferredLinkResult(DeferredLinkStatus.networkError,
          'Server timeout (10 s). Retried on the next launch.');
    } on http.ClientException catch (e) {
      return DeferredLinkResult(DeferredLinkStatus.networkError,
          'No connection to the server: ${e.message}');
    } finally {
      if (httpClient == null) client.close();
    }

    final code = response.statusCode;
    if (code == 401 || code == 403) {
      return DeferredLinkResult(DeferredLinkStatus.unauthorized,
          'The server rejected the API key (HTTP $code). Check the key in the dashboard.');
    }
    if (code == 429) {
      return const DeferredLinkResult(DeferredLinkStatus.rateLimited,
          'Too many requests (HTTP 429). Retried later.');
    }
    if (code != 200) {
      return DeferredLinkResult(
          DeferredLinkStatus.serverError, 'Server error (HTTP $code).');
    }

    Object? data;
    try {
      data = jsonDecode(response.body);
    } catch (_) {
      return const DeferredLinkResult(DeferredLinkStatus.serverError,
          'The server response was not valid JSON.');
    }

    // From here the answer is final: the token is used up or unknown.
    await prefs.setBool(_prefsKeyChecked, true);
    if (isIOS) await _clearClipboardToken();

    if (data is Map<String, dynamic> &&
        data['matched'] == true &&
        data['link'] is Map<String, dynamic>) {
      final link = LinkHoppLink.fromJson(data);
      return DeferredLinkResult(
        DeferredLinkStatus.matched,
        'Match (${link.matchMethod ?? 'unknown method'}).',
        link: link,
      );
    }
    return const DeferredLinkResult(DeferredLinkStatus.noMatch,
        'The server does not know this token (expired, already redeemed or other project).');
  }

  /// Android: reads the Play Install Referrer (native part: android/ in the package).
  static Future<_ReferrerRead> _readInstallReferrer() async {
    try {
      final referrer = await _referrerChannel
          .invokeMethod<String>('getInstallReferrer')
          .timeout(const Duration(seconds: 5));
      return _ReferrerRead(value: referrer);
    } on MissingPluginException {
      return _ReferrerRead(
        failure: const DeferredLinkResult(
          DeferredLinkStatus.referrerUnavailable,
          'The native Android part of the plugin is not linked. '
          'Do one full rebuild of the app (not hot reload/restart).',
        ),
      );
    } on PlatformException catch (e) {
      if (e.code == 'FEATURE_NOT_SUPPORTED') {
        return _ReferrerRead(
          permanent: true,
          failure: const DeferredLinkResult(
            DeferredLinkStatus.noToken,
            'This device does not support the Play Install Referrer '
            '(FEATURE_NOT_SUPPORTED). The result is remembered, there is no '
            'retry.',
          ),
        );
      }
      return _ReferrerRead(
        failure: DeferredLinkResult(
          DeferredLinkStatus.referrerUnavailable,
          'Play Install Referrer not readable: ${e.code}'
          '${e.message == null ? '' : ' (${e.message})'}.',
        ),
      );
    } on TimeoutException {
      return _ReferrerRead(
        failure: const DeferredLinkResult(
          DeferredLinkStatus.referrerUnavailable,
          'Play Install Referrer timeout (5 s). Retried on the next launch.',
        ),
      );
    }
  }

  /// Extracts the token from the Play referrer (`linkhopp_token=<token>`).
  @visibleForTesting
  static String? tokenFromReferrer(String referrer) =>
      _tokenFromReferrer(referrer);

  static String? _tokenFromReferrer(String referrer) {
    final candidates = <String>[referrer];
    try {
      final decoded = Uri.decodeComponent(referrer);
      if (decoded != referrer) candidates.add(decoded);
    } catch (_) {}
    final pattern =
        RegExp(r'(?:^|[&?])linkhopp_token=([A-Za-z0-9]{8,64})(?=&|$)');
    for (final c in candidates) {
      final m = pattern.firstMatch(c);
      if (m != null) return m.group(1);
    }
    return null;
  }

  /// iOS: reads the clipboard token. Only on explicit request (allowClipboard).
  ///
  /// The interstitial page stores `linkhopp:<token>`. The server stores only
  /// `<token>`, so the prefix is stripped here.
  /// Without a token, [reason] names the cause without revealing the content.
  static Future<({String? token, String reason})> _readClipboardToken() async {
    String? text;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text?.trim();
    } catch (e) {
      debugPrint('LinkHopp: clipboard error: $e');
      return (token: null, reason: 'Reason: read error ($e).');
    }
    if (text != null && text.startsWith('linkhopp:')) {
      final token = text.substring('linkhopp:'.length);
      if (_tokenPattern.hasMatch(token)) return (token: token, reason: '');
      return (
        token: null,
        reason: 'Reason: entry with LinkHopp prefix but invalid token.'
      );
    }
    if (text != null && text.isNotEmpty) {
      return (
        token: null,
        reason:
            'Reason: other text is there (${text.length} characters); the token was overwritten or never stored.'
      );
    }
    // Read as empty: was there really nothing, or did iOS refuse the paste?
    bool? hasText;
    try {
      hasText = await Clipboard.hasStrings();
    } catch (_) {}
    if (hasText == true) {
      return (
        token: null,
        reason: 'Reason: there is text, but iOS did not allow the paste.'
      );
    }
    if (hasText == false) {
      return (
        token: null,
        reason: 'Reason: the clipboard is empty; the token was never stored.'
      );
    }
    return (token: null, reason: 'Reason: empty or access denied.');
  }

  /// iOS: clears the clipboard token.
  static Future<void> _clearClipboardToken() async {
    try {
      await Clipboard.setData(const ClipboardData(text: ''));
    } catch (_) {}
  }
}

enum _DirectLinkSource { initial, startupEvent, event }

class _DirectLinks {
  final pending = <String, Future<LinkHoppLink?>>{};
  final recent = <String, DateTime>{};
  String? initialUrl;
  String? startupEventUrl;
}

class _ReferrerRead {
  final String? value;
  final DeferredLinkResult? failure;

  /// Final (for example FEATURE_NOT_SUPPORTED): the result is remembered.
  final bool permanent;
  _ReferrerRead({this.value, this.failure, this.permanent = false});
}
