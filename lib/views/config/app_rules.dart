import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/installed_apps.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/features.dart';
import 'package:fl_clash/features/ip_quality/labels.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/ip_quality.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/connection/connection_poller.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

const _appRuleItemHeight = 112.0;
const _customNodeOption = '';
const _pollOptions = [2, 5, 15, 30, 0];
const _maxHealthSamples = 10;

class _NodeHealth {
  const _NodeHealth({
    required this.latestDelayMs,
    required this.successRate,
    required this.jitterMs,
    required this.samples,
  });

  final int? latestDelayMs;
  final double successRate;
  final int jitterMs;
  final int samples;
}

class _NodeHealthTracker {
  final _samples = <String, List<int>>{};

  void record(String target, int delayMs) {
    final list = _samples.putIfAbsent(target, () => <int>[]);
    list.add(delayMs);
    if (list.length > _maxHealthSamples) {
      list.removeAt(0);
    }
  }

  _NodeHealth? healthOf(String target) {
    final list = _samples[target];
    if (list == null || list.isEmpty) {
      return null;
    }
    final valid = [for (final d in list) if (d > 0) d];
    final rate = valid.length / list.length;
    var jitter = 0;
    if (valid.length >= 2) {
      var minVal = valid.first;
      var maxVal = valid.first;
      for (final d in valid) {
        if (d < minVal) minVal = d;
        if (d > maxVal) maxVal = d;
      }
      jitter = maxVal - minVal;
    }
    final latest = list.last;
    return _NodeHealth(
      latestDelayMs: latest > 0 ? latest : null,
      successRate: rate,
      jitterMs: jitter,
      samples: list.length,
    );
  }
}

int? _chainHopDelayMs(int? firstHopMs, int? totalChainMs) {
  if (totalChainMs == null || totalChainMs <= 0) {
    return null;
  }
  if (firstHopMs == null || firstHopMs <= 0) {
    return totalChainMs;
  }
  final diff = totalChainMs - firstHopMs;
  return diff > 0 ? diff : 1;
}

Color _delayTone(BuildContext context, int? delayMs) {
  final colorScheme = context.colorScheme;
  if (delayMs == null || delayMs <= 0) {
    return colorScheme.error;
  }
  if (delayMs <= 150) {
    return colorScheme.success;
  }
  if (delayMs <= 350) {
    return colorScheme.primary;
  }
  return colorScheme.warning;
}

typedef _AppLiveSpeed = ({int downloadSpeed, int uploadSpeed, int connections});

class AppRulesView extends ConsumerStatefulWidget {
  const AppRulesView({super.key});

  @override
  ConsumerState<AppRulesView> createState() => _AppRulesViewState();
}

class _AppRulesViewState extends ConsumerState<AppRulesView> {
  var _query = SearchQuery('');
  final _searchTexts = Expando<String>();
  final _poller = ConnectionPoller();
  final _healthTracker = _NodeHealthTracker();
  final _watchedTargets = <String>{};
  late final OutboundIpProbe _ipProbe;
  Timer? _speedTimer;
  Timer? _healthTimer;
  int _pollSeconds = 5;
  bool _probingHealth = false;

  @override
  void initState() {
    super.initState();
    _ipProbe = ref.read(outboundIpProbeProvider.notifier);
    unawaited(_initPolling());
  }

  Future<void> _initPolling() async {
    final saved = await preferences.getAppRulePollSeconds();
    if (!mounted) {
      return;
    }
    setState(() {
      _pollSeconds = _pollOptions.contains(saved) ? saved : 5;
    });
    _syncWatchedTargets(ref.read(appRulesProvider));
    _restartTimers();
    unawaited(_pollSpeedOnce());
    unawaited(_probeNodesHealth());
  }

  @override
  void dispose() {
    _speedTimer?.cancel();
    _healthTimer?.cancel();
    for (final target in _watchedTargets) {
      _ipProbe.unwatch(target);
    }
    _watchedTargets.clear();
    super.dispose();
  }

  void _syncWatchedTargets(List<AppRule> rules) {
    final nextTargets = <String>{
      for (final rule in rules)
        if (_isProbeableTarget(rule.effectiveTarget)) rule.effectiveTarget,
    };
    final toRemove = _watchedTargets.difference(nextTargets);
    final toAdd = nextTargets.difference(_watchedTargets);
    for (final target in toRemove) {
      _ipProbe.unwatch(target);
    }
    for (final target in toAdd) {
      _ipProbe.watch(target);
    }
    _watchedTargets
      ..clear()
      ..addAll(nextTargets);
  }

  static bool _isProbeableTarget(String target) {
    final upper = target.trim().toUpperCase();
    return upper.isNotEmpty &&
        upper != 'REJECT' &&
        upper != 'REJECT-DROP' &&
        upper != 'PASS';
  }

  void _restartTimers() {
    _speedTimer?.cancel();
    _healthTimer?.cancel();
    if (_pollSeconds <= 0) {
      return;
    }
    _speedTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_pollSpeedOnce()),
    );
    _healthTimer = Timer.periodic(
      Duration(seconds: _pollSeconds),
      (_) => unawaited(_probeNodesHealth()),
    );
  }

  Future<void> _setPollSeconds(int seconds) async {
    setState(() {
      _pollSeconds = seconds;
    });
    await preferences.saveAppRulePollSeconds(seconds);
    _restartTimers();
    if (seconds > 0) {
      unawaited(_pollSpeedOnce());
      unawaited(_probeNodesHealth());
    }
  }

  Future<void> _pollSpeedOnce() async {
    if (!mounted) {
      return;
    }
    await _poller.read(ref, reader: null, mounted: () => mounted);
  }

  Future<void> _probeNodesHealth({bool refreshIp = false}) async {
    if (_probingHealth || !mounted) {
      return;
    }
    if (ref.read(coreStatusProvider) != CoreStatus.connected) {
      return;
    }
    final rules = ref.read(appRulesProvider);
    final ipTargets = <String>{};
    final delayTargets = <String>{};
    for (final rule in rules) {
      final effective = rule.effectiveTarget;
      if (_isProbeableTarget(effective)) {
        ipTargets.add(effective);
        delayTargets.add(effective);
      }
      if (rule.hasValidChain && _isProbeableTarget(rule.target)) {
        delayTargets.add(rule.target.trim());
      }
    }
    if (delayTargets.isEmpty) {
      return;
    }
    _probingHealth = true;
    try {
      if (refreshIp && ipTargets.isNotEmpty) {
        _ipProbe.refresh(ipTargets);
      }
      final testUrl = ref.read(patchClashConfigProvider).testUrl;
      final core = ref.read(coreHandlerProvider);
      await Future.wait([
        for (final target in delayTargets)
          _probeSingleDelay(core, target, testUrl),
      ]);
      if (mounted) {
        setState(() {});
      }
    } finally {
      _probingHealth = false;
    }
  }

  Future<void> _probeSingleDelay(
    CoreController core,
    String target,
    String testUrl,
  ) async {
    try {
      final delay = await core.testDelay(
        TestDelayParams(
          proxyName: target,
          testUrl: testUrl,
          timeout: 5000,
        ),
      );
      _healthTracker.record(target, delay.value ?? -1);
    } catch (_) {
      _healthTracker.record(target, -1);
    }
  }

  _AppLiveSpeed _speedForRule(AppRule rule, List<TrackerInfo> connections) {
    final targetProc = rule.process.trim().toLowerCase();
    if (targetProc.isEmpty) {
      return (downloadSpeed: 0, uploadSpeed: 0, connections: 0);
    }
    var down = 0;
    var up = 0;
    var count = 0;
    for (final conn in connections) {
      if (conn.closedAt != null) {
        continue;
      }
      final proc = conn.metadata.process.trim().toLowerCase();
      final procPath = conn.metadata.processPath.trim().toLowerCase();
      final matched = rule.matchType == AppRuleMatchType.processPath
          ? procPath == targetProc
          : proc == targetProc ||
              (procPath.isNotEmpty && p.basename(procPath) == targetProc);
      if (!matched) {
        continue;
      }
      down += conn.downloadSpeed ?? 0;
      up += conn.uploadSpeed ?? 0;
      count++;
    }
    return (downloadSpeed: down, uploadSpeed: up, connections: count);
  }

  List<AppRule> _visibleRules(List<AppRule> rules) {
    return rules
        .whereMatches(_query, (rule) => rule.searchFields, texts: _searchTexts)
        .toList();
  }

  void _handleSearch(String query) {
    setState(() {
      _query = SearchQuery(query);
    });
  }

  Future<void> _handleAddOrUpdate([AppRule? rule]) async {
    final res = await BaseNavigator.push<AppRule>(
      context,
      _AppRuleForm(rule: rule),
    );
    if (res == null || !mounted) {
      return;
    }
    ref.read(appRulesProvider.notifier).put(res);
  }

  Future<void> _handleDelete(AppRule rule) async {
    final appLocalizations = context.appLocalizations;
    final confirmed = await dialogs.showMessage(
      title: appLocalizations.tip,
      message: TextSpan(
        text: appLocalizations.deleteTip(rule.displayName),
      ),
      destructive: true,
      confirmText: appLocalizations.delete,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    ref.read(appRulesProvider.notifier).delete(rule.id);
  }

  String _pollLabel(BuildContext context, int seconds) {
    final appLocalizations = context.appLocalizations;
    return switch (seconds) {
      2 => appLocalizations.polling2s,
      5 => appLocalizations.polling5s,
      15 => appLocalizations.polling15s,
      30 => appLocalizations.polling30s,
      _ => appLocalizations.pollingOff,
    };
  }

  EdgeInsets _listPadding(BuildContext context) => EdgeInsets.fromLTRB(
    16,
    context.contentTopPadding,
    16,
    16 + context.bottomInset,
  );

  Widget _buildRuleItem(
    List<AppRule> rules,
    int index,
    List<TrackerInfo> connections,
  ) {
    final rule = rules[index];
    final speed = _speedForRule(rule, connections);
    final health = _healthTracker.healthOf(rule.effectiveTarget);
    final firstHopHealth = rule.hasValidChain
        ? _healthTracker.healthOf(rule.target.trim())
        : null;
    return ItemPositionProvider(
      key: ObjectKey(rule),
      position: ItemPosition.get(index, rules.length),
      child: _AppRuleItem(
        rule: rule,
        speed: speed,
        health: health,
        firstHopHealth: firstHopHealth,
        onToggle: (value) =>
            ref.read(appRulesProvider.notifier).setEnabled(rule.id, value),
        onEdit: () => _handleAddOrUpdate(rule),
        onDelete: () => _handleDelete(rule),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final allRules = ref.watch(appRulesProvider);
    _syncWatchedTargets(allRules);
    final connections = ref.watch(requestsProvider).list;
    final rules = _visibleRules(allRules);
    final isSearching = _query.isNotEmpty;
    return Scaffold(
      title: appLocalizations.appRules,
      searchState: AppBarSearchState(onSearch: _handleSearch),
      actions: [
        IconButton(
          tooltip: appLocalizations.add,
          onPressed: _handleAddOrUpdate,
          icon: const GlyphIcon(AppGlyphs.addCircle),
        ),
      ],
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: appLocalizations.update,
          onPressed: () {
            unawaited(_pollSpeedOnce());
            unawaited(_probeNodesHealth(refreshIp: true));
          },
        ),
      ],
      menuItems: [
        for (final seconds in _pollOptions)
          PopupMenuItem(
            glyph: AppGlyphs.clock,
            label: _pollLabel(context, seconds),
            checked: _pollSeconds == seconds,
            section: seconds == _pollOptions.first
                ? PopupMenuSection(title: appLocalizations.pollingPolicy)
                : null,
            onPressed: () => unawaited(_setPollSeconds(seconds)),
          ),
      ],
      body: NullStatusSwitcher(
        isEmpty: rules.isEmpty,
        isSearching: isSearching,
        nullStatus: NullStatus(
          label: appLocalizations.nullTip(appLocalizations.appRules),
          description: appLocalizations.appRuleDesc,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => isSearching
              ? PrismListView(
                  padding: _listPadding(context),
                  itemBuilder: (_, index) =>
                      _buildRuleItem(rules, index, connections),
                  itemExtent: _appRuleItemHeight,
                  itemCount: rules.length,
                )
              : PrismReorderableListView(
                  padding: _listPadding(context),
                  itemBuilder: (_, index) => ReorderDragStartListener(
                    key: ObjectKey(rules[index]),
                    index: index,
                    child: _buildRuleItem(rules, index, connections),
                  ),
                  proxyDecorator: (child, index, animation) =>
                      commonProxyDecorator(
                        _buildRuleItem(rules, index, connections),
                        index,
                        animation,
                      ),
                  itemExtent: _appRuleItemHeight,
                  itemCount: rules.length,
                  onReorderItem: (oldIndex, newIndex) => ref
                      .read(appRulesProvider.notifier)
                      .reorder(oldIndex, newIndex),
                ),
        ),
      ),
    );
  }
}

class _AppRuleItem extends ConsumerWidget {
  const _AppRuleItem({
    required this.rule,
    required this.speed,
    required this.health,
    required this.firstHopHealth,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  final AppRule rule;
  final _AppLiveSpeed speed;
  final _NodeHealth? health;
  final _NodeHealth? firstHopHealth;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  List<Widget> _buildLatencyAndStabilityChips(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final current = health;
    if (rule.hasValidChain) {
      final hop1Ms = firstHopHealth?.latestDelayMs;
      final totalMs = current?.latestDelayMs;
      final hop2Ms = _chainHopDelayMs(hop1Ms, totalMs);
      final hop1Color = hop1Ms == null
          ? (firstHopHealth == null
                ? colorScheme.onSurfaceVariant
                : colorScheme.error)
          : _delayTone(context, hop1Ms);
      final hop2Color = hop2Ms == null
          ? (current == null ? colorScheme.onSurfaceVariant : colorScheme.error)
          : _delayTone(context, hop2Ms);
      final hop1Label = hop1Ms != null
          ? '${appLocalizations.firstHopDelay} ${hop1Ms}ms'
          : firstHopHealth == null
          ? '${appLocalizations.firstHopDelay} --'
          : '${appLocalizations.firstHopDelay} ${appLocalizations.timeout}';
      final hop2Label = hop2Ms != null
          ? '${appLocalizations.chainHopDelay} ${hop2Ms}ms'
          : current == null
          ? '${appLocalizations.chainHopDelay} --'
          : '${appLocalizations.chainHopDelay} ${appLocalizations.timeout}';
      return [
        TonalChip(
          label: hop1Label,
          color: hop1Color.opacity15,
          foregroundColor: hop1Color,
        ),
        TonalChip(
          label: hop2Label,
          color: hop2Color.opacity15,
          foregroundColor: hop2Color,
        ),
        if (current != null) _buildStabilityOnlyChip(context, current),
      ];
    }
    if (current == null) {
      return [
        TonalChip(
          label: '-- ms',
          color: colorScheme.onSurfaceVariant.opacity15,
          foregroundColor: colorScheme.onSurfaceVariant,
        ),
      ];
    }
    final pct = (current.successRate * 100).round();
    final delayText = current.latestDelayMs != null
        ? '${current.latestDelayMs}ms'
        : appLocalizations.timeout;
    final (statusLabel, color) = current.latestDelayMs == null || pct == 0
        ? (appLocalizations.timeout, colorScheme.error)
        : current.successRate >= 0.9 && current.jitterMs <= 120
        ? ('${appLocalizations.stabilityStable} $pct%', colorScheme.success)
        : current.successRate >= 0.7
        ? ('${appLocalizations.stabilityGood} $pct%', colorScheme.primary)
        : ('${appLocalizations.stabilityUnstable} $pct%', colorScheme.warning);
    final label = current.latestDelayMs == null
        ? statusLabel
        : '$delayText · $statusLabel';
    return [
      TonalChip(
        label: label,
        color: color.opacity15,
        foregroundColor: color,
      ),
    ];
  }

  Widget _buildStabilityOnlyChip(BuildContext context, _NodeHealth current) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final pct = (current.successRate * 100).round();
    final (label, color) = current.latestDelayMs == null || pct == 0
        ? (appLocalizations.timeout, colorScheme.error)
        : current.successRate >= 0.9 && current.jitterMs <= 120
        ? ('${appLocalizations.stabilityStable} $pct%', colorScheme.success)
        : current.successRate >= 0.7
        ? ('${appLocalizations.stabilityGood} $pct%', colorScheme.primary)
        : ('${appLocalizations.stabilityUnstable} $pct%', colorScheme.warning);
    return TonalChip(
      label: label,
      color: color.opacity15,
      foregroundColor: color,
    );
  }

  Widget _buildIpQualityChip(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final target = rule.effectiveTarget;
    final probeEntry = ref.watch(
      outboundIpProbeProvider.select((state) => state.entryOf(target)),
    );
    final ipInfo = probeEntry.value;
    if (ipInfo == null) {
      final failed = probeEntry.phase == ProbePhase.failed;
      return TonalChip(
        label: failed ? 'IP --' : appLocalizations.ipChecking,
        color: colorScheme.onSurfaceVariant.opacity15,
        foregroundColor: colorScheme.onSurfaceVariant,
      );
    }
    final qualityState = ref.watch(ipQualityProvider(ipInfo.ip));
    final quality = qualityState.value;
    if (quality == null) {
      return GestureDetector(
        onTap: () => unawaited(showIpQualitySheet(context, ip: ipInfo.ip)),
        child: TonalChip(
          label: qualityState.isLoading
              ? appLocalizations.ipChecking
              : ipInfo.ip,
          color: colorScheme.onSurfaceVariant.opacity15,
          foregroundColor: colorScheme.onSurfaceVariant,
        ),
      );
    }
    final level = quality.level;
    final (label, color) = switch (level) {
      IpQualityLevel.good => (
        '${appLocalizations.ipClean} · ${quality.type.label(context)}',
        colorScheme.success,
      ),
      IpQualityLevel.normal => (
        '${appLocalizations.ipNormal} · ${quality.type.label(context)}',
        colorScheme.primary,
      ),
      IpQualityLevel.risky => (
        appLocalizations.ipRisky,
        colorScheme.error,
      ),
    };
    return GestureDetector(
      onTap: () => unawaited(showIpQualitySheet(context, ip: ipInfo.ip)),
      child: TonalChip(
        label: label,
        color: color.opacity15,
        foregroundColor: color,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final effectiveTarget = rule.effectiveTarget;
    final isDirect = effectiveTarget.toUpperCase() == RuleTarget.DIRECT.value;
    final chipColor = isDirect ? colorScheme.success : colorScheme.primary;
    final speedText =
        '↓ ${speed.downloadSpeed.shortTraffic.show}/s  ↑ ${speed.uploadSpeed.shortTraffic.show}/s';
    return ContextMenuRegion(
      menuItems: [
        PopupMenuItem(
          glyph: AppGlyphs.edit,
          label: appLocalizations.edit,
          onPressed: onEdit,
        ),
        PopupMenuItem(
          danger: true,
          glyph: AppGlyphs.delete,
          label: appLocalizations.delete,
          onPressed: onDelete,
        ),
      ],
      child: DecorationListItem(
        contentPadding: EdgeInsetsDirectional.only(
          start: context.listInsets.leading,
          end: context.listInsets.trailing - Switch.edgeInset,
        ),
        leading: PackageIcon(packageName: rule.iconId, size: 44),
        title: Row(
          children: [
            Expanded(
              child: Text(
                rule.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.body.of(context, emphasized: true),
              ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: TonalChip(
                label: rule.effectiveTargetLabel,
                color: chipColor.opacity15,
                foregroundColor: chipColor,
              ),
            ),
          ],
        ),
        subtitle: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 2),
            Row(
              children: [
                Flexible(
                  child: TooltipText(
                    text: Text(
                      rule.process,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.listCaptionStyle.toJetBrainsMono,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  speedText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.listCaptionStyle.toJetBrainsMono.copyWith(
                    color: speed.connections > 0
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 6,
                children: [
                  ..._buildLatencyAndStabilityChips(context),
                  _buildIpQualityChip(context, ref),
                ],
              ),
            ),
          ],
        ),
        trailing: Switch(value: rule.enabled, onChanged: onToggle),
        onPressed: onEdit,
      ),
    );
  }
}

enum _AppRuleField { process, customNode, chainServer }

typedef _RecentApp = ({
  String label,
  String process,
  String processPath,
});

class _AppRuleForm extends ConsumerStatefulWidget {
  const _AppRuleForm({this.rule});

  final AppRule? rule;

  @override
  ConsumerState<_AppRuleForm> createState() => _AppRuleFormState();
}

class _AppRuleFormState extends ConsumerState<_AppRuleForm> {
  late final TextEditingController _nameController;
  late final TextEditingController _processController;
  late final TextEditingController _customNodeController;
  late final TextEditingController _chainServerController;
  late final TextEditingController _chainUsernameController;
  late final TextEditingController _chainPasswordController;
  late AppRuleMatchType _matchType;
  late String _target;
  late String _iconPath;
  late bool _enabled;
  late bool _chainEnabled;
  late String _chainType;
  bool _attempted = false;
  bool _testingBase = false;
  int? _baseTestDelayMs;
  bool _baseTestFailed = false;
  bool _testingChain = false;
  int? _chainHopTestDelayMs;
  bool _chainTestFailed = false;
  String? _chainTestNotice;

  @override
  void initState() {
    super.initState();
    final rule = widget.rule;
    final options = _collectNodeOptions(ref.read(groupsProvider));
    final initialTarget =
        rule?.target ?? _defaultTarget(ref.read(groupsProvider));
    final isKnown = options.all.contains(initialTarget);
    _nameController = TextEditingController(text: rule?.name ?? '');
    _processController = TextEditingController(text: rule?.process ?? '');
    _customNodeController = TextEditingController(
      text: isKnown ? '' : initialTarget,
    );
    _chainServerController = TextEditingController(
      text: rule?.chainServer ?? '',
    );
    _chainUsernameController = TextEditingController(
      text: rule?.chainUsername ?? '',
    );
    _chainPasswordController = TextEditingController(
      text: rule?.chainPassword ?? '',
    );
    _matchType = rule?.matchType ?? AppRuleMatchType.processName;
    _target = isKnown ? initialTarget : _customNodeOption;
    _iconPath = rule?.iconPath ?? '';
    _enabled = rule?.enabled ?? true;
    _chainEnabled = rule?.chainEnabled ?? false;
    _chainType = rule?.chainType == 'http' ? 'http' : 'socks5';
  }

  @override
  void dispose() {
    _nameController.dispose();
    _processController.dispose();
    _customNodeController.dispose();
    _chainServerController.dispose();
    _chainUsernameController.dispose();
    _chainPasswordController.dispose();
    super.dispose();
  }

  String get _resolvedBaseTarget => _target == _customNodeOption
      ? _customNodeController.text.trim()
      : _target;

  bool get _chainConfigMatchesSaved {
    final saved = widget.rule;
    if (saved == null || !saved.hasValidChain) {
      return false;
    }
    return saved.target.trim() == _resolvedBaseTarget &&
        saved.chainType == _chainType &&
        saved.chainServer.trim() == _chainServerController.text.trim() &&
        saved.chainUsername.trim() == _chainUsernameController.text.trim() &&
        saved.chainPassword.trim() == _chainPasswordController.text.trim();
  }

  Future<void> _handleTestBaseNode() async {
    final target = _resolvedBaseTarget;
    if (target.isEmpty || _testingBase) {
      return;
    }
    setState(() {
      _testingBase = true;
      _baseTestFailed = false;
      _baseTestDelayMs = null;
    });
    try {
      final testUrl = ref.read(patchClashConfigProvider).testUrl;
      final delay = await ref
          .read(coreHandlerProvider)
          .testDelay(
            TestDelayParams(
              proxyName: target,
              testUrl: testUrl,
              timeout: 5000,
            ),
          );
      if (!mounted) {
        return;
      }
      final value = delay.value ?? -1;
      setState(() {
        _baseTestDelayMs = value > 0 ? value : null;
        _baseTestFailed = value <= 0;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _baseTestDelayMs = null;
          _baseTestFailed = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _testingBase = false;
        });
      }
    }
  }

  Future<void> _handleTestChainNode() async {
    if (_testingChain) {
      return;
    }
    final appLocalizations = context.appLocalizations;
    if (parseAppChainServer(_chainServerController.text) == null) {
      setState(() {
        _attempted = true;
        _chainTestNotice = appLocalizations.invalidHostPort;
      });
      return;
    }
    final saved = widget.rule;
    if (saved == null || !_chainConfigMatchesSaved) {
      setState(() {
        _chainHopTestDelayMs = null;
        _chainTestFailed = false;
        _chainTestNotice = appLocalizations.saveBeforeChainTest;
      });
      return;
    }
    setState(() {
      _testingChain = true;
      _chainTestFailed = false;
      _chainHopTestDelayMs = null;
      _chainTestNotice = null;
    });
    try {
      final testUrl = ref.read(patchClashConfigProvider).testUrl;
      final core = ref.read(coreHandlerProvider);
      final baseTarget = _resolvedBaseTarget;
      final results = await Future.wait([
        core.testDelay(
          TestDelayParams(
            proxyName: baseTarget,
            testUrl: testUrl,
            timeout: 5000,
          ),
        ),
        core.testDelay(
          TestDelayParams(
            proxyName: saved.chainProxyName,
            testUrl: testUrl,
            timeout: 5000,
          ),
        ),
      ]);
      if (!mounted) {
        return;
      }
      final hop1 = results[0].value ?? -1;
      final total = results[1].value ?? -1;
      final hop2 = _chainHopDelayMs(
        hop1 > 0 ? hop1 : null,
        total > 0 ? total : null,
      );
      setState(() {
        if (hop1 > 0) {
          _baseTestDelayMs = hop1;
          _baseTestFailed = false;
        }
        _chainHopTestDelayMs = hop2;
        _chainTestFailed = hop2 == null;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _chainHopTestDelayMs = null;
          _chainTestFailed = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _testingChain = false;
        });
      }
    }
  }

  static String _defaultTarget(List<Group> groups) {
    for (final group in groups) {
      if (group.name != GroupName.GLOBAL.name) {
        return group.name;
      }
    }
    if (groups.isNotEmpty) {
      return groups.first.name;
    }
    return RuleTarget.DIRECT.value;
  }

  static ({
    List<String> all,
    List<String> groups,
    List<String> nodes,
  })
  _collectNodeOptions(List<Group> groups) {
    final groupNames = <String>[];
    final seenGroups = <String>{RuleTarget.DIRECT.value};
    for (final group in groups) {
      if (seenGroups.add(group.name)) {
        groupNames.add(group.name);
      }
    }
    final nodeNames = <String>[];
    final seenNodes = <String>{...seenGroups, ...RuleTarget.ruleTargets};
    for (final group in groups) {
      for (final proxy in group.all) {
        if (seenNodes.add(proxy.name)) {
          nodeNames.add(proxy.name);
        }
      }
    }
    return (
      all: [
        RuleTarget.DIRECT.value,
        ...groupNames,
        ...nodeNames,
        _customNodeOption,
      ],
      groups: groupNames,
      nodes: nodeNames,
    );
  }

  List<_RecentApp> _recentApps() {
    final requests = ref.read(requestsProvider).list;
    final seen = <String>{};
    final result = <_RecentApp>[];
    for (final item in requests.reversed) {
      final process = item.metadata.process.trim();
      final processPath = item.metadata.processPath.trim();
      final key = process.isNotEmpty ? process : processPath;
      if (key.isEmpty || !seen.add(key)) {
        continue;
      }
      result.add((
        label: process.isNotEmpty ? process : processPath,
        process: process,
        processPath: processPath,
      ));
    }
    return result;
  }

  void _applyPickedPackage(Package picked) {
    if (!mounted) {
      return;
    }
    setState(() {
      _matchType = AppRuleMatchType.processName;
      _processController.text = picked.packageName;
      _iconPath = picked.packageName;
      _nameController.text = picked.label;
    });
  }

  void _applyPickedDesktopApp(DesktopInstalledApp picked) {
    if (!mounted) {
      return;
    }
    setState(() {
      _matchType = AppRuleMatchType.processName;
      _processController.text = picked.processName;
      _iconPath = picked.executablePath;
      _nameController.text = picked.name;
    });
  }

  void _applyPickedRecentApp(_RecentApp picked) {
    if (!mounted) {
      return;
    }
    setState(() {
      if (picked.process.isNotEmpty) {
        _matchType = AppRuleMatchType.processName;
        _processController.text = picked.process;
      } else {
        _matchType = AppRuleMatchType.processPath;
        _processController.text = picked.processPath;
      }
      _iconPath = picked.processPath.isNotEmpty
          ? picked.processPath
          : picked.process;
      _nameController.text = picked.label;
    });
  }

  Future<void> _pickInstalledApp() async {
    if (system.isAndroid) {
      final picked = await BaseNavigator.push<Package>(
        context,
        _InstalledAppPickerSheet(onSelected: _applyPickedPackage),
      );
      if (picked != null) {
        _applyPickedPackage(picked);
      }
      return;
    }
    final picked = await BaseNavigator.push<DesktopInstalledApp>(
      context,
      _DesktopInstalledAppPickerSheet(onSelected: _applyPickedDesktopApp),
    );
    if (picked != null) {
      _applyPickedDesktopApp(picked);
    }
  }

  Future<void> _browseLocalApp() async {
    final file = await FilePicker.pickFile(
      type: system.isWindows ? FileType.custom : FileType.any,
      allowedExtensions: system.isWindows ? const ['exe'] : null,
    );
    final filePath = file?.path;
    if (filePath == null || filePath.isEmpty || !mounted) {
      return;
    }
    setState(() {
      _matchType = AppRuleMatchType.processName;
      _processController.text = p.basename(filePath);
      _iconPath = filePath;
      _nameController.text = p.basenameWithoutExtension(filePath);
    });
  }

  Future<void> _pickRecentApp(List<_RecentApp> recentApps) async {
    final picked = await BaseNavigator.push<_RecentApp>(
      context,
      _RecentAppPickerSheet(
        apps: recentApps,
        onSelected: _applyPickedRecentApp,
      ),
    );
    if (picked != null) {
      _applyPickedRecentApp(picked);
    }
  }

  ({_AppRuleField field, String message})? _issue() {
    final appLocalizations = context.appLocalizations;
    if (_processController.text.trim().isEmpty) {
      return (
        field: _AppRuleField.process,
        message: appLocalizations.emptyTip(
          _matchType == AppRuleMatchType.processPath
              ? appLocalizations.processPath
              : appLocalizations.processName,
        ),
      );
    }
    if (_target == _customNodeOption &&
        _customNodeController.text.trim().isEmpty) {
      return (
        field: _AppRuleField.customNode,
        message: appLocalizations.emptyTip(appLocalizations.targetNode),
      );
    }
    if (_chainEnabled &&
        parseAppChainServer(_chainServerController.text) == null) {
      return (
        field: _AppRuleField.chainServer,
        message: appLocalizations.invalidHostPort,
      );
    }
    return null;
  }

  void _handleSubmit() {
    if (_issue() != null) {
      setState(() {
        _attempted = true;
      });
      return;
    }
    final resolvedTarget = _resolvedBaseTarget;
    final process = _processController.text.trim();
    final name = _nameController.text.trim();
    final existing = widget.rule;
    final chainServer = _chainServerController.text.trim();
    final chainUsername = _chainUsernameController.text.trim();
    final chainPassword = _chainPasswordController.text.trim();
    final next = existing == null
        ? AppRule.create(
            name: name,
            process: process,
            iconPath: _iconPath,
            matchType: _matchType,
            target: resolvedTarget,
            enabled: _enabled,
            chainEnabled: _chainEnabled,
            chainType: _chainType,
            chainServer: chainServer,
            chainUsername: chainUsername,
            chainPassword: chainPassword,
          )
        : existing.copyWith(
            name: name,
            process: process,
            iconPath: _iconPath,
            matchType: _matchType,
            target: resolvedTarget,
            enabled: _enabled,
            chainEnabled: _chainEnabled,
            chainType: _chainType,
            chainServer: chainServer,
            chainUsername: chainUsername,
            chainPassword: chainPassword,
          );
    Navigator.of(context).pop(next);
  }

  Widget _buildTestRow({
    required BuildContext context,
    required String title,
    required bool testing,
    required int? delayMs,
    required bool failed,
    required String? notice,
    required String prefix,
    required VoidCallback onTest,
  }) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    Widget? badge;
    if (testing) {
      badge = TonalChip(
        label: appLocalizations.testing,
        color: colorScheme.primary.opacity15,
        foregroundColor: colorScheme.primary,
      );
    } else if (notice != null) {
      badge = TonalChip(
        label: notice,
        color: colorScheme.warning.opacity15,
        foregroundColor: colorScheme.warning,
      );
    } else if (delayMs != null) {
      final tone = _delayTone(context, delayMs);
      badge = TonalChip(
        label: '$prefix ${delayMs}ms',
        color: tone.opacity15,
        foregroundColor: tone,
      );
    } else if (failed) {
      badge = TonalChip(
        label: appLocalizations.timeout,
        color: colorScheme.error.opacity15,
        foregroundColor: colorScheme.error,
      );
    }
    return FormRow(
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          ?badge,
          TonalButton(
            size: TonalButtonSize.compact,
            label: appLocalizations.testConnection,
            onPressed: testing ? null : onTest,
          ),
        ],
      ),
    );
  }

  int? _lookupDelay(
    String name,
    List<Group> groups,
    Map<String, Map<String, int?>> delayData,
    String defaultTestUrl,
  ) {
    if (name.isEmpty || RuleTarget.ruleTargets.contains(name)) {
      return null;
    }
    var resolved = name;
    String? groupTestUrl;
    final visited = <String>{};
    while (visited.add(resolved)) {
      final group = groups.getGroup(resolved);
      if (group == null) {
        break;
      }
      groupTestUrl ??= group.testUrl;
      final now = group.now;
      if (now == null || now.isEmpty) {
        break;
      }
      resolved = now;
    }
    final preferredUrl = (groupTestUrl != null && groupTestUrl.isNotEmpty)
        ? groupTestUrl
        : defaultTestUrl;
    final direct = delayData[preferredUrl]?[resolved] ??
        delayData[defaultTestUrl]?[resolved];
    if (direct != null) {
      return direct;
    }
    for (final bucket in delayData.values) {
      final value = bucket[resolved];
      if (value != null) {
        return value;
      }
    }
    return null;
  }

  String _formatTargetOption(
    BuildContext context,
    String value,
    List<Group> groups,
    Map<String, Map<String, int?>> delayData,
    String defaultTestUrl,
  ) {
    final appLocalizations = context.appLocalizations;
    if (value == _customNodeOption) {
      return appLocalizations.customNode;
    }
    final group = groups.getGroup(value);
    final delay = _lookupDelay(value, groups, delayData, defaultTestUrl);
    final base = (group?.now != null && group!.now!.isNotEmpty)
        ? '$value (${group.now})'
        : value;
    if (delay == null) {
      return base;
    }
    if (delay <= 0) {
      return '$base · ${appLocalizations.timeout}';
    }
    return '$base · ${delay}ms';
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final issue = _attempted ? _issue() : null;
    final groups = ref.watch(groupsProvider);
    final delayData = ref.watch(delayDataSourceProvider);
    final defaultTestUrl = ref.watch(
      patchClashConfigProvider.select((state) => state.testUrl),
    );
    final options = _collectNodeOptions(groups);
    final recentApps = _recentApps();
    final targetValue = options.all.contains(_target)
        ? _target
        : _customNodeOption;
    final sectionStarts = <String>{
      if (options.groups.isNotEmpty) options.groups.first,
      if (options.nodes.isNotEmpty) options.nodes.first,
      _customNodeOption,
    };
    return FormPage(
      title: widget.rule != null
          ? appLocalizations.editAppRule
          : appLocalizations.addAppRule,
      onSave: _handleSubmit,
      error: issue?.message,
      children: [
        generateSection(
          items: [
            if (_processController.text.trim().isNotEmpty)
              DecorationListItem(
                leading: PackageIcon(
                  packageName: _iconPath.trim().isNotEmpty
                      ? _iconPath.trim()
                      : _processController.text.trim(),
                  size: 44,
                ),
                title: Text(
                  _nameController.text.trim().isNotEmpty
                      ? _nameController.text.trim()
                      : _processController.text.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.body.of(context, emphasized: true),
                ),
                subtitle: Text(
                  _processController.text.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.listCaptionStyle.toJetBrainsMono,
                ),
                trailing: TonalChip(
                  label: _enabled
                      ? _resolvedBaseTarget
                      : RuleTarget.DIRECT.value,
                  color: (_enabled
                          ? context.colorScheme.primary
                          : context.colorScheme.success)
                      .opacity15,
                  foregroundColor: _enabled
                      ? context.colorScheme.primary
                      : context.colorScheme.success,
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TonalButton(
                    size: TonalButtonSize.compact,
                    glyph: AppGlyphs.appsList,
                    label: appLocalizations.selectFromInstalledApps,
                    onPressed: _pickInstalledApp,
                  ),
                  if (system.isDesktop)
                    TonalButton(
                      size: TonalButtonSize.compact,
                      glyph: AppGlyphs.profiles,
                      label: appLocalizations.browseLocalApp,
                      onPressed: _browseLocalApp,
                    ),
                  if (recentApps.isNotEmpty)
                    TonalButton(
                      size: TonalButtonSize.compact,
                      glyph: AppGlyphs.requests,
                      label: appLocalizations.selectFromRecentApps,
                      onPressed: () => _pickRecentApp(recentApps),
                    ),
                ],
              ),
            ),
          ],
        ),
        generateSection(
          title: appLocalizations.basicInfo,
          footer: appLocalizations.appRuleDesc,
          items: [
            FormRow(
              title: appLocalizations.enableAppRule,
              onPressed: () {
                setState(() {
                  _enabled = !_enabled;
                });
              },
              trailing: Switch(
                value: _enabled,
                onChanged: (value) {
                  setState(() {
                    _enabled = value;
                  });
                },
              ),
            ),
            ListItem<AppRuleMatchType>.options(
              title: Text(appLocalizations.matchType),
              options: AppRuleMatchType.values,
              value: _matchType,
              textBuilder: (type) => switch (type) {
                AppRuleMatchType.processName => appLocalizations.processName,
                AppRuleMatchType.processPath => appLocalizations.processPath,
              },
              onChanged: (value) {
                setState(() {
                  _matchType = value;
                });
              },
            ),
            FormRow(
              title: _matchType == AppRuleMatchType.processPath
                  ? appLocalizations.processPath
                  : appLocalizations.processName,
              invalid: issue?.field == _AppRuleField.process,
              trailing: FormRowTextField(
                controller: _processController,
                hintText: _matchType == AppRuleMatchType.processPath
                    ? appLocalizations.inputProcessPath
                    : appLocalizations.inputProcessName,
                autocorrect: false,
                inputFormatters: [
                  FilteringTextInputFormatter.singleLineFormatter,
                  FilteringTextInputFormatter.deny(','),
                  ...TextInputLimits.limit(TextInputLimits.rule),
                ],
                onChanged: (_) {
                  setState(() {});
                },
                onFieldSubmitted: (_) => _handleSubmit(),
              ),
            ),
            FormRow(
              title: appLocalizations.appName,
              trailing: FormRowTextField(
                controller: _nameController,
                hintText: appLocalizations.inputAppName,
                inputFormatters: TextInputLimits.limit(TextInputLimits.name),
                onChanged: (_) {
                  setState(() {});
                },
                onFieldSubmitted: (_) => _handleSubmit(),
              ),
            ),
            ListItem<String>.options(
              title: Text(appLocalizations.targetNode),
              options: options.all,
              value: targetValue,
              sectionStarts: sectionStarts,
              textBuilder: (value) => _formatTargetOption(
                context,
                value,
                groups,
                delayData,
                defaultTestUrl,
              ),
              onChanged: (value) {
                setState(() {
                  _target = value;
                  _baseTestDelayMs = null;
                  _baseTestFailed = false;
                  _chainHopTestDelayMs = null;
                  _chainTestNotice = null;
                });
              },
            ),
            if (targetValue == _customNodeOption)
              FormRow(
                title: appLocalizations.customNode,
                invalid: issue?.field == _AppRuleField.customNode,
                trailing: FormRowTextField(
                  controller: _customNodeController,
                  hintText: appLocalizations.inputNodeName,
                  autofocus: true,
                  autocorrect: false,
                  inputFormatters: [
                    FilteringTextInputFormatter.singleLineFormatter,
                    FilteringTextInputFormatter.deny(','),
                    ...TextInputLimits.limit(TextInputLimits.name),
                  ],
                  onChanged: (_) {
                    if (_attempted) {
                      setState(() {});
                    }
                  },
                  onFieldSubmitted: (_) => _handleSubmit(),
                ),
              ),
            _buildTestRow(
              context: context,
              title: appLocalizations.firstHopDelay,
              testing: _testingBase,
              delayMs: _baseTestDelayMs,
              failed: _baseTestFailed,
              notice: null,
              prefix: appLocalizations.firstHopDelay,
              onTest: () => unawaited(_handleTestBaseNode()),
            ),
          ],
        ),
        generateSection(
          title: appLocalizations.chainedProxy,
          footer: appLocalizations.chainedProxyDesc,
          items: [
            FormRow(
              title: appLocalizations.enableChainedProxy,
              onPressed: () {
                setState(() {
                  _chainEnabled = !_chainEnabled;
                });
              },
              trailing: Switch(
                value: _chainEnabled,
                onChanged: (value) {
                  setState(() {
                    _chainEnabled = value;
                  });
                },
              ),
            ),
            if (_chainEnabled) ...[
              ListItem<String>.options(
                title: Text(appLocalizations.proxyProtocol),
                options: const ['socks5', 'http'],
                value: _chainType,
                textBuilder: (value) => value.toUpperCase(),
                onChanged: (value) {
                  setState(() {
                    _chainType = value;
                    _chainHopTestDelayMs = null;
                    _chainTestNotice = null;
                  });
                },
              ),
              FormRow(
                title: appLocalizations.proxyHostPort,
                invalid: issue?.field == _AppRuleField.chainServer,
                trailing: FormRowTextField(
                  controller: _chainServerController,
                  hintText: appLocalizations.inputProxyHostPort,
                  autocorrect: false,
                  inputFormatters: [
                    FilteringTextInputFormatter.singleLineFormatter,
                    ...TextInputLimits.limit(TextInputLimits.rule),
                  ],
                  onChanged: (_) {
                    setState(() {
                      _chainHopTestDelayMs = null;
                      _chainTestNotice = null;
                    });
                  },
                  onFieldSubmitted: (_) => _handleSubmit(),
                ),
              ),
              FormRow(
                title: appLocalizations.proxyAccount,
                trailing: FormRowTextField(
                  controller: _chainUsernameController,
                  hintText: appLocalizations.optional,
                  autocorrect: false,
                  inputFormatters: [
                    FilteringTextInputFormatter.singleLineFormatter,
                    ...TextInputLimits.limit(TextInputLimits.name),
                  ],
                  onFieldSubmitted: (_) => _handleSubmit(),
                ),
              ),
              FormRow(
                title: appLocalizations.proxyPassword,
                trailing: FormRowTextField(
                  controller: _chainPasswordController,
                  hintText: appLocalizations.optional,
                  autocorrect: false,
                  inputFormatters: [
                    FilteringTextInputFormatter.singleLineFormatter,
                    ...TextInputLimits.limit(TextInputLimits.name),
                  ],
                  onFieldSubmitted: (_) => _handleSubmit(),
                ),
              ),
              _buildTestRow(
                context: context,
                title: appLocalizations.chainHopDelay,
                testing: _testingChain,
                delayMs: _chainHopTestDelayMs,
                failed: _chainTestFailed,
                notice: _chainTestNotice,
                prefix: appLocalizations.chainHopDelay,
                onTest: () => unawaited(_handleTestChainNode()),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _DesktopInstalledAppPickerSheet extends StatefulWidget {
  const _DesktopInstalledAppPickerSheet({required this.onSelected});

  final ValueChanged<DesktopInstalledApp> onSelected;

  @override
  State<_DesktopInstalledAppPickerSheet> createState() =>
      _DesktopInstalledAppPickerSheetState();
}

class _DesktopInstalledAppPickerSheetState
    extends State<_DesktopInstalledAppPickerSheet> {
  var _query = SearchQuery('');
  var _loading = true;
  var _apps = const <DesktopInstalledApp>[];

  @override
  void initState() {
    super.initState();
    unawaited(_loadApps());
  }

  Future<void> _loadApps({bool forceRefresh = false}) async {
    if (mounted) {
      setState(() {
        _loading = true;
      });
    }
    final apps = await DesktopInstalledApps.load(forceRefresh: forceRefresh);
    if (!mounted) {
      return;
    }
    setState(() {
      _apps = apps;
      _loading = false;
    });
  }

  void _selectApp(DesktopInstalledApp app) {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onSelected(app);
    Navigator.of(context).pop(app);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final apps = _apps
        .whereMatches(_query, (app) => app.searchFields)
        .toList();
    return Scaffold(
      title: appLocalizations.selectFromInstalledApps,
      searchState: AppBarSearchState(
        onSearch: (value) {
          setState(() {
            _query = SearchQuery(value);
          });
        },
      ),
      actions: [
        IconButton(
          tooltip: appLocalizations.update,
          onPressed: _loading ? null : () => _loadApps(forceRefresh: true),
          icon: const GlyphIcon(AppGlyphs.refresh),
        ),
      ],
      body: NullStatusSwitcher(
        isLoading: _loading,
        isEmpty: apps.isEmpty,
        isSearching: _query.isNotEmpty,
        nullStatus: NullStatus(
          label: appLocalizations.noData,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => PrismListView(
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding + 12,
              16,
              16 + context.bottomInset,
            ),
            itemExtent: 72,
            itemCount: apps.length,
            itemBuilder: (_, index) {
              final app = apps[index];
              return ItemPositionProvider(
                key: ValueKey(app.executablePath),
                position: ItemPosition.get(index, apps.length),
                child: DecorationListItem(
                  leading: PackageIcon(
                    packageName: app.executablePath,
                    size: 44,
                  ),
                  title: Text(
                    app.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    app.processName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.listCaptionStyle.toJetBrainsMono,
                  ),
                  trailing: const GlyphIcon(AppGlyphs.chevronForward),
                  onPressed: () => _selectApp(app),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _InstalledAppPickerSheet extends ConsumerStatefulWidget {
  const _InstalledAppPickerSheet({required this.onSelected});

  final ValueChanged<Package> onSelected;

  @override
  ConsumerState<_InstalledAppPickerSheet> createState() =>
      _InstalledAppPickerSheetState();
}

class _InstalledAppPickerSheetState
    extends ConsumerState<_InstalledAppPickerSheet> {
  var _query = SearchQuery('');
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (ref.read(packagesProvider).isEmpty) {
      _loading = true;
      unawaited(_loadPackages());
    }
  }

  Future<void> _loadPackages() async {
    try {
      await ref.read(systemActionProvider.notifier).getPackages();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _loading = false;
      });
    }
  }

  void _selectPackage(Package package) {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onSelected(package);
    Navigator.of(context).pop(package);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final packages = ref
        .watch(packagesProvider)
        .whereMatches(_query, (pkg) => [pkg.label, pkg.packageName])
        .toList();
    return Scaffold(
      title: appLocalizations.selectFromInstalledApps,
      searchState: AppBarSearchState(
        onSearch: (value) {
          setState(() {
            _query = SearchQuery(value);
          });
        },
      ),
      body: NullStatusSwitcher(
        isLoading: _loading,
        isEmpty: packages.isEmpty,
        isSearching: _query.isNotEmpty,
        nullStatus: NullStatus(
          label: appLocalizations.noData,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => PrismListView(
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding + 12,
              16,
              16 + context.bottomInset,
            ),
            itemExtent: 72,
            itemCount: packages.length,
            itemBuilder: (_, index) {
              final package = packages[index];
              return ItemPositionProvider(
                key: ValueKey(package.packageName),
                position: ItemPosition.get(index, packages.length),
                child: DecorationListItem(
                  leading: PackageIcon(
                    packageName: package.packageName,
                    size: 44,
                  ),
                  title: Text(
                    package.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    package.packageName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.listCaptionStyle.toJetBrainsMono,
                  ),
                  trailing: const GlyphIcon(AppGlyphs.chevronForward),
                  onPressed: () => _selectPackage(package),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RecentAppPickerSheet extends StatefulWidget {
  const _RecentAppPickerSheet({
    required this.apps,
    required this.onSelected,
  });

  final List<_RecentApp> apps;
  final ValueChanged<_RecentApp> onSelected;

  @override
  State<_RecentAppPickerSheet> createState() => _RecentAppPickerSheetState();
}

class _RecentAppPickerSheetState extends State<_RecentAppPickerSheet> {
  var _query = SearchQuery('');

  void _selectRecent(_RecentApp app) {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onSelected(app);
    Navigator.of(context).pop(app);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final apps = widget.apps
        .whereMatches(_query, (app) => [app.label, app.process, app.processPath])
        .toList();
    return Scaffold(
      title: appLocalizations.selectFromRecentApps,
      searchState: AppBarSearchState(
        onSearch: (value) {
          setState(() {
            _query = SearchQuery(value);
          });
        },
      ),
      body: NullStatusSwitcher(
        isEmpty: apps.isEmpty,
        isSearching: _query.isNotEmpty,
        nullStatus: NullStatus(
          label: appLocalizations.noData,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => PrismListView(
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding + 12,
              16,
              16 + context.bottomInset,
            ),
            itemExtent: 72,
            itemCount: apps.length,
            itemBuilder: (_, index) {
              final app = apps[index];
              final iconId = app.processPath.isNotEmpty
                  ? app.processPath
                  : app.process;
              return ItemPositionProvider(
                key: ValueKey(iconId),
                position: ItemPosition.get(index, apps.length),
                child: DecorationListItem(
                  leading: PackageIcon(packageName: iconId, size: 44),
                  title: Text(
                    app.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: app.processPath.isNotEmpty
                      ? Text(
                          app.processPath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listCaptionStyle.toJetBrainsMono,
                        )
                      : null,
                  trailing: const GlyphIcon(AppGlyphs.chevronForward),
                  onPressed: () => _selectRecent(app),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
