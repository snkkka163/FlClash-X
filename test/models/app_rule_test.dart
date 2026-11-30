import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/app_rules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppRule', () {
    test('routes to configured target when enabled and DIRECT when disabled', () {
      const rule = AppRule(
        id: 1,
        name: 'Claude',
        process: 'Claude',
        target: 'Proxy A',
        enabled: true,
      );

      expect(rule.effectiveTarget, 'Proxy A');
      final enabledClashRule = rule.toClashRule();
      expect(enabledClashRule.ruleAction, RuleAction.PROCESS_NAME);
      expect(enabledClashRule.content, 'Claude');
      expect(enabledClashRule.ruleTarget, 'Proxy A');
      expect(enabledClashRule.customExit, isTrue);
      expect(enabledClashRule.rawValue, 'PROCESS-NAME,Claude,Proxy A');

      final disabledRule = rule.copyWith(enabled: false);
      expect(disabledRule.effectiveTarget, 'DIRECT');
      final disabledClashRule = disabledRule.toClashRule();
      expect(disabledClashRule.ruleAction, RuleAction.PROCESS_NAME);
      expect(disabledClashRule.content, 'Claude');
      expect(disabledClashRule.ruleTarget, 'DIRECT');
      expect(disabledClashRule.customExit, isFalse);
      expect(disabledClashRule.rawValue, 'PROCESS-NAME,Claude,DIRECT');
    });

    test('supports PROCESS-PATH matching and DIRECT target', () {
      const rule = AppRule(
        id: 2,
        process: '/Applications/Safari.app/Contents/MacOS/Safari',
        matchType: AppRuleMatchType.processPath,
        target: 'DIRECT',
        enabled: true,
      );

      final clashRule = rule.toClashRule();
      expect(clashRule.ruleAction, RuleAction.PROCESS_PATH);
      expect(clashRule.customExit, isFalse);
      expect(
        clashRule.rawValue,
        'PROCESS-PATH,/Applications/Safari.app/Contents/MacOS/Safari,DIRECT',
      );
    });

    test('round-trips JSON serialization', () {
      const rule = AppRule(
        id: 42,
        name: 'ChatGPT',
        process: 'com.openai.chat',
        matchType: AppRuleMatchType.processName,
        target: 'Proxy B',
        enabled: false,
      );

      final restored = AppRule.fromJson(rule.toJson());
      expect(restored, rule);
    });

    test('buildAppClashRules skips blank process entries', () {
      final rules = buildAppClashRules(const [
        AppRule(id: 1, process: '  ', target: 'Proxy A'),
        AppRule(id: 2, process: 'Chrome', target: 'Proxy A', enabled: true),
        AppRule(id: 3, process: 'Safari', target: 'Proxy A', enabled: false),
      ]);

      expect(rules.length, 2);
      expect(rules[0].rawValue, 'PROCESS-NAME,Chrome,Proxy A');
      expect(rules[1].rawValue, 'PROCESS-NAME,Safari,DIRECT');
    });
  });
}
