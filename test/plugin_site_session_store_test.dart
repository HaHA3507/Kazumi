import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/request/clients/plugin_site_session_store.dart';

void main() {
  group('PluginSiteSessionStore', () {
    test('stores and replays cookies per host', () {
      final store = PluginSiteSessionStore(uaChooser: () => 'UA/1');
      store.saveCookies('a.example.com', [
        'gate=abc123; expires=Wed, 01-Jan-38 00:00:00 GMT; path=/',
      ]);
      expect(store.cookieHeaderFor('a.example.com'), 'gate=abc123');
      expect(store.cookieHeaderFor('b.example.com'), '');
    });

    test('merges explicit cookies and lets them win on conflicts', () {
      final store = PluginSiteSessionStore(uaChooser: () => 'UA/1');
      store.saveCookies('a.example.com', ['gate=1; path=/', 'extra=2']);
      final merged = store.cookieHeaderFor(
        'a.example.com',
        existingHeader: 'gate=9; verified=yes',
      );
      expect(merged, 'gate=9; extra=2; verified=yes');
    });

    test('skips expired cookies', () {
      final store = PluginSiteSessionStore(uaChooser: () => 'UA/1');
      store.saveCookies('a.example.com', [
        'old=1; expires=Wed, 01-Jan-20 00:00:00 GMT; path=/',
        'fresh=2',
      ]);
      expect(store.cookieHeaderFor('a.example.com'), 'fresh=2');
    });

    test('unparseable expires becomes a session cookie', () {
      final store = PluginSiteSessionStore(uaChooser: () => 'UA/1');
      store.saveCookies('a.example.com', ['gate=1; expires=not-a-date']);
      expect(store.cookieHeaderFor('a.example.com'), 'gate=1');
    });

    test('keeps UA stable per host and rotates on demand', () {
      var counter = 0;
      final store =
          PluginSiteSessionStore(uaChooser: () => 'UA/${++counter}');
      final first = store.userAgentFor('a.example.com');
      expect(store.userAgentFor('a.example.com'), first);
      expect(store.userAgentFor('b.example.com'), isNot(first));
      store.rotateUserAgent('a.example.com');
      expect(store.userAgentFor('a.example.com'), isNot(first));
    });

    test('accept-language stays stable per host', () {
      final store = PluginSiteSessionStore(uaChooser: () => 'UA/1');
      expect(
        store.acceptLanguageFor('a.example.com'),
        store.acceptLanguageFor('a.example.com'),
      );
    });
  });
}
