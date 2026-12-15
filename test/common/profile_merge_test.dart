import 'dart:io';

import 'package:fl_clash/common/profile_merge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

void main() {
  test('mergeProfileFiles prefixes, deduplicates, and remaps groups/dialers', () async {
    final dir = await Directory.systemTemp.createTemp('flclashx_merge_test_');
    addTearDown(() => dir.delete(recursive: true));

    final firstPath = p.join(dir.path, 'a.yaml');
    final secondPath = p.join(dir.path, 'b.yaml');
    final outPath = p.join(dir.path, 'merged.yaml');

    await File(firstPath).writeAsString('''
mixed-port: 7890
proxies:
  - name: HK-01
    type: ss
    server: hk1.example.com
    port: 443
    cipher: aes-128-gcm
    password: secret
  - name: Relay-01
    type: ss
    server: jp1.example.com
    port: 443
    cipher: aes-128-gcm
    password: secret
    dialer-proxy: HK-01
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - HK-01
      - Relay-01
rules:
  - MATCH,Proxy
''');

    await File(secondPath).writeAsString('''
proxies:
  - name: HK-Dup
    type: ss
    server: hk1.example.com
    port: 443
    cipher: aes-128-gcm
    password: secret
  - name: US-01
    type: ss
    server: us1.example.com
    port: 8443
    cipher: aes-128-gcm
    password: secret2
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - HK-Dup
      - US-01
''');

    final report = await mergeProfileFiles(
      outputPath: outPath,
      members: [
        MergeProfileMemberInput(prefix: 'SubA', path: firstPath),
        MergeProfileMemberInput(prefix: 'SubB', path: secondPath),
      ],
    );

    expect(report.proxies, 3);
    expect(report.duplicates, 1);
    expect(report.groups, 1);

    final parsed = loadYaml(await File(outPath).readAsString()) as YamlMap;
    final proxies = (parsed['proxies'] as YamlList).cast<YamlMap>();
    expect(
      proxies.map((m) => m['name']).toList(),
      ['[ SubA ] - HK-01', '[ SubA ] - Relay-01', '[ SubB ] - US-01'],
    );
    expect(proxies[1]['dialer-proxy'], '[ SubA ] - HK-01');

    final groups = (parsed['proxy-groups'] as YamlList).cast<YamlMap>();
    expect(groups.length, 1);
    expect(
      (groups.first['proxies'] as YamlList).toList(),
      ['[ SubA ] - HK-01', '[ SubA ] - Relay-01', '[ SubB ] - US-01'],
    );
  });

  test('mergeProfileFiles supports nodesOnly mode', () async {
    final dir = await Directory.systemTemp.createTemp('flclashx_merge_nodes_');
    addTearDown(() => dir.delete(recursive: true));

    final firstPath = p.join(dir.path, 'a.yaml');
    final outPath = p.join(dir.path, 'merged.yaml');

    await File(firstPath).writeAsString('''
proxies:
  - name: SG-01
    type: ss
    server: sg.example.com
    port: 443
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: CustomOldGroup
    type: select
    proxies:
      - SG-01
rules:
  - DOMAIN,example.com,DIRECT
''');

    final report = await mergeProfileFiles(
      outputPath: outPath,
      members: [MergeProfileMemberInput(prefix: 'A', path: firstPath)],
      nodesOnly: true,
    );

    expect(report.proxies, 1);
    expect(report.groups, 1);

    final parsed = loadYaml(await File(outPath).readAsString()) as YamlMap;
    final groups = (parsed['proxy-groups'] as YamlList).cast<YamlMap>();
    expect(groups.single['name'], 'Proxy');
    expect((parsed['rules'] as YamlList).single, 'MATCH,Proxy');
  });

  test('extractProfileProxyNames returns deduplicated names in order', () {
    const yaml = '''
proxies:
  - name: "[ SubA ] - HK-01"
    type: ss
  - name: "[ SubA ] - JP-01"
    type: vmess
  - name: "[ SubA ] - HK-01"
    type: ss
  - name: "   "
    type: ss
''';
    expect(
      extractProfileProxyNames(yaml),
      ['[ SubA ] - HK-01', '[ SubA ] - JP-01'],
    );
    expect(extractProfileProxies(yaml), [
      (name: '[ SubA ] - HK-01', type: 'Shadowsocks'),
      (name: '[ SubA ] - JP-01', type: 'VMess'),
    ]);
    expect(extractProfileProxyNames(''), isEmpty);
    expect(extractProfileProxyNames('not: [valid'), isEmpty);
  });
}
