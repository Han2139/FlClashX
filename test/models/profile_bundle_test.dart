import 'dart:convert';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ProfileBundle round-trips through JSON including usageStyle', () {
    const bundle = ProfileBundle(
      members: [
        BundleMember(id: 101),
        BundleMember(id: 202, prefix: 'AirportB'),
      ],
      report: BundleReport(proxies: 42, duplicates: 3, groups: 5),
      failures: {'202': 'timeout'},
      collapsed: true,
      nodesOnly: true,
      usageStyle: ProfileUsageStyle.concentric,
    );
    final raw = jsonDecode(jsonEncode(bundle.toJson())) as Map<String, Object?>;
    final decoded = ProfileBundle.fromJson(raw);
    expect(decoded, bundle);
  });

  test('AppSettingProps persists expandedBundleIds through JSON', () {
    const props = AppSettingProps(expandedBundleIds: [101, 202]);
    final raw = jsonDecode(jsonEncode(props.toJson())) as Map<String, Object?>;
    final decoded = AppSettingProps.fromJson(raw);
    expect(decoded.expandedBundleIds, [101, 202]);
  });

  test('bundlePrefixOf strips whitespace and trims long labels', () {
    expect(bundlePrefixOf('  My\nSub,Name  '), 'My SubName');
    expect(bundlePrefixOf('A' * 40).length, 24);
  });

  test('bundleMemberUsages returns all members without capping at 3', () {
    final members = [
      for (var i = 1; i <= 5; i++)
        Profile.normal(label: 'Sub$i', url: 'https://s$i.example').copyWith(
          subscriptionInfo: SubscriptionInfo(
            upload: i * 100,
            download: i * 200,
            total: 10000,
            expire: 1800000000 + i * 86400,
          ),
        ),
    ];
    final bundle = Profile.bundle(
      label: 'Merged',
      bundle: ProfileBundle(
        members: [for (final m in members) BundleMember(id: m.id)],
      ),
    );
    final all = [...members, bundle];
    final usages = all.bundleMemberUsages(bundle);
    expect(usages.length, 5);
    expect(usages.map((u) => u.name).toList(), [
      'Sub1',
      'Sub2',
      'Sub3',
      'Sub4',
      'Sub5',
    ]);
    final agg = all.bundleAggregatedInfo(bundle);
    expect(agg, isNotNull);
    expect(agg!.upload + agg.download, 15 * 300);
    expect(agg.total, 50000);
    expect(
      agg.expireDate,
      DateTime.fromMillisecondsSinceEpoch((1800000000 + 86400) * 1000),
    );
  });

  test('bundlesOf returns all bundles containing a member', () {
    final memberA = Profile.normal(label: 'A', url: 'https://a.example');
    final memberB = Profile.normal(label: 'B', url: 'https://b.example');
    final bundle = Profile.bundle(
      label: 'Merged',
      bundle: ProfileBundle(
        members: [
          BundleMember(id: memberA.id),
          BundleMember(id: memberB.id),
        ],
      ),
    );
    final list = [memberA, memberB, bundle];
    expect(list.bundlesOf(memberA.id), [bundle]);
    expect(list.bundlesOf(999999), isEmpty);
    expect(bundle.type, ProfileType.bundle);
  });

  test(
    'resolveCurrentNodeName resolves nested selector groups and direct mode',
    () {
      final groups = [
        const Group(
          type: GroupType.Selector,
          name: 'Proxy',
          now: 'HK Group',
          all: [
            Proxy(name: 'HK Group', type: 'URLTest'),
            Proxy(name: 'JP 01', type: 'Trojan'),
          ],
        ),
        const Group(
          type: GroupType.URLTest,
          name: 'HK Group',
          now: 'HK 01',
          all: [Proxy(name: 'HK 01', type: 'VMess')],
        ),
      ];
      expect(
        resolveCurrentNodeName(
          mode: Mode.rule,
          groups: groups,
          selectedMap: const {'Proxy': 'HK Group'},
          directLabel: 'Direct',
        ),
        'HK 01',
      );
      expect(
        resolveCurrentNodeName(
          mode: Mode.direct,
          groups: groups,
          selectedMap: const {'Proxy': 'HK Group'},
          directLabel: 'Direct',
        ),
        'Direct',
      );
    },
  );
}
