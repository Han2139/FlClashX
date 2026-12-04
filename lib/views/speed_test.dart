import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/speed_test_store.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/features.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _speedTestDurations = [5, 10, 15, 20];
const _directTarget = 'DIRECT';

String _formatBandwidthValue(double bps) {
  final mbps = bps / 1e6;
  if (mbps >= 1000) return (mbps / 1000).toStringAsFixed(2);
  return mbps.toStringAsFixed(1);
}

String _formatBandwidthUnit(double bps) => bps / 1e6 >= 1000 ? 'Gbps' : 'Mbps';

String _formatBandwidth(double bps) => bps > 0
    ? '${_formatBandwidthValue(bps)} ${_formatBandwidthUnit(bps)}'
    : '—';

String _formatMs(double value) => value > 0 ? '${value.round()} ms' : '—';

String _providerLabel(SpeedTestProvider provider) => switch (provider) {
  SpeedTestProvider.apple => 'Apple',
  SpeedTestProvider.cloudflare => 'Cloudflare',
  SpeedTestProvider.speedtest => 'Speedtest.net',
};

String _phaseLabel(BuildContext context, SpeedTestPhase phase) {
  final l10n = context.appLocalizations;
  return switch (phase) {
    SpeedTestPhase.connecting => l10n.speedTestConnecting,
    SpeedTestPhase.latency => l10n.speedTestLatency,
    SpeedTestPhase.download => l10n.download,
    SpeedTestPhase.upload => l10n.upload,
    SpeedTestPhase.done => l10n.speedTestDone,
  };
}

String _errorLabel(BuildContext context, String error) {
  final l10n = context.appLocalizations;
  return switch (error) {
    'rejected' => l10n.speedTestErrorRejected,
    'blocked' => l10n.speedTestErrorBlocked,
    'unavailable' => l10n.speedTestErrorUnavailable,
    'timeout' => l10n.timeout,
    'cancelled' => l10n.speedTestErrorCancelled,
    _ => error,
  };
}

String _serverLine(SpeedTestServer? server, SpeedTestProvider provider) {
  if (server == null) return _providerLabel(provider);
  final parts = <String>[
    if (RegExp(r'^[A-Z]{2}$').hasMatch(server.country) &&
        server.country != 'XX')
      '${server.country.countryFlagEmoji} ${server.country}'
    else if (server.country.length > 2)
      server.country,
    if (server.city.isNotEmpty) server.city,
    if (server.colo.isNotEmpty) server.colo,
    if (server.sponsor.isNotEmpty) server.sponsor,
    _providerLabel(provider),
  ];
  return parts.join(' · ');
}

String _exitRegionOf(SpeedTestState? state) {
  final info = state?.exitInfo;
  if (info == null) return '';
  final code = (info['countryCode'] ?? info['country_code'] ?? '').toString();
  final city = (info['city'] ?? '').toString();
  final country = (info['country'] ?? '').toString();
  final isp = (info['isp'] ?? info['org'] ?? '').toString();
  final parts = <String>[
    if (RegExp(r'^[A-Z]{2}$').hasMatch(code)) code.countryFlagEmoji,
    if (city.isNotEmpty) city else if (country.isNotEmpty) country,
    if (isp.isNotEmpty) isp,
  ];
  return parts.join(' ');
}

class SpeedTestView extends ConsumerStatefulWidget {
  const SpeedTestView({super.key, this.initialProxy = ''});

  final String initialProxy;

  @override
  ConsumerState<SpeedTestView> createState() => _SpeedTestViewState();
}

class _SpeedTestViewState extends ConsumerState<SpeedTestView>
    with CoreEventListener {
  SpeedTestSettings _settings = const SpeedTestSettings();
  late String _proxy = widget.initialProxy;
  SpeedTestState? _state;
  SpeedTestState? _probe;
  var _probing = false;
  var _probeSerial = 0;
  var _testing = false;
  var _records = <SpeedTestRecord>[];
  var _downloadSamples = <double>[];
  var _uploadSamples = <double>[];
  var _sampleRevision = 0;

  @override
  void initState() {
    super.initState();
    coreEventManager.addListener(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    coreEventManager.removeListener(this);
    if (_testing || _probing) {
      unawaited(
        ref.read(coreHandlerProvider).cancelSpeedTest().catchError((_) => true),
      );
    }
    super.dispose();
  }

  @override
  void onSpeedTest(SpeedTestState state) {
    if (!mounted || !_testing) return;
    setState(() {
      _state = state;
      if (state.phase == SpeedTestPhase.download && state.speed > 0) {
        _downloadSamples = [..._downloadSamples, state.speed];
        _sampleRevision++;
      } else if (state.phase == SpeedTestPhase.upload && state.speed > 0) {
        _uploadSamples = [..._uploadSamples, state.speed];
        _sampleRevision++;
      }
    });
  }

  Future<void> _load() async {
    final data = await speedTestStore.load();
    if (!mounted) return;
    setState(() {
      _settings = data.settings.normalized;
      _records = data.records;
    });
    unawaited(_runProbe());
  }

  Future<void> _persist() async {
    await speedTestStore.save(
      SpeedTestData(settings: _settings, records: _records),
    );
  }

  String _effectiveProxy(List<Group> groups) {
    if (_proxy.isEmpty || _proxy == _directTarget) return _proxy;
    final exists = groups.any(
      (group) =>
          group.name == _proxy ||
          group.all.any((proxy) => proxy.name == _proxy),
    );
    return exists ? _proxy : '';
  }

  String _requestProxy() {
    final running = ref.read(isStartProvider);
    return running ? _effectiveProxy(ref.read(groupsProvider)) : '';
  }

  Future<void> _runProbe() async {
    if (_testing) return;
    final serial = ++_probeSerial;
    setState(() {
      _probing = true;
    });
    try {
      final result = await ref
          .read(coreHandlerProvider)
          .probeSpeedTest(_settings.toParams(_requestProxy()));
      if (!mounted || serial != _probeSerial || _testing) return;
      setState(() {
        _probe = result;
        _probing = false;
      });
    } catch (_) {
      if (!mounted || serial != _probeSerial) return;
      setState(() {
        _probing = false;
      });
    }
  }

  Future<void> _startTest() async {
    if (_testing) return;
    final proxy = _requestProxy();
    setState(() {
      _testing = true;
      _probing = false;
      _downloadSamples = [];
      _uploadSamples = [];
      _sampleRevision++;
      _state = SpeedTestState(
        provider: _settings.provider,
        protocol: _settings.protocol.value,
        streams: _settings.multiThread
            ? SpeedTestSettingsExt.multiThreadStreams
            : 1,
        duration: _settings.duration,
        phase: SpeedTestPhase.connecting,
      );
    });
    try {
      final result = await ref
          .read(coreHandlerProvider)
          .startSpeedTest(_settings.toParams(proxy));
      if (!mounted) return;
      final shouldSave =
          result.error.isEmpty && (result.download > 0 || result.upload > 0);
      setState(() {
        _testing = false;
        _state = result;
        _probe = result;
        if (shouldSave) {
          _records = [
            SpeedTestRecord(
              time: DateTime.now().millisecondsSinceEpoch,
              proxy: proxy,
              result: result,
            ),
            ..._records,
          ].take(50).toList();
        }
      });
      if (shouldSave) {
        unawaited(_persist());
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _state = (_state ?? const SpeedTestState()).copyWith(
          phase: SpeedTestPhase.done,
          error: compactError(error),
        );
      });
    }
  }

  Future<void> _stopTest() async {
    if (!_testing) return;
    try {
      await ref.read(coreHandlerProvider).cancelSpeedTest();
    } catch (_) {}
  }

  void _updateSettings(SpeedTestSettings next, {bool reprobe = true}) {
    final normalized = next.normalized;
    setState(() {
      _settings = normalized;
    });
    unawaited(_persist());
    if (reprobe && !_testing) {
      unawaited(_runProbe());
    }
  }

  Future<void> _openProxyPicker() async {
    final groups = ref.read(groupsProvider);
    final selected = await showNestedSheet<String>(
      context,
      builder: (_) => _SpeedTestProxyPicker(
        groups: groups,
        current: _effectiveProxy(groups),
      ),
    );
    if (selected == null || !mounted || selected == _proxy) return;
    setState(() {
      _proxy = selected;
      _probe = null;
    });
    unawaited(_runProbe());
  }

  Future<void> _openSettingsSheet() async {
    await showNestedSheet<void>(
      context,
      builder: (_) => _SpeedTestSettingsSheet(
        settings: _settings,
        proxy: _requestProxy(),
        onChanged: (next) => _updateSettings(next),
      ),
    );
  }

  Future<void> _openHistorySheet() async {
    await showNestedSheet<void>(
      context,
      builder: (_) => _SpeedTestHistorySheet(
        records: _records,
        onClear: () {
          setState(() {
            _records = [];
          });
          unawaited(_persist());
        },
      ),
    );
  }

  double _displaySpeed(SpeedTestState? current) {
    if (current == null) return 0;
    if (_testing) {
      if (current.phase == SpeedTestPhase.download ||
          current.phase == SpeedTestPhase.upload) {
        return current.speed;
      }
      return 0;
    }
    if (current.download > 0) return current.download;
    return current.upload;
  }

  String _proxyLabel(BuildContext context, List<Group> groups) {
    final l10n = context.appLocalizations;
    final effective = _effectiveProxy(groups);
    if (!ref.watch(isStartProvider)) {
      return l10n.speedTestDirectCoreStopped;
    }
    if (effective.isEmpty) return l10n.speedTestFollowRules;
    if (effective == _directTarget) return l10n.direct;
    return effective;
  }

  Widget _buildHeroCard(BuildContext context, SpeedTestState? current) {
    final l10n = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final speed = _displaySpeed(current);
    final phase = current?.phase;
    final isUpload = _testing && phase == SpeedTestPhase.upload;
    final activeSamples = isUpload
        ? _uploadSamples
        : _downloadSamples.isNotEmpty
        ? _downloadSamples
        : _uploadSamples;
    final chartColor = isUpload
        ? DashboardColors.of(context).series2
        : colorScheme.primary;
    final statusText = _testing && phase != null
        ? _phaseLabel(context, phase)
        : current != null && current.error.isNotEmpty
        ? _errorLabel(context, current.error)
        : current?.phase == SpeedTestPhase.done
        ? l10n.download
        : l10n.speedTestReady;
    final hasError = !_testing && (current?.error.isNotEmpty ?? false);

    return DashboardCard(
      clipBehavior: Clip.antiAlias,
      padding: EdgeInsets.zero,
      child: Stack(
        children: [
          if (activeSamples.length >= 2)
            Positioned(
              left: -3,
              right: -3,
              bottom: -3,
              height: 84,
              child: RepaintBoundary(
                child: LineChart(
                  values: activeSamples,
                  revision: _sampleRevision,
                  capacity: math.max(activeSamples.length, 24),
                  minScale: 10e6,
                  baselineRatio: 1,
                  color: chartColor,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    GlyphIcon(
                      AppGlyphs.speed,
                      size: 18,
                      color: hasError ? colorScheme.error : colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        statusText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DashboardText.cardTitle(
                          context,
                        ).copyWith(color: hasError ? colorScheme.error : null),
                      ),
                    ),
                    DashboardChip(
                      label: _providerLabel(_settings.provider),
                      tone: DashboardChipTone.idle,
                    ),
                    const SizedBox(width: 6),
                    DashboardChip(
                      label: current != null && current.protocol.isNotEmpty
                          ? current.protocolLabel
                          : _settings.protocol.label,
                      tone: (current?.fallback ?? false)
                          ? DashboardChipTone.warn
                          : DashboardChipTone.idle,
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Center(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: speed > 0
                              ? _formatBandwidthValue(speed)
                              : '0.0',
                          style: AppTextStyle.largeTitle
                              .of(context, emphasized: true)
                              .toTabular
                              .copyWith(fontSize: 46, height: 1.05),
                        ),
                        TextSpan(
                          text: ' ${_formatBandwidthUnit(speed)}',
                          style: AppTextStyle.title3
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                    maxLines: 1,
                  ),
                ),
                const SizedBox(height: 12),
                ClipRSuperellipse(
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    height: 6,
                    color: colorScheme.surfaceContainerHighest,
                    alignment: AlignmentDirectional.centerStart,
                    child: FractionallySizedBox(
                      widthFactor: _testing
                          ? (current?.progress ?? 0).clamp(0.02, 1.0)
                          : current?.phase == SpeedTestPhase.done && !hasError
                          ? 1.0
                          : 0.0,
                      child: Container(color: chartColor),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Center(
                  child: TonalButton(
                    size: TonalButtonSize.bar,
                    glyph: _testing ? AppGlyphs.close : AppGlyphs.bolt,
                    label: _testing ? l10n.stop : l10n.speedTestStart,
                    onPressed: _testing ? _stopTest : _startTest,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricsGrid(BuildContext context, SpeedTestState? current) {
    final l10n = context.appLocalizations;
    final loadedParts = <String>[
      if ((current?.downloadLatency ?? 0) > 0)
        '↓${current!.downloadLatency.round()}',
      if ((current?.uploadLatency ?? 0) > 0)
        '↑${current!.uploadLatency.round()}',
    ];
    final loadedText = loadedParts.isEmpty
        ? '—'
        : '${loadedParts.join(' ')} ms';
    final rpmText = (current?.rpm ?? 0) > 0 ? '${current!.rpm} RPM' : null;
    final jitterText = (current?.jitter ?? 0) > 0
        ? '${l10n.speedTestJitter} ${current!.jitter.round()} ms'
        : null;

    return Column(
      spacing: 10,
      children: [
        Row(
          spacing: 10,
          children: [
            Expanded(
              child: _MetricTile(
                glyph: AppGlyphs.arrowDown,
                glyphColor: context.colorScheme.primary,
                label: l10n.download,
                value: _formatBandwidth(current?.download ?? 0),
                sublabel: (current?.bytes ?? 0) > 0
                    ? current!.bytes.traffic.show
                    : null,
              ),
            ),
            Expanded(
              child: _MetricTile(
                glyph: AppGlyphs.arrowUp,
                glyphColor: DashboardColors.of(context).series2,
                label: l10n.upload,
                value: _formatBandwidth(current?.upload ?? 0),
                sublabel:
                    '${_settings.multiThread ? SpeedTestSettingsExt.multiThreadStreams : 1}x · ${_settings.duration}s',
              ),
            ),
          ],
        ),
        Row(
          spacing: 10,
          children: [
            Expanded(
              child: _MetricTile(
                glyph: AppGlyphs.clock,
                label: l10n.speedTestLatency,
                value: _formatMs(current?.latency ?? 0),
                sublabel: jitterText,
              ),
            ),
            Expanded(
              child: _MetricTile(
                glyph: AppGlyphs.speed,
                label: l10n.speedTestLoadedLatency,
                value: loadedText,
                sublabel: rpmText,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildInfoSection(BuildContext context, SpeedTestState? info) {
    final l10n = context.appLocalizations;
    final groups = ref.watch(groupsProvider);
    final isStart = ref.watch(isStartProvider);
    final exitIp = info?.exitIp ?? '';
    final exitRegion = _exitRegionOf(info);
    final chains = info?.outbound?.chains ?? const <String>[];
    final routeText = chains.isNotEmpty
        ? chains.reversed.join(' → ')
        : (info?.direct ?? !isStart)
        ? l10n.direct
        : '—';
    final ruleText = [
      if ((info?.outbound?.rule ?? '').isNotEmpty) info!.outbound!.rule,
      if ((info?.outbound?.rulePayload ?? '').isNotEmpty)
        info!.outbound!.rulePayload,
    ].join(', ');
    final serverText = _serverLine(info?.server, _settings.provider);

    return generateSection(
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.target),
          title: Text(l10n.speedTestRouteTarget),
          subtitle: Text(_proxyLabel(context, groups)),
          trailing: _testing ? null : const GlyphIcon(AppGlyphs.chevronForward),
          onTap: _testing || !isStart ? null : _openProxyPicker,
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.connections),
          title: Text(l10n.outboundIp),
          subtitle: Text(
            _probing && exitIp.isEmpty
                ? l10n.loading
                : exitIp.isEmpty
                ? '—'
                : exitRegion.isEmpty
                ? exitIp
                : '$exitIp · $exitRegion',
          ),
          trailing: exitIp.isNotEmpty
              ? const GlyphIcon(AppGlyphs.chevronForward)
              : null,
          onTap: exitIp.isEmpty
              ? null
              : () => showIpQualitySheet(context, ip: exitIp),
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.proxies),
          title: Text(l10n.speedTestOutboundChain),
          subtitle: Text(
            ruleText.isEmpty ? routeText : '$routeText ($ruleText)',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.radar),
          title: Text(l10n.speedTestServer),
          subtitle: Text(
            _probing && info?.server == null ? l10n.loading : serverText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final current = _state ?? _probe;
    return Scaffold(
      title: l10n.speedTest,
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.clock,
          tooltip: l10n.speedTestHistory,
          onPressed: _openHistorySheet,
        ),
        IconButtonData(
          glyph: AppGlyphs.sliders,
          tooltip: l10n.settings,
          onPressed: _testing ? null : _openSettingsSheet,
        ),
      ],
      body: ListView(
        padding: context.listInsets.page(
          top: context.contentTopPadding,
          bottom: 24 + context.bottomInset,
        ),
        children: [
          _buildHeroCard(context, _state),
          const SizedBox(height: 12),
          _buildMetricsGrid(context, _state),
          const SizedBox(height: 16),
          _buildInfoSection(context, current),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.glyph,
    required this.label,
    required this.value,
    this.glyphColor,
    this.sublabel,
  });

  final Glyph glyph;
  final Color? glyphColor;
  final String label;
  final String value;
  final String? sublabel;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return DashboardCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: 6,
            children: [
              GlyphIcon(
                glyph,
                size: 16,
                color: glyphColor ?? colorScheme.onSurfaceVariant,
              ),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.title3.of(context, emphasized: true).toTabular,
          ),
          const SizedBox(height: 2),
          Text(
            sublabel ?? ' ',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _SpeedTestProxyPicker extends StatelessWidget {
  const _SpeedTestProxyPicker({required this.groups, required this.current});

  final List<Group> groups;
  final String current;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final seen = <String>{};
    final nodes = <String>[];
    for (final group in groups) {
      for (final proxy in group.all) {
        if (proxy.name == _directTarget ||
            proxy.name == 'REJECT' ||
            proxy.name == 'PASS') {
          continue;
        }
        if (seen.add(proxy.name)) {
          nodes.add(proxy.name);
        }
      }
    }
    return Scaffold(
      title: l10n.speedTestRouteTarget,
      body: ListView(
        padding: context.listInsets.page(
          top: context.contentTopPadding,
          bottom: 20 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              ListItem(
                title: Text(l10n.speedTestFollowRules),
                trailing: current.isEmpty
                    ? const GlyphIcon(AppGlyphs.check)
                    : null,
                onTap: () => Navigator.of(context).pop(''),
              ),
              ListItem(
                title: Text(l10n.direct),
                trailing: current == _directTarget
                    ? const GlyphIcon(AppGlyphs.check)
                    : null,
                onTap: () => Navigator.of(context).pop(_directTarget),
              ),
            ],
          ),
          if (groups.isNotEmpty) ...[
            const SizedBox(height: 16),
            generateSection(
              title: l10n.proxyGroup,
              items: [
                for (final group in groups)
                  ListItem(
                    title: EmojiText(
                      group.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: group.now != null && group.now!.isNotEmpty
                        ? EmojiText(
                            group.now!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )
                        : null,
                    trailing: current == group.name
                        ? const GlyphIcon(AppGlyphs.check)
                        : null,
                    onTap: () => Navigator.of(context).pop(group.name),
                  ),
              ],
            ),
          ],
          if (nodes.isNotEmpty) ...[
            const SizedBox(height: 16),
            generateSection(
              title: l10n.proxies,
              items: [
                for (final name in nodes)
                  ListItem(
                    title: EmojiText(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: current == name
                        ? const GlyphIcon(AppGlyphs.check)
                        : null,
                    onTap: () => Navigator.of(context).pop(name),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _SpeedTestSettingsSheet extends ConsumerStatefulWidget {
  const _SpeedTestSettingsSheet({
    required this.settings,
    required this.proxy,
    required this.onChanged,
  });

  final SpeedTestSettings settings;
  final String proxy;
  final ValueChanged<SpeedTestSettings> onChanged;

  @override
  ConsumerState<_SpeedTestSettingsSheet> createState() =>
      _SpeedTestSettingsSheetState();
}

class _SpeedTestSettingsSheetState
    extends ConsumerState<_SpeedTestSettingsSheet> {
  late SpeedTestSettings _settings = widget.settings;
  List<SpeedTestNode>? _servers;
  var _loadingServers = false;

  void _update(SpeedTestSettings next) {
    setState(() {
      _settings = next;
    });
    widget.onChanged(next);
  }

  Future<void> _pickServer() async {
    setState(() {
      _loadingServers = true;
    });
    try {
      final list = await ref
          .read(coreHandlerProvider)
          .getSpeedTestServers(
            proxy: widget.proxy,
            useSystemDns: _settings.useSystemDns,
          );
      if (!mounted) return;
      setState(() {
        _servers = list;
        _loadingServers = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingServers = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final servers = _servers;
    return Scaffold(
      title: l10n.settings,
      body: ListView(
        padding: context.listInsets.page(
          top: context.contentTopPadding,
          bottom: 20 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              ListItem<SpeedTestProvider>.options(
                title: Text(l10n.speedTestProvider),
                options: SpeedTestProvider.values,
                value: _settings.provider,
                textBuilder: _providerLabel,
                onChanged: (value) {
                  _update(
                    _settings.copyWith(
                      provider: value,
                      server: value == SpeedTestProvider.speedtest
                          ? _settings.server
                          : null,
                    ),
                  );
                },
              ),
              ListItem<SpeedTestProtocol>.options(
                title: Text(l10n.speedTestProtocol),
                options: const [
                  SpeedTestProtocol.http2,
                  SpeedTestProtocol.quic,
                ],
                value: _settings.protocol == SpeedTestProtocol.quic
                    ? SpeedTestProtocol.quic
                    : SpeedTestProtocol.http2,
                textBuilder: (value) => value.label,
                onChanged: (value) {
                  _update(_settings.copyWith(protocol: value));
                },
              ),
              ListItem<int>.options(
                title: Text(l10n.speedTestDuration),
                options: _speedTestDurations,
                value: _speedTestDurations.contains(_settings.duration)
                    ? _settings.duration
                    : 10,
                textBuilder: (value) => '${value}s',
                onChanged: (value) {
                  _update(_settings.copyWith(duration: value));
                },
              ),
              ListItem(
                title: Text(l10n.speedTestMultiThread),
                subtitle: Text(l10n.speedTestMultiThreadDesc),
                trailing: Switch(
                  value: _settings.multiThread,
                  onChanged: (value) =>
                      _update(_settings.copyWith(multiThread: value)),
                ),
              ),
              ListItem(
                title: Text(l10n.speedTestSystemDns),
                trailing: Switch(
                  value: _settings.useSystemDns,
                  onChanged: (value) =>
                      _update(_settings.copyWith(useSystemDns: value)),
                ),
              ),
            ],
          ),
          if (_settings.provider == SpeedTestProvider.speedtest) ...[
            const SizedBox(height: 16),
            generateSection(
              title: l10n.speedTestServer,
              items: [
                ListItem(
                  title: Text(l10n.speedTestAutoServer),
                  trailing: _settings.server == null
                      ? const GlyphIcon(AppGlyphs.check)
                      : null,
                  onTap: () => _update(_settings.copyWith(server: null)),
                ),
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.refresh),
                  title: Text(l10n.speedTestLoadServers),
                  trailing: _loadingServers
                      ? const ActivityIndicator(size: 18)
                      : null,
                  onTap: _loadingServers ? null : _pickServer,
                ),
                if (servers != null)
                  for (final node in servers)
                    ListItem(
                      title: Text(
                        node.sponsor.isNotEmpty ? node.sponsor : node.host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          if (node.name.isNotEmpty) node.name,
                          if (node.cc.isNotEmpty) node.cc,
                          if (node.latency > 0) '${node.latency.round()} ms',
                        ].join(' · '),
                      ),
                      trailing: _settings.server?.host == node.host
                          ? const GlyphIcon(AppGlyphs.check)
                          : null,
                      onTap: () => _update(_settings.copyWith(server: node)),
                    ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _SpeedTestHistorySheet extends StatelessWidget {
  const _SpeedTestHistorySheet({required this.records, required this.onClear});

  final List<SpeedTestRecord> records;
  final VoidCallback onClear;

  String _formatTime(int millis) {
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    return Scaffold(
      title: l10n.speedTestHistory,
      iconActions: [
        if (records.isNotEmpty)
          IconButtonData(
            glyph: AppGlyphs.delete,
            tooltip: l10n.delete,
            onPressed: () {
              onClear();
              Navigator.of(context).pop();
            },
          ),
      ],
      body: records.isEmpty
          ? NullStatus(
              label: l10n.nullTip(l10n.speedTestHistory),
              illustration: NullStatusIllustration.requests,
            )
          : ListView(
              padding: context.listInsets.page(
                top: context.contentTopPadding,
                bottom: 20 + context.bottomInset,
              ),
              children: [
                generateSection(
                  items: [
                    for (final record in records)
                      ListItem(
                        title: Text(
                          '↓ ${_formatBandwidth(record.result.download)}   ↑ ${_formatBandwidth(record.result.upload)}',
                          style: AppTextStyle.subheadline
                              .of(context, emphasized: true)
                              .toTabular,
                        ),
                        subtitle: Text(
                          [
                            _formatTime(record.time),
                            if (record.proxy.isNotEmpty) record.proxy,
                            _providerLabel(record.result.provider),
                            if (record.result.latency > 0)
                              '${record.result.latency.round()} ms',
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}
