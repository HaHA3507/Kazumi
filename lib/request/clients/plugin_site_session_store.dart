import 'package:kazumi/utils/http_headers.dart';

/// Per-host browser-session state for plugin site requests.
///
/// Sites that gate bots with a first-visit 403 + Set-Cookie + redirect expect
/// the *same* client to come back with the issued cookies. Two invariants
/// make that work:
///
/// * cookies issued to a host are kept and replayed on later requests;
/// * the User-Agent (and Accept-Language) stay stable per host — session
///   cookies are frequently bound to the UA they were issued to, and a UA
///   that changes on every request breaks that binding.
///
/// The store is in-memory only: state lives for the app session, which
/// matches the short validity (hours) of the gate cookies involved.
class PluginSiteSessionStore {
  PluginSiteSessionStore({String Function()? uaChooser})
      : _uaChooser = uaChooser ?? getRandomUA;

  final String Function() _uaChooser;
  final Map<String, String> _userAgentsByHost = {};
  final Map<String, String> _acceptLanguagesByHost = {};
  final Map<String, Map<String, _SessionCookie>> _cookiesByHost = {};

  /// Stable User-Agent for [host], chosen on first use.
  String userAgentFor(String host) =>
      _userAgentsByHost.putIfAbsent(host, _uaChooser);

  /// Forgets the cached User-Agent for [host] so the next [userAgentFor]
  /// call rolls a fresh one. Used when a host keeps rejecting requests.
  void rotateUserAgent(String host) => _userAgentsByHost.remove(host);

  /// Stable Accept-Language for [host], chosen on first use.
  String acceptLanguageFor(String host) =>
      _acceptLanguagesByHost.putIfAbsent(host, getRandomAcceptedLanguage);

  /// Stores cookies parsed from `Set-Cookie` header values of [host].
  void saveCookies(String host, List<String> setCookieValues) {
    if (host.isEmpty) return;
    for (final value in setCookieValues) {
      final cookie = _SessionCookie.parse(value);
      if (cookie == null) continue;
      _cookiesByHost.putIfAbsent(host, () => {})[cookie.name] = cookie;
    }
  }

  /// Cookie header value for [host], merged with [existingHeader] (cookies
  /// set explicitly by the caller, e.g. verification cookies, win on name
  /// conflicts). Returns '' when neither side has cookies.
  String cookieHeaderFor(String host, {String existingHeader = ''}) {
    final jar = _cookiesByHost[host];
    final merged = <String, String>{};
    if (jar != null) {
      final now = DateTime.now();
      for (final cookie in jar.values) {
        if (cookie.isExpired(now)) continue;
        merged[cookie.name] = cookie.value;
      }
    }
    for (final pair in _splitCookiePairs(existingHeader)) {
      merged[pair.key] = pair.value;
    }
    if (merged.isEmpty) return '';
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }
}

List<MapEntry<String, String>> _splitCookiePairs(String header) {
  if (header.trim().isEmpty) return const [];
  final pairs = <MapEntry<String, String>>[];
  for (final part in header.split(';')) {
    final separator = part.indexOf('=');
    if (separator <= 0) continue;
    final name = part.substring(0, separator).trim();
    final value = part.substring(separator + 1).trim();
    if (name.isEmpty) continue;
    pairs.add(MapEntry(name, value));
  }
  return pairs;
}

class _SessionCookie {
  const _SessionCookie(this.name, this.value, this.expiresAt);

  final String name;
  final String value;
  final DateTime? expiresAt;

  bool isExpired(DateTime now) =>
      expiresAt != null && now.isAfter(expiresAt!);

  static _SessionCookie? parse(String setCookieValue) {
    final parts = setCookieValue.split(';');
    if (parts.isEmpty) return null;
    final pair = parts.first;
    final separator = pair.indexOf('=');
    if (separator <= 0) return null;
    final name = pair.substring(0, separator).trim();
    final value = pair.substring(separator + 1).trim();
    if (name.isEmpty) return null;
    DateTime? expiresAt;
    for (var i = 1; i < parts.length; i++) {
      final attribute = parts[i].trim();
      if (attribute.toLowerCase().startsWith('expires=')) {
        expiresAt = _tryParseDate(attribute.substring(8).trim());
      }
    }
    return _SessionCookie(name, value, expiresAt);
  }

  /// Set-Cookie dates use either "Www, DD-Mon-YY HH:MM:SS GMT" (two-digit
  /// year, '-' separators — what gate sites issue) or the RFC 1123 form
  /// "Www, DD Mon YYYY HH:MM:SS GMT". Never throws: unparseable values
  /// return null and become session cookies.
  ///
  /// (dart:io's HttpDate.parse cannot be used here: it rejects the common
  /// dash format with abbreviated weekday names and throws HttpException.)
  static DateTime? _tryParseDate(String value) {
    final match = RegExp(
      r'^\w{3},\s+(\d{1,2})[- ](\w{3})[- ](\d{2,4})\s+(\d{1,2}):(\d{1,2}):(\d{1,2})',
      caseSensitive: false,
    ).firstMatch(value.trim());
    if (match == null) return null;
    final day = int.tryParse(match[1]!);
    final month = _monthNumber(match[2]!);
    var year = int.tryParse(match[3]!);
    final hour = int.tryParse(match[4]!);
    final minute = int.tryParse(match[5]!);
    final second = int.tryParse(match[6]!);
    if (day == null ||
        month == null ||
        year == null ||
        hour == null ||
        minute == null ||
        second == null) {
      return null;
    }
    // RFC 6265: two-digit years 0-68 → 20xx, 69-99 → 19xx.
    if (year < 100) {
      year += year <= 69 ? 2000 : 1900;
    }
    if (day < 1 ||
        day > 31 ||
        month < 1 ||
        month > 12 ||
        year < 1601 ||
        hour > 23 ||
        minute > 59 ||
        second > 59) {
      return null;
    }
    final date = DateTime.utc(year, month, day, hour, minute, second);
    if (date.day != day) return null; // day overflowed into the next month
    return date;
  }

  static int? _monthNumber(String name) {
    const months = [
      'jan', 'feb', 'mar', 'apr', 'may', 'jun',
      'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
    ];
    final index = months.indexOf(name.toLowerCase());
    return index < 0 ? null : index + 1;
  }
}
