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
