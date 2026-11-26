import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:linkhopp/linkhopp.dart';

const _linkMethods = MethodChannel('com.llfbandit.app_links/messages');
const _linkEvents = MethodChannel('com.llfbandit.app_links/events');
const _appKey = 'fixture-app-key';
const _managementKey = 'fixture-management-key';
const _inviteA =
    'https://team.linkhopp.com/invite-a?utm_source=mail&value=%62#original';
const _inviteB = 'https://team.linkhopp.com/invite-b';

http.Response _resolved(String invite) => http.Response(
      jsonEncode({
        'resolved': true,
        'link': {
          'destination_url': 'myapp://invitation/$invite?view=details',
          'metadata': {
            'invite': invite,
            'role': 'guest',
            'nested': {'area': 'Süd'},
          },
          'campaign': 'signups',
          'utm_source': 'mail',
          'utm_medium': 'newsletter',
          'utm_campaign': 'welcome',
        },
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Future<void> _flushEvents() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<http.Request> requests;
  late Future<String?> Function() getInitialUrl;
  late List<String> warnings;

  setUp(() async {
    LinkHopp.debugReset();
    await LinkHopp.init(
        apiKey: _appKey, baseUrl: 'https://resolver.example.test/');
    requests = [];
    getInitialUrl = () async => null;
    warnings = [];
    final originalDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null) warnings.add(message);
    };
    addTearDown(() => debugPrint = originalDebugPrint);
    messenger.setMockMethodCallHandler(_linkMethods, (call) async {
      expect(call.method, 'getInitialLink');
      return getInitialUrl();
    });
    messenger.setMockMethodCallHandler(_linkEvents, (call) async => null);
  });

  tearDown(() async {
    LinkHopp.dispose();
    await _flushEvents();
    messenger.setMockMethodCallHandler(_linkMethods, null);
    messenger.setMockMethodCallHandler(_linkEvents, null);
  });

  void useServer(FutureOr<http.Response> Function(http.Request) answer) {
    LinkHopp.httpClient = MockClient((request) async {
      requests.add(request);
      return answer(request);
    });
  }

  Future<void> emit(String url) async {
    await messenger.handlePlatformMessage(
      _linkEvents.name,
      const StandardMethodCodec().encodeSuccessEnvelope(url),
      null,
    );
    await _flushEvents();
  }

  test('resolves two invitations with the exact destination and metadata',
      () async {
    getInitialUrl = () async => _inviteA;
    useServer((request) {
      return _resolved(jsonDecode(request.body)['url'] == _inviteA ? 'a' : 'b');
    });

    final initial = (await LinkHopp.getInitialLink())!;
    expect(initial.destinationUrl, 'myapp://invitation/a?view=details');
    expect(initial.path, '/invitation/a?view=details');
    expect(initial.metadata, {
      'invite': 'a',
      'role': 'guest',
      'nested': {'area': 'Süd'},
    });
    expect(initial.campaign, 'signups');
    expect(initial.utmSource, 'mail');
    expect(initial.utmMedium, 'newsletter');
    expect(initial.utmCampaign, 'welcome');
    expect(initial.matchMethod, 'direct');

    final delivered = <LinkHoppLink>[];
    LinkHopp.handleLink(delivered.add);
    await emit(_inviteB);
    expect(
        delivered.single.destinationUrl, 'myapp://invitation/b?view=details');
    expect(delivered.single.metadata, {
      'invite': 'b',
      'role': 'guest',
      'nested': {'area': 'Süd'},
    });
    expect(delivered.single.matchMethod, 'direct');

    expect(requests, hasLength(2));
    for (final request in requests) {
      expect(request.url.toString(),
          'https://resolver.example.test/api/v1/resolve');
      expect(request.method, 'POST');
      expect(request.headers['X-API-Key'], _appKey);
      expect(request.followRedirects, isFalse);
    }
    expect(requests.map((request) => jsonDecode(request.body)), [
      {'url': _inviteA},
      {'url': _inviteB},
    ]);
  });

  for (final listenerFirst in [false, true]) {
    final first = listenerFirst ? 'listener' : 'initial';
    test('coalesces concurrent start and repeat events when $first is first',
        () async {
      getInitialUrl = () async => _inviteA;
      final response = Completer<http.Response>();
      useServer((_) => response.future);
      final delivered = <LinkHoppLink>[];
      LinkHopp.handleLink(delivered.add);
      if (listenerFirst) await emit(_inviteA);

      final initial = LinkHopp.getInitialLink();
      await _flushEvents();
      await emit(_inviteA);
      await emit(_inviteA);
      expect(requests, hasLength(1));
      expect(delivered, isEmpty);

      response.complete(_resolved('a'));
      final link = await initial;
      await _flushEvents();
      expect((link == null ? 0 : 1) + delivered.length, 1);
      await emit(_inviteA);
      expect((link == null ? 0 : 1) + delivered.length, 1);
      expect(await LinkHopp.getInitialLink(), isNull);
      expect(requests, hasLength(1));
    });
  }

  test('a no-match does not consume the link or call the listener', () async {
    getInitialUrl = () async => _inviteA;
    useServer((_) => requests.length == 1
        ? http.Response('{"resolved":false,"link":null}', 200)
        : _resolved('a'));
    expect(await LinkHopp.getInitialLink(), isNull);
    expect(warnings, contains('LinkHopp: direct link was not resolved'));
    final delivered = <LinkHoppLink>[];
    LinkHopp.handleLink(delivered.add);
    await emit(_inviteA);
    expect(
        delivered.single.destinationUrl, 'myapp://invitation/a?view=details');
    expect(await LinkHopp.getInitialLink(), isNull);
    expect(requests, hasLength(2));
  });

  for (final status in [400, 401, 403, 429, 503]) {
    test('HTTP $status returns no link and diagnostics omit private data',
        () async {
      useServer(
          (_) => http.Response('$_managementKey $_appKey $_inviteA', status));
      expect(await LinkHopp.resolveLink(_inviteA), isNull);
      expect(warnings.single, contains('$status'));
      for (final value in [_managementKey, _appKey, _inviteA]) {
        expect(warnings.join(' '), isNot(contains(value)));
      }
    });
  }

  test('net failure returns no link and a manual retry delivers no callback',
      () async {
    useServer((_) {
      if (requests.length == 1) {
        throw http.ClientException('$_managementKey $_appKey $_inviteA');
      }
      return _resolved('a');
    });
    final delivered = <LinkHoppLink>[];
    LinkHopp.handleLink(delivered.add);

    expect(await LinkHopp.resolveLink(_inviteA), isNull);
    expect(warnings, ['LinkHopp: resolve request failed']);
    expect((await LinkHopp.resolveLink(_inviteA))?.matchMethod, 'direct');
    expect(delivered, isEmpty);
  });

  test('ignores foreign URLs and rejects a response with no destination',
      () async {
    useServer((_) => http.Response('{"resolved":true,"link":{}}', 200));
    expect(
      await LinkHopp.resolveLink(
          'https://account.example.test/oauth?code=private'),
      isNull,
    );
    expect(requests, isEmpty);
    expect(await LinkHopp.resolveLink(_inviteA), isNull);
    expect(warnings, contains('LinkHopp: resolve response was invalid'));
  });

  test('disposing a listener while resolving lets the getter deliver the link',
      () async {
    getInitialUrl = () async => _inviteA;
    final response = Completer<http.Response>();
    useServer((_) => response.future);
    final delivered = <LinkHoppLink>[];
    LinkHopp.handleLink(delivered.add);
    await emit(_inviteA);
    LinkHopp.dispose();
    final initial = LinkHopp.getInitialLink();
    await _flushEvents();
    response.complete(_resolved('a'));

    expect((await initial)?.matchMethod, 'direct');
    expect(delivered, isEmpty);
    expect(requests, hasLength(1));
  });
}
