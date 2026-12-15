import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/models/models.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

class MergeProfileMemberInput {
  final String prefix;
  final String path;

  const MergeProfileMemberInput({required this.prefix, required this.path});
}

class _MergeInput {
  final Map<String, Object?> config;
  final String prefix;

  const _MergeInput({required this.config, required this.prefix});
}

class _MemberFilter {
  final String mode;
  final List<Object?> items;

  const _MemberFilter({required this.mode, required this.items});
}

const _reservedProxyNames = {
  'DIRECT',
  'REJECT',
  'REJECT-DROP',
  'PASS',
  'COMPATIBLE',
  'GLOBAL',
};

const _mergeRebuiltKeys = {
  'proxies',
  'proxy-groups',
  'rule-providers',
  'dns',
  'hosts',
};

const _mergeNodesKeys = ['proxies', 'dns', 'hosts'];

const _mergeNodesGroup = 'Proxy';

final _proxyNameBlank = RegExp(r'[\r\n\t]+');

const _yamlLeadingKeys = ['name', 'type', 'server', 'port'];

Future<BundleReport> mergeProfileFiles({
  required String outputPath,
  required List<MergeProfileMemberInput> members,
  bool nodesOnly = false,
}) async {
  if (members.isEmpty) {
    throw StateError('no profiles to merge');
  }
  if (outputPath.trim().isEmpty) {
    throw StateError('output path is required');
  }

  final inputs = <_MergeInput>[];
  List<String>? rootOrder;
  for (var index = 0; index < members.length; index++) {
    final member = members[index];
    final text = await File(member.path).readAsString();
    final (cfg, keys) = _decodeMergeConfig(text);
    if (index == 0) {
      rootOrder = keys;
    }
    final prepared = nodesOnly ? _pickKeys(cfg, _mergeNodesKeys) : cfg;
    if (nodesOnly) {
      _dropUnresolvedDialers(prepared);
    }
    inputs.add(_MergeInput(config: prepared, prefix: member.prefix));
  }

  final (merged, report) = _mergeProfileConfigs(inputs, nodesOnly: nodesOnly);
  final yamlText = encodeOrderedYaml(merged, leadingOrder: rootOrder);
  // Sanity-check emitted YAML can be parsed back as a mapping.
  final parsedBack = loadYaml(yamlText);
  if (parsedBack is! YamlMap) {
    throw const FormatException('merged profile YAML root is not a mapping');
  }
  await _commitMergedProfile(utf8.encode(yamlText), outputPath);
  return report;
}

(Map<String, Object?>, List<String>) _decodeMergeConfig(String text) {
  final doc = loadYaml(text);
  if (doc is! YamlMap) {
    throw const FormatException('profile root must be a mapping');
  }
  final keys = doc.keys.map((k) => '$k').toList();
  final normalized = _normalizeYamlValue(doc);
  if (normalized is! Map<String, Object?>) {
    throw const FormatException('profile root must be a mapping');
  }
  return (normalized, keys);
}

Object? _normalizeYamlValue(Object? value) {
  if (value is YamlMap) {
    return <String, Object?>{
      for (final entry in value.entries)
        '${entry.key}': _normalizeYamlValue(entry.value),
    };
  }
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries)
        '${entry.key}': _normalizeYamlValue(entry.value),
    };
  }
  if (value is YamlList) {
    return value.map(_normalizeYamlValue).toList();
  }
  if (value is List) {
    return value.map(_normalizeYamlValue).toList();
  }
  return value;
}

Future<void> _commitMergedProfile(List<int> data, String output) async {
  final file = File(output);
  if (await file.exists()) {
    final existing = await file.readAsBytes();
    if (_bytesEqual(existing, data)) {
      return;
    }
  }
  await Directory(p.dirname(output)).create(recursive: true);
  final tmpFile = File('$output.tmp');
  await tmpFile.writeAsBytes(data, flush: true);
  try {
    await tmpFile.rename(output);
  } catch (_) {
    if (await tmpFile.exists()) {
      await tmpFile.delete();
    }
    await file.writeAsBytes(data, flush: true);
  }
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

(Map<String, Object?>, BundleReport) _mergeProfileConfigs(
  List<_MergeInput> inputs, {
  bool nodesOnly = false,
}) {
  var proxyCount = 0;
  var duplicateCount = 0;

  final used = <String>{};
  for (final input in inputs) {
    for (final group in _mapItems(input.config['proxy-groups'])) {
      final name = _stringValue(group['name']);
      if (name.isNotEmpty) {
        used.add(name);
      }
    }
  }

  final fingerprints = <String, String>{};
  final proxies = <Object?>[];
  final proxyNames = <String>{};
  final groups = <String, Map<String, Object?>>{};
  final groupOrders = <List<String>>[];
  final ruleProviders = <String, Object?>{};
  final hosts = <String, Object?>{};
  Map<String, Object?>? dns;
  final policy = <String, Object?>{};
  List<Object?>? proxyServers;
  final filters = <_MemberFilter>[];

  for (final input in inputs) {
    final rename = <String, String>{};
    final kept = <Map<String, Object?>>[];
    final domains = <String>[];

    for (final proxy in _mapItems(input.config['proxies'])) {
      final server = proxy['server'];
      if (server is String && _isDomainName(server)) {
        domains.add(server.toLowerCase());
      }
      final original = _stringValue(proxy['name']).trim();
      final fingerprint = _proxyFingerprint(proxy);
      final existing = fingerprints[fingerprint];
      if (existing != null) {
        if (!_isGeneratedProxy(proxy)) {
          duplicateCount++;
        }
        if (original.isNotEmpty) {
          rename[original] = existing;
        }
        continue;
      }
      final name = _allocateProxyName(
        _sanitizeProxyName(_prefixProxyName(proxy, original, input.prefix)),
        used,
      );
      fingerprints[fingerprint] = name;
      if (original.isNotEmpty) {
        rename[original] = name;
      }
      final copied = Map<String, Object?>.of(proxy);
      copied['name'] = name;
      kept.add(copied);
    }

    for (final proxy in kept) {
      final dialer = proxy['dialer-proxy'];
      if (dialer is String) {
        final mapped = rename[dialer];
        if (mapped != null) {
          proxy['dialer-proxy'] = mapped;
        }
      }
      if (!_isGeneratedProxy(proxy)) {
        proxyCount++;
      }
      proxies.add(proxy);
      proxyNames.add(_stringValue(proxy['name']));
    }

    final order = <String>[];
    final ordered = <String>{};
    for (final group in _mapItems(input.config['proxy-groups'])) {
      final name = _stringValue(group['name']);
      if (name.isEmpty) continue;
      if (ordered.add(name)) {
        order.add(name);
      }
      final references = _remapReferences(group['proxies'], rename);
      final existing = groups[name];
      if (existing == null) {
        final copied = Map<String, Object?>.of(group);
        if (group.containsKey('proxies')) {
          copied['proxies'] = references;
        }
        groups[name] = copied;
        continue;
      }
      if (references.isNotEmpty) {
        existing['proxies'] = _mergeReferences(
          existing['proxies'],
          references,
          proxyNames,
        );
      }
    }
    groupOrders.add(order);

    final memberRuleProviders = _mapValue(input.config['rule-providers']);
    if (memberRuleProviders != null) {
      for (final entry in memberRuleProviders.entries) {
        ruleProviders.putIfAbsent(entry.key, () => entry.value);
      }
    }

    final memberDns = _mapValue(input.config['dns']);
    if (memberDns != null) {
      if (dns == null || (memberDns['enable'] == true && dns['enable'] != true)) {
        dns = Map<String, Object?>.of(memberDns);
      }
      final servers = _listValue(memberDns['proxy-server-nameserver']);
      if (servers != null && servers.isNotEmpty && proxyServers == null) {
        proxyServers = servers;
      }
      final expanded = _expandNameserverPolicy(
        _mapValue(memberDns['proxy-server-nameserver-policy']),
        domains,
      );
      for (final key in _sortedKeys(expanded)) {
        policy.putIfAbsent(key, () => expanded[key]);
      }
      filters.add(
        _MemberFilter(
          mode: _fakeIpFilterMode(memberDns['fake-ip-filter-mode']),
          items: _listValue(memberDns['fake-ip-filter']) ?? const [],
        ),
      );
    }

    final memberHosts = _mapValue(input.config['hosts']);
    if (memberHosts != null) {
      for (final key in _sortedKeys(memberHosts)) {
        final value = memberHosts[key];
        if (value == null) continue;
        hosts.putIfAbsent(key, () => value);
      }
    }
  }

  final merged = <String, Object?>{};
  for (final entry in inputs[0].config.entries) {
    if (!_mergeRebuiltKeys.contains(entry.key)) {
      merged[entry.key] = entry.value;
    }
  }
  merged['proxies'] = proxies;

  final order = _restoreGroupOrder(groupOrders);
  if (order.isNotEmpty) {
    merged['proxy-groups'] = [for (final name in order) groups[name]];
  }
  if (ruleProviders.isNotEmpty) {
    merged['rule-providers'] = ruleProviders;
  }
  if (dns != null) {
    if (policy.isNotEmpty) {
      dns['proxy-server-nameserver-policy'] = _simplifyDomainPolicy(policy);
      final existingServers = _listValue(dns['proxy-server-nameserver']);
      if ((existingServers == null || existingServers.isEmpty) &&
          proxyServers != null) {
        dns['proxy-server-nameserver'] = proxyServers;
      }
    } else {
      dns.remove('proxy-server-nameserver-policy');
    }
    final mode = _fakeIpFilterMode(dns['fake-ip-filter-mode']);
    final fakeIpFilter = <Object?>[];
    final fakeIpSeen = <String>{};
    for (final filter in filters) {
      if (filter.mode != mode) continue;
      for (final pattern in filter.items) {
        final text = '$pattern';
        if (fakeIpSeen.add(text)) {
          fakeIpFilter.add(pattern);
        }
      }
    }
    if (fakeIpFilter.isNotEmpty) {
      dns['fake-ip-filter'] = fakeIpFilter;
    }
    merged['dns'] = dns;
  }
  if (hosts.isNotEmpty) {
    merged['hosts'] = hosts;
  }

  var groupCount = order.length;
  if (nodesOnly) {
    _dropRuleSetReferences(_mapValue(merged['dns']));
    _addNodesGroup(merged);
    groupCount = 1;
  }

  return (
    merged,
    BundleReport(
      proxies: proxyCount,
      duplicates: duplicateCount,
      groups: groupCount,
    ),
  );
}

String _fakeIpFilterMode(Object? value) {
  final mode = _stringValue(value).toLowerCase();
  return mode.isNotEmpty ? mode : 'blacklist';
}

bool _hasRuleSetReference(String entry) {
  final trimmed = entry.trim();
  if (trimmed.length >= 9 &&
      trimmed.substring(0, 9).toLowerCase() == 'rule-set:') {
    return true;
  }
  final comma = trimmed.indexOf(',');
  if (comma >= 0 &&
      trimmed.substring(0, comma).trim().toUpperCase() == 'RULE-SET') {
    return true;
  }
  return false;
}

void _dropRuleSetReferences(Map<String, Object?>? dns) {
  if (dns == null) return;
  for (final key in const ['nameserver-policy', 'proxy-server-nameserver-policy']) {
    final policy = _mapValue(dns[key]);
    if (policy == null) continue;
    policy.removeWhere((name, _) => _hasRuleSetReference(name));
    if (policy.isEmpty) {
      dns.remove(key);
    }
  }
  final filter = _listValue(dns['fake-ip-filter']);
  if (filter != null) {
    dns['fake-ip-filter'] = [
      for (final pattern in filter)
        if (!_hasRuleSetReference('$pattern')) pattern,
    ];
  }
}

Map<String, Object?> _pickKeys(Map<String, Object?> value, List<String> keys) {
  return <String, Object?>{
    for (final key in keys)
      if (value.containsKey(key)) key: value[key],
  };
}

void _dropUnresolvedDialers(Map<String, Object?> cfg) {
  var proxies = _mapItems(cfg['proxies']);
  final total = proxies.length;
  var prevCount = -1;
  while (prevCount != proxies.length) {
    prevCount = proxies.length;
    final names = {
      for (final proxy in proxies) _stringValue(proxy['name']).trim(),
    };
    proxies = proxies.where((proxy) {
      final dialer = _stringValue(proxy['dialer-proxy']);
      return dialer.isEmpty ||
          names.contains(dialer) ||
          _reservedProxyNames.contains(dialer);
    }).toList();
  }
  if (proxies.length == total) return;
  cfg['proxies'] = List<Object?>.of(proxies);
}

void _addNodesGroup(Map<String, Object?> merged) {
  final proxies = _mapItems(merged['proxies']);
  final used = <String>{};
  final members = <Object?>[];
  for (final proxy in proxies) {
    final name = _stringValue(proxy['name']);
    used.add(name);
    members.add(name);
  }
  if (members.isEmpty) {
    members.add('DIRECT');
  }
  final name = _allocateProxyName(_mergeNodesGroup, used);
  merged['proxy-groups'] = <Object?>[
    <String, Object?>{'name': name, 'type': 'select', 'proxies': members},
  ];
  merged['rules'] = <Object?>['MATCH,$name'];
}

List<String> _restoreGroupOrder(List<List<String>> memberOrders) {
  final orders = <({int index, List<String> order})>[];
  for (var i = 0; i < memberOrders.length; i++) {
    if (memberOrders[i].isNotEmpty) {
      orders.add((index: i, order: memberOrders[i]));
    }
  }
  if (orders.isEmpty) return const [];
  orders.sort((a, b) {
    final cmp = b.order.length.compareTo(a.order.length);
    return cmp != 0 ? cmp : a.index.compareTo(b.index);
  });

  final result = List<String>.of(orders.first.order);
  final placed = result.toSet();

  for (final entry in orders.skip(1)) {
    final order = entry.order;
    for (var i = 0; i < order.length; i++) {
      final name = order[i];
      if (!placed.add(name)) continue;
      var insertAt = -1;
      for (var j = i - 1; j >= 0 && insertAt == -1; j--) {
        final idx = result.indexOf(order[j]);
        if (idx != -1) insertAt = idx + 1;
      }
      for (var j = i + 1; j < order.length && insertAt == -1; j++) {
        final idx = result.indexOf(order[j]);
        if (idx != -1) insertAt = idx;
      }
      if (insertAt == -1) {
        insertAt = result.length;
      }
      result.insert(insertAt, name);
    }
  }
  return result;
}

Map<String, Object?> _expandNameserverPolicy(
  Map<String, Object?>? policy,
  List<String> domains,
) {
  if (policy == null || policy.isEmpty) return const {};
  final result = <String, Object?>{};
  final rules = <({String pattern, Object? value})>[];
  for (final key in _sortedKeys(policy)) {
    for (final rawPattern in key.split(',')) {
      final pattern = rawPattern.trim().toLowerCase();
      if (pattern.isEmpty) continue;
      if (pattern.contains(':')) {
        result[pattern] = policy[key];
        continue;
      }
      rules.add((pattern: pattern, value: policy[key]));
    }
  }
  for (final domain in domains) {
    var best = -1;
    var score = -1;
    for (var i = 0; i < rules.length; i++) {
      final value = _domainPatternScore(rules[i].pattern, domain);
      if (value > score) {
        best = i;
        score = value;
      }
    }
    if (best >= 0) {
      result[domain] = rules[best].value;
    }
  }
  return result;
}

int _domainPatternScore(String pattern, String domain) {
  final labels = '.'.allMatches(pattern).length + 1;
  if (pattern == domain) {
    return 1000;
  }
  if (pattern.startsWith('+.')) {
    final suffix = pattern.substring(2);
    if (domain == suffix || domain.endsWith('.$suffix')) {
      return 100 + (labels - 1) * 2;
    }
  } else if (pattern.startsWith('.')) {
    if (domain.endsWith(pattern)) {
      return 100 + (labels - 1) * 2;
    }
  } else if (pattern.contains('*')) {
    final patternLabels = pattern.split('.');
    final domainLabels = domain.split('.');
    if (patternLabels.length != domainLabels.length) return -1;
    for (var i = 0; i < patternLabels.length; i++) {
      if (patternLabels[i] != '*' && patternLabels[i] != domainLabels[i]) {
        return -1;
      }
    }
    return 100 + labels * 2 - 1;
  }
  return -1;
}

Map<String, Object?> _simplifyDomainPolicy(Map<String, Object?> policy) {
  final result = <String, Object?>{};
  final groups = <String, List<({String domain, Object? value, String key})>>{};
  final suffixes = <String>[];
  for (final domain in _sortedKeys(policy)) {
    final value = policy[domain];
    final parts = domain.split('.');
    if (domain.startsWith('+.') ||
        domain.startsWith('.') ||
        domain.contains('*') ||
        domain.contains(':') ||
        parts.length < 3) {
      result[domain] = value;
      continue;
    }
    final suffix = '${parts[parts.length - 2]}.${parts[parts.length - 1]}';
    if (!groups.containsKey(suffix)) {
      suffixes.add(suffix);
      groups[suffix] = [];
    }
    groups[suffix]!.add((
      domain: domain,
      value: value,
      key: _dnsValueKey(value),
    ));
  }
  for (final suffix in suffixes) {
    final entries = groups[suffix]!;
    var same = entries.length >= 2;
    for (var i = 1; i < entries.length; i++) {
      if (entries[i].key != entries[0].key) {
        same = false;
        break;
      }
    }
    if (same && !result.containsKey('+.$suffix')) {
      result['+.$suffix'] = entries[0].value;
      continue;
    }
    for (final item in entries) {
      result[item.domain] = item.value;
    }
  }
  return result;
}

String _dnsValueKey(Object? value) {
  if (value is! List) {
    return _canonicalJson(value);
  }
  final items = value.map((item) => '$item').toList()..sort();
  return _canonicalJson(items);
}

bool _isDomainName(String server) {
  if (server.isEmpty) return false;
  var trimmed = server;
  if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
    trimmed = trimmed.substring(1, trimmed.length - 1);
  }
  return InternetAddress.tryParse(trimmed) == null;
}

bool _isGeneratedProxy(Map<String, Object?> proxy) {
  return switch (_stringValue(proxy['type']).toLowerCase()) {
    'direct' || 'reject' || 'rematch' => true,
    _ => false,
  };
}

String _prefixProxyName(
  Map<String, Object?> proxy,
  String original,
  String prefix,
) {
  if (prefix.isEmpty || original.isEmpty || _isGeneratedProxy(proxy)) {
    return original;
  }
  return '[ $prefix ] - $original';
}

String _sanitizeProxyName(String name) {
  return name.replaceAll(_proxyNameBlank, ' ').replaceAll(',', '，').trim();
}

String _allocateProxyName(String name, Set<String> used) {
  final base = name.isEmpty ? 'Proxy' : name;
  if (!_reservedProxyNames.contains(base.toUpperCase()) && !used.contains(base)) {
    used.add(base);
    return base;
  }
  for (var index = 2; ; index++) {
    final candidate = '$base-$index';
    if (!used.contains(candidate)) {
      used.add(candidate);
      return candidate;
    }
  }
}

List<Object?> _remapReferences(Object? value, Map<String, String> rename) {
  if (value is! List) return <Object?>[];
  final result = <Object?>[];
  for (final item in value) {
    if (item == null) continue;
    final name = '$item';
    result.add(rename[name] ?? name);
  }
  return result;
}

List<Object?> _mergeReferences(
  Object? current,
  List<Object?> incoming,
  Set<String> proxyNames,
) {
  final existing = current is List ? current : const <Object?>[];
  final names = <String>[];
  final positions = <String, int>{};
  for (final item in existing) {
    final name = '$item';
    if (!positions.containsKey(name)) {
      positions[name] = names.length;
      names.add(name);
    }
  }
  final next = List<int>.filled(incoming.length + 1, names.length);
  for (var index = incoming.length - 1; index >= 0; index--) {
    next[index] = next[index + 1];
    final position = positions['${incoming[index]}'];
    if (position != null) {
      next[index] = position;
    }
  }
  final slots = <int, List<String>>{};
  final added = <String>{};
  var slot = -1;
  for (var index = 0; index < incoming.length; index++) {
    final name = '${incoming[index]}';
    final position = positions[name];
    if (position != null) {
      slot = position + 1;
      continue;
    }
    if (!added.add(name)) continue;
    if (slot < 0) {
      slot = next[index];
    }
    if (proxyNames.contains(name)) {
      while (slot < names.length && proxyNames.contains(names[slot])) {
        slot++;
      }
    }
    (slots[slot] ??= []).add(name);
  }
  final result = <Object?>[];
  for (var index = 0; index <= names.length; index++) {
    final inserted = slots[index];
    if (inserted != null) {
      result.addAll(inserted);
    }
    if (index < names.length) {
      result.add(names[index]);
    }
  }
  return result;
}

String _proxyFingerprint(Map<String, Object?> proxy) {
  final content = Map<String, Object?>.of(proxy)..remove('name');
  return md5.convert(utf8.encode(_canonicalJson(content))).toString();
}

String _canonicalJson(Object? value) {
  return jsonEncode(_sortJsonValue(value));
}

Object? _sortJsonValue(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    return <String, Object?>{
      for (final key in keys) key: _sortJsonValue(value[key]),
    };
  }
  if (value is List) {
    return value.map(_sortJsonValue).toList();
  }
  return value;
}

String encodeOrderedYaml(
  Map<String, Object?> root, {
  List<String>? leadingOrder,
}) {
  final buffer = StringBuffer();
  _writeYamlMap(buffer, root, 0, leadingOrder ?? _yamlLeadingKeys);
  return buffer.toString();
}

void _writeYamlMap(
  StringBuffer buffer,
  Map<String, Object?> map,
  int indent,
  List<String> leading,
) {
  if (map.isEmpty) {
    buffer.writeln('{}');
    return;
  }
  final prefix = ' ' * indent;
  for (final key in _orderedKeys(map, leading)) {
    final value = map[key];
    final formattedKey = _formatYamlKey(key);
    if (value is Map<String, Object?>) {
      if (value.isEmpty) {
        buffer.writeln('$prefix$formattedKey: {}');
      } else {
        buffer.writeln('$prefix$formattedKey:');
        _writeYamlMap(buffer, value, indent + 2, _yamlLeadingKeys);
      }
    } else if (value is List) {
      if (value.isEmpty) {
        buffer.writeln('$prefix$formattedKey: []');
      } else {
        buffer.writeln('$prefix$formattedKey:');
        _writeYamlList(buffer, value, indent + 2);
      }
    } else {
      buffer.writeln('$prefix$formattedKey: ${_formatYamlScalar(value)}');
    }
  }
}

void _writeYamlList(StringBuffer buffer, List<Object?> list, int indent) {
  final prefix = ' ' * indent;
  for (final item in list) {
    if (item is Map<String, Object?>) {
      if (item.isEmpty) {
        buffer.writeln('$prefix- {}');
      } else {
        final keys = _orderedKeys(item, _yamlLeadingKeys);
        final firstKey = keys.first;
        final firstValue = item[firstKey];
        final formattedKey = _formatYamlKey(firstKey);
        if (firstValue is Map<String, Object?>) {
          if (firstValue.isEmpty) {
            buffer.writeln('$prefix- $formattedKey: {}');
          } else {
            buffer.writeln('$prefix- $formattedKey:');
            _writeYamlMap(buffer, firstValue, indent + 4, _yamlLeadingKeys);
          }
        } else if (firstValue is List) {
          if (firstValue.isEmpty) {
            buffer.writeln('$prefix- $formattedKey: []');
          } else {
            buffer.writeln('$prefix- $formattedKey:');
            _writeYamlList(buffer, firstValue, indent + 4);
          }
        } else {
          buffer.writeln(
            '$prefix- $formattedKey: ${_formatYamlScalar(firstValue)}',
          );
        }
        if (keys.length > 1) {
          final rest = <String, Object?>{
            for (final k in keys.skip(1)) k: item[k],
          };
          _writeYamlMap(buffer, rest, indent + 2, keys.skip(1).toList());
        }
      }
    } else if (item is List) {
      if (item.isEmpty) {
        buffer.writeln('$prefix- []');
      } else {
        buffer.writeln('$prefix-');
        _writeYamlList(buffer, item, indent + 2);
      }
    } else {
      buffer.writeln('$prefix- ${_formatYamlScalar(item)}');
    }
  }
}

final _safeYamlPlainKey = RegExp(r'^[A-Za-z0-9_.-]+$');
const _yamlReservedScalars = {
  'null',
  '~',
  'true',
  'false',
  'yes',
  'no',
  'on',
  'off',
  'y',
  'n',
};

String _formatYamlKey(String key) {
  if (key.isEmpty ||
      _yamlReservedScalars.contains(key.toLowerCase()) ||
      !_safeYamlPlainKey.hasMatch(key) ||
      num.tryParse(key) != null) {
    return jsonEncode(key);
  }
  return key;
}

String _formatYamlScalar(Object? value) {
  if (value == null) return 'null';
  if (value is bool || value is num) return '$value';
  final text = '$value';
  if (text.isEmpty) return '""';
  if (_yamlReservedScalars.contains(text.toLowerCase()) ||
      num.tryParse(text) != null ||
      text.contains('\n') ||
      text.contains('\r') ||
      text.contains('\t') ||
      text.contains(': ') ||
      text.contains(' #') ||
      text.startsWith(' ') ||
      text.endsWith(' ') ||
      text.startsWith('-') ||
      text.startsWith('?') ||
      text.startsWith(':') ||
      text.startsWith('[') ||
      text.startsWith(']') ||
      text.startsWith('{') ||
      text.startsWith('}') ||
      text.startsWith('#') ||
      text.startsWith('&') ||
      text.startsWith('*') ||
      text.startsWith('!') ||
      text.startsWith('|') ||
      text.startsWith('>') ||
      text.startsWith("'") ||
      text.startsWith('"') ||
      text.startsWith('%') ||
      text.startsWith('@') ||
      text.startsWith('`') ||
      text.endsWith(':')) {
    return jsonEncode(text);
  }
  return text;
}

List<String> _orderedKeys(Map<String, Object?> value, List<String> leading) {
  final keys = <String>[];
  final taken = <String>{};
  for (final key in leading) {
    if (value.containsKey(key) && taken.add(key)) {
      keys.add(key);
    }
  }
  for (final key in _sortedKeys(value)) {
    if (taken.add(key)) {
      keys.add(key);
    }
  }
  return keys;
}

List<String> _sortedKeys(Map<String, Object?> value) {
  final keys = value.keys.toList()..sort();
  return keys;
}

Map<String, Object?>? _mapValue(Object? value) =>
    value is Map<String, Object?> ? value : null;

List<Object?>? _listValue(Object? value) =>
    value is List<Object?> ? value : null;

List<Map<String, Object?>> _mapItems(Object? value) {
  if (value is! List) return const [];
  return [
    for (final item in value)
      if (item is Map<String, Object?>) item,
  ];
}

String _stringValue(Object? value) => value is String ? value : '';

typedef BundleProxyEntry = ({String name, String type});

String _formatProxyType(String raw) {
  final lower = raw.trim().toLowerCase();
  return switch (lower) {
    '' => '',
    'ss' => 'Shadowsocks',
    'ssr' => 'ShadowsocksR',
    'vmess' => 'VMess',
    'vless' => 'Vless',
    'trojan' => 'Trojan',
    'hysteria' => 'Hysteria',
    'hysteria2' => 'Hysteria2',
    'tuic' => 'TUIC',
    'anytls' => 'AnyTLS',
    'wireguard' => 'WireGuard',
    'socks5' => 'Socks5',
    'http' => 'HTTP',
    'snell' => 'Snell',
    'ssh' => 'SSH',
    'mieru' => 'Mieru',
    _ => '${lower[0].toUpperCase()}${lower.substring(1)}',
  };
}

/// Extracts deduplicated proxy entries (name + display type) in order from a
/// Clash YAML profile string.
List<BundleProxyEntry> extractProfileProxies(String yamlText) {
  if (yamlText.trim().isEmpty) return const [];
  final Object? doc;
  try {
    doc = loadYaml(yamlText);
  } catch (_) {
    return const [];
  }
  if (doc is! YamlMap) return const [];
  final proxies = doc['proxies'];
  if (proxies is! YamlList) return const [];
  final entries = <BundleProxyEntry>[];
  final seen = <String>{};
  for (final item in proxies) {
    if (item is! YamlMap) continue;
    final raw = item['name'];
    if (raw is! String) continue;
    final name = raw.trim();
    if (name.isEmpty || !seen.add(name)) continue;
    final rawType = item['type'];
    final type = rawType is String ? _formatProxyType(rawType) : '';
    entries.add((name: name, type: type));
  }
  return entries;
}

/// Reads deduplicated proxy entries from a profile YAML file on disk.
Future<List<BundleProxyEntry>> loadProfileProxies(File file) async {
  if (!await file.exists()) return const [];
  try {
    final text = await file.readAsString();
    return extractProfileProxies(text);
  } catch (_) {
    return const [];
  }
}

/// Extracts deduplicated proxy names in order from a Clash YAML profile string.
List<String> extractProfileProxyNames(String yamlText) => [
  for (final entry in extractProfileProxies(yamlText)) entry.name,
];

/// Reads deduplicated proxy names from a profile YAML file on disk.
Future<List<String>> loadProfileProxyNames(File file) async => [
  for (final entry in await loadProfileProxies(file)) entry.name,
];
