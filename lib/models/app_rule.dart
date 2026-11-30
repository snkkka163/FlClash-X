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

({String host, int port})? parseAppChainServer(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  String host;
  String portRaw;
  if (trimmed.startsWith('[')) {
    final end = trimmed.indexOf(']:');
    if (end <= 1) {
      return null;
    }
    host = trimmed.substring(1, end).trim();
    portRaw = trimmed.substring(end + 2).trim();
  } else {
    final sep = trimmed.lastIndexOf(':');
    if (sep <= 0 || sep == trimmed.length - 1) {
      return null;
    }
    host = trimmed.substring(0, sep).trim();
    portRaw = trimmed.substring(sep + 1).trim();
  }
  final port = int.tryParse(portRaw);
  if (host.isEmpty || port == null || port <= 0 || port > 65535) {
    return null;
  }
  return (host: host, port: port);
}

class AppRule {
  final int id;
  final String name;
  final String process;
  final String iconPath;
  final AppRuleMatchType matchType;
  final String target;
  final bool enabled;
  final bool chainEnabled;
  final String chainType;
  final String chainServer;
  final String chainUsername;
  final String chainPassword;

  const AppRule({
    required this.id,
    this.name = '',
    required this.process,
    this.iconPath = '',
    this.matchType = AppRuleMatchType.processName,
    required this.target,
    this.enabled = true,
    this.chainEnabled = false,
    this.chainType = 'socks5',
    this.chainServer = '',
    this.chainUsername = '',
    this.chainPassword = '',
  });

  factory AppRule.create({
    String name = '',
    required String process,
    String iconPath = '',
    AppRuleMatchType matchType = AppRuleMatchType.processName,
    required String target,
    bool enabled = true,
    bool chainEnabled = false,
    String chainType = 'socks5',
    String chainServer = '',
    String chainUsername = '',
    String chainPassword = '',
  }) {
    return AppRule(
      id: snowflake.id,
      name: name,
      process: process,
      iconPath: iconPath,
      matchType: matchType,
      target: target,
      enabled: enabled,
      chainEnabled: chainEnabled,
      chainType: chainType,
      chainServer: chainServer,
      chainUsername: chainUsername,
      chainPassword: chainPassword,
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

  ({String host, int port})? get parsedChainServer =>
      parseAppChainServer(chainServer);

  bool get hasValidChain =>
      enabled && chainEnabled && parsedChainServer != null;

  String get chainProxyName => 'AppChain-$id';

  String get effectiveTarget {
    if (!enabled) {
      return RuleTarget.DIRECT.value;
    }
    if (hasValidChain) {
      return chainProxyName;
    }
    final trimmed = target.trim();
    return trimmed.isEmpty ? RuleTarget.DIRECT.value : trimmed;
  }

  String get effectiveTargetLabel {
    if (!enabled) {
      return RuleTarget.DIRECT.value;
    }
    final chain = parsedChainServer;
    if (chainEnabled && chain != null) {
      final base = target.trim();
      final endpoint = '${chain.host}:${chain.port}';
      if (base.isEmpty || base.toUpperCase() == RuleTarget.DIRECT.value) {
        return endpoint;
      }
      return '$base → $endpoint';
    }
    final trimmed = target.trim();
    return trimmed.isEmpty ? RuleTarget.DIRECT.value : trimmed;
  }

  List<String> get searchFields => [
    displayName,
    process,
    target,
    effectiveTarget,
    effectiveTargetLabel,
    chainServer,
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

  Map<String, dynamic>? toChainProxyConfig(Set<String> availableOutbounds) {
    if (!hasValidChain) {
      return null;
    }
    final parsed = parsedChainServer!;
    final baseTarget = target.trim();
    final useDialer =
        baseTarget.isNotEmpty &&
        baseTarget.toUpperCase() != RuleTarget.DIRECT.value &&
        availableOutbounds.contains(baseTarget);
    return {
      'name': chainProxyName,
      'type': chainType == 'http' ? 'http' : 'socks5',
      'server': parsed.host,
      'port': parsed.port,
      if (chainUsername.trim().isNotEmpty) 'username': chainUsername.trim(),
      if (chainPassword.trim().isNotEmpty) 'password': chainPassword.trim(),
      'udp': true,
      if (useDialer) 'dialer-proxy': baseTarget,
    };
  }

  AppRule copyWith({
    int? id,
    String? name,
    String? process,
    String? iconPath,
    AppRuleMatchType? matchType,
    String? target,
    bool? enabled,
    bool? chainEnabled,
    String? chainType,
    String? chainServer,
    String? chainUsername,
    String? chainPassword,
  }) {
    return AppRule(
      id: id ?? this.id,
      name: name ?? this.name,
      process: process ?? this.process,
      iconPath: iconPath ?? this.iconPath,
      matchType: matchType ?? this.matchType,
      target: target ?? this.target,
      enabled: enabled ?? this.enabled,
      chainEnabled: chainEnabled ?? this.chainEnabled,
      chainType: chainType ?? this.chainType,
      chainServer: chainServer ?? this.chainServer,
      chainUsername: chainUsername ?? this.chainUsername,
      chainPassword: chainPassword ?? this.chainPassword,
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
    'chainEnabled': chainEnabled,
    'chainType': chainType,
    'chainServer': chainServer,
    'chainUsername': chainUsername,
    'chainPassword': chainPassword,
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
      chainEnabled: (json['chainEnabled'] as bool?) ?? false,
      chainType: (json['chainType'] as String?) ?? 'socks5',
      chainServer: (json['chainServer'] as String?) ?? '',
      chainUsername: (json['chainUsername'] as String?) ?? '',
      chainPassword: (json['chainPassword'] as String?) ?? '',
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
        other.enabled == enabled &&
        other.chainEnabled == chainEnabled &&
        other.chainType == chainType &&
        other.chainServer == chainServer &&
        other.chainUsername == chainUsername &&
        other.chainPassword == chainPassword;
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    process,
    iconPath,
    matchType,
    target,
    enabled,
    chainEnabled,
    chainType,
    chainServer,
    chainUsername,
    chainPassword,
  );
}
