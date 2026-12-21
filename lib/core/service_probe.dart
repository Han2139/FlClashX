import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart';

import 'api/model_api.dart';
import 'controller.dart';

const directOutbound = 'DIRECT';
const routedOutbound = '';

/// The Core's name for a probe that ran out of time.
const probeErrorTimeout = 'timeout';

/// [id] must match the Core's name for the checker.
enum ServiceTarget {
  google('google', 'Google', 'google'),
  github('github', 'GitHub', 'github'),
  youtube('youtube', 'YouTube', 'youtube'),
  chatgpt('chatgpt', 'ChatGPT', 'openai'),
  claude('claude', 'Claude', 'claude'),
  gemini('gemini', 'Gemini', 'gemini'),
  netflix('netflix', 'Netflix', 'netflix'),
  disneyPlus('disney-plus', 'Disney+', 'disneyplus'),
  primeVideo('prime-video', 'Prime Video', 'primevideo'),
  spotify('spotify', 'Spotify', 'spotify'),
  tiktok('tiktok', 'TikTok', 'tiktok'),
  discord('discord', 'Discord', 'discord'),
  bilibili('bilibili', 'Bilibili', 'bilibili');

  const ServiceTarget(this.id, this.label, this.icon);

  final String id;
  final String label;
  final String icon;

  static ServiceTarget? byId(String id) {
    for (final target in values) {
      if (target.id == id) return target;
    }
    return null;
  }
}

enum ServiceProbeStatus {
  available('available'),
  unavailable('unavailable'),
  restricted('restricted'),
  disallowedIsp('disallowed-isp'),
  blocked('blocked'),
  unsupportedRegion('unsupported-region'),
  originalsOnly('originals-only'),
  comingSoon('coming-soon'),
  timeout('timeout'),
  failed('failed');

  const ServiceProbeStatus(this.id);

  final String id;

  static ServiceProbeStatus byId(String id) {
    for (final status in values) {
      if (status.id == id) return status;
    }
    return ServiceProbeStatus.failed;
  }
}

List<ServiceTarget> orderServiceTargets(List<String> order) {
  return {
    for (final id in order) ?ServiceTarget.byId(id),
    ...ServiceTarget.values,
  }.toList();
}

@immutable
class ServiceDescriptor {
  const ServiceDescriptor.builtin(ServiceTarget target)
    : builtin = target,
      custom = null;

  const ServiceDescriptor.custom(CustomServiceConfig service)
    : builtin = null,
      custom = service;

  final ServiceTarget? builtin;
  final CustomServiceConfig? custom;

  bool get isCustom => custom != null;
  String get id => builtin?.id ?? custom!.id;
  String get label => builtin?.label ?? custom!.label;
  String? get icon => builtin?.icon;
  String? get url => custom?.url;

  @override
  bool operator ==(Object other) =>
      other is ServiceDescriptor &&
      other.builtin == builtin &&
      other.custom == custom;

  @override
  int get hashCode => Object.hash(builtin, custom);
}

List<ServiceDescriptor> orderServiceDescriptors(
  List<String> order,
  List<CustomServiceConfig> customServices,
) {
  final byId = <String, ServiceDescriptor>{
    for (final target in ServiceTarget.values)
      target.id: ServiceDescriptor.builtin(target),
    for (final service in customServices)
      service.id: ServiceDescriptor.custom(service),
  };
  final result = <ServiceDescriptor>[];
  final seen = <String>{};
  for (final id in order) {
    final descriptor = byId[id];
    if (descriptor != null && seen.add(id)) {
      result.add(descriptor);
    }
  }
  for (final entry in byId.entries) {
    if (seen.add(entry.key)) {
      result.add(entry.value);
    }
  }
  return result;
}

class ServiceCheck {
  const ServiceCheck(
    this.status, {
    this.delay,
    this.chains = const [],
    this.region,
    this.ip,
    this.checkedAt,
    this.coreEpoch = 0,
    this.routeVersion = 0,
  });

  factory ServiceCheck.of(ServiceCheckItem item) {
    return ServiceCheck(
      ServiceProbeStatus.byId(item.status),
      delay: item.delay > 0 ? item.delay : null,
      chains: item.chains,
      region: item.region.isEmpty ? null : item.region,
      ip: item.ip.isEmpty ? null : item.ip,
      checkedAt: item.checkedAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(item.checkedAt)
          : null,
      coreEpoch: item.coreEpoch,
      routeVersion: item.routeVersion,
    );
  }

  final ServiceProbeStatus status;
  final int? delay;
  final List<String> chains;
  final String? region;

  /// The address the service itself saw, which a node that routes the
  /// service out another way does not share with its other traffic.
  final String? ip;
  final DateTime? checkedAt;
  final int coreEpoch;
  final int routeVersion;

  String? get node => chains.firstOrNull;

  @override
  bool operator ==(Object other) =>
      other is ServiceCheck &&
      other.status == status &&
      other.delay == delay &&
      listEquals(other.chains, chains) &&
      other.region == region &&
      other.ip == ip &&
      other.checkedAt == checkedAt &&
      other.coreEpoch == coreEpoch &&
      other.routeVersion == routeVersion;

  @override
  int get hashCode => Object.hash(
    status,
    delay,
    Object.hashAll(chains),
    region,
    ip,
    checkedAt,
    coreEpoch,
    routeVersion,
  );

  @override
  String toString() =>
      'ServiceCheck(${status.id}, delay: $delay, node: $node, region: $region, '
      'ip: $ip)';
}

/// An empty [proxyName] lets the Core route by its rules; an empty [targets]
/// checks every service.
Future<Map<ServiceTarget, ServiceCheck>> checkServices(
  CoreController core, {
  String proxyName = '',
  List<ServiceTarget> targets = const [],
  Duration timeout = probeTimeoutDuration,
}) async {
  final items = await core.api.probeServices(
    ServiceCheckParams(
      proxyName: proxyName,
      names: targets.map((target) => target.id).toList(),
      timeout: timeout.inMilliseconds,
    ),
  );
  return {
    for (final item in items)
      ?ServiceTarget.byId(item.name): ServiceCheck.of(item),
  };
}

Future<Map<CustomServiceConfig, ServiceCheck>> checkCustomServices({
  String proxyName = '',
  int? mixedPort,
  int coreEpoch = 0,
  int routeVersion = 0,
  List<CustomServiceConfig> targets = const [],
  Duration timeout = probeTimeoutDuration,
  List<String> Function(List<String> hosts)? resolveChains,
}) async {
  if (targets.isEmpty) return const {};
  final useProxy =
      proxyName != directOutbound && mixedPort != null && mixedPort > 0;
  final results = await Future.wait(
    targets.map((target) async {
      final check = await _probeCustomUrl(
        target.url,
        mixedPort: useProxy ? mixedPort : null,
        timeout: timeout,
        coreEpoch: coreEpoch,
        routeVersion: routeVersion,
        resolveChains: resolveChains,
      );
      return MapEntry(target, check);
    }),
  );
  return Map<CustomServiceConfig, ServiceCheck>.fromEntries(results);
}

Future<ServiceCheck> _probeCustomUrl(
  String rawUrl, {
  int? mixedPort,
  required Duration timeout,
  required int coreEpoch,
  required int routeVersion,
  List<String> Function(List<String> hosts)? resolveChains,
}) async {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return ServiceCheck(
      ServiceProbeStatus.failed,
      checkedAt: DateTime.now(),
      coreEpoch: coreEpoch,
      routeVersion: routeVersion,
    );
  }
  final client = HttpClient()..connectionTimeout = timeout;
  if (mixedPort != null) {
    client.findProxy = (_) => 'PROXY $localhost:$mixedPort';
  } else {
    client.findProxy = (_) => 'DIRECT';
  }
  final sw = Stopwatch()..start();
  try {
    final request = await client.getUrl(uri).timeout(timeout);
    request.followRedirects = true;
    request.maxRedirects = 5;
    request.headers.set(HttpHeaders.userAgentHeader, browserUa);
    final response = await request.close().timeout(timeout);
    sw.stop();
    await response.drain<void>().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    final code = response.statusCode;
    final status = switch (code) {
      >= 200 && < 400 => ServiceProbeStatus.available,
      401 || 403 || 429 || 451 => ServiceProbeStatus.restricted,
      _ => ServiceProbeStatus.unavailable,
    };
    final hosts = <String>[
      uri.host,
      for (final redirect in response.redirects)
        if (redirect.location.host.isNotEmpty) redirect.location.host,
    ];
    List<String> chains;
    if (mixedPort == null) {
      chains = const [directOutbound];
    } else if (resolveChains != null) {
      chains = resolveChains(hosts);
      if (chains.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 220));
        chains = resolveChains(hosts);
      }
    } else {
      chains = const [];
    }
    return ServiceCheck(
      status,
      delay: sw.elapsedMilliseconds > 0 ? sw.elapsedMilliseconds : 1,
      chains: chains,
      checkedAt: DateTime.now(),
      coreEpoch: coreEpoch,
      routeVersion: routeVersion,
    );
  } on TimeoutException {
    return ServiceCheck(
      ServiceProbeStatus.timeout,
      checkedAt: DateTime.now(),
      coreEpoch: coreEpoch,
      routeVersion: routeVersion,
    );
  } catch (_) {
    return ServiceCheck(
      ServiceProbeStatus.failed,
      checkedAt: DateTime.now(),
      coreEpoch: coreEpoch,
      routeVersion: routeVersion,
    );
  } finally {
    client.close(force: true);
  }
}

IpInfo Function(String) _json(IpInfo Function(Map<String, dynamic>) parse) {
  return (body) => parse(jsonDecode(body) as Map<String, dynamic>);
}

final Map<String, IpInfo Function(String)> ipInfoSources = {
  'https://www.cloudflare.com/cdn-cgi/trace': IpInfo.fromCloudflareTrace,
  'https://api.ip.sb/geoip': _json(IpInfo.fromIpSbJson),
  'https://ipinfo.io/json': _json(IpInfo.fromIpInfoIoJson),
  'https://ipwho.is': _json(IpInfo.fromIpWhoIsJson),
  'https://get.geojs.io/v1/ip/geo.json': _json(IpInfo.fromGeoJsJson),
  'https://api.country.is': _json(IpInfo.fromCountryIsJson),
  'https://api.ipquery.io/?format=json': _json(IpInfo.fromIpQueryJson),
  'https://ident.me/json': _json(IpInfo.fromIdentMeJson),
};

/// Raw so the route stamp survives; [parseOutboundIp] reads the address.
Future<OutboundIpResult> lookupOutboundIp(
  CoreController core,
  String proxyName, {
  String? reuse,
  Duration timeout = outboundIpTimeoutDuration,
}) {
  return core.api.probeOutboundIp(
    OutboundIpParams(
      proxyName: proxyName,
      urls: ipInfoSources.keys.toList(),
      reuse: reuse,
      timeout: timeout.inMilliseconds,
    ),
  );
}

IpInfo? parseOutboundIp(OutboundIpResult result) {
  if (result.error != null || result.body.isEmpty) {
    return null;
  }
  final parse = ipInfoSources[result.url];
  if (parse == null) return null;
  try {
    return parse(result.body);
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}
