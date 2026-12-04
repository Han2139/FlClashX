import 'dart:math';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/features/features.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/providers/service_status.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'card.dart';

String _statusLabel(BuildContext context, ServiceProbeStatus status) {
  final localizations = context.appLocalizations;
  return switch (status) {
    ServiceProbeStatus.available => localizations.serviceAvailable,
    ServiceProbeStatus.restricted => localizations.serviceRestricted,
    ServiceProbeStatus.unavailable => localizations.serviceUnavailable,
    ServiceProbeStatus.disallowedIsp => localizations.serviceDisallowedIsp,
    ServiceProbeStatus.blocked => localizations.serviceBlocked,
    ServiceProbeStatus.unsupportedRegion =>
      localizations.serviceUnsupportedRegion,
    ServiceProbeStatus.originalsOnly => localizations.serviceOriginalsOnly,
    ServiceProbeStatus.comingSoon => localizations.serviceComingSoon,
    ServiceProbeStatus.timeout => localizations.timeout,
    ServiceProbeStatus.failed => localizations.serviceFailed,
  };
}

Color _statusColor(BuildContext context, ServiceProbeStatus status) {
  final colorScheme = context.colorScheme;
  return switch (status) {
    ServiceProbeStatus.available => colorScheme.success,
    ServiceProbeStatus.restricted ||
    ServiceProbeStatus.disallowedIsp ||
    ServiceProbeStatus.blocked ||
    ServiceProbeStatus.unsupportedRegion ||
    ServiceProbeStatus.originalsOnly ||
    ServiceProbeStatus.comingSoon => colorScheme.warning,
    ServiceProbeStatus.unavailable ||
    ServiceProbeStatus.timeout ||
    ServiceProbeStatus.failed => colorScheme.error,
  };
}

(String, Color) _statusOf(
  BuildContext context,
  ServiceCheck? check,
  ProbePhase phase,
) {
  final localizations = context.appLocalizations;
  final idle = context.colorScheme.onSurfaceVariant;
  if (phase == ProbePhase.probing) {
    return (localizations.loading, idle);
  }
  if (check != null) {
    return (
      _statusLabel(context, check.status),
      _statusColor(context, check.status),
    );
  }
  if (phase == ProbePhase.failed) {
    return (
      _statusLabel(context, ServiceProbeStatus.failed),
      context.colorScheme.error,
    );
  }
  return (localizations.servicePending, idle);
}

class _ServiceView {
  _ServiceView(this.target, ProbeEntry<ServiceCheck> entry)
    : phase = entry.phase,
      check = entry.value;

  final ServiceDescriptor target;
  final ProbePhase phase;
  final ServiceCheck? check;

  bool get loading => phase == ProbePhase.probing && check == null;

  bool get abnormal => switch (check) {
    final check? => check.status != ServiceProbeStatus.available,
    null => phase == ProbePhase.failed,
  };

  (String, Color) statusOf(BuildContext context) => switch (check) {
    ServiceCheck(status: ServiceProbeStatus.available, :final delay) => (
      delay != null
          ? '$delay ms'
          : _statusLabel(context, ServiceProbeStatus.available),
      context.colorScheme.onSurfaceVariant,
    ),
    final ServiceCheck check => (
      _statusLabel(context, check.status),
      _statusColor(context, check.status),
    ),
    null => _statusOf(context, null, phase),
  };

  Color? dotOf(BuildContext context) => switch (check) {
    final check? => _statusColor(context, check.status),
    null when phase == ProbePhase.failed => context.colorScheme.error,
    null => null,
  };
}

const serviceStatusCountOptions = [2, 4, 6, 8];

class ServiceStatusCard extends ConsumerStatefulWidget {
  const ServiceStatusCard({super.key, this.columns = 2});

  final int columns;

  @override
  ConsumerState<ServiceStatusCard> createState() => _ServiceStatusCardState();
}

class _ServiceStatusCardState extends ConsumerState<ServiceStatusCard> {
  late final ServiceStatus _services;
  late final CustomServiceStatus _customServices;
  Set<ServiceDescriptor> _shown = const {};
  Set<ServiceDescriptor> _watched = const {};
  int? _shownCount;
  var _syncScheduled = false;

  @override
  void initState() {
    super.initState();
    _services = ref.read(serviceStatusProvider.notifier);
    _customServices = ref.read(customServiceStatusProvider.notifier);
  }

  @override
  void dispose() {
    for (final entry in _watched) {
      _unwatchEntry(entry);
    }
    super.dispose();
  }

  void _watchEntry(ServiceDescriptor entry) {
    if (entry.builtin case final target?) {
      _services.watch(target);
    } else if (entry.custom case final custom?) {
      _customServices.watch(custom);
    }
  }

  void _unwatchEntry(ServiceDescriptor entry) {
    if (entry.builtin case final target?) {
      _services.unwatch(target);
    } else if (entry.custom case final custom?) {
      _customServices.unwatch(custom);
    }
  }

  void _refreshEntries(Iterable<ServiceDescriptor> entries) {
    final builtins = <ServiceTarget>[];
    final customs = <CustomServiceConfig>[];
    for (final entry in entries) {
      if (entry.builtin case final target?) {
        builtins.add(target);
      } else if (entry.custom case final custom?) {
        customs.add(custom);
      }
    }
    if (builtins.isNotEmpty) _services.refresh(builtins);
    if (customs.isNotEmpty) _customServices.refresh(customs);
  }

  void _syncShown(Set<ServiceDescriptor> shown, int count) {
    if (setEquals(shown, _shown) && count == _shownCount) return;
    _shown = shown;
    _shownCount = count;
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (!mounted) return;
      ref.read(shownServiceCountProvider.notifier).value = _shownCount!;
      final shown = _shown;
      for (final target in shown.difference(_watched)) {
        _watchEntry(target);
      }
      for (final target in _watched.difference(shown)) {
        _unwatchEntry(target);
      }
      _watched = shown;
    });
  }

  @override
  Widget build(BuildContext context) {
    final density = DashboardDensityScope.of(context);
    final mobile = !density.isDesktop;
    final appLocalizations = context.appLocalizations;
    final allEnabled = ref.watch(enabledServiceEntriesProvider);
    final shownCount = mobile
        ? ref
              .watch(
                appSettingProvider.select((state) => state.serviceStatusCount),
              )
              .clamp(1, max(1, allEnabled.length))
              .toInt()
        : 2 * widget.columns;
    final stacked = widget.columns == 1;
    final shown = allEnabled.take(shownCount).toList();
    _syncShown(shown.toSet(), shownCount);
    final state = ref.watch(serviceStatusProvider);
    final customState = ref.watch(customServiceStatusProvider);
    ProbeEntry<ServiceCheck> entryOf(ServiceDescriptor item) =>
        item.builtin != null
        ? state.entryOf(item.builtin!)
        : customState.entryOf(item.custom!);
    bool isLoading(ServiceDescriptor item) => item.builtin != null
        ? state.isLoading(item.builtin!)
        : customState.isLoading(item.custom!);
    final services = [
      for (final target in shown) _ServiceView(target, entryOf(target)),
    ];
    final problems = services.where((service) => service.abnormal).length;
    final verdict = problems > 0
        ? DashboardChip(
            label: appLocalizations.serviceAbnormalCount(problems),
            tone: DashboardChipTone.warn,
          )
        : services.every((service) => service.check != null)
        ? DashboardChip(
            label: appLocalizations.serviceAllAvailable,
            tone: DashboardChipTone.ok,
          )
        : null;
    Future<void> openSheet() => showServiceStatusSheet(context);
    final scale = DashboardDensityScope.scaleOf(context);
    final grid = _ServiceGrid(
      services: services,
      columns: widget.columns,
      fill: !mobile,
      cellHeight:
          (mobile
              ? 44
              : density.isCompact
              ? 40
              : 46) *
          scale,
      gap: density.isCompact ? 6 : 8,
    );
    return DashboardCard(
      semanticLabel: appLocalizations.serviceStatus,
      onTap: mobile ? openSheet : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: mobile ? MainAxisSize.min : MainAxisSize.max,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.radar,
            title: appLocalizations.serviceStatus,
            chevron: mobile,
            trailing: [
              if (!stacked) ?verdict,
              if (!mobile)
                Transform.translate(
                  offset: const Offset(8, 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!stacked)
                        _CheckAllButton(
                          loading: shown.any(isLoading),
                          onPressed: () => _refreshEntries(shown),
                        ),
                      DashboardIconButton(
                        glyph: AppGlyphs.chevronForward,
                        tooltip: appLocalizations.serviceStatus,
                        onPressed: openSheet,
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (mobile) const SizedBox(height: 12) else const Spacer(),
          grid,
        ],
      ),
    );
  }
}

class _ServiceGrid extends StatelessWidget {
  const _ServiceGrid({
    required this.services,
    required this.columns,
    required this.fill,
    required this.cellHeight,
    required this.gap,
  });

  final List<_ServiceView> services;
  final int columns;

  /// Holds two rows on a fixed-height card, a single row growing into tiles.
  final bool fill;
  final double cellHeight;
  final double gap;

  @override
  Widget build(BuildContext context) {
    if (fill && services.length <= columns) {
      return SizedBox(
        height: cellHeight * 2 + gap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap,
          children: [
            for (final service in services)
              Expanded(
                child: _ServiceCell(
                  service: service,
                  height: cellHeight,
                  tile: true,
                ),
              ),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      children: [
        for (var start = 0; start < services.length; start += columns)
          Row(
            spacing: gap,
            children: [
              for (final service in services.skip(start).take(columns))
                Expanded(
                  child: _ServiceCell(service: service, height: cellHeight),
                ),
            ],
          ),
      ],
    );
  }
}

class _ServiceCell extends StatelessWidget {
  const _ServiceCell({
    required this.service,
    required this.height,
    this.tile = false,
  });

  static const _inset = 7.0;

  // Lines the text up with the 12 a cell keeps clear at its end.
  static const _tileText = EdgeInsetsDirectional.fromSTEB(5, 0, 5, 3);

  final _ServiceView service;
  final double height;

  final bool tile;

  @override
  Widget build(BuildContext context) {
    final (label, color) = service.statusOf(context);
    final status = AppTextStyle.caption1
        .of(context, emphasized: true)
        .toTabular
        .copyWith(color: color);
    final badge = _ServiceBadge(
      target: service.target,
      size: height - _inset * 2,
      radius: DashboardCorner.tab - _inset,
      color: DashboardColors.of(context).card,
      ink: context.colorScheme.onSurfaceVariant,
      dot: service.dotOf(context),
    );
    final text = ExcludeSemantics(
      child: service.loading
          ? SkeletonText(width: 44, style: status)
          : Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: status,
            ),
    );
    return Semantics(
      label: service.target.label,
      value: label,
      liveRegion: true,
      child: Tooltip(
        message: '${service.target.label}\n$label',
        excludeFromSemantics: true,
        child: tile
            ? DashboardBlock(
                radius: DashboardCorner.tab,
                padding: const EdgeInsets.all(_inset),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    badge,
                    Padding(padding: _tileText, child: text),
                  ],
                ),
              )
            : SizedBox(
                height: height,
                child: DashboardBlock(
                  radius: DashboardCorner.tab,
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    _inset,
                    0,
                    8,
                    0,
                  ),
                  child: Row(
                    spacing: 6,
                    children: [
                      badge,
                      Expanded(child: text),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

class _CheckAllButton extends StatelessWidget {
  const _CheckAllButton({required this.loading, required this.onPressed});

  final bool loading;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const SizedBox.square(
        dimension: 32,
        child: Center(child: ActivityIndicator(size: 18)),
      );
    }
    return DashboardIconButton(
      glyph: AppGlyphs.bolt,
      tooltip: context.appLocalizations.serviceCheckAll,
      onPressed: onPressed,
    );
  }
}

mixin _NodeAddressWatch<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  late final OutboundIpProbe _ips;
  String? _node;

  @override
  void initState() {
    super.initState();
    _ips = ref.read(outboundIpProbeProvider.notifier);
  }

  @override
  void dispose() {
    _showNode(null);
    super.dispose();
  }

  void _showNode(String? node) {
    final previous = _node;
    if (node == previous) return;
    _node = node;
    if (node != null) _ips.watch(node);
    if (previous != null) _ips.unwatch(previous);
  }
}

/// Node names tend to carry their own flag emoji, so a service shows where
/// its traffic leaves from as a flag and the address instead, and falls
/// back to the node only when the address could not be looked up.
class _OutboundIpLine extends StatelessWidget {
  const _OutboundIpLine({
    required this.address,
    required this.region,
    required this.pending,
    required this.fallback,
    required this.style,
  });

  final String? address;
  final String? region;
  final bool pending;
  final String? fallback;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final address = this.address;
    final fallback = this.fallback;
    final flag = region;
    if (flag == null && address == null && !pending && fallback == null) {
      return _NoValue(style: style);
    }
    final line = Row(
      spacing: 4,
      children: [
        if (flag != null)
          Text(
            flag.countryFlagEmoji,
            style: style?.copyWith(fontFamily: FontFamily.twEmoji.value),
          ),
        if (address != null)
          Flexible(
            child: IpQualityText(ip: address, style: style),
          )
        else if (pending)
          Flexible(child: SkeletonText(width: 88, style: style))
        else if (fallback != null)
          Flexible(
            child: Text(
              fallback,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
      ],
    );
    if (address == null) return line;
    return Tooltip(
      message: context.appLocalizations.outboundIp,
      child: PressRegion(
        onTap: () => showIpQualitySheet(context, ip: address),
        shape: AppShape.xs,
        overlay: PressRegion.focusOverlay,
        child: line,
      ),
    );
  }
}

class _NoValue extends StatelessWidget {
  const _NoValue({this.style});

  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Text(
        '—',
        style: style?.copyWith(color: context.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// The status dot sits in a notch cleared from the tile rather than on a ring
/// painted in the surface colour, which differs between the card and the rows.
class _ServiceBadge extends StatelessWidget {
  const _ServiceBadge({
    required this.target,
    required this.size,
    this.radius,
    this.dot,
    this.enabled = true,
    this.color,
    this.ink,
  });

  static const _glyphShare = 0.56;

  final ServiceDescriptor target;
  final double size;
  final double? radius;
  final Color? dot;
  final bool enabled;
  final Color? color;
  final Color? ink;

  String _monogramOf(String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return '?';
    return String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final fgColor =
        ink ??
        (enabled
            ? colorScheme.onSurfaceVariant
            : colorScheme.onSurfaceVariant.opacity38);
    final iconName = target.icon;
    return CustomPaint(
      size: Size.square(size),
      painter: _BadgePainter(
        color: color ?? context.raisedSurfaceLevel.colorOf(colorScheme),
        radius: radius ?? AppCorner.fit(size),
        dot: dot,
        dotRadius: max(size / 10, 4),
        ring: max(size / 16, 2),
      ),
      child: SizedBox.square(
        dimension: size,
        child: Center(
          child: iconName != null
              ? SvgPicture.asset(
                  'assets/images/services/$iconName.svg',
                  width: size * _glyphShare,
                  height: size * _glyphShare,
                  excludeFromSemantics: true,
                  theme: SvgTheme(currentColor: fgColor),
                )
              : Text(
                  _monogramOf(target.label),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: size * 0.44,
                    fontWeight: FontWeight.w700,
                    height: 1,
                    color: enabled
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant.opacity38,
                  ),
                ),
        ),
      ),
    );
  }
}

class _BadgePainter extends CustomPainter {
  const _BadgePainter({
    required this.color,
    required this.radius,
    required this.dot,
    required this.dotRadius,
    required this.ring,
  });

  final Color color;
  final double radius;
  final Color? dot;
  final double dotRadius;
  final double ring;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final tile = RSuperellipse.fromRectAndRadius(
      bounds,
      Radius.circular(radius),
    );
    final dot = this.dot;
    if (dot == null) {
      canvas.drawRSuperellipse(tile, Paint()..color = color);
      return;
    }
    final center = size.bottomRight(Offset(-dotRadius, -dotRadius));
    final gap = Path()
      ..addOval(Rect.fromCircle(center: center, radius: dotRadius + ring));
    canvas
      ..drawPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRSuperellipse(tile),
          gap,
        ),
        Paint()..color = color,
      )
      ..drawCircle(center, dotRadius, Paint()..color = dot);
  }

  @override
  bool shouldRepaint(_BadgePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.dot != dot ||
      oldDelegate.dotRadius != dotRadius ||
      oldDelegate.ring != ring;
}

Future<void> showServiceStatusSheet(BuildContext context) {
  return showNestedSheet<void>(
    context,
    builder: (_) => const ServiceStatusSheet(),
  );
}

/// Every enabled service, read from the cache and checked only on request.
class ServiceStatusSheet extends ConsumerWidget {
  const ServiceStatusSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final targets = ref.watch(enabledServiceEntriesProvider);
    final state = ref.watch(serviceStatusProvider);
    final customState = ref.watch(customServiceStatusProvider);
    final services = ref.read(serviceStatusProvider.notifier);
    final customServices = ref.read(customServiceStatusProvider.notifier);
    final localizations = context.appLocalizations;

    ProbeEntry<ServiceCheck> entryOf(ServiceDescriptor item) =>
        item.builtin != null
        ? state.entryOf(item.builtin!)
        : customState.entryOf(item.custom!);
    bool isLoading(ServiceDescriptor item) => item.builtin != null
        ? state.isLoading(item.builtin!)
        : customState.isLoading(item.custom!);
    void refreshAll() {
      final builtins = [for (final t in targets) ?t.builtin];
      final customs = [for (final t in targets) ?t.custom];
      if (builtins.isNotEmpty) services.refresh(builtins);
      if (customs.isNotEmpty) customServices.refresh(customs);
    }

    return Scaffold(
      title: localizations.serviceStatus,
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.bolt,
          tooltip: localizations.serviceCheckAll,
          isLoading: targets.any(isLoading),
          onPressed: refreshAll,
        ),
        IconButtonData(
          glyph: AppGlyphs.sliders,
          tooltip: localizations.serviceManage,
          onPressed: () => Navigator.of(
            context,
          ).push(PagedSheetRoute(builder: (_) => const ServiceManageView())),
        ),
      ],
      body: CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverToBoxAdapter(
            child: SizedBox(height: context.contentTopPadding),
          ),
          SliverPadding(
            padding: context.listInsets.page(bottom: 16 + context.bottomInset),
            sliver: SliverPrismList(
              itemCount: targets.length,
              itemBuilder: (context, index) {
                final target = targets[index];
                return ItemPositionProvider(
                  position: ItemPosition.get(index, targets.length),
                  child: _ServiceRow(
                    target: target,
                    entry: entryOf(target),
                    onCheck: () {
                      if (target.builtin case final b?) {
                        services.refresh([b]);
                      } else if (target.custom case final c?) {
                        customServices.refresh([c]);
                      }
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class ServiceManageView extends ConsumerWidget {
  const ServiceManageView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final targets = ref.watch(serviceEntriesProvider);
    final enabled = ref.watch(enabledServiceEntriesProvider);
    final settings = ref.read(appSettingProvider.notifier);
    final l10n = context.appLocalizations;

    void reorder(int oldIndex, int newIndex) {
      settings.update(
        (state) => state.copyWith(
          serviceOrder: [
            for (final target in targets.copyAndReorder(oldIndex, newIndex))
              target.id,
          ],
        ),
      );
    }

    void toggle(ServiceDescriptor target, bool value) {
      settings.update((state) {
        final disabled = {...state.disabledServices};
        if (value) {
          disabled.remove(target.id);
        } else {
          disabled.add(target.id);
        }
        return state.copyWith(disabledServices: disabled.toList());
      });
    }

    void openCustomEditor([CustomServiceConfig? editing]) {
      Navigator.of(context).push(
        PagedSheetRoute<void>(
          builder: (_) => _CustomServiceEditorView(editing: editing),
        ),
      );
    }

    void deleteCustom(CustomServiceConfig service) {
      settings.update((state) {
        return state.copyWith(
          customServices: [
            for (final item in state.customServices)
              if (item.id != service.id) item,
          ],
          serviceOrder: [
            for (final id in state.serviceOrder)
              if (id != service.id) id,
          ],
          disabledServices: [
            for (final id in state.disabledServices)
              if (id != service.id) id,
          ],
        );
      });
    }

    final isMobile = ref.watch(isMobileViewProvider);
    final selectedCount = ref.watch(
      appSettingProvider.select((state) => state.serviceStatusCount),
    );
    final shown = enabled
        .take(isMobile ? selectedCount : ref.watch(shownServiceCountProvider))
        .toSet();

    Widget itemAt(int index) {
      final target = targets[index];
      final isEnabled = enabled.contains(target);
      final locked = isEnabled && enabled.length == 1;
      final custom = target.custom;
      return _ServiceManageItem(
        key: ValueKey(target.id),
        target: target,
        index: index,
        position: ItemPosition.get(index, targets.length),
        enabled: isEnabled,
        shown: shown.contains(target),
        onChanged: locked ? null : (value) => toggle(target, value),
        onEdit: custom == null ? null : () => openCustomEditor(custom),
        onDelete: custom == null ? null : () => deleteCustom(custom),
      );
    }

    return Scaffold(
      title: l10n.serviceManage,
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.addCircle,
          tooltip: l10n.serviceAddCustom,
          onPressed: () => openCustomEditor(),
        ),
      ],
      body: CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverToBoxAdapter(
            child: SizedBox(height: context.contentTopPadding),
          ),
          if (isMobile)
            SliverPadding(
              padding: context.listInsets.page(bottom: 16),
              sliver: SliverToBoxAdapter(
                child: generateSection(
                  items: [
                    ListItem<int>.options(
                      title: Text(l10n.serviceStatusCount),
                      options: serviceStatusCountOptions,
                      value: serviceStatusCountOptions.contains(selectedCount)
                          ? selectedCount
                          : 4,
                      textBuilder: (value) => '$value',
                      onChanged: (value) {
                        settings.update(
                          (state) => state.copyWith(serviceStatusCount: value),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          SliverPrismReorderableList(
            itemBuilder: (_, index) => itemAt(index),
            itemCount: targets.length,
            proxyDecorator: (child, index, animation) =>
                commonProxyDecorator(itemAt(index), index, animation),
            onReorderItem: reorder,
          ),
          SliverPadding(
            padding: context.listInsets.page(
              top: 16,
              bottom: 16 + context.bottomInset,
            ),
            sliver: SliverToBoxAdapter(
              child: generateSection(
                items: [
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.addCircle),
                    title: Text(l10n.serviceAddCustom),
                    trailing: const GlyphIcon(AppGlyphs.chevronForward),
                    onTap: () => openCustomEditor(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CustomServiceEditorView extends ConsumerStatefulWidget {
  const _CustomServiceEditorView({this.editing});

  final CustomServiceConfig? editing;

  @override
  ConsumerState<_CustomServiceEditorView> createState() =>
      _CustomServiceEditorViewState();
}

class _CustomServiceEditorViewState
    extends ConsumerState<_CustomServiceEditorView> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.editing?.label ?? '',
  );
  late final TextEditingController _urlController = TextEditingController(
    text: widget.editing?.url ?? '',
  );
  String? _errorText;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  String _normalizeUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.contains('://')) return trimmed;
    return 'https://$trimmed';
  }

  void _handleSave() {
    final l10n = context.appLocalizations;
    final normalized = _normalizeUrl(_urlController.text);
    final uri = Uri.tryParse(normalized);
    final scheme = uri?.scheme.toLowerCase();
    if (uri == null ||
        (scheme != 'http' && scheme != 'https') ||
        uri.host.isEmpty) {
      setState(() {
        _errorText = l10n.serviceCustomUrlInvalid;
      });
      return;
    }
    final customLabel = _nameController.text.trim();
    final label = customLabel.isNotEmpty ? customLabel : uri.host;
    final settings = ref.read(appSettingProvider.notifier);
    final editing = widget.editing;
    if (editing != null) {
      final updated = editing.copyWith(label: label, url: normalized);
      settings.update(
        (state) => state.copyWith(
          customServices: [
            for (final item in state.customServices)
              item.id == editing.id ? updated : item,
          ],
        ),
      );
    } else {
      final id = 'custom-${DateTime.now().microsecondsSinceEpoch}';
      final created = CustomServiceConfig(
        id: id,
        label: label,
        url: normalized,
      );
      settings.update(
        (state) => state.copyWith(
          customServices: [...state.customServices, created],
          serviceOrder: [
            id,
            ...state.serviceOrder.where((existing) => existing != id),
          ],
        ),
      );
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final isEdit = widget.editing != null;
    return Scaffold(
      title: isEdit ? l10n.serviceEditCustom : l10n.serviceAddCustom,
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: l10n.save,
        onPressed: _handleSave,
      ),
      body: CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverToBoxAdapter(
            child: SizedBox(height: context.contentTopPadding),
          ),
          SliverPadding(
            padding: context.listInsets.page(bottom: 16),
            sliver: SliverToBoxAdapter(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: colorScheme.primary.opacity10,
                  shape: AppShape.lg,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: GlyphIcon(
                          AppGlyphs.info,
                          size: 18,
                          color: colorScheme.primary,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          l10n.serviceCustomGuide,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: context.listInsets.page(bottom: 16 + context.bottomInset),
            sliver: SliverToBoxAdapter(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  generateSection(
                    items: [
                      FormRow(
                        title: l10n.serviceCustomName,
                        trailing: FormRowTextField(
                          controller: _nameController,
                          hintText: l10n.serviceCustomNameHint,
                          textInputAction: TextInputAction.next,
                        ),
                      ),
                      FormRow(
                        title: l10n.serviceCustomUrl,
                        trailing: FormRowTextField(
                          controller: _urlController,
                          hintText: l10n.serviceCustomUrlHint,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.done,
                        ),
                      ),
                    ],
                  ),
                  if (_errorText != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        _errorText!,
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const _rowBadgeSize = 40.0;
const _rowStatusShare = 0.5;
const _rowBadgeInset = 12.0;
// Concentric with the corners DecorationListItem gives the ends of a run.
const _rowBadgeRadius = AppCorner.listGroup - _rowBadgeInset;

class _ServiceManageItem extends StatelessWidget {
  const _ServiceManageItem({
    super.key,
    required this.target,
    required this.index,
    required this.position,
    required this.enabled,
    required this.shown,
    required this.onChanged,
    this.onEdit,
    this.onDelete,
  });

  final ServiceDescriptor target;
  final int index;
  final ItemPosition position;
  final bool enabled;
  final bool shown;
  final ValueChanged<bool>? onChanged;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    final subtitleText = [
      if (shown) context.appLocalizations.serviceShownOnDashboard,
      ?target.url,
    ].join(' · ');
    return ReorderDragStartListener(
      index: index,
      child: Padding(
        padding: context.listInsets.page(),
        child: ItemPositionProvider(
          position: position,
          child: DecorationListItem(
            minVerticalPadding: _rowBadgeInset,
            minHeight: _rowBadgeSize + 2 * _rowBadgeInset,
            contentPadding: EdgeInsetsDirectional.only(
              start: _rowBadgeInset,
              end: context.listInsets.trailing - Switch.edgeInset,
            ),
            onPressed: onChanged == null ? null : () => onChanged(!enabled),
            leading: _ServiceBadge(
              target: target,
              size: _rowBadgeSize,
              radius: _rowBadgeRadius,
              enabled: enabled,
            ),
            title: Text(
              target.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: enabled
                  ? null
                  : TextStyle(color: context.colorScheme.onSurfaceVariant),
            ),
            subtitle: subtitleText.isNotEmpty
                ? Text(
                    subtitleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onEdit != null)
                  IconButton(
                    tooltip: context.appLocalizations.edit,
                    onPressed: onEdit,
                    icon: const GlyphIcon(AppGlyphs.edit, size: 18),
                  ),
                if (onDelete != null)
                  IconButton(
                    tooltip: context.appLocalizations.delete,
                    onPressed: onDelete,
                    icon: GlyphIcon(
                      AppGlyphs.delete,
                      size: 18,
                      color: context.colorScheme.error,
                    ),
                  ),
                Switch(value: enabled, onChanged: onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ServiceRow extends ConsumerStatefulWidget {
  const _ServiceRow({
    required this.target,
    required this.entry,
    required this.onCheck,
  });

  final ServiceDescriptor target;
  final ProbeEntry<ServiceCheck> entry;
  final VoidCallback onCheck;

  @override
  ConsumerState<_ServiceRow> createState() => _ServiceRowState();
}

class _ServiceRowState extends ConsumerState<_ServiceRow>
    with _NodeAddressWatch<_ServiceRow> {
  @override
  Widget build(BuildContext context) {
    final secondary = AppTextStyle.footnote
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    final target = widget.target;
    final entry = widget.entry;
    final check = entry.value;
    final loading = entry.isLoading;
    final serviceIp = check?.ip;
    final node = check?.node;
    _showNode(serviceIp == null ? node : null);
    final ipEntry = serviceIp == null && node != null
        ? ref.watch(
            outboundIpProbeProvider.select((state) => state.entryOf(node)),
          )
        : null;
    final outboundIp = ipEntry?.value;
    final service = _ServiceView(target, entry);
    return LayoutBuilder(
      builder: (context, constraints) => DecorationListItem(
        minVerticalPadding: _rowBadgeInset,
        minHeight: _rowBadgeSize + 2 * _rowBadgeInset,
        contentPadding: EdgeInsetsDirectional.only(
          start: _rowBadgeInset,
          end: context.listInsets.trailing,
        ),
        onPressed: loading ? null : widget.onCheck,
        leading: _ServiceBadge(
          target: target,
          size: _rowBadgeSize,
          radius: _rowBadgeRadius,
          dot: loading
              ? context.colorScheme.onSurfaceVariant
              : service.dotOf(context),
        ),
        title: Text(target.label, maxLines: 1, overflow: TextOverflow.ellipsis),
        // A one-line tile is shorter than a two-line one, so the line is always
        // there and a check does not resize the row.
        subtitle: loading
            ? SkeletonText(width: 96, style: secondary)
            : _OutboundIpLine(
                address: serviceIp ?? outboundIp?.ip,
                region: serviceIp != null
                    ? check?.region
                    : outboundIp?.countryCode ?? check?.region,
                pending:
                    ipEntry != null &&
                    ipEntry.phase != ProbePhase.failed &&
                    outboundIp == null,
                fallback: node,
                style: secondary,
              ),
        trailing: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: constraints.maxWidth * _rowStatusShare,
          ),
          child: _ServiceRowStatus(service: service, loading: loading),
        ),
      ),
    );
  }
}

class _ServiceRowStatus extends StatelessWidget {
  const _ServiceRowStatus({required this.service, required this.loading});

  final _ServiceView service;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final (label, color) = service.statusOf(context);
    final style = AppTextStyle.footnote
        .of(context, emphasized: true)
        .toTabular
        .copyWith(color: color);
    if (loading) {
      return SkeletonText(width: 44, style: style);
    }
    return TooltipText(
      text: Text(
        label,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.end,
        style: style,
      ),
    );
  }
}
