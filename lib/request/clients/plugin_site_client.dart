import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/request/clients/plugin_site_session_store.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';

class PluginSiteClient {
  PluginSiteClient._();

  static final PluginSiteClient instance = PluginSiteClient._();

  Dio? _testDio;
  PluginSiteSessionStore _session = PluginSiteSessionStore();

  /// Replaces the Dio instance and the session store; tests only.
  @visibleForTesting
  void debugConfigure({Dio? dio, PluginSiteSessionStore? session}) {
    _testDio = dio;
    _session = session ?? PluginSiteSessionStore();
  }

  Dio get _dio => _testDio ?? DioFactory.pluginDio;

  Future<String> requestText(
    String url, {
    required String method,
    Map<String, dynamic> headers = const {},
    Map<String, dynamic> queryParameters = const {},
    Object? data,
    CancelToken? cancelToken,
  }) async {
    final host = Uri.tryParse(url)?.host ?? '';
    try {
      final response = await _send(
        host,
        url,
        method: method,
        headers: headers,
        queryParameters: queryParameters,
        data: data,
        cancelToken: cancelToken,
      );
      _storeCookies(host, response.headers);
      return response.data ?? '';
    } on DioException catch (error) {
      final setCookies = error.response?.headers.map['set-cookie'];
      final rejectedWithGate = error.response?.statusCode == 403 &&
          setCookies != null &&
          setCookies.isNotEmpty;
      if (rejectedWithGate && host.isNotEmpty) {
        // First-visit gate: the site issued session cookies and expects the
        // same client to return with them. Retry once with the same UA and
        // the fresh cookies.
        _session.saveCookies(host, setCookies);
        try {
          final response = await _send(
            host,
            url,
            method: method,
            headers: headers,
            queryParameters: queryParameters,
            data: data,
            cancelToken: cancelToken,
          );
          _storeCookies(host, response.headers);
          return response.data ?? '';
        } on DioException catch (retryError) {
          if (retryError.response?.statusCode == 403) {
            _session.rotateUserAgent(host);
          }
          throw await NetworkErrorMapper.mapException(retryError);
        }
      }
      if (error.response?.statusCode == 403 && host.isNotEmpty) {
        // The host rejects this UA outright; re-roll it for next time.
        _session.rotateUserAgent(host);
      }
      throw await NetworkErrorMapper.mapException(error);
    }
  }

  Future<Response<String>> _send(
    String host,
    String url, {
    required String method,
    required Map<String, dynamic> headers,
    required Map<String, dynamic> queryParameters,
    Object? data,
    CancelToken? cancelToken,
  }) {
    return _dio.request<String>(
      url,
      queryParameters: queryParameters,
      data: data,
      options: Options(
        method: method,
        responseType: ResponseType.plain,
        headers: _headers(host, headers),
      ),
      cancelToken: cancelToken,
    );
  }

  void _storeCookies(String host, Headers responseHeaders) {
    if (host.isEmpty) return;
    final setCookies = responseHeaders.map['set-cookie'];
    if (setCookies == null || setCookies.isEmpty) return;
    _session.saveCookies(host, setCookies);
  }

  Map<String, dynamic> _headers(String host, Map<String, dynamic> headers) {
    final result = <String, dynamic>{
      if (!_hasHeader(headers, 'user-agent'))
        'user-agent': _session.userAgentFor(host),
      if (!_hasHeader(headers, 'accept-language'))
        'accept-language': _session.acceptLanguageFor(host),
      'Connection': 'keep-alive',
      ...headers,
    };
    // Merge stored session cookies with any explicit cookie header (e.g.
    // verification cookies); explicit cookies win on name conflicts.
    final existingCookie = _firstHeaderValue(headers, 'cookie');
    final mergedCookies =
        _session.cookieHeaderFor(host, existingHeader: existingCookie);
    result.removeWhere((name, _) => name.toLowerCase() == 'cookie');
    if (mergedCookies.isNotEmpty) {
      result['cookie'] = mergedCookies;
    }
    return result;
  }

  static bool _hasHeader(Map<String, dynamic> headers, String lowerName) {
    return headers.keys.any((name) => name.toLowerCase() == lowerName);
  }

  static String _firstHeaderValue(
    Map<String, dynamic> headers,
    String lowerName,
  ) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lowerName) return entry.value.toString();
    }
    return '';
  }
}
