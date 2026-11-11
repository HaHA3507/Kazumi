import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/request/clients/plugin_site_client.dart';
import 'package:kazumi/request/clients/plugin_site_session_store.dart';
import 'package:kazumi/request/core/network_exception.dart';

class _ScriptedResponse {
  const _ScriptedResponse(
    this.statusCode,
    this.body, [
    this.headers = const {},
  ]);

  final int statusCode;
  final String body;
  final Map<String, List<String>> headers;
}

class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.responses);

  final List<_ScriptedResponse> responses;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final response = requests.length <= responses.length
        ? responses[requests.length - 1]
        : responses.last;
    return ResponseBody(
      Stream<Uint8List>.fromIterable(
        [Uint8List.fromList(utf8.encode(response.body))],
      ),
      response.statusCode,
      headers: response.headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _dioFor(HttpClientAdapter adapter) {
  final dio = Dio(
    BaseOptions(
      validateStatus: (status) =>
          status != null && status >= 200 && status < 300,
    ),
  );
  dio.httpClientAdapter = adapter;
  return dio;
}

void main() {
  tearDown(() {
    PluginSiteClient.instance.debugConfigure();
  });

  test('retries once with the issued cookies when a 403 carries Set-Cookie',
      () async {
    var counter = 0;
    final adapter = _ScriptedAdapter([
      const _ScriptedResponse(403, '<html></html>', {
        'set-cookie': ['gate=abc123; expires=Wed, 01-Jan-38 00:00:00 GMT; path=/'],
      }),
      const _ScriptedResponse(200, 'ok'),
    ]);
    final store = PluginSiteSessionStore(uaChooser: () => 'UA/${++counter}');
    PluginSiteClient.instance
        .debugConfigure(dio: _dioFor(adapter), session: store);
    const url = 'http://viphktv.example/vod/search.html?wd=test';

    final body = await PluginSiteClient.instance.requestText(
      url,
      method: 'GET',
    );

    expect(body, 'ok');
    expect(adapter.requests, hasLength(2));
    // The dance retry keeps the same UA and carries the fresh cookie.
    expect(
      adapter.requests[1].headers['user-agent'],
      adapter.requests[0].headers['user-agent'],
    );
    expect(
      adapter.requests[1].headers['cookie'],
      contains('gate=abc123'),
    );
    // Later requests to the host replay the stored cookie automatically.
    await PluginSiteClient.instance.requestText(url, method: 'GET');
    expect(adapter.requests.last.headers['cookie'], contains('gate=abc123'));
    expect(adapter.requests.last.headers['user-agent'], 'UA/1');
  });

  test('gives up after one retry and rotates the UA', () async {
    var counter = 0;
    final adapter = _ScriptedAdapter([
      const _ScriptedResponse(403, 'nope', {
        'set-cookie': ['gate=1; path=/'],
      }),
      const _ScriptedResponse(403, 'still nope'),
    ]);
    final store = PluginSiteSessionStore(uaChooser: () => 'UA/${++counter}');
    PluginSiteClient.instance
        .debugConfigure(dio: _dioFor(adapter), session: store);

    await expectLater(
      PluginSiteClient.instance.requestText(
        'http://viphktv.example/',
        method: 'GET',
      ),
      throwsA(
        isA<NetworkException>()
            .having((e) => e.type, 'type', NetworkExceptionType.badResponse),
      ),
    );
    expect(adapter.requests, hasLength(2));
    expect(
      store.userAgentFor('viphktv.example'),
      isNot(adapter.requests.first.headers['user-agent']),
    );
  });

  test('merges explicit cookies with stored session cookies', () async {
    final adapter = _ScriptedAdapter([
      const _ScriptedResponse(200, 'ok', {
        'set-cookie': ['session=1; path=/'],
      }),
      const _ScriptedResponse(200, 'ok'),
    ]);
    final store = PluginSiteSessionStore(uaChooser: () => 'UA/1');
    PluginSiteClient.instance
        .debugConfigure(dio: _dioFor(adapter), session: store);

    await PluginSiteClient.instance
        .requestText('http://merge.example/', method: 'GET');
    await PluginSiteClient.instance.requestText(
      'http://merge.example/',
      method: 'GET',
      headers: {'cookie': 'verified=yes; session=9'},
    );

    expect(adapter.requests[1].headers['cookie'], 'session=9; verified=yes');
  });

  test('passes an explicit user-agent through untouched', () async {
    final adapter = _ScriptedAdapter([const _ScriptedResponse(200, 'ok')]);
    final store = PluginSiteSessionStore(uaChooser: () => 'UA/1');
    PluginSiteClient.instance
        .debugConfigure(dio: _dioFor(adapter), session: store);

    await PluginSiteClient.instance.requestText(
      'http://ua.example/',
      method: 'GET',
      headers: {'User-Agent': 'RuleUA/9'},
    );

    // RequestOptions.headers is a case-insensitive map, so the explicit UA
    // is reachable through any key case and never duplicated on the wire.
    final requestHeaders = adapter.requests.single.headers;
    final userAgents = requestHeaders.entries
        .where((entry) => entry.key.toLowerCase() == 'user-agent')
        .map((entry) => entry.value)
        .toList();
    expect(userAgents, ['RuleUA/9']);
  });
}
