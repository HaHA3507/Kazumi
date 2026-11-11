import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/media/media_rule.dart';
import 'package:kazumi/modules/media/media_type.dart';
import 'package:kazumi/services/media/media_rule_models.dart';

void main() {
  group('MediaRuleExecutionConfig', () {
    test('carries the rule userAgent into both config layers', () {
      final config = MediaRuleExecutionConfig.fromRule(_rule('MyUA/1'));
      expect(config.userAgent, 'MyUA/1');
      expect(config.toLegacyConfig().userAgent, 'MyUA/1');
    });

    test('defaults userAgent to empty when unset', () {
      final config = MediaRuleExecutionConfig.fromRule(_rule());
      expect(config.userAgent, '');
    });
  });
}

MediaRule _rule([String? userAgent]) {
  return MediaRule(
    version: '9',
    id: 'test',
    name: 'test',
    baseUrl: 'https://a.example.com/',
    type: MediaType.video,
    search: RuleSearch(
      mode: 'xpath',
      url: 'https://a.example.com/search?q=@keyword',
      itemXPath: RuleSearchItemXPath(
        itemXPath: '//article',
        titleXPath: './/h2/a',
        detailUrlXPath: './/h2/a/@href',
      ),
    ),
    userAgent: userAgent,
  );
}
