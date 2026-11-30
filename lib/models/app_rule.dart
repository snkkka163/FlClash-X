import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';

import 'clash_config.dart';

enum AppRuleMatchType {
  processName,
  processPath;

  RuleAction get ruleAction => switch (this) {
    AppRuleMatchType.processName => RuleAction.PROCESS_NAME,
    AppRuleMatchType.processPath => RuleAction.PROCESS_PATH,
  };

  static AppRuleMatchType parse(Object? value) {
    if (value == AppRuleMatchType.processPath.name) {
      return AppRuleMatchType.processPath;
    }
    return AppRuleMatchType.processName;
  }
}

class AppRule {
  final int id;
  final String name;
  final String process;
  final String iconPath;
  final AppRuleMatchType matchType;
  final String target;
  final bool enabled;

  const AppRule({
    required this.id,
    this.name = '',
    required this.process,
    this.iconPath = '',
    this.matchType = AppRuleMatchType.processName,
    required this.target,
    this.enabled = true,
  });

  factory AppRule.create({
    String name = '',
    required String process,
    String iconPath = '',
    AppRuleMatchType matchType = AppRuleMatchType.processName,
    required String target,
    bool enabled = true,
  }) {
    return AppRule(
      id: snowflake.id,
      name: name,
      process: process,
      iconPath: iconPath,
      matchType: matchType,
      target: target,
      enabled: enabled,
    );
  }

  String get displayName {
    final trimmed = name.trim();
    return trimmed.isNotEmpty ? trimmed : process.trim();
  }

  String get iconId {
    final trimmed = iconPath.trim();
    return trimmed.isNotEmpty ? trimmed : process.trim();
  }

  String get effectiveTarget {
    if (!enabled) {
      return RuleTarget.DIRECT.value;
    }
    final trimmed = target.trim();
    return trimmed.isEmpty ? RuleTarget.DIRECT.value : trimmed;
  }

  List<String> get searchFields => [
    displayName,
    process,
    target,
    effectiveTarget,
  ];

  Rule toClashRule() {
    final resolvedTarget = effectiveTarget;
    final isBuiltIn = RuleTarget.ruleTargets.contains(resolvedTarget);
    return Rule(
      id: id,
      ruleAction: matchType.ruleAction,
      content: process.trim(),
      ruleTarget: resolvedTarget,
      customExit: !isBuiltIn,
    );
  }

  AppRule copyWith({
    int? id,
    String? name,
    String? process,
    String? iconPath,
    AppRuleMatchType? matchType,
    String? target,
    bool? enabled,
  }) {
    return AppRule(
      id: id ?? this.id,
      name: name ?? this.name,
      process: process ?? this.process,
      iconPath: iconPath ?? this.iconPath,
      matchType: matchType ?? this.matchType,
      target: target ?? this.target,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'process': process,
    'iconPath': iconPath,
    'matchType': matchType.name,
    'target': target,
    'enabled': enabled,
  };

  factory AppRule.fromJson(Map<String, Object?> json) {
    final rawId = json['id'];
    final id = rawId is int ? rawId : snowflake.id;
    return AppRule(
      id: id,
      name: (json['name'] as String?) ?? '',
      process: (json['process'] as String?) ?? '',
      iconPath: (json['iconPath'] as String?) ?? '',
      matchType: AppRuleMatchType.parse(json['matchType']),
      target: (json['target'] as String?) ?? RuleTarget.DIRECT.value,
      enabled: (json['enabled'] as bool?) ?? true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppRule &&
        other.id == id &&
        other.name == name &&
        other.process == process &&
        other.iconPath == iconPath &&
        other.matchType == matchType &&
        other.target == target &&
        other.enabled == enabled;
  }

  @override
  int get hashCode =>
      Object.hash(id, name, process, iconPath, matchType, target, enabled);
}
