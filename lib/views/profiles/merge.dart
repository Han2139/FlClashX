import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/proxies/common.dart';
import 'package:fl_clash/views/proxies/group_tabs.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yaml/yaml.dart';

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
  late Set<String> _draftGlobalHidden;
  late Map<String, Set<String>> _draftGroupHidden;
  var _hiddenDraftDirty = false;
  var _saving = false;

  int? get _id => widget.profile?.id;

  @override
  void initState() {
    super.initState();
    final profiles = ref.read(profilesProvider);
    final proxiesStyle = ref.read(proxiesStyleSettingProvider);
    _draftGlobalHidden = proxiesStyle.hiddenProxies.toSet();
    _draftGroupHidden = {
      for (final entry in proxiesStyle.hiddenGroupProxies.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.toSet(),
    };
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
    unawaited(
      BaseNavigator.push(
        context,
        _BundleHiddenNodesPage(
          profile: current,
          members: _members,
          allProfiles: profiles,
          initialNodes: _bundleNodes,
          initialGlobalHidden: _draftGlobalHidden,
          initialGroupHidden: _draftGroupHidden,
          onDraftChanged: (nextGlobal, nextGroups) {
            if (!mounted) return;
            setState(() {
              _draftGlobalHidden = nextGlobal;
              _draftGroupHidden = nextGroups;
              _hiddenDraftDirty = true;
            });
          },
        ),
      ),
    );
  }

  void _commitHiddenDraft() {
    if (!_hiddenDraftDirty) return;
    final cleanedGlobal = _draftGlobalHidden
        .where((n) => n.isNotEmpty)
        .toList();
    final cleanedGroupMap = <String, List<String>>{};
    for (final entry in _draftGroupHidden.entries) {
      final list = entry.value.where((n) => n.isNotEmpty).toList();
      if (entry.key.isNotEmpty && list.isNotEmpty) {
        cleanedGroupMap[entry.key] = list;
      }
    }
    ref
        .read(proxiesStyleSettingProvider.notifier)
        .update(
          (state) => state.copyWith(
            hiddenProxies: cleanedGlobal,
            hiddenGroupProxies: cleanedGroupMap,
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
      final hiddenChanged = _hiddenDraftDirty;
      _commitHiddenDraft();
      await globalState.safeRun(
        () async {
          await action.updateBundle(
            id: id,
            label: label,
            members: members,
            collapsed: _collapsed,
            nodesOnly: _nodesOnly,
            usageStyle: _usageStyle,
            scriptId: _scriptId,
            regenerate: changed,
          );
          if (hiddenChanged &&
              !changed &&
              ref.read(currentProfileIdProvider) == id) {
            await ref
                .read(setupActionProvider.notifier)
                .applyProfile(silence: true);
          }
        },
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
    final hiddenGroupCount = _draftGroupHidden.values.fold<int>(
      0,
      (sum, set) => sum + set.length,
    );
    final hiddenInBundleCount = switch (_bundleNodes) {
      final nodes? when _draftGlobalHidden.isNotEmpty =>
        nodes.where((node) => _draftGlobalHidden.contains(node.name)).length +
            hiddenGroupCount,
      _ => hiddenGroupCount,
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

typedef _MemberOption = ({String label, String token, int count});

class _BundleHiddenNodesPage extends ConsumerStatefulWidget {
  const _BundleHiddenNodesPage({
    required this.profile,
    required this.members,
    required this.allProfiles,
    required this.initialGlobalHidden,
    required this.initialGroupHidden,
    required this.onDraftChanged,
    this.initialNodes,
  });

  final Profile profile;
  final List<BundleMember> members;
  final List<Profile> allProfiles;
  final Set<String> initialGlobalHidden;
  final Map<String, Set<String>> initialGroupHidden;
  final void Function(Set<String> global, Map<String, Set<String>> groups)
  onDraftChanged;
  final List<BundleProxyEntry>? initialNodes;

  @override
  ConsumerState<_BundleHiddenNodesPage> createState() =>
      _BundleHiddenNodesPageState();
}

class _BundleHiddenNodesPageState extends ConsumerState<_BundleHiddenNodesPage>
    with TickerProviderStateMixin {
  static const _builtinTypes = {
    'Direct',
    'Reject',
    'RejectDrop',
    'Pass',
    'PassRule',
    'Rematch',
    'Compatible',
    'Dns',
  };
  static const _builtinNames = {
    'DIRECT',
    'REJECT',
    'REJECT-DROP',
    'PASS',
    'COMPATIBLE',
  };

  List<BundleProxyEntry>? _nodes;
  Map<String, List<String>>? _unfilteredGroups;
  late Set<String> _globalHidden;
  late Map<String, Set<String>> _groupHidden;
  var _query = SearchQuery('');
  String? _selectedMemberToken;
  String? _selectedGroupName;
  TabController? _tabController;
  List<String> _tabKeys = const [];
  final Map<String, PageController> _memberPages = {};

  @override
  void initState() {
    super.initState();
    _nodes = widget.initialNodes;
    _globalHidden = Set.of(widget.initialGlobalHidden);
    _groupHidden = {
      for (final e in widget.initialGroupHidden.entries)
        if (e.value.isNotEmpty) e.key: Set.of(e.value),
    };
    if (_nodes == null) unawaited(_loadNodes());
    unawaited(_loadUnfilteredGroups());
  }

  @override
  void dispose() {
    for (final c in _memberPages.values) {
      c.dispose();
    }
    _destroyTabController();
    super.dispose();
  }

  Future<void> _loadNodes() async {
    final nodes = await loadProfileProxies(await widget.profile.file);
    if (mounted) setState(() => _nodes = nodes);
  }

  Future<void> _loadUnfilteredGroups() async {
    try {
      final rawRecipe = await sourceRecipeOf(
        profileId: widget.profile.id,
        type: widget.profile.type,
        trustInbounds: widget.profile.trustInbounds,
        scriptId: widget.profile.scriptId,
      );
      final doc = (await ref
              .read(coreHandlerProvider)
              .previewProfile(rawRecipe, document: true))
          .document;
      if (doc == null || doc.isEmpty) return;
      final decoded = loadYaml(doc);
      final rawGroups = decoded is Map ? decoded['proxy-groups'] : null;
      if (rawGroups is! List) return;
      final allGroupNames = {
        for (final g in rawGroups)
          if (g is Map && g['name'] is String) g['name'] as String,
      };
      final result = <String, List<String>>{};
      for (final g in rawGroups) {
        if (g is! Map || g['hidden'] == true) continue;
        final name = g['name'];
        final rawProxies = g['proxies'];
        if (name is! String || name.isEmpty || rawProxies is! List) continue;
        final seen = <String>{};
        result[name] = [
          for (final entry in rawProxies)
            if (entry is String &&
                entry.isNotEmpty &&
                !allGroupNames.contains(entry) &&
                !_builtinNames.contains(entry.toUpperCase()) &&
                seen.add(entry))
              entry,
        ];
      }
      if (mounted && result.isNotEmpty) {
        setState(() => _unfilteredGroups = result);
      }
    } catch (_) {}
  }

  void _destroyTabController() {
    _tabController?.removeListener(_handleTabChange);
    _tabController?.dispose();
    _tabController = null;
  }

  void _handleTabChange() {
    final idx = _tabController?.index ?? -1;
    if (idx < 0 || idx >= _tabKeys.length) return;
    final nextGroup = _tabKeys[idx].isEmpty ? null : _tabKeys[idx];
    if (nextGroup == _selectedGroupName) return;
    final prevPage = _memberPages[_selectedGroupName ?? '__global__'];
    if (prevPage != null && prevPage.hasClients) prevPage.jumpToPage(0);
    setState(() {
      _selectedGroupName = nextGroup;
      _selectedMemberToken = null;
    });
  }

  TabController _syncTabController(List<String> nextKeys) {
    final existing = _tabController;
    if (existing != null && stringListEquality.equals(_tabKeys, nextKeys)) {
      return existing;
    }
    final targetIdx = nextKeys.indexOf(_selectedGroupName ?? '');
    _destroyTabController();
    _tabKeys = nextKeys;
    final controller = TabController(
      length: nextKeys.length,
      initialIndex: targetIdx >= 0 ? targetIdx : 0,
      vsync: this,
    )..addListener(_handleTabChange);
    _tabController = controller;
    if (targetIdx < 0) _selectedGroupName = null;
    return controller;
  }

  PageController _memberPageOf(String scopeKey) =>
      _memberPages.putIfAbsent(scopeKey, PageController.new);

  Set<String> _hiddenSetFor(String? scope) =>
      scope == null ? _globalHidden : (_groupHidden[scope] ?? const {});

  void _updateScopeHidden(
    String? scope,
    void Function(Set<String> set) mutate,
  ) {
    setState(() {
      if (scope == null) {
        final next = Set.of(_globalHidden);
        mutate(next);
        next.removeWhere((n) => n.isEmpty);
        _globalHidden = next;
      } else {
        final next = Set.of(_groupHidden[scope] ?? const <String>{});
        mutate(next);
        next.removeWhere((n) => n.isEmpty);
        if (next.isEmpty) {
          _groupHidden.remove(scope);
        } else {
          _groupHidden[scope] = next;
        }
      }
    });
    widget.onDraftChanged(Set.of(_globalHidden), {
      for (final e in _groupHidden.entries)
        if (e.value.isNotEmpty) e.key: Set.of(e.value),
    });
  }

  List<String> _editableNames(
    Iterable<BundleProxyEntry> nodes,
    String? scope,
  ) => [
    for (final n in nodes)
      if (scope == null || !_globalHidden.contains(n.name)) n.name,
  ];

  void _toggleNode(String name, String? scope) {
    if (scope != null && _globalHidden.contains(name)) {
      dialogs.showBanner(context.appLocalizations.hiddenGloballyTapTip);
      return;
    }
    _updateScopeHidden(scope, (set) {
      if (!set.remove(name)) set.add(name);
    });
  }

  void _toggleAll(List<String> editable, String? scope, {required bool hide}) {
    if (editable.isEmpty) return;
    _updateScopeHidden(scope, (set) {
      if (hide) {
        set.addAll(editable);
      } else {
        set.removeAll(editable);
      }
    });
  }

  void _invertAll(List<String> editable, String? scope) {
    if (editable.isEmpty) return;
    _updateScopeHidden(scope, (set) {
      for (final name in editable) {
        if (!set.remove(name)) set.add(name);
      }
    });
  }

  void _selectMember(
    String? token,
    List<_MemberOption> options,
    String scopeKey,
  ) {
    if (token == _selectedMemberToken) return;
    final nextIdx = token == null
        ? 0
        : (options.indexWhere((o) => o.token == token) + 1).clamp(
            0,
            options.length,
          );
    setState(() => _selectedMemberToken = token);
    final controller = _memberPageOf(scopeKey);
    void animate() {
      if (!mounted || !controller.hasClients) return;
      unawaited(
        controller.animateToPage(
          nextIdx,
          duration: kTabScrollDuration,
          curve: Curves.ease,
        ),
      );
    }

    if (controller.hasClients) {
      animate();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => animate());
    }
  }

  bool _isHideableProxy(Proxy proxy, Set<String> groupNames) =>
      !groupNames.contains(proxy.name) &&
      !_builtinTypes.contains(proxy.type) &&
      !GroupType.values.any((t) => t.name == proxy.type);

  List<BundleProxyEntry> _scopedNodesFor(
    String? scope,
    List<BundleProxyEntry> allNodes,
    Map<String, String> typeByName,
    List<Group> visibleGroups,
    Set<String> allGroupNames,
  ) {
    if (scope == null) return allNodes;
    final list = <BundleProxyEntry>[];
    final seen = <String>{};
    final unfiltered = _unfilteredGroups?[scope];
    if (unfiltered != null) {
      for (final name in unfiltered) {
        if (seen.add(name)) {
          list.add((name: name, type: typeByName[name] ?? ''));
        }
      }
    } else {
      final group = visibleGroups.getGroup(scope);
      if (group != null) {
        for (final p in group.all) {
          if (_isHideableProxy(p, allGroupNames) && seen.add(p.name)) {
            list.add((name: p.name, type: p.type));
          }
        }
      }
    }
    for (final name in _groupHidden[scope] ?? const <String>{}) {
      if (seen.add(name)) {
        list.add((name: name, type: typeByName[name] ?? ''));
      }
    }
    return list;
  }

  List<_MemberOption> _memberOptionsFor(List<BundleProxyEntry> nodes) {
    final options = <_MemberOption>[];
    final seen = <String>{};
    for (final member in widget.members) {
      final target = widget.allProfiles.getProfile(member.id);
      final label = (target?.realLabel ?? member.prefix ?? '').trim();
      final token = bundleMemberPrefixToken(member, target);
      if (label.isEmpty || token.isEmpty || !seen.add(token)) continue;
      final count = nodes.where((n) => n.name.startsWith(token)).length;
      if (count > 0) options.add((label: label, token: token, count: count));
    }
    return options;
  }

  int _ownHiddenCount(String? scope, List<BundleProxyEntry> allNodes) {
    if (scope == null) {
      return allNodes.where((n) => _globalHidden.contains(n.name)).length;
    }
    return (_groupHidden[scope] ?? const <String>{})
        .where((n) => !_globalHidden.contains(n))
        .length;
  }

  Widget _buildMemberChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool subscriptionHidden = false,
    VoidCallback? onToggleHide,
  }) {
    final colors = context.colorScheme;
    final fgColor = selected ? colors.onPrimary : colors.onSurfaceVariant;
    final eyeColor = selected
        ? colors.onPrimary
        : (subscriptionHidden ? colors.primary : colors.onSurfaceVariant);
    return Card(
      isSelected: selected,
      fillsSelection: true,
      shape: AppShape.full,
      padding: EdgeInsets.only(left: 14, right: onToggleHide != null ? 6 : 14),
      onPressed: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          AnimatedDefaultTextStyle(
            duration: midDuration,
            style: AppTextStyle.footnote
                .of(context, emphasized: true)
                .copyWith(color: fgColor),
            child: EmojiText(label, maxLines: 1),
          ),
          if (onToggleHide != null)
            PressRegion(
              onTap: onToggleHide,
              shape: AppShape.full,
              overlay: PressRegion.pressOverlay,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: GlyphIcon(
                  subscriptionHidden ? AppGlyphs.eyeOff : AppGlyphs.eye,
                  size: 14,
                  color: eyeColor,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildNodeCard(
    BundleProxyEntry node, {
    required String? scope,
    required bool isHidden,
    required bool isGlobalInGroup,
    required ProxyCardType cardType,
  }) {
    final l10n = context.appLocalizations;
    final colors = context.colorScheme;
    final measure = globalState.measure;
    final maxLines = switch (cardType) {
      ProxyCardType.compact => 1,
      ProxyCardType.standard => 2,
      ProxyCardType.loose => 3,
    };
    return Opacity(
      opacity: isGlobalInGroup ? 0.68 : 1.0,
      child: Card(
        key: ValueKey('${scope ?? '__global__'}:${node.name}'),
        radius: AppCorner.lg,
        enterActionsOnRight: true,
        isSelected: isHidden || isGlobalInGroup,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        onPressed: () => _toggleNode(node.name, scope),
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
                if (isHidden && !isGlobalInGroup) const SelectionBadge(),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: measure.textHeight(AppTextStyle.footnote),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                spacing: 6,
                children: [
                  Flexible(
                    child: Text(
                      isGlobalInGroup ? l10n.hiddenGloballyTag : node.type,
                      maxLines: 1,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(
                            overflow: TextOverflow.ellipsis,
                            color: isGlobalInGroup
                                ? colors.primary
                                : colors.onSurface.opacity80,
                          ),
                    ),
                  ),
                  if (isHidden || isGlobalInGroup)
                    GlyphIcon(
                      AppGlyphs.eyeOff,
                      size: 14,
                      color: isGlobalInGroup
                          ? colors.onSurfaceVariant
                          : colors.primary,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNodeGrid({
    required String? scope,
    required List<BundleProxyEntry> scopedNodes,
    required String? memberToken,
    required ProxyCardType cardType,
    required ProxiesLayout layout,
    required double cardHeight,
  }) {
    final l10n = context.appLocalizations;
    final hiddenSet = _hiddenSetFor(scope);
    final filtered = [
      for (final n in scopedNodes)
        if (memberToken == null || n.name.startsWith(memberToken)) n,
    ].whereMatches(_query, (n) => [n.name, n.type]).toList();

    return NullStatusSwitcher(
      isEmpty: filtered.isEmpty,
      isSearching: _query.isNotEmpty,
      nullStatus: NullStatus(
        illustration: NullStatusIllustration.proxies,
        label: l10n.nullTip(l10n.proxies),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => GridView.builder(
          padding: context.listInsets.page(bottom: 32 + context.bottomInset),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: getProxiesColumns(constraints.maxWidth, layout),
            mainAxisSpacing: proxyGridSpacing,
            crossAxisSpacing: proxyGridSpacing,
            mainAxisExtent: cardHeight,
          ),
          itemCount: filtered.length,
          itemBuilder: (context, index) {
            final node = filtered[index];
            final isGlobalInGroup =
                scope != null && _globalHidden.contains(node.name);
            return _buildNodeCard(
              node,
              scope: scope,
              isHidden: hiddenSet.contains(node.name),
              isGlobalInGroup: isGlobalInGroup,
              cardType: cardType,
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final proxyStyle = ref.watch(
      proxiesStyleSettingProvider.select(
        (s) => (cardType: s.cardType, layout: s.layout),
      ),
    );
    final allGroups = ref.watch(groupsProvider);
    final visibleGroups = [
      for (final g in allGroups)
        if (!(g.hidden ?? false)) g,
    ];
    final allGroupNames = {for (final g in allGroups) g.name};
    final unfiltered = _unfilteredGroups;
    final scopeNames = <String>[
      if (unfiltered != null)
        ...unfiltered.keys
      else
        for (final g in visibleGroups) g.name,
      for (final name in _groupHidden.keys)
        if ((unfiltered == null || !unfiltered.containsKey(name)) &&
            !visibleGroups.any((g) => g.name == name) &&
            (_groupHidden[name]?.isNotEmpty ?? false))
          name,
    ];
    final tabKeys = <String>['', ...scopeNames];
    final tabController = _syncTabController(tabKeys);
    final tabGroups = [
      Group(type: GroupType.Selector, name: l10n.hiddenProxiesScopeGlobal),
      for (final name in scopeNames) Group(type: GroupType.Selector, name: name),
    ];

    final nodes = _nodes;
    if (nodes == null) {
      return Scaffold(
        title: l10n.hideProxy,
        body: const Center(child: ActivityIndicator(size: 28)),
      );
    }

    final typeByName = {for (final n in nodes) n.name: n.type};
    final cardHeight = getItemHeight(proxyStyle.cardType);
    final activeScope = _selectedGroupName;
    final activeScopeKey = activeScope ?? '__global__';
    final activeScopedNodes = _scopedNodesFor(
      activeScope,
      nodes,
      typeByName,
      visibleGroups,
      allGroupNames,
    );
    final activeHidden = _hiddenSetFor(activeScope);
    final memberOptions = _memberOptionsFor(activeScopedNodes);
    final activeToken =
        memberOptions.any((o) => o.token == _selectedMemberToken)
        ? _selectedMemberToken
        : null;
    final activeFiltered = [
      for (final n in activeScopedNodes)
        if (activeToken == null || n.name.startsWith(activeToken)) n,
    ].whereMatches(_query, (n) => [n.name, n.type]).toList();
    final editableNames = _editableNames(activeFiltered, activeScope);
    final hiddenVisibleCount = activeFiltered
        .where(
          (n) =>
              activeHidden.contains(n.name) ||
              (activeScope != null && _globalHidden.contains(n.name)),
        )
        .length;
    final allEditableHidden =
        editableNames.isNotEmpty && editableNames.every(activeHidden.contains);

    return Scaffold(
      title: l10n.hideProxy,
      searchState: AppBarSearchState(
        onSearch: (q) => setState(() => _query = SearchQuery(q)),
      ),
      // Non-scrolling PageView matches HomePage's Scrollable ancestor so
      // GroupTabs' PopupAnchor uses kPressTimeout instead of Duration.zero.
      body: PageView(
        physics: const NeverScrollableScrollPhysics(),
        children: [
          AppBarClearance(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.only(
                    top: context.contentTopPadding - context.appBarInset,
                    bottom: 10,
                  ),
                  child: GroupTabs(
                    controller: tabController,
                    groups: tabGroups,
                    menuDetailBuilder: (index, _) {
                      final key = tabKeys[index];
                      final count = _ownHiddenCount(
                        key.isEmpty ? null : key,
                        nodes,
                      );
                      return count > 0
                          ? l10n.bundleHiddenNodesCount(count)
                          : null;
                    },
                  ),
                ),
                if (memberOptions.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SizedBox(
                      height: 36,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: context.listInsets.page(),
                        child: Row(
                          spacing: 8,
                          children: [
                            _buildMemberChip(
                              label:
                                  '${l10n.connectionsAll} (${activeScopedNodes.length})',
                              selected: activeToken == null,
                              onTap: () => _selectMember(
                                null,
                                memberOptions,
                                activeScopeKey,
                              ),
                            ),
                            for (final opt in memberOptions)
                              () {
                                final subEditable = _editableNames(
                                  activeScopedNodes.where(
                                    (n) => n.name.startsWith(opt.token),
                                  ),
                                  activeScope,
                                );
                                final subAllHidden =
                                    subEditable.isNotEmpty &&
                                    subEditable.every(activeHidden.contains);
                                return _buildMemberChip(
                                  label: '${opt.label} (${opt.count})',
                                  selected: activeToken == opt.token,
                                  onTap: () => _selectMember(
                                    opt.token,
                                    memberOptions,
                                    activeScopeKey,
                                  ),
                                  subscriptionHidden: subAllHidden,
                                  onToggleHide: subEditable.isEmpty
                                      ? null
                                      : () => _toggleAll(
                                          subEditable,
                                          activeScope,
                                          hide: !subAllHidden,
                                        ),
                                );
                              }(),
                          ],
                        ),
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
                          '${l10n.bundleHiddenNodesCount(hiddenVisibleCount)} / ${activeFiltered.length}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(
                                color: context.colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                      GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragStart: (_) {},
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 8,
                          children: [
                            TonalButton(
                              size: TonalButtonSize.compact,
                              label: l10n.selectAll,
                              onPressed:
                                  allEditableHidden || editableNames.isEmpty
                                  ? null
                                  : () => _toggleAll(
                                      editableNames,
                                      activeScope,
                                      hide: true,
                                    ),
                            ),
                            TonalButton(
                              size: TonalButtonSize.compact,
                              label: l10n.invertSelection,
                              onPressed: editableNames.isEmpty
                                  ? null
                                  : () => _invertAll(
                                      editableNames,
                                      activeScope,
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    controller: tabController,
                    children: [
                      for (final key in tabKeys)
                        Builder(
                          key: ValueKey(key.isEmpty ? '__global__' : key),
                          builder: (context) {
                            final scopeKey = key.isEmpty ? '__global__' : key;
                            final scope = key.isEmpty ? null : key;
                            final scopedNodes = _scopedNodesFor(
                              scope,
                              nodes,
                              typeByName,
                              visibleGroups,
                              allGroupNames,
                            );
                            final options = _memberOptionsFor(scopedNodes);
                            if (options.length <= 1) {
                              return _buildNodeGrid(
                                scope: scope,
                                scopedNodes: scopedNodes,
                                memberToken: null,
                                cardType: proxyStyle.cardType,
                                layout: proxyStyle.layout,
                                cardHeight: cardHeight,
                              );
                            }
                            final tokens = <String?>[
                              null,
                              for (final o in options) o.token,
                            ];
                            return PageView.builder(
                              controller: _memberPageOf(scopeKey),
                              physics: const NeverScrollableScrollPhysics(),
                              itemCount: tokens.length,
                              itemBuilder: (context, index) => _buildNodeGrid(
                                scope: scope,
                                scopedNodes: scopedNodes,
                                memberToken: tokens[index],
                                cardType: proxyStyle.cardType,
                                layout: proxyStyle.layout,
                                cardHeight: cardHeight,
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
