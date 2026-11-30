import 'dart:async';

import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class AppRulesNotifier extends Notifier<List<AppRule>> {
  AppRulesNotifier([this._initial = const []]);

  final List<AppRule> _initial;

  @override
  List<AppRule> build() => List.unmodifiable(_initial);

  void _commit(List<AppRule> next) {
    final list = List<AppRule>.unmodifiable(next);
    state = list;
    unawaited(preferences.saveAppRules(list));
  }

  void put(AppRule rule) {
    final list = List<AppRule>.from(state);
    final index = list.indexWhere((item) => item.id == rule.id);
    if (index >= 0) {
      list[index] = rule;
    } else {
      list.insert(0, rule);
    }
    _commit(list);
  }

  void setEnabled(int id, bool enabled) {
    final list = [
      for (final item in state)
        if (item.id == id) item.copyWith(enabled: enabled) else item,
    ];
    _commit(list);
  }

  void delete(int id) {
    _commit([
      for (final item in state)
        if (item.id != id) item,
    ]);
  }

  void deleteAll(Set<int> ids) {
    if (ids.isEmpty) {
      return;
    }
    _commit([
      for (final item in state)
        if (!ids.contains(item.id)) item,
    ]);
  }

  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= state.length ||
        newIndex < 0 ||
        newIndex > state.length) {
      return;
    }
    final list = List<AppRule>.from(state);
    final adjustedIndex = oldIndex < newIndex ? newIndex - 1 : newIndex;
    final item = list.removeAt(oldIndex);
    list.insert(adjustedIndex, item);
    _commit(list);
  }
}

final appRulesProvider = NotifierProvider<AppRulesNotifier, List<AppRule>>(
  AppRulesNotifier.new,
);

List<Rule> buildAppClashRules(Iterable<AppRule> appRules) => [
  for (final rule in appRules)
    if (rule.process.trim().isNotEmpty) rule.toClashRule(),
];

List<Map<String, dynamic>> buildAppChainProxies(
  Iterable<AppRule> appRules,
  Set<String> availableOutbounds,
) => [
  for (final rule in appRules)
    if (rule.process.trim().isNotEmpty)
      if (rule.toChainProxyConfig(availableOutbounds) case final proxy?) proxy,
];
