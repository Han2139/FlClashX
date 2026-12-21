import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _maxBundleMembers = 10;

class MergeProfileView extends ConsumerStatefulWidget {
  const MergeProfileView({super.key, this.profile});

  final Profile? profile;

  @override
  ConsumerState<MergeProfileView> createState() => _MergeProfileViewState();
}

class _MergeProfileViewState extends ConsumerState<MergeProfileView> {
  final _labelController = TextEditingController();
  late List<BundleMember> _members;
  final Map<int, String> _pendingUrls = {};
  var _pendingSeq = -1;
  late var _collapsed = widget.profile?.bundle?.collapsed ?? true;
  late var _nodesOnly = widget.profile?.bundle?.nodesOnly ?? false;
  late var _usageStyle =
      widget.profile?.bundle?.usageStyle ?? ProfileUsageStyle.ring;
  late int? _scriptId = widget.profile?.scriptId;
  List<BundleProxyEntry>? _bundleNodes;
  var _saving = false;

  int? get _id => widget.profile?.id;

  @override
  void initState() {
    super.initState();
    final profiles = ref.read(profilesProvider);
    _members = [
      for (final member
          in widget.profile?.bundle?.members ?? const <BundleMember>[])
        if (profiles.getProfile(member.id) != null) member,
    ];
    _labelController.text = widget.profile?.label ?? _defaultLabel(profiles);
    final profile = widget.profile;
    if (profile != null) {
      unawaited(_loadBundleNodes(profile));
    }
  }

  Future<void> _loadBundleNodes(Profile profile) async {
    final file = await profile.file;
    final nodes = await loadProfileProxies(file);
    if (!mounted) return;
    setState(() {
      _bundleNodes = nodes;
    });
  }

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  String _defaultLabel(List<Profile> profiles) {
    final l10n = currentAppLocalizations;
    final taken = {for (final profile in profiles) profile.realLabel};
    var index = 1;
    while (taken.contains(l10n.mergedSubscriptionName(index))) {
      index++;
    }
    return l10n.mergedSubscriptionName(index);
  }

  String _hostOf(String url) => switch (Uri.tryParse(url)?.host) {
    final host? when host.isNotEmpty => host,
    _ => url,
  };

  void _setMembers(List<BundleMember> members) {
    setState(() {
      _members = members;
      _pendingUrls.removeWhere(
        (id, _) => !members.any((member) => member.id == id),
      );
    });
  }

  bool _reachedLimit() {
    if (_members.length < _maxBundleMembers) return false;
    dialogs.showBanner(
      context.appLocalizations.bundleMemberLimit(_maxBundleMembers),
      level: BannerLevel.warning,
    );
    return true;
  }

  Future<void> _handleAddUrl([BundleMember? editing]) async {
    if (editing == null && _reachedLimit()) return;
    final value = await dialogs.showUrlInput(
      title: context.appLocalizations.bundleAddUrl,
      value: editing == null ? '' : (_pendingUrls[editing.id] ?? ''),
    );
    if (value == null || !mounted) return;
    final url = value.trim();
    final existing = ref
        .read(profilesProvider)
        .where(
          (profile) => profile.type == ProfileType.url && profile.url == url,
        )
        .firstOrNull;
    final entry = BundleMember(
      id: existing?.id ?? editing?.id ?? _pendingSeq--,
      prefix: editing?.prefix,
    );
    final duplicate = _members.any(
      (item) =>
          item.id != editing?.id &&
          (item.id == entry.id || _pendingUrls[item.id] == url),
    );
    if (existing == null && !duplicate) {
      _pendingUrls[entry.id] = url;
    }
    _setMembers([
      for (final item in _members)
        if (item.id != editing?.id) item else if (!duplicate) entry,
      if (editing == null && !duplicate) entry,
    ]);
  }

  Future<void> _handleEditPrefix(BundleMember member, String label) async {
    final l10n = context.appLocalizations;
    final fallback = bundlePrefixOf(label);
    final value = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.nodePrefix,
        value: member.prefix ?? fallback,
        resetValue: fallback,
        labelText: l10n.nodePrefix,
      ),
    );
    if (value == null || !mounted) return;
    final prefix = value.trim();
    _setMembers([
      for (final item in _members)
        item.id == member.id
            ? item.copyWith(prefix: prefix == fallback ? null : prefix)
            : item,
    ]);
  }

  Future<void> _importPending() async {
    final action = ref.read(profilesActionProvider.notifier);
    for (final member in List.of(_members)) {
      final url = _pendingUrls[member.id];
      if (url == null) continue;
      final imported = await action.importProfileForBundle(url);
      if (!mounted) return;
      _setMembers([
        for (final item in _members)
          item.id == member.id ? item.copyWith(id: imported.id) : item,
      ]);
    }
  }

  Future<void> _handleRegenerate(int id) async {
    await globalState.safeRun(
      () => ref
          .read(profilesActionProvider.notifier)
          .generateBundle(id, refresh: true),
      silence: false,
      title: context.appLocalizations.mergeProfile,
    );
    final refreshed = ref.read(profilesProvider).getProfile(id);
    if (refreshed != null && mounted) {
      unawaited(_loadBundleNodes(refreshed));
    }
  }

  void _handleHideNodes(Profile current, List<Profile> profiles) {
    showNestedSheet<void>(
      context,
      builder: (_) => _BundleHiddenNodesSheet(
        profile: current,
        members: _members,
        allProfiles: profiles,
        initialNodes: _bundleNodes,
      ),
    );
  }

  Future<void> _handleSave() async {
    if (_saving) return;
    if (_members.isEmpty) {
      dialogs.showBanner(
        context.appLocalizations.bundleNoMembers,
        level: BannerLevel.warning,
      );
      return;
    }
    setState(() {
      _saving = true;
    });
    try {
      final action = ref.read(profilesActionProvider.notifier);
      if (_pendingUrls.isNotEmpty) {
        final imported = await globalState.safeRun<bool>(
          () async {
            await _importPending();
            return true;
          },
          silence: false,
          title: context.appLocalizations.addProfile,
        );
        if (imported != true || !mounted) return;
      }
      final profiles = ref.read(profilesProvider);
      final text = _labelController.text.trim();
      final label = text.isNotEmpty
          ? text
          : widget.profile?.label ?? _defaultLabel(profiles);
      final members = List<BundleMember>.of(_members);
      final id = _id;
      if (id == null) {
        final created = await globalState.safeRun<bool>(
          () async {
            await action.createBundle(
              label: label,
              members: members,
              collapsed: _collapsed,
              nodesOnly: _nodesOnly,
              usageStyle: _usageStyle,
              scriptId: _scriptId,
            );
            return true;
          },
          silence: false,
          title: context.appLocalizations.mergeProfile,
        );
        if (created == true && mounted) {
          Navigator.of(context).pop();
        }
        return;
      }
      final latest = profiles.getProfile(id);
      final bundle = latest?.bundle;
      if (latest == null || bundle == null) return;
      final changed =
          !listEquals(bundle.members, members) ||
          bundle.nodesOnly != _nodesOnly;
      await globalState.safeRun(
        () => action.updateBundle(
          id: id,
          label: label,
          members: members,
          collapsed: _collapsed,
          nodesOnly: _nodesOnly,
          usageStyle: _usageStyle,
          scriptId: _scriptId,
          regenerate: changed,
        ),
        silence: false,
        title: context.appLocalizations.mergeProfile,
      );
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  Widget _buildMemberItem(
    BuildContext context,
    int index,
    List<Profile> profiles,
    Map<String, String> failures,
  ) {
    final l10n = context.appLocalizations;
    final member = _members[index];
    final pendingUrl = _pendingUrls[member.id];
    final label = pendingUrl != null
        ? _hostOf(pendingUrl)
        : (profiles.getProfile(member.id)?.realLabel ?? '${member.id}');
    final failure = failures[member.id.toString()];
    final prefix = member.prefix ?? bundlePrefixOf(label);
    return ReorderDragStartListener(
      key: ValueKey(member.id),
      index: index,
      child: Padding(
        padding: context.listInsets.page(),
        child: ItemPositionProvider(
          position: ItemPosition.get(index, _members.length),
          child: DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.dragHandle),
            title: EmojiText(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              pendingUrl != null
                  ? l10n.bundlePendingImport
                  : failure ??
                        (prefix.isEmpty
                            ? l10n.noNodePrefix
                            : l10n.nodePrefixValue(prefix)),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: failure != null
                  ? TextStyle(color: context.colorScheme.error)
                  : null,
            ),
            trailing: IconButton(
              tooltip: l10n.delete,
              onPressed: () => _setMembers(List.of(_members)..removeAt(index)),
              icon: const GlyphIcon(AppGlyphs.removeCircle),
            ),
            onPressed: () => pendingUrl != null
                ? _handleAddUrl(member)
                : _handleEditPrefix(member, label),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final profiles = ref.watch(profilesProvider);
    final scripts = ref.watch(scriptsProvider).value ?? const <Script>[];
    final current = _id == null ? null : profiles.getProfile(_id);
    final isUpdating =
        current != null && ref.watch(isUpdatingProvider(current.updatingKey));
    final failures = current?.bundle?.failures ?? const <String, String>{};
    final candidates = [
      for (final profile in profiles)
        if (profile.type != ProfileType.bundle &&
            profile.type != ProfileType.custom &&
            !_members.any((member) => member.id == profile.id))
          profile,
    ];
    final validScriptId = scripts.any((s) => s.id == _scriptId)
        ? _scriptId
        : null;
    final hiddenProxies = ref
        .watch(
          proxiesStyleSettingProvider.select(
            (state) => SelectValue(state.hiddenProxies),
          ),
        )
        .value;
    final hiddenInBundleCount = switch (_bundleNodes) {
      final nodes? when hiddenProxies.isNotEmpty =>
        nodes.where((node) => hiddenProxies.toSet().contains(node.name)).length,
      _ => 0,
    };

    return Scaffold(
      title: l10n.mergeProfile,
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: l10n.save,
        isLoading: _saving,
        onPressed: _saving ? null : _handleSave,
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: SizedBox(height: context.contentTopPadding),
          ),
          SliverPadding(
            padding: context.listInsets.page(bottom: 16),
            sliver: SliverToBoxAdapter(
              child: generateSection(
                items: [
                  FormRow(
                    title: l10n.name,
                    trailing: FormRowTextField(
                      controller: _labelController,
                      hintText: l10n.name,
                      textInputAction: TextInputAction.done,
                      inputFormatters: TextInputLimits.limit(
                        TextInputLimits.name,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (current != null)
            SliverPadding(
              padding: context.listInsets.page(bottom: 16),
              sliver: SliverToBoxAdapter(
                child: generateSection(
                  items: [
                    ListItem(
                      title: Text(l10n.bundleLastMerged),
                      subtitle: Text(
                        l10n.bundleReportDesc(
                          current.bundle?.report.proxies ?? 0,
                          current.bundle?.report.duplicates ?? 0,
                          current.bundle?.report.groups ?? 0,
                        ),
                      ),
                      trailing: isUpdating
                          ? const ActivityIndicator(size: 20)
                          : IconButton(
                              tooltip: l10n.sync,
                              onPressed: () => _handleRegenerate(current.id),
                              icon: const GlyphIcon(AppGlyphs.sync),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          if (_members.isNotEmpty) ...[
            SliverPadding(
              padding: context.listInsets.page(bottom: 6),
              sliver: SliverToBoxAdapter(
                child: Text(
                  l10n.bundleMembers,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
            SliverPrismReorderableList(
              itemCount: _members.length,
              itemBuilder: (context, index) =>
                  _buildMemberItem(context, index, profiles, failures),
              proxyDecorator: (child, index, animation) => commonProxyDecorator(
                _buildMemberItem(context, index, profiles, failures),
                index,
                animation,
              ),
              onReorderItem: (oldIndex, newIndex) {
                final next = List.of(_members);
                next.insert(newIndex, next.removeAt(oldIndex));
                _setMembers(next);
              },
            ),
            SliverPadding(
              padding: context.listInsets.page(top: 6, bottom: 16),
              sliver: SliverToBoxAdapter(
                child: Text(
                  l10n.bundleDedupTip,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
          ],
          SliverPadding(
            padding: context.listInsets.page(bottom: 16),
            sliver: SliverToBoxAdapter(
              child: generateSection(
                title: l10n.addBundleMember,
                items: [
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.cloudDownload),
                    title: Text(l10n.bundleAddUrl),
                    subtitle: Text(l10n.bundleAddUrlDesc),
                    onTap: _handleAddUrl,
                  ),
                  for (final profile in candidates)
                    ListItem(
                      leading: const GlyphIcon(AppGlyphs.addCircle),
                      title: EmojiText(
                        profile.realLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () {
                        if (_reachedLimit()) return;
                        _setMembers([
                          ..._members,
                          BundleMember(id: profile.id),
                        ]);
                      },
                    ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: context.listInsets.page(bottom: 24 + context.bottomInset),
            sliver: SliverToBoxAdapter(
              child: generateSection(
                title: l10n.settings,
                items: [
                  ListItem(
                    title: Text(l10n.bundleCollapse),
                    subtitle: Text(l10n.bundleCollapseDesc),
                    trailing: Switch(
                      value: _collapsed,
                      onChanged: (value) => setState(() => _collapsed = value),
                    ),
                  ),
                  ListItem(
                    title: Text(l10n.bundleNodesOnly),
                    subtitle: Text(l10n.bundleNodesOnlyDesc),
                    trailing: Switch(
                      value: _nodesOnly,
                      onChanged: (value) => setState(() => _nodesOnly = value),
                    ),
                  ),
                  ListItem<ProfileUsageStyle>.options(
                    title: Text(l10n.bundleUsageStyle),
                    options: ProfileUsageStyle.values,
                    value: _usageStyle,
                    textBuilder: (style) => switch (style) {
                      ProfileUsageStyle.ring => l10n.bundleUsageStyleRing,
                      ProfileUsageStyle.bar => l10n.bundleUsageStyleBar,
                      ProfileUsageStyle.concentric =>
                        l10n.bundleUsageStyleConcentric,
                    },
                    onChanged: (value) => setState(() => _usageStyle = value),
                  ),
                  if (current != null)
                    ListItem(
                      title: Text(l10n.hideProxy),
                      subtitle: Text(l10n.bundleHiddenNodesDesc),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 6,
                        children: [
                          if (hiddenInBundleCount > 0)
                            Text(
                              l10n.bundleHiddenNodesCount(hiddenInBundleCount),
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(
                                    color: context.colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          GlyphIcon(
                            AppGlyphs.chevronForward,
                            size: 16,
                            color: context.colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                      onTap: () => _handleHideNodes(current, profiles),
                    ),
                  if (scripts.isNotEmpty)
                    ListItem<int?>.options(
                      title: Text(l10n.script),
                      options: [null, for (final s in scripts) s.id],
                      value: validScriptId,
                      textBuilder: (id) => id == null
                          ? l10n.none
                          : (scripts
                                    .where((s) => s.id == id)
                                    .firstOrNull
                                    ?.label ??
                                '$id'),
                      onChanged: (value) => setState(() => _scriptId = value),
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

String _memberPrefixToken(BundleMember member, Profile? target) {
  final raw =
      member.prefix ?? (target != null ? bundlePrefixOf(target.realLabel) : '');
  final sanitized = raw
      .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
      .replaceAll(',', '，')
      .trim();
  if (sanitized.isEmpty) {
    return '';
  }
  return '[ $sanitized ] - ';
}

typedef _MemberFilterOption = ({String label, String token, int count});

class _BundleHiddenNodesSheet extends ConsumerStatefulWidget {
  const _BundleHiddenNodesSheet({
    required this.profile,
    required this.members,
    required this.allProfiles,
    this.initialNodes,
  });

  final Profile profile;
  final List<BundleMember> members;
  final List<Profile> allProfiles;
  final List<BundleProxyEntry>? initialNodes;

  @override
  ConsumerState<_BundleHiddenNodesSheet> createState() =>
      _BundleHiddenNodesSheetState();
}

class _BundleHiddenNodesSheetState
    extends ConsumerState<_BundleHiddenNodesSheet> {
  static const _gridSpacing = 8.0;

  List<BundleProxyEntry>? _nodes;
  late Set<String> _hidden;
  var _query = SearchQuery('');
  String? _selectedMemberToken;

  @override
  void initState() {
    super.initState();
    _nodes = widget.initialNodes;
    _hidden = ref.read(proxiesStyleSettingProvider).hiddenProxies.toSet();
    if (_nodes == null) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final file = await widget.profile.file;
    final nodes = await loadProfileProxies(file);
    if (!mounted) return;
    setState(() {
      _nodes = nodes;
    });
  }

  double _cardHeightOf(ProxyCardType cardType) {
    final measure = globalState.measure;
    final baseHeight =
        16 +
        measure.textHeight(AppTextStyle.subheadline) * 2 +
        measure.textHeight(AppTextStyle.footnote) +
        8 +
        4;
    return switch (cardType) {
      ProxyCardType.loose =>
        baseHeight + measure.textHeight(AppTextStyle.subheadline),
      ProxyCardType.standard => baseHeight,
      ProxyCardType.compact =>
        baseHeight - measure.textHeight(AppTextStyle.subheadline),
    };
  }

  List<_MemberFilterOption> _buildMemberOptions(List<BundleProxyEntry> nodes) {
    final options = <_MemberFilterOption>[];
    final seenTokens = <String>{};
    for (final member in widget.members) {
      final target = widget.allProfiles.getProfile(member.id);
      final label = (target?.realLabel ?? member.prefix ?? '').trim();
      final token = _memberPrefixToken(member, target);
      if (label.isEmpty || token.isEmpty || !seenTokens.add(token)) {
        continue;
      }
      var count = 0;
      for (final node in nodes) {
        if (node.name.startsWith(token)) {
          count++;
        }
      }
      if (count > 0) {
        options.add((label: label, token: token, count: count));
      }
    }
    return options;
  }

  void _toggleNode(String name, bool hidden) {
    setState(() {
      if (hidden) {
        _hidden.add(name);
      } else {
        _hidden.remove(name);
      }
    });
  }

  void _setVisibleHidden(List<BundleProxyEntry> visible, bool hidden) {
    if (visible.isEmpty) return;
    setState(() {
      if (hidden) {
        _hidden.addAll(visible.map((node) => node.name));
      } else {
        _hidden.removeAll(visible.map((node) => node.name));
      }
    });
  }

  void _invertVisibleHidden(List<BundleProxyEntry> visible) {
    if (visible.isEmpty) return;
    setState(() {
      for (final node in visible) {
        if (!_hidden.remove(node.name)) {
          _hidden.add(node.name);
        }
      }
    });
  }

  void _handleSave() {
    final nodes = _nodes;
    if (nodes != null) {
      final bundleSet = {for (final node in nodes) node.name};
      ref.read(proxiesStyleSettingProvider.notifier).update((state) {
        final preserved = [
          for (final name in state.hiddenProxies)
            if (!bundleSet.contains(name)) name,
        ];
        final newlyHidden = [
          for (final node in nodes)
            if (_hidden.contains(node.name)) node.name,
        ];
        return state.copyWith(hiddenProxies: [...preserved, ...newlyHidden]);
      });
    }
    Navigator.of(context).pop();
  }

  Widget _buildFilterChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      shape: AppShape.full,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: selected
              ? colorScheme.primary
              : context.raisedSurfaceLevel.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Text(
            label,
            maxLines: 1,
            style: AppTextStyle.footnote
                .of(context, emphasized: selected)
                .copyWith(
                  color: selected
                      ? colorScheme.onPrimary
                      : colorScheme.onSurface,
                ),
          ),
        ),
      ),
    );
  }

  Widget _buildProxyCard(
    BuildContext context,
    BundleProxyEntry node, {
    required bool isHidden,
    required ProxyCardType cardType,
  }) {
    final measure = globalState.measure;
    final maxLines = switch (cardType) {
      ProxyCardType.compact => 1,
      ProxyCardType.standard => 2,
      ProxyCardType.loose => 3,
    };
    final typeStyle = AppTextStyle.footnote
        .of(context)
        .copyWith(
          overflow: TextOverflow.ellipsis,
          color: context.colorScheme.onSurface.opacity80,
        );
    return Card(
      radius: AppCorner.lg,
      enterActionsOnRight: true,
      key: ValueKey(node.name),
      onPressed: () => _toggleNode(node.name, !isHidden),
      isSelected: isHidden,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Expanded(
                child: SizedBox(
                  height:
                      measure.textHeight(AppTextStyle.subheadline) * maxLines,
                  child: EmojiText(
                    node.name,
                    maxLines: maxLines,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.subheadline.of(context),
                  ),
                ),
              ),
              if (isHidden) const SelectionBadge(),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: measure.textHeight(AppTextStyle.footnote),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              spacing: 6,
              children: [
                Flexible(
                  child: Text(node.type, maxLines: 1, style: typeStyle),
                ),
                if (isHidden)
                  GlyphIcon(
                    AppGlyphs.eyeOff,
                    size: 14,
                    color: context.colorScheme.primary,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final proxyStyle = ref.watch(
      proxiesStyleSettingProvider.select(
        (state) => (cardType: state.cardType, layout: state.layout),
      ),
    );
    final nodes = _nodes;
    final memberOptions = nodes == null
        ? const <_MemberFilterOption>[]
        : _buildMemberOptions(nodes);
    final activeToken =
        memberOptions.any((item) => item.token == _selectedMemberToken)
        ? _selectedMemberToken
        : null;
    final filtered = nodes == null
        ? const <BundleProxyEntry>[]
        : [
            for (final node in nodes)
              if (activeToken == null || node.name.startsWith(activeToken))
                node,
          ].whereMatches(_query, (node) => [node.name, node.type]).toList();
    final hiddenVisibleCount = filtered
        .where((node) => _hidden.contains(node.name))
        .length;
    final allVisibleHidden =
        filtered.isNotEmpty && hiddenVisibleCount == filtered.length;
    final anyVisibleHidden = hiddenVisibleCount > 0;
    final cardHeight = _cardHeightOf(proxyStyle.cardType);

    return Scaffold(
      title: l10n.hideProxy,
      searchState: AppBarSearchState(
        onSearch: (query) {
          setState(() {
            _query = SearchQuery(query);
          });
        },
      ),
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: l10n.save,
        onPressed: nodes == null ? null : _handleSave,
      ),
      body: nodes == null
          ? const Center(child: ActivityIndicator(size: 28))
          : Builder(
              builder: (context) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: context.contentTopPadding),
                  if (memberOptions.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: context.listInsets.page(),
                        child: Row(
                          spacing: 8,
                          children: [
                            _buildFilterChip(
                              label: '${l10n.connectionsAll} (${nodes.length})',
                              selected: activeToken == null,
                              onTap: () =>
                                  setState(() => _selectedMemberToken = null),
                            ),
                            for (final option in memberOptions)
                              _buildFilterChip(
                                label: '${option.label} (${option.count})',
                                selected: activeToken == option.token,
                                onTap: () => setState(
                                  () => _selectedMemberToken = option.token,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  Padding(
                    padding: context.listInsets.page(bottom: 10),
                    child: Row(
                      spacing: 8,
                      children: [
                        Expanded(
                          child: Text(
                            '${l10n.bundleHiddenNodesCount(hiddenVisibleCount)} / ${filtered.length}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.footnote
                                .of(context)
                                .copyWith(
                                  color: context.colorScheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                        TonalButton(
                          size: TonalButtonSize.compact,
                          label: l10n.selectAll,
                          onPressed: allVisibleHidden || filtered.isEmpty
                              ? null
                              : () => _setVisibleHidden(filtered, true),
                        ),
                        TonalButton(
                          size: TonalButtonSize.compact,
                          label: l10n.invertSelection,
                          onPressed: filtered.isEmpty
                              ? null
                              : () => _invertVisibleHidden(filtered),
                        ),
                        TonalButton(
                          size: TonalButtonSize.compact,
                          label: l10n.cancelSelectAll,
                          onPressed: !anyVisibleHidden
                              ? null
                              : () => _setVisibleHidden(filtered, false),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: NullStatusSwitcher(
                      isEmpty: filtered.isEmpty,
                      isSearching: _query.isNotEmpty,
                      nullStatus: NullStatus(
                        illustration: NullStatusIllustration.proxies,
                        label: l10n.nullTip(l10n.proxies),
                      ),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final columns = getProxiesColumns(
                            constraints.maxWidth,
                            proxyStyle.layout,
                          );
                          return GridView.builder(
                            padding: context.listInsets.page(
                              bottom: 32 + context.bottomInset,
                            ),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: columns,
                                  mainAxisSpacing: _gridSpacing,
                                  crossAxisSpacing: _gridSpacing,
                                  mainAxisExtent: cardHeight,
                                ),
                            itemCount: filtered.length,
                            itemBuilder: (context, index) {
                              final node = filtered[index];
                              return _buildProxyCard(
                                context,
                                node,
                                isHidden: _hidden.contains(node.name),
                                cardType: proxyStyle.cardType,
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
