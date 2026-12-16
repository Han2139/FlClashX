import 'package:fl_clash/common/mixin.dart';
import 'package:fl_clash/core/service_probe.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'app.dart';
import 'config.dart';
import 'core.dart';
import 'route_state.dart';
import 'routed_probe.dart';

part 'generated/service_status.g.dart';

@Riverpod(keepAlive: true)
class ServiceStatus extends _$ServiceStatus
    with RoutedProbe<ServiceTarget, ServiceCheck> {
  @override
  RoutedProbeState<ServiceTarget, ServiceCheck> build() => buildProbe();

  @override
  bool get recheckFailures => true;

  @override
  bool isFailure(ServiceCheck value) =>
      value.status == ServiceProbeStatus.timeout ||
      value.status == ServiceProbeStatus.failed;

  @override
  Future<Map<ServiceTarget, ProbeAnswer<ServiceCheck>>> probe(
    ServiceTarget target,
    RouteState route,
  ) async {
    final checks = await checkServices(
      ref.read(coreHandlerProvider),
      proxyName: route.proxied ? '' : directOutbound,
      targets: [target],
    );
    final check = checks[target];
    return {
      if (check != null)
        target: ProbeAnswer(
          value: check,
          coreEpoch: check.coreEpoch,
          routeVersion: check.routeVersion,
          timedOut: check.status == ServiceProbeStatus.timeout,
        ),
    };
  }
}

@Riverpod(keepAlive: true)
class CustomServiceStatus extends _$CustomServiceStatus
    with RoutedProbe<CustomServiceConfig, ServiceCheck> {
  @override
  RoutedProbeState<CustomServiceConfig, ServiceCheck> build() => buildProbe();

  @override
  bool get recheckFailures => true;

  @override
  bool isFailure(ServiceCheck value) =>
      value.status == ServiceProbeStatus.timeout ||
      value.status == ServiceProbeStatus.failed;

  List<String> _resolveHostsChains(List<String> hosts) {
    final normalized = [
      for (final h in hosts)
        if (h.trim().isNotEmpty) h.trim().toLowerCase(),
    ];
    if (normalized.isEmpty) return const [];
    final recent = ref.read(requestsProvider).recentReversed(120);
    for (final item in recent) {
      if (item.chains.isEmpty) continue;
      final itemHost = item.metadata.host.trim().toLowerCase();
      if (itemHost.isEmpty) continue;
      for (final target in normalized) {
        if (itemHost == target ||
            itemHost.endsWith('.$target') ||
            target.endsWith('.$itemHost')) {
          return item.chains;
        }
      }
    }
    return const [];
  }

  @override
  Future<Map<CustomServiceConfig, ProbeAnswer<ServiceCheck>>> probe(
    CustomServiceConfig target,
    RouteState route,
  ) async {
    final mixedPort = ref.read(
      patchClashConfigProvider.select((state) => state.mixedPort),
    );
    final checks = await checkCustomServices(
      proxyName: route.proxied ? '' : directOutbound,
      mixedPort: route.proxied ? mixedPort : null,
      coreEpoch: route.coreEpoch,
      routeVersion: route.routeVersion,
      targets: [target],
      resolveChains: _resolveHostsChains,
    );
    final check = checks[target];
    return {
      if (check != null)
        target: ProbeAnswer(
          value: check,
          coreEpoch: check.coreEpoch,
          routeVersion: check.routeVersion,
          timedOut: check.status == ServiceProbeStatus.timeout,
        ),
    };
  }
}

/// How many of [enabledServiceEntries] the dashboard card has room for, which
/// its sheet marks as shown there.
@Riverpod(keepAlive: true)
class ShownServiceCount extends _$ShownServiceCount
    with AutoDisposeNotifierMixin {
  @override
  int build() => 4;
}

@riverpod
List<ServiceTarget> serviceTargets(Ref ref) {
  final order = ref.watch(
    appSettingProvider.select((state) => SelectValue(state.serviceOrder)),
  );
  return orderServiceTargets(order.value);
}

@riverpod
List<ServiceTarget> enabledServiceTargets(Ref ref) {
  final targets = ref.watch(serviceTargetsProvider);
  final disabled = ref.watch(
    appSettingProvider.select((state) => SelectValue(state.disabledServices)),
  );
  final enabled = [
    for (final target in targets)
      if (!disabled.value.contains(target.id)) target,
  ];
  return enabled.isEmpty ? targets : enabled;
}

@riverpod
List<ServiceDescriptor> serviceEntries(Ref ref) {
  final order = ref.watch(
    appSettingProvider.select((state) => SelectValue(state.serviceOrder)),
  );
  final custom = ref.watch(
    appSettingProvider.select((state) => SelectValue(state.customServices)),
  );
  return orderServiceDescriptors(order.value, custom.value);
}

@riverpod
List<ServiceDescriptor> enabledServiceEntries(Ref ref) {
  final entries = ref.watch(serviceEntriesProvider);
  final disabled = ref.watch(
    appSettingProvider.select((state) => SelectValue(state.disabledServices)),
  );
  final enabled = [
    for (final entry in entries)
      if (!disabled.value.contains(entry.id)) entry,
  ];
  return enabled.isEmpty ? entries : enabled;
}
