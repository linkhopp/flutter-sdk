import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:linkhopp/linkhopp.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('com.linkhopp/install_referrer');
const _token = 'AbCdEfGh12345678';

Map<String, dynamic> _matchBody() => {
      'matched': true,
      'method': 'referrer',
      'link': {
        'destination_url': 'myapp://produkt/123',
        'metadata': {'k': 'v'},
        'campaign': 'herbst',
        'utm_source': 'mail',
        'utm_medium': null,
        'utm_campaign': null,
      },
    };

void _mockReferrer(Future<Object?> Function() handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
    expect(call.method, 'getInstallReferrer');
    return handler();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<http.Request> requests;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LinkHopp.debugReset();
    requests = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await LinkHopp.init(apiKey: 'test-key', baseUrl: 'https://example.test/');
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  void useServer(http.Response Function(http.Request) answer) {
    LinkHopp.httpClient = MockClient((req) async {
      requests.add(req);
      return answer(req);
    });
  }

  group('Referrer-Token', () {
    test('liest linkhopp_token aus dem Referrer', () {
      expect(LinkHopp.tokenFromReferrer('linkhopp_token=$_token'), _token);
      expect(
          LinkHopp.tokenFromReferrer(
              'utm_source=x&linkhopp_token=$_token&utm_medium=y'),
          _token);
      expect(LinkHopp.tokenFromReferrer('linkhopp_token%3D$_token'), _token);
    });

    test('lehnt fremde und kaputte Referrer ab', () {
      expect(LinkHopp.tokenFromReferrer(''), isNull);
      expect(
          LinkHopp.tokenFromReferrer(
              'utm_source=google-play&utm_medium=organic'),
          isNull);
      expect(LinkHopp.tokenFromReferrer('linkhopp_token=kurz'), isNull);
      expect(LinkHopp.tokenFromReferrer('xlinkhopp_token=$_token'), isNull);
      expect(LinkHopp.tokenFromReferrer('linkhopp_token=%ZZ'), isNull);
    });
  });

  group('Android', () {
    test('Treffer: Token geht an den Server, Link kommt zurueck', () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      useServer((_) => http.Response(jsonEncode(_matchBody()), 200));

      final r = await LinkHopp.checkDeferredLinkResult();

      expect(r.status, DeferredLinkStatus.matched);
      expect(r.matched, isTrue);
      expect(r.link!.destinationUrl, 'myapp://produkt/123');
      expect(r.link!.path, '/produkt/123');
      expect(r.link!.campaign, 'herbst');
      expect(r.link!.matchMethod, 'referrer');
      expect(requests, hasLength(1));
      expect(
          requests.single.url.toString(), 'https://example.test/api/v1/match');
      expect(requests.single.headers['X-API-Key'], 'test-key');
      // Nur der Token geht raus, keine Geraetesignale.
      expect(jsonDecode(requests.single.body), {'token': _token});
    });

    test('zweiter Aufruf nach Treffer: alreadyChecked, kein Netzaufruf',
        () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      useServer((_) => http.Response(jsonEncode(_matchBody()), 200));
      await LinkHopp.checkDeferredLinkResult();
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.alreadyChecked);
      expect(requests, hasLength(1));
    });

    test('organische Installation: noToken, kein Netzaufruf, endgueltig',
        () async {
      _mockReferrer(() async => 'utm_source=google-play&utm_medium=organic');
      useServer((_) => fail('darf nicht aufgerufen werden'));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.noToken);
      expect(r.link, isNull);
      expect(r.message, contains('LinkHopp'));
      final again = await LinkHopp.checkDeferredLinkResult();
      expect(again.status, DeferredLinkStatus.alreadyChecked);
    });

    test('leerer Referrer: noToken mit eigener Begruendung', () async {
      _mockReferrer(() async => '');
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.noToken);
      expect(r.message, contains('no Install Referrer'));
    });

    test('Server kennt Token nicht: noMatch, endgueltig', () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      useServer((_) => http.Response(
          jsonEncode({'matched': false, 'method': null, 'link': null}), 200));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.noMatch);
      expect((await LinkHopp.checkDeferredLinkResult()).status,
          DeferredLinkStatus.alreadyChecked);
    });

    test('native Seite fehlt: referrerUnavailable, nicht als erledigt markiert',
        () async {
      // Kein Mock-Handler: MissingPluginException.
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.referrerUnavailable);
      expect(r.canRetry, isTrue);
      expect(r.message, contains('not linked'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('linkhopp_deferred_checked'), isNull);
    });

    test('Play-Fehler wird mit Code gemeldet und wiederholt', () async {
      _mockReferrer(() async => throw PlatformException(
          code: 'SERVICE_UNAVAILABLE', message: 'no'));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.referrerUnavailable);
      expect(r.message, contains('SERVICE_UNAVAILABLE'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('linkhopp_deferred_checked'), isNull);
    });

    test('FEATURE_NOT_SUPPORTED wird gemerkt, kein erneuter Versuch', () async {
      var calls = 0;
      _mockReferrer(() async {
        calls++;
        throw PlatformException(code: 'FEATURE_NOT_SUPPORTED', message: 'no');
      });
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.noToken);
      expect(r.message, contains('FEATURE_NOT_SUPPORTED'));
      expect(r.canRetry, isFalse);
      final r2 = await LinkHopp.checkDeferredLinkResult();
      expect(r2.status, DeferredLinkStatus.alreadyChecked);
      expect(calls, 1);
    });

    test('Referrer-Zeitueberschreitung nach 5 s', () async {
      final never = Completer<Object?>();
      _mockReferrer(() => never.future);
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.referrerUnavailable);
      expect(r.message, contains('timeout'));
    }, timeout: const Timeout(Duration(seconds: 15)));

    test('HTTP 401 -> unauthorized, nicht erledigt', () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      useServer((_) => http.Response('{"error":"x"}', 401));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.unauthorized);
      expect(r.canRetry, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('linkhopp_deferred_checked'), isNull);
    });

    test(
        'HTTP 429 -> rateLimited, HTTP 500 -> serverError, beides wiederholbar',
        () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      useServer((_) => http.Response('', 429));
      expect((await LinkHopp.checkDeferredLinkResult()).status,
          DeferredLinkStatus.rateLimited);
      useServer((_) => http.Response('', 500));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.serverError);
      expect(r.message, contains('500'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('linkhopp_deferred_checked'), isNull);
    });

    test('Antwort ohne JSON -> serverError, nicht erledigt', () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      useServer((_) => http.Response('<html>', 200));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.serverError);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('linkhopp_deferred_checked'), isNull);
    });

    test('Netzfehler -> networkError, spaeter erneut moeglich', () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      LinkHopp.httpClient =
          MockClient((_) async => throw http.ClientException('no network'));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.networkError);
      expect(r.message, contains('no network'));

      useServer((_) => http.Response(jsonEncode(_matchBody()), 200));
      expect((await LinkHopp.checkDeferredLinkResult()).status,
          DeferredLinkStatus.matched);
    });

    test('checkDeferredLink liefert weiter Link oder null', () async {
      _mockReferrer(() async => 'linkhopp_token=$_token');
      useServer((_) => http.Response(jsonEncode(_matchBody()), 200));
      final link = await LinkHopp.checkDeferredLink();
      expect(link?.destinationUrl, 'myapp://produkt/123');
    });

    test('parallele Aufrufe: der zweite meldet inProgress', () async {
      final gate = Completer<Object?>();
      _mockReferrer(() => gate.future);
      final first = LinkHopp.checkDeferredLinkResult();
      await Future<void>.delayed(Duration.zero);
      final second = await LinkHopp.checkDeferredLinkResult();
      expect(second.status, DeferredLinkStatus.inProgress);
      gate.complete('');
      expect((await first).status, DeferredLinkStatus.noToken);
    });
  });

  group('iOS', () {
    String? clipboard;
    var clipboardReads = 0;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      clipboard = 'linkhopp:$_token';
      clipboardReads = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          clipboardReads++;
          return clipboard == null ? null : {'text': clipboard};
        }
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
          return null;
        }
        return null;
      });
    });

    test('ohne allowClipboard wird die Zwischenablage NICHT gelesen', () async {
      useServer((_) => fail('darf nicht aufgerufen werden'));
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.noToken);
      expect(r.message, contains('allowClipboard'));
      expect(clipboardReads, 0);
      expect(clipboard, 'linkhopp:$_token');
    });

    test(
        'mit allowClipboard: Token geht mit Praefix an den Server (Herkunft clipboard), Zwischenablage geleert',
        () async {
      useServer((_) => http.Response(jsonEncode(_matchBody()), 200));
      final r = await LinkHopp.checkDeferredLinkResult(allowClipboard: true);
      expect(r.status, DeferredLinkStatus.matched);
      expect(clipboardReads, 1);
      expect(jsonDecode(requests.single.body), {'token': 'linkhopp:$_token'});
      expect(clipboard, '');
    });

    test('fremder Inhalt in der Zwischenablage: noToken, nicht erledigt',
        () async {
      clipboard = 'Einkaufsliste: Brot';
      final r = await LinkHopp.checkDeferredLinkResult(allowClipboard: true);
      expect(r.status, DeferredLinkStatus.noToken);
      expect(clipboard, 'Einkaufsliste: Brot');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('linkhopp_deferred_checked'), isNull);
    });
  });

  group('Sonstiges', () {
    test('Desktop/Web: unsupportedPlatform', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final r = await LinkHopp.checkDeferredLinkResult();
      expect(r.status, DeferredLinkStatus.unsupportedPlatform);
    });

    test('init ohne Key und Aufruf vor init werfen', () async {
      LinkHopp.debugReset();
      expect(() => LinkHopp.init(apiKey: ''), throwsArgumentError);
      expect(() => LinkHopp.checkDeferredLinkResult(), throwsStateError);
    });

    test('LinkHoppLink.path fuer eigene Schemes und https', () {
      String p(String u) => LinkHoppLink(destinationUrl: u).path;
      expect(p('myapp://produkt/123'), '/produkt/123');
      expect(p('myapp://produkt/123?a=1'), '/produkt/123?a=1');
      expect(p('myapp://produkt'), '/produkt');
      expect(p('myapp:///produkt/1'), '/produkt/1');
      expect(p('https://linkhopp.com/abc123'), '/abc123');
      expect(p('https://example.com/a?b=1'), '/a?b=1');
    });

    test('LinkHoppLink.fromJson', () {
      final link = LinkHoppLink.fromJson(_matchBody());
      expect(link.utmSource, 'mail');
      expect(link.metadata, {'k': 'v'});
      expect(link.matchMethod, 'referrer');
    });
  });
}
