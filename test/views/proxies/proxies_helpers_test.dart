import 'package:fl_clash/common/compute.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/views/proxies/common.dart';
import 'package:test/test.dart';

void main() {
  group('bundleMemberPrefixToken', () {
    test('uses default sanitized profile label prefix', () {
      final profile = Profile.normal(
        label: 'Doro Cloud',
        url: 'https://a.test',
      );
      final member = BundleMember(id: profile.id);
      expect(bundleMemberPrefixToken(member, profile), '[ Doro Cloud ] - ');
    });

    test(
      'prefers custom member prefix and sanitizes commas and whitespace',
      () {
        final profile = Profile.normal(label: 'Sub A', url: 'https://a.test');
        final member = BundleMember(id: profile.id, prefix: 'My,Sub\tOne');
        expect(bundleMemberPrefixToken(member, profile), '[ My，Sub One ] - ');
      },
    );

    test('returns empty string when explicit prefix is empty', () {
      final profile = Profile.normal(label: 'Sub A', url: 'https://a.test');
      final member = BundleMember(id: profile.id, prefix: '');
      expect(bundleMemberPrefixToken(member, profile), '');
    });
  });

  group('proxyRowOffsetWhere', () {
    const proxies = [
      Proxy(name: '[ SubA ] - HK 01', type: 'AnyTLS'),
      Proxy(name: '[ SubA ] - JP 01', type: 'AnyTLS'),
      Proxy(name: '[ SubB ] - SG 01', type: 'Shadowsocks'),
      Proxy(name: '[ SubB ] - US 01', type: 'Shadowsocks'),
      Proxy(name: '[ SubC ] - UK 01', type: 'AnyTLS'),
    ];

    test('computes first matching proxy row offset for multi-column grid', () {
      expect(
        proxyRowOffsetWhere(
          proxies: proxies,
          predicate: (p) => p.name.startsWith('[ SubA ] - '),
          columns: 2,
          rowExtent: 100,
        ),
        0,
      );
      expect(
        proxyRowOffsetWhere(
          proxies: proxies,
          predicate: (p) => p.name.startsWith('[ SubB ] - '),
          columns: 2,
          rowExtent: 100,
        ),
        100,
      );
      expect(
        proxyRowOffsetWhere(
          proxies: proxies,
          predicate: (p) => p.name.startsWith('[ SubC ] - '),
          columns: 2,
          rowExtent: 100,
        ),
        200,
      );
    });

    test('returns null when no proxy matches', () {
      expect(
        proxyRowOffsetWhere(
          proxies: proxies,
          predicate: (p) => p.name.startsWith('[ Missing ] - '),
          columns: 2,
          rowExtent: 100,
        ),
        isNull,
      );
    });
  });

  group('computeHideProxies', () {
    const groups = [
      Group(
        name: 'Proxy',
        type: GroupType.Selector,
        all: [
          Proxy(name: 'Auto', type: 'URLTest'),
          Proxy(name: '官网：example.com', type: 'Shadowsocks'),
          Proxy(name: '剩余流量：120 GB', type: 'Shadowsocks'),
          Proxy(name: 'Japan 01', type: 'AnyTLS'),
        ],
      ),
      Group(
        name: 'Auto',
        type: GroupType.URLTest,
        all: [
          Proxy(name: 'Japan 01', type: 'AnyTLS'),
          Proxy(name: '官网：example.com', type: 'Shadowsocks'),
        ],
      ),
    ];

    test(
      'hides matched proxy nodes across groups while keeping nested groups',
      () {
        final result = computeHideProxies(
          groups: groups,
          allGroups: groups,
          hiddenProxies: const {'官网：example.com', '剩余流量：120 GB', 'Auto'},
        );
        expect(result.first.all.map((p) => p.name), ['Auto', 'Japan 01']);
        expect(result.last.all.map((p) => p.name), ['Japan 01']);
      },
    );

    test('returns input unchanged when hiddenProxies is empty', () {
      final result = computeHideProxies(
        groups: groups,
        allGroups: groups,
        hiddenProxies: const {},
      );
      expect(identical(result, groups), isTrue);
    });
  });

  group('ProxiesStyleProps.hiddenProxies', () {
    test('defaults to empty list and round-trips through JSON', () {
      const defaults = ProxiesStyleProps();
      expect(defaults.hiddenProxies, isEmpty);

      final legacy = ProxiesStyleProps.fromJson(const {
        'hideTimeoutProxies': true,
      });
      expect(legacy.hideTimeoutProxies, isTrue);
      expect(legacy.hiddenProxies, isEmpty);

      const custom = ProxiesStyleProps(
        hiddenProxies: ['官网：example.com', '剩余流量：50G'],
      );
      final restored = ProxiesStyleProps.fromJson(custom.toJson());
      expect(restored.hiddenProxies, ['官网：example.com', '剩余流量：50G']);
    });
  });
}
