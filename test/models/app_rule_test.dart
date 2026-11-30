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

    test('builds chained residential proxy with dialer-proxy when enabled', () {
      const rule = AppRule(
        id: 99,
        name: 'Chrome',
        process: 'chrome.exe',
        target: 'JP A01',
        enabled: true,
        chainEnabled: true,
        chainType: 'socks5',
        chainServer: '1.2.3.4:1080',
        chainUsername: 'user1',
        chainPassword: 'secret',
      );

      expect(rule.hasValidChain, isTrue);
      expect(rule.effectiveTarget, 'AppChain-99');
      expect(rule.effectiveTargetLabel, 'JP A01 → 1.2.3.4:1080');
      expect(rule.toClashRule().rawValue, 'PROCESS-NAME,chrome.exe,AppChain-99');

      final proxy = rule.toChainProxyConfig(const {'JP A01'});
      expect(proxy, {
        'name': 'AppChain-99',
        'type': 'socks5',
        'server': '1.2.3.4',
        'port': 1080,
        'username': 'user1',
        'password': 'secret',
        'udp': true,
        'dialer-proxy': 'JP A01',
      });

      final disabled = rule.copyWith(enabled: false);
      expect(disabled.hasValidChain, isFalse);
      expect(disabled.effectiveTarget, 'DIRECT');
      expect(disabled.toChainProxyConfig(const {'JP A01'}), isNull);
    });

    test('round-trips JSON serialization with chained proxy fields', () {
      const rule = AppRule(
        id: 42,
        name: 'ChatGPT',
        process: 'com.openai.chat',
        iconPath: r'C:\Apps\ChatGPT.exe',
        matchType: AppRuleMatchType.processName,
        target: 'Proxy B',
        enabled: true,
        chainEnabled: true,
        chainType: 'http',
        chainServer: 'res.example.com:8080',
        chainUsername: 'alice',
        chainPassword: 'pwd',
      );

      final restored = AppRule.fromJson(rule.toJson());
      expect(restored, rule);
    });
  });
}
