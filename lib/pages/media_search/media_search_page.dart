import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/media_card.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/modules/media/media_item.dart';
import 'package:kazumi/modules/media/media_rule.dart';
import 'package:kazumi/pages/info/source_sheet.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/media/media_deduplicator.dart';
import 'package:kazumi/services/media/media_rule_engine.dart';
import 'package:kazumi/services/media/media_search_service.dart';
import 'package:kazumi/services/media/plugin_rule_extension.dart';
import 'package:kazumi/services/plugin/plugin_cookie_manager.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart'
    show CaptchaRequiredException, NoResultException;

/// Universal media search page — concurrent multi-rule search with
/// deduplication.
///
/// Replaces the Bangumi-centric SearchPage. Searches all installed rules
/// via [MediaSearchService] and shows deduplicated results.
///
/// Rules whose response is an anti-crawler challenge (e.g. Cloudflare)
/// surface an inline verify action. Verification runs in a WebView via
/// [SourceCaptchaFlow]; once it passes, the rule is re-searched and its
/// items are merged into the results (first-seen order preserved).
class MediaSearchPage extends StatefulWidget {
  const MediaSearchPage({super.key, this.initialKeyword});

  final String? initialKeyword;

  @override
  State<MediaSearchPage> createState() => _MediaSearchPageState();
}

class _MediaSearchPageState extends State<MediaSearchPage> {
  static const _deduplicator = MediaDeduplicator();

  late final TextEditingController _searchController;
  late final MediaSearchService _searchService;
  late final MediaRuleEngine _ruleEngine;
  late final PluginsController _pluginsController;
  late final SourceCaptchaFlow _captchaFlow;

  List<DeduplicatedMediaItem> _results = [];
  List<MediaItem> _allItems = [];
  Map<String, MediaSearchStatus> _statusByRule = {};
  Map<String, Plugin> _pluginsByRuleId = {};
  String _lastKeyword = '';
  bool _isSearching = false;
  bool _hasSearched = false;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(text: widget.initialKeyword);
    _searchService = inject<MediaSearchService>();
    _ruleEngine = inject<MediaRuleEngine>();
    _pluginsController = inject<PluginsController>();
    _captchaFlow = SourceCaptchaFlow(
      onVerified: _onCaptchaVerified,
      onCancelled: _onCaptchaCancelled,
    );

    if (widget.initialKeyword != null && widget.initialKeyword!.isNotEmpty) {
      _performSearch(widget.initialKeyword!);
    }
  }

  @override
  void dispose() {
    _captchaFlow.dispose();
    _searchService.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _performSearch(String keyword) {
    if (keyword.trim().isEmpty) return;
    _lastKeyword = keyword;

    final plugins =
        _pluginsController.pluginList.where((p) => p.enabled).toList();
    final rules = plugins.map((p) => p.toMediaRule()).toList();
    _pluginsByRuleId = {
      for (var i = 0; i < plugins.length; i++) rules[i].id: plugins[i],
    };

    setState(() {
      _isSearching = true;
      _hasSearched = true;
      _results = [];
      _allItems = [];
      _statusByRule = {};
    });

    _searchService.searchAll(rules, keyword).then((response) {
      if (mounted) {
        setState(() {
          _allItems = response.allItems.toList();
          _results = response.results;
          _statusByRule = response.statusByRule;
          _isSearching = false;
        });
      }
    });
  }

  void _onCaptchaVerified(Plugin plugin, String pageHtml) {
    if (!mounted) return;
    // The verification WebView already fetched the search page; parse the
    // harvested HTML directly (the legacy flow's post-verification path) so
    // no extra Dio round trip has to pass the challenge again. Fall back to
    // a Dio re-search when the page does not parse into results.
    final rule = plugin.toMediaRule();
    final harvested = _ruleEngine.searchFromHtml(rule, pageHtml);
    if (harvested != null && harvested.items.isNotEmpty) {
      final cookieNames =
          PluginCookieManager.instance.cookieNamesFor(plugin.name);
      KazumiDialog.showToast(
        message: cookieNames.isEmpty
            ? '验证成功 · 未捕获 Cookie'
            : '验证成功 · Cookie: ${cookieNames.join(", ")}',
      );
      _mergeRuleResult(rule, harvested.items);
      return;
    }
    _captchaFlow.showSuccess(
      plugin.name,
      onComplete: () => _reSearchRule(plugin),
    );
  }

  void _onCaptchaCancelled(Plugin plugin) {
    // Status stays captcha; the banner remains available for another try.
  }

  /// Merges [items] freshly returned by [rule] into the results, preserving
  /// first-seen order, and marks the rule's status accordingly.
  void _mergeRuleResult(MediaRule rule, List<MediaItem> items) {
    setState(() {
      _allItems = [..._allItems, ...items];
      _results = _deduplicator.deduplicate(_allItems);
      _statusByRule[rule.id] = items.isEmpty
          ? MediaSearchStatus.noResult
          : MediaSearchStatus.success;
    });
  }

  /// Re-searches [plugin] after its captcha verification succeeded and
  /// merges the new items into the results, preserving first-seen order.
  Future<void> _reSearchRule(Plugin plugin) async {
    final rule = plugin.toMediaRule();
    try {
      final result = await _searchService.search(rule, _lastKeyword);
      if (!mounted) return;
      _mergeRuleResult(rule, result.items);
    } catch (error) {
      if (!mounted) return;
      KazumiLogger()
          .w('MediaSearchPage: re-search failed for ${rule.id}', error: error);
      setState(() {
        if (error is CaptchaRequiredException) {
          // Verification did not stick; keep the captcha status so the
          // banner stays available for another attempt.
        } else if (error is NoResultException) {
          _statusByRule[rule.id] = MediaSearchStatus.noResult;
        } else {
          _statusByRule[rule.id] = MediaSearchStatus.error;
        }
      });
    }
  }

  void _navigateToDetail(DeduplicatedMediaItem item) {
    // Navigate to the media detail page with the primary item.
    // If there are multiple variants, pass all of them so the detail
    // page can show source selection.
    context.pushNamed('/media_detail/', arguments: item);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _searchController,
          autofocus: widget.initialKeyword == null,
          textInputAction: TextInputAction.search,
          onSubmitted: _performSearch,
          decoration: InputDecoration(
            hintText: '搜索任意内容...',
            border: InputBorder.none,
            suffixIcon: IconButton(
              icon: const Icon(Icons.search),
              onPressed: () => _performSearch(_searchController.text),
            ),
          ),
        ),
      ),
      body: _buildBody(context, theme),
    );
  }

  Widget _buildBody(BuildContext context, ThemeData theme) {
    if (!_hasSearched) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.search, size: 64, color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.3)),
            const SizedBox(height: 16),
            Text('输入关键词开始搜索', style: theme.textTheme.bodyLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            )),
          ],
        ),
      );
    }

    if (_isSearching) {
      return Column(
        children: [
          _buildStatusBar(theme),
          const Expanded(child: Center(child: CircularProgressIndicator())),
        ],
      );
    }

    if (_results.isEmpty) {
      return Column(
        children: [
          _buildCaptchaBanner(theme),
          _buildStatusBar(theme),
          Expanded(
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.sentiment_dissatisfied, size: 64, color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.3)),
                  const SizedBox(height: 16),
                  Text('未找到结果', style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  )),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        _buildCaptchaBanner(theme),
        _buildStatusBar(theme),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.all(16),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 160,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 0.65,
            ),
            itemCount: _results.length,
            itemBuilder: (context, index) {
              return MediaCard.deduplicated(
                dedup: _results[index],
                onTap: () => _navigateToDetail(_results[index]),
              );
            },
          ),
        ),
      ],
    );
  }

  List<String> get _captchaRuleIds => _statusByRule.entries
      .where((entry) => entry.value == MediaSearchStatus.captcha)
      .map((entry) => entry.key)
      .toList();

  /// Inline banner listing rules whose search hit an anti-crawler challenge,
  /// each with a verify action that opens the WebView verification flow.
  Widget _buildCaptchaBanner(ThemeData theme) {
    final ruleIds = _captchaRuleIds;
    if (ruleIds.isEmpty) return const SizedBox.shrink();
    final colors = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.verified_user_outlined,
                  size: 18, color: colors.onSecondaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '以下来源需要完成人机验证后才能搜索',
                  style: theme.textTheme.labelLarge
                      ?.copyWith(color: colors.onSecondaryContainer),
                ),
              ),
            ],
          ),
          for (final ruleId in ruleIds)
            _buildCaptchaRuleRow(theme, ruleId),
        ],
      ),
    );
  }

  Widget _buildCaptchaRuleRow(ThemeData theme, String ruleId) {
    final plugin = _pluginsByRuleId[ruleId];
    return Row(
      children: [
        Expanded(
          child: Text(
            plugin?.name ?? ruleId,
            style: theme.textTheme.bodyMedium,
          ),
        ),
        TextButton.icon(
          onPressed: plugin == null
              ? null
              : () => _captchaFlow.start(plugin, _lastKeyword),
          icon: const Icon(Icons.verified_outlined, size: 18),
          label: const Text('验证'),
        ),
      ],
    );
  }

  Widget _buildStatusBar(ThemeData theme) {
    final successCount = _statusByRule.values
        .where((s) => s == MediaSearchStatus.success)
        .length;
    final totalRules = _statusByRule.length;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Text(
            '$successCount/$totalRules 个来源已响应 · ${_results.length} 条结果',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
