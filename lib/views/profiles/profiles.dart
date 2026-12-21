import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/profiles/custom/custom.dart';
import 'package:fl_clash/views/profiles/extend/extend.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'add.dart';
import 'edit.dart';
import 'merge.dart';
import 'preview.dart';
import 'resources.dart';

Future<void> syncProfile(WidgetRef ref, Profile profile) async {
  await globalState.safeRun(() async {
    final action = ref.read(profilesActionProvider.notifier);
    if (profile.type == ProfileType.bundle) {
      final failures = await action.generateBundle(profile.id, refresh: true);
      dialogs.showFailures(failures);
    } else {
      await action.updateProfile(profile);
    }
  }, silence: false);
}

double get _profileItemHeight {
  final measure = globalState.measure;
  return listRowExtent(
    titleHeight: measure.textHeight(AppTextStyle.headline),
    subtitleHeight: measure.textHeight(AppTextStyle.footnote),
  );
}

class ProfilesView extends ConsumerStatefulWidget {
  const ProfilesView({super.key, this.picker = false});

  /// Clears the bar and opens at the top, for switching profiles from a sheet.
  final bool picker;

  @override
  ConsumerState<ProfilesView> createState() => _ProfilesViewState();
}

class _ProfilesViewState extends ConsumerState<ProfilesView> {
  Future<void> _update() =>
      ref.read(profilesActionProvider.notifier).updateProfiles();

  List<IconButtonData> _buildActions(List<Profile> profiles, bool mobile) {
    final resources = IconButtonData(
      glyph: AppGlyphs.resourceBox,
      onPressed: () =>
          BaseNavigator.push(context, const ProfileResourcesView()),
      tooltip: context.appLocalizations.profileResources,
    );
    if (profiles.isEmpty) {
      return [resources];
    }
    return [
      if (!mobile)
        IconButtonData(
          glyph: AppGlyphs.sync,
          tooltip: context.appLocalizations.update,
          onPressed: _update,
        ),
      IconButtonData(
        glyph: AppGlyphs.sort,
        onPressed: () {
          showNestedSheet(
            context,
            builder: (_) {
              return ReorderableProfilesSheet(profiles: profiles);
            },
          );
        },
        tooltip: context.appLocalizations.profilesSort,
      ),
      resources,
    ];
  }

  Widget _addButton(bool isMobile) {
    final appLocalizations = context.appLocalizations;
    return AddProfileMenu(
      builder: (open) => IconButton(
        tooltip: appLocalizations.addProfile,
        onPressed: open,
        icon: GlyphIcon(isMobile ? AppGlyphs.add : AppGlyphs.addCircle),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer(
      builder: (context, ref, _) {
        final appLocalizations = context.appLocalizations;
        final isLoading = ref.watch(loadingProvider(LoadingTag.profiles));
        final state = ref.watch(profilesStateProvider);
        final spacing = cardSpacingOf(context, ref.watch(viewModeProvider));
        final picker = widget.picker;
        final isMobile =
            getViewMode(MediaQuery.sizeOf(context).width) == ViewMode.mobile;
        final refresh = !picker && state.profiles.isNotEmpty;
        final refreshing =
            refresh && ref.watch(loadingProvider(LoadingTag.profilesRefresh));
        final grid = _ProfilesGrid(
          profiles: state.profiles,
          currentProfileId: state.currentProfileId,
          spacing: spacing,
          picker: picker,
          refreshing: refreshing,
          onRefresh: isMobile && refresh ? _update : null,
        );
        return Scaffold(
          isLoading: isLoading || (!isMobile && refreshing),
          title: appLocalizations.profiles,
          iconActions: picker
              ? const []
              : _buildActions(state.profiles, isMobile),
          actions: state.profiles.isEmpty || picker
              ? null
              : [_addButton(isMobile)],
          body: NullStatusSwitcher(
            isEmpty: state.profiles.isEmpty,
            nullStatus: NullStatus(
              label: appLocalizations.nullTip(appLocalizations.profiles),
              description: appLocalizations.nullProfileDesc,
              illustration: NullStatusIllustration.profile,
              action: AddProfileMenu(
                builder: (open) => TonalButton(
                  size: TonalButtonSize.bar,
                  glyph: AppGlyphs.addCircle,
                  label: appLocalizations.addProfile,
                  onPressed: open,
                ),
              ),
            ),
            child: grid,
          ),
        );
      },
    );
  }
}

class _ProfilesGrid extends ConsumerStatefulWidget {
  const _ProfilesGrid({
    required this.profiles,
    required this.currentProfileId,
    required this.spacing,
    required this.picker,
    required this.onRefresh,
    required this.refreshing,
  });

  final List<Profile> profiles;
  final int? currentProfileId;
  final double spacing;
  final bool picker;

  final Future<void> Function()? onRefresh;
  final bool refreshing;

  @override
  ConsumerState<_ProfilesGrid> createState() => _ProfilesGridState();
}

class _ProfilesGridState extends ConsumerState<_ProfilesGrid> {
  ScrollController? _controller;
  var _revealed = false;

  void _toggleExpanded(int id) {
    if (system.isAndroid) {
      HapticFeedback.selectionClick();
    }
    ref.read(appSettingProvider.notifier).update((state) {
      final next = state.expandedBundleIds.toSet();
      if (!next.remove(id)) {
        next.add(id);
      }
      return state.copyWith(expandedBundleIds: next.toList());
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  double get _horizontalPadding => context.listInsets.margin;

  EdgeInsets get _padding => EdgeInsets.only(
    left: _horizontalPadding,
    right: _horizontalPadding,
    top: context.contentTopPadding,
    bottom: 16 + context.bottomInset,
  );

  int _columnsFor(double width) => getProfilesColumns(
    width - _horizontalPadding * 2,
    spacing: widget.spacing,
    minItemWidth: profileItemMinWidth.ap(context),
  );

  double? _revealOffset({
    required double width,
    required double viewport,
    required double pixels,
    required double maxScrollExtent,
  }) {
    final index = widget.profiles.indexWhere(
      (profile) => profile.id == widget.currentProfileId,
    );
    if (index == -1) {
      return null;
    }
    final height = _profileItemHeight;
    final row = index ~/ _columnsFor(width);
    final topOffset = row * (height + widget.spacing);
    final atBottom = topOffset + _padding.vertical + height - viewport;
    if (pixels >= atBottom && pixels <= topOffset) {
      return null;
    }
    return ((topOffset + atBottom) / 2).clamp(0.0, maxScrollExtent);
  }

  /// A tab switch draws the page it brings in from a snapshot of its first
  /// frame, so a reveal after that frame would only show once the switch ends.
  double _initialOffset(Size size) {
    if (!_revealed) {
      return 0;
    }
    final rows = (widget.profiles.length / _columnsFor(size.width)).ceil();
    final extent =
        _padding.vertical +
        rows * _profileItemHeight +
        math.max(0, rows - 1) * widget.spacing;
    return _revealOffset(
          width: size.width,
          viewport: size.height,
          pixels: 0,
          maxScrollExtent: math.max(0, extent - size.height),
        ) ??
        0;
  }

  void _revealSelected() {
    final controller = _controller;
    if (!mounted || controller == null || !controller.hasClients) {
      return;
    }
    final position = controller.position;
    final offset = _revealOffset(
      width: context.size!.width,
      viewport: position.viewportDimension,
      pixels: position.pixels,
      maxScrollExtent: position.maxScrollExtent,
    );
    if (offset != null) {
      controller.jumpTo(offset);
    }
  }

  Widget _buildItem(
    Profile profile,
    List<Profile> allProfiles, {
    bool nested = false,
    bool? expanded,
  }) {
    final merged = !nested && allProfiles.bundlesOf(profile.id).isNotEmpty;
    return ProfileItem(
      key: ValueKey(profile.id),
      profile: profile,
      allProfiles: allProfiles,
      merged: merged,
      nested: nested,
      expanded: expanded,
      onToggleExpanded: expanded == null
          ? null
          : () => _toggleExpanded(profile.id),
      groupValue: widget.currentProfileId,
      onChanged: (profileId) {
        ref.read(currentProfileIdProvider.notifier).value = profileId;
      },
    );
  }

  List<WidgetBuilder> _buildEntryBuilders(
    List<Profile> allProfiles,
    int columns,
    Set<int> expandedIds,
  ) {
    final foldedIds = <int>{
      for (final profile in allProfiles)
        if (profile.type == ProfileType.bundle &&
            (profile.bundle?.collapsed ?? false))
          for (final member
              in profile.bundle?.members ?? const <BundleMember>[])
            member.id,
    };

    final builders = <WidgetBuilder>[];
    final pendingNormal = <Profile>[];

    void flushPending() {
      if (pendingNormal.isEmpty) return;
      if (columns <= 1) {
        for (final profile in List<Profile>.of(pendingNormal)) {
          builders.add((_) => _buildItem(profile, allProfiles));
        }
      } else {
        for (var i = 0; i < pendingNormal.length; i += columns) {
          final slice = List<Profile>.of(
            pendingNormal.sublist(
              i,
              math.min(i + columns, pendingNormal.length),
            ),
          );
          builders.add(
            (_) => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: widget.spacing,
              children: [
                for (final profile in slice)
                  Expanded(child: _buildItem(profile, allProfiles)),
                for (var pad = slice.length; pad < columns; pad++)
                  const Expanded(child: SizedBox.shrink()),
              ],
            ),
          );
        }
      }
      pendingNormal.clear();
    }

    for (final profile in allProfiles) {
      if (foldedIds.contains(profile.id)) continue;
      final bundle = profile.bundle;
      if (profile.type != ProfileType.bundle || bundle == null) {
        pendingNormal.add(profile);
        continue;
      }
      flushPending();
      final canExpand = bundle.collapsed && bundle.members.isNotEmpty;
      final isExpanded = canExpand && expandedIds.contains(profile.id);
      if (!canExpand) {
        builders.add((_) => _buildItem(profile, allProfiles));
        continue;
      }
      final visibleMembers = [
        for (final member in bundle.members)
          if (allProfiles.getProfile(member.id) case final target?
              when isExpanded || target.id == widget.currentProfileId)
            target,
      ];
      builders.add(
        (context) => Column(
          key: ValueKey('${profile.id}/group'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildItem(profile, allProfiles, expanded: isExpanded),
            AnimatedSize(
              duration: context.motionDuration(
                const Duration(milliseconds: 240),
              ),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              clipBehavior: Clip.hardEdge,
              child: visibleMembers.isEmpty
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: EdgeInsets.only(top: widget.spacing),
                      child: _ProfileFold(
                        key: ValueKey('${profile.id}/members'),
                        columns: columns,
                        spacing: widget.spacing,
                        children: [
                          for (final member in visibleMembers)
                            _buildItem(member, allProfiles, nested: true),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      );
    }
    flushPending();
    return builders;
  }

  @override
  Widget build(BuildContext context) {
    final allProfiles = widget.profiles;
    final expandedIds = ref
        .watch(
          appSettingProvider.select(
            (state) => SelectValue(state.expandedBundleIds),
          ),
        )
        .value
        .toSet();
    final grid = WidthBuilder(
      builder: (_, width) {
        final columns = _columnsFor(width);
        final entryBuilders = _buildEntryBuilders(
          allProfiles,
          columns,
          expandedIds,
        );
        return ArrivalCacheExtentBuilder(
          builder: (cacheExtent) => RefreshScrollView(
            key: profilesStoreKey,
            controller: _controller!,
            bounces: !widget.picker,
            label: context.appLocalizations.update,
            refreshingLabel: context.appLocalizations.updatingProfiles,
            onArmed: HapticFeedback.selectionClick,
            onRefresh: widget.onRefresh,
            refreshing: widget.refreshing,
            padding: _padding,
            scrollCacheExtent: cacheExtent,
            semanticChildCount: entryBuilders.length,
            sliver: SliverList.separated(
              itemCount: entryBuilders.length,
              itemBuilder: (context, index) => entryBuilders[index](context),
              separatorBuilder: (_, _) => SizedBox(height: widget.spacing),
            ),
          ),
        );
      },
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!_revealed &&
            !widget.picker &&
            PageActivityScope.isActiveOf(context)) {
          _revealed = true;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _revealSelected(),
          );
        }
        _controller ??= sheetScrollController(
          context,
          initialScrollOffset: _initialOffset(constraints.biggest),
        );
        return grid;
      },
    );
  }
}

class _ProfileFold extends StatelessWidget {
  const _ProfileFold({
    super.key,
    required this.columns,
    required this.spacing,
    required this.children,
  });

  final int columns;
  final double spacing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final content = columns <= 1
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: spacing,
            children: children,
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: spacing,
            children: [
              for (var i = 0; i < children.length; i += columns)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: spacing,
                  children: [
                    for (
                      var j = i;
                      j < math.min(i + columns, children.length);
                      j++
                    )
                      Expanded(child: children[j]),
                    for (
                      var pad = math.min(i + columns, children.length) - i;
                      pad < columns;
                      pad++
                    )
                      const Expanded(child: SizedBox.shrink()),
                  ],
                ),
            ],
          );
    return Container(
      margin: const EdgeInsetsDirectional.only(start: 8),
      padding: const EdgeInsetsDirectional.only(start: 12),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: context.colorScheme.outlineVariant, width: 2),
        ),
      ),
      child: content,
    );
  }
}

class ProfileItem extends ConsumerWidget {
  final Profile profile;
  final List<Profile> allProfiles;
  final int? groupValue;
  final void Function(int? value) onChanged;
  final bool merged;
  final bool nested;
  final bool? expanded;
  final VoidCallback? onToggleExpanded;

  const ProfileItem({
    super.key,
    required this.profile,
    this.allProfiles = const [],
    required this.groupValue,
    required this.onChanged,
    this.merged = false,
    this.nested = false,
    this.expanded,
    this.onToggleExpanded,
  });

  Future<void> _handleDeleteProfile(BuildContext context, WidgetRef ref) async {
    final profilesAction = ref.read(profilesActionProvider.notifier);
    final appLocalizations = context.appLocalizations;
    final users = await profilesAction.providerUsers(profile);
    final res = await dialogs.showMessage(
      title: appLocalizations.tip,
      message: TextSpan(
        text: users.isEmpty
            ? appLocalizations.deleteTip(appLocalizations.profile)
            : appLocalizations.providerInUse(
                profile.realLabel,
                users.map((item) => item.realLabel).join(', '),
              ),
      ),
      destructive: true,
      confirmText: appLocalizations.delete,
    );
    if (res != true) {
      return;
    }
    await profilesAction.deleteProfile(profile.id);
  }

  Future<void> _handlePreview(BuildContext context) async {
    unawaited(
      pushNestedPage<void>(context, PreviewProfileView(profile: profile)),
    );
  }

  SubscriptionInfo? get _subscriptionInfo =>
      profile.type == ProfileType.url ? profile.subscriptionInfo : null;

  String _subtitle(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    if (profile.type == ProfileType.bundle) {
      final bundle = profile.bundle;
      final members = bundle?.members.length ?? 0;
      final proxies = bundle?.report.proxies ?? 0;
      return appLocalizations.bundleSubtitle(members, proxies);
    }
    final info = _subscriptionInfo;
    if (info != null && info.usage != null) {
      final used = info.upload + info.download;
      final base = '${used.traffic.show} / ${info.total.traffic.show}';
      return merged ? '$base · ${appLocalizations.merged}' : base;
    }
    final base = switch (profile.type) {
      ProfileType.url => appLocalizations.remote,
      ProfileType.file => appLocalizations.local,
      ProfileType.custom => appLocalizations.custom,
      ProfileType.bundle => appLocalizations.merged,
    };
    return merged ? '$base · ${appLocalizations.merged}' : base;
  }

  Widget _buildTrailing(BuildContext context, {required bool isUpdating}) {
    return AnimatedSwitcher(
      duration: context.motionDuration(commonDuration),
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: AlignmentDirectional.centerEnd,
        children: [...previousChildren, ?currentChild],
      ),
      child: isUpdating
          ? const ActivityIndicator(key: ValueKey('updating'), size: 24)
          : LastUpdateTimeText(
              key: const ValueKey('lastUpdate'),
              lastUpdateDate: profile.lastUpdateDate,
              style: AppTextStyle.footnote.of(context).toLighter,
              compact: true,
            ),
    );
  }

  Future<void> _handleCopyLink(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: profile.url));
    if (context.mounted) {
      dialogs.showBanner(
        context.appLocalizations.copySuccess,
        level: BannerLevel.success,
      );
    }
  }

  Future<void> _handleExportFile(BuildContext context) async {
    final appLocalizations = context.appLocalizations;
    final res = await globalState.safeRun<bool>(() async {
      final mFile = await profile.file;
      final value = await picker.saveFile(
        profile.exportFileName,
        mFile.readAsBytesSync(),
      );
      if (value == null) return false;
      return true;
    }, title: appLocalizations.tip);
    if (res == true && context.mounted) {
      dialogs.showBanner(
        appLocalizations.exportSuccess,
        level: BannerLevel.success,
      );
    }
  }

  void _handlePushGenProfilePage(BuildContext context, int id) {
    BaseNavigator.push(context, ExtendView(profileId: id));
  }

  void _handlePushCustomProfilePage(BuildContext context, int id) {
    BaseNavigator.push(context, CustomProfileView(profileId: id));
  }

  void _handleEdit(BuildContext context) {
    if (profile.type == ProfileType.custom) {
      _handlePushCustomProfilePage(context, profile.id);
    } else if (profile.type == ProfileType.bundle) {
      unawaited(
        BaseNavigator.push(context, MergeProfileView(profile: profile)),
      );
    } else {
      unawaited(showEditProfile(context, profile));
    }
  }

  List<PopupMenuItem> _menuItems(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final isUrl = profile.type == ProfileType.url;
    final isCustom = profile.type == ProfileType.custom;
    final isBundle = profile.type == ProfileType.bundle;
    return [
      PopupMenuItem(
        glyph: AppGlyphs.edit,
        label: appLocalizations.edit,
        onPressed: () => _handleEdit(context),
      ),
      if (isCustom) ...[
        PopupMenuItem(
          glyph: AppGlyphs.textShort,
          label: appLocalizations.rename,
          onPressed: () {
            renameProfile(context, ref, profile);
          },
        ),
        PopupMenuItem(
          glyph: AppGlyphs.eye,
          label: appLocalizations.runtimeConfig,
          onPressed: () {
            _handlePreview(context);
          },
        ),
      ] else
        PopupMenuItem(
          glyph: AppGlyphs.puzzle,
          label: appLocalizations.extend,
          onPressed: () {
            _handlePushGenProfilePage(context, profile.id);
          },
        ),
      if (isBundle)
        PopupMenuItem(
          glyph: AppGlyphs.dataUsage,
          label: appLocalizations.bundleUsageStyle,
          subItems: [
            for (final style in ProfileUsageStyle.values)
              PopupMenuItem(
                glyph: profile.bundle?.usageStyle == style
                    ? AppGlyphs.check
                    : null,
                label: switch (style) {
                  ProfileUsageStyle.ring =>
                    appLocalizations.bundleUsageStyleRing,
                  ProfileUsageStyle.bar => appLocalizations.bundleUsageStyleBar,
                  ProfileUsageStyle.concentric =>
                    appLocalizations.bundleUsageStyleConcentric,
                },
                onPressed: () {
                  ref
                      .read(profilesActionProvider.notifier)
                      .setBundleUsageStyle(profile.id, style);
                },
              ),
          ],
        ),
      if (isUrl || isBundle)
        PopupMenuItem(
          glyph: AppGlyphs.sync,
          label: appLocalizations.sync,
          onPressed: () => syncProfile(ref, profile),
        ),
      if (!isCustom)
        PopupMenuItem(
          glyph: AppGlyphs.moreCircle,
          label: appLocalizations.more,
          subItems: [
            PopupMenuItem(
              glyph: AppGlyphs.eye,
              label: appLocalizations.runtimeConfig,
              onPressed: () {
                _handlePreview(context);
              },
            ),
            if (isUrl)
              PopupMenuItem(
                glyph: AppGlyphs.copy,
                label: appLocalizations.copyLink,
                onPressed: () {
                  _handleCopyLink(context);
                },
              ),
            if (isUrl)
              PopupMenuItem(
                glyph: AppGlyphs.qrCode,
                label: appLocalizations.qrcode,
                onPressed: () {
                  dialogs.showQrCode(
                    title: profile.realLabel,
                    data: profile.url,
                    message: appLocalizations.shareQrcodeTip,
                  );
                },
              ),
            PopupMenuItem(
              glyph: AppGlyphs.export,
              label: appLocalizations.exportFile,
              onPressed: () {
                _handleExportFile(context);
              },
            ),
          ],
        ),
      PopupMenuItem(
        danger: true,
        glyph: AppGlyphs.delete,
        label: appLocalizations.delete,
        onPressed: () {
          _handleDeleteProfile(context, ref);
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUpdating = ref.watch(isUpdatingProvider(profile.updatingKey));
    final subscriptionInfo = _subscriptionInfo;
    final isSelected = profile.id == groupValue;
    final isBundle =
        profile.type == ProfileType.bundle && profile.bundle != null;
    return ContextMenuRegion(
      menuBuilder: isUpdating ? null : (context) => _menuItems(context, ref),
      child: Card(
        enterActionsOnRight: true,
        radius: AppCorner.xl,
        isSelected: isSelected,
        onPressed: () {
          onChanged(profile.id);
        },
        child: isBundle
            ? _BundleProfileBody(
                profile: profile,
                allProfiles: allProfiles,
                isUpdating: isUpdating,
                isSelected: isSelected,
                expanded: expanded,
                onToggleExpanded: onToggleExpanded,
              )
            : ListItem(
                key: Key(profile.id.toString()),
                minTileHeight: _profileItemHeight,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    if (profile.type == ProfileType.custom)
                      _GroupsCountChip(profileId: profile.id)
                    else
                      _buildTrailing(context, isUpdating: isUpdating),
                    if (isSelected) const SelectionBadge(size: 24),
                  ],
                ),
                title: ChipTitle(
                  title: profile.realLabel,
                  expire: subscriptionInfo?.expireDate,
                  style: AppTextStyle.headline.of(context),
                ),
                subtitle: Text(
                  _subtitle(context),
                  style: AppTextStyle.footnote.of(context).toLighter,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
      ),
    );
  }
}

class _BundleProfileBody extends StatelessWidget {
  const _BundleProfileBody({
    required this.profile,
    required this.allProfiles,
    required this.isUpdating,
    required this.isSelected,
    this.expanded,
    this.onToggleExpanded,
  });

  final Profile profile;
  final List<Profile> allProfiles;
  final bool isUpdating;
  final bool isSelected;
  final bool? expanded;
  final VoidCallback? onToggleExpanded;

  double? _ratioOf(SubscriptionInfo info) => info.total > 0
      ? ((info.upload + info.download) / info.total).clamp(0.0, 1.0)
      : null;

  String _percentOf(SubscriptionInfo info) => switch (_ratioOf(info)) {
    final ratio? => '${(ratio * 100).round()}%',
    null => '∞',
  };

  String _compactTraffic(SubscriptionInfo info, {required bool short}) {
    final used = (info.upload + info.download).traffic.show;
    if (short) return used;
    if (info.total <= 0) return '$used / ∞';
    return '$used / ${info.total.traffic.show}';
  }

  TextStyle _trafficStyle(BuildContext context, SubscriptionInfo info) {
    final expired = info.expireDate?.isBeforeNow ?? false;
    final base = AppTextStyle.caption1.of(context).toTabular;
    return expired
        ? base.copyWith(color: context.colorScheme.error)
        : base.toLighter;
  }

  Color _ringColorAt(BuildContext context, int index) {
    final scheme = context.colorScheme;
    final palette = [
      scheme.primary,
      scheme.primary.withValues(alpha: 0.72),
      scheme.tertiary,
      scheme.secondary,
      scheme.primary.withValues(alpha: 0.48),
      scheme.tertiary.withValues(alpha: 0.72),
    ];
    return palette[index % palette.length];
  }

  Widget _buildUsageBar(BuildContext context, double value, Color color) {
    return SizedBox(
      height: 5,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: color.withValues(alpha: 0.16),
          shape: AppShape.full,
        ),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: FractionallySizedBox(
            widthFactor: value.clamp(0.0, 1.0),
            heightFactor: 1,
            child: DecoratedBox(
              decoration: ShapeDecoration(color: color, shape: AppShape.full),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRingUsages(
    BuildContext context,
    List<({String name, SubscriptionInfo info})> usages,
    double width,
  ) {
    final perRow = width >= 560
        ? math.min(usages.length, 4)
        : usages.length <= 2
        ? usages.length
        : usages.length == 4
        ? 2
        : 3;
    final shortTraffic = perRow >= 3 && width < 560;
    final primary = context.colorScheme.primary;
    final rows = <Widget>[];
    for (var i = 0; i < usages.length; i += perRow) {
      final slice = usages.sublist(i, math.min(i + perRow, usages.length));
      rows.add(
        Row(
          spacing: 10,
          children: [
            for (final item in slice)
              Expanded(
                child: Row(
                  spacing: 8,
                  children: [
                    _MiniRingChart(
                      size: 38,
                      strokeWidth: 4,
                      progress: _ratioOf(item.info) ?? 0,
                      color: (item.info.expireDate?.isBeforeNow ?? false)
                          ? context.colorScheme.error
                          : primary,
                      trackColor: primary.withValues(alpha: 0.15),
                      center: Text(
                        _percentOf(item.info),
                        style: AppTextStyle.caption2
                            .of(context, emphasized: true)
                            .copyWith(fontSize: 10, height: 1),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          EmojiText(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.caption1.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              _compactTraffic(item.info, short: shortTraffic),
                              maxLines: 1,
                              style: _trafficStyle(context, item.info),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            for (var pad = slice.length; pad < perRow; pad++)
              const Expanded(child: SizedBox.shrink()),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: rows,
    );
  }

  Widget _buildBarUsages(
    BuildContext context,
    List<({String name, SubscriptionInfo info})> usages,
  ) {
    final primary = context.colorScheme.primary;
    final error = context.colorScheme.error;
    return Table(
      columnWidths: const {
        0: MinColumnWidth(IntrinsicColumnWidth(), FractionColumnWidth(0.32)),
        1: FlexColumnWidth(),
        2: IntrinsicColumnWidth(),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        for (final (index, item) in usages.indexed)
          TableRow(
            children: [
              Padding(
                padding: EdgeInsets.only(top: index > 0 ? 6 : 0, right: 10),
                child: EmojiText(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1.of(context, emphasized: true),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(top: index > 0 ? 6 : 0),
                child: _buildUsageBar(
                  context,
                  _ratioOf(item.info) ?? 0,
                  (item.info.expireDate?.isBeforeNow ?? false)
                      ? error
                      : primary,
                ),
              ),
              Padding(
                padding: EdgeInsets.only(top: index > 0 ? 6 : 0, left: 10),
                child: Text(
                  _compactTraffic(item.info, short: false),
                  maxLines: 1,
                  textAlign: TextAlign.end,
                  style: _trafficStyle(context, item.info),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildConcentricUsages(
    BuildContext context,
    List<({String name, SubscriptionInfo info})> usages,
  ) {
    final count = usages.length;
    final chartSize = (52.0 + math.max(0, count - 3) * 8.0).clamp(52.0, 84.0);
    final colors = [for (var i = 0; i < count; i++) _ringColorAt(context, i)];
    final rings = [
      for (var i = 0; i < count; i++)
        (progress: _ratioOf(usages[i].info) ?? 0.0, color: colors[i]),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      spacing: 14,
      children: [
        _ConcentricRingChart(
          size: chartSize,
          trackColor: context.colorScheme.primary.withValues(alpha: 0.12),
          rings: rings,
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              for (final (index, item) in usages.indexed)
                Row(
                  spacing: 6,
                  children: [
                    SizedBox.square(
                      dimension: 7,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: colors[index],
                          shape: const CircleBorder(),
                        ),
                      ),
                    ),
                    Expanded(
                      child: EmojiText(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption1.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                    ),
                    Text(
                      [
                        if (_ratioOf(item.info) != null) _percentOf(item.info),
                        _compactTraffic(item.info, short: false),
                      ].join(' · '),
                      maxLines: 1,
                      style: _trafficStyle(context, item.info),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final bundle = profile.bundle!;
    final usages = allProfiles.bundleMemberUsages(profile);
    final isExpanded = expanded ?? false;
    final subtitleStyle = AppTextStyle.footnote.of(context).toLighter;
    final colorScheme = context.colorScheme;

    return Padding(
      key: Key(profile.id.toString()),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 24),
            child: Row(
              spacing: 8,
              children: [
                Expanded(
                  child: ChipTitle(
                    title: profile.realLabel,
                    style: AppTextStyle.headline.of(context),
                  ),
                ),
                if (isUpdating)
                  const SizedBox.square(
                    dimension: 24,
                    child: Center(
                      child: ActivityIndicator(
                        key: ValueKey('updating'),
                        size: 22,
                      ),
                    ),
                  )
                else if (isSelected)
                  const SelectionBadge(size: 24),
              ],
            ),
          ),
          if (usages.isNotEmpty) ...[
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) => switch (bundle.usageStyle) {
                ProfileUsageStyle.ring => _buildRingUsages(
                  context,
                  usages,
                  constraints.maxWidth,
                ),
                ProfileUsageStyle.bar => _buildBarUsages(context, usages),
                ProfileUsageStyle.concentric => _buildConcentricUsages(
                  context,
                  usages,
                ),
              },
            ),
          ],
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 22),
            child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        l10n.bundleSubtitle(
                          bundle.members.length,
                          bundle.report.proxies,
                        ),
                        style: subtitleStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (profile.lastUpdateDate != null) ...[
                      Text(' · ', style: subtitleStyle),
                      LastUpdateTimeText(
                        lastUpdateDate: profile.lastUpdateDate,
                        style: subtitleStyle,
                        compact: true,
                      ),
                    ],
                  ],
                ),
              ),
              if (onToggleExpanded != null)
                Tooltip(
                  message: isExpanded
                      ? l10n.bundleCollapseMembers
                      : l10n.bundleExpandMembers,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onToggleExpanded,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: AnimatedRotation(
                        turns: isExpanded ? 0.5 : 0.0,
                        duration: context.motionDuration(
                          const Duration(milliseconds: 220),
                        ),
                        curve: Curves.easeOutCubic,
                        child: GlyphIcon(
                          AppGlyphs.chevronDown,
                          size: 18,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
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

class _MiniRingChart extends StatelessWidget {
  const _MiniRingChart({
    required this.size,
    required this.strokeWidth,
    required this.progress,
    required this.color,
    required this.trackColor,
    required this.center,
  });

  final double size;
  final double strokeWidth;
  final double progress;
  final Color color;
  final Color trackColor;
  final Widget center;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CustomPaint(
              size: Size.square(size),
              painter: _RingPainter(
                progress: progress,
                strokeWidth: strokeWidth,
                color: color,
                trackColor: trackColor,
              ),
            ),
            center,
          ],
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.progress,
    required this.strokeWidth,
    required this.color,
    required this.trackColor,
  });

  final double progress;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    if (radius <= 0) return;
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, trackPaint);
    final clamped = progress.clamp(0.0, 1.0);
    if (clamped <= 0) return;
    final arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi * 2 * clamped,
      false,
      arcPaint,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      progress != oldDelegate.progress ||
      strokeWidth != oldDelegate.strokeWidth ||
      color != oldDelegate.color ||
      trackColor != oldDelegate.trackColor;
}

class _ConcentricRingChart extends StatelessWidget {
  const _ConcentricRingChart({
    required this.size,
    required this.trackColor,
    required this.rings,
  });

  final double size;
  final Color trackColor;
  final List<({double progress, Color color})> rings;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          size: Size.square(size),
          painter: _ConcentricRingPainter(trackColor: trackColor, rings: rings),
        ),
      ),
    );
  }
}

class _ConcentricRingPainter extends CustomPainter {
  const _ConcentricRingPainter({required this.trackColor, required this.rings});

  final Color trackColor;
  final List<({double progress, Color color})> rings;

  @override
  void paint(Canvas canvas, Size size) {
    if (rings.isEmpty) return;
    final center = size.center(Offset.zero);
    final maxRadius = math.min(size.width, size.height) / 2;
    final minInnerRadius = maxRadius * 0.22;
    final available = maxRadius - minInnerRadius;
    final slot = available / rings.length;
    final strokeWidth = (slot * 0.68).clamp(2.5, 5.5);

    for (var i = 0; i < rings.length; i++) {
      final radius = maxRadius - strokeWidth / 2 - i * slot;
      if (radius <= 0) continue;
      final trackPaint = Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;
      canvas.drawCircle(center, radius, trackPaint);
      final clamped = rings[i].progress.clamp(0.0, 1.0);
      if (clamped <= 0) continue;
      final arcPaint = Paint()
        ..color = rings[i].color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        math.pi * 2 * clamped,
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(_ConcentricRingPainter oldDelegate) =>
      trackColor != oldDelegate.trackColor ||
      !listEquals(rings, oldDelegate.rings);
}

/// Square-cornered so a lone digit never reads as a second [SelectionBadge].
class _GroupsCountChip extends ConsumerWidget {
  const _GroupsCountChip({required this.profileId});

  final int profileId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(profileGroupsCountProvider(profileId)).value;
    if (count == null) {
      return const SizedBox.shrink();
    }
    final colorScheme = context.colorScheme;
    return Tooltip(
      message: context.appLocalizations.proxyGroupsCount(count, count.compact),
      child: TonalChip(
        label: count.compact,
        color: colorScheme.primary.opacity15,
        foregroundColor: colorScheme.primary,
      ),
    );
  }
}

class ReorderableProfilesSheet extends ConsumerStatefulWidget {
  final List<Profile> profiles;

  const ReorderableProfilesSheet({super.key, required this.profiles});

  @override
  ConsumerState<ReorderableProfilesSheet> createState() =>
      _ReorderableProfilesSheetState();
}

class _ReorderableProfilesSheetState
    extends ConsumerState<ReorderableProfilesSheet> {
  late List<Profile> profiles;

  @override
  void initState() {
    super.initState();
    profiles = List.from(widget.profiles);
  }

  Widget _buildItem(int index) {
    final position = ItemPosition.get(index, profiles.length);
    final profile = profiles[index];
    return ReorderDragStartListener(
      key: Key(profile.id.toString()),
      index: index,
      child: ItemPositionProvider(
        position: position,
        child: DecorationListItem(
          contentPadding: EdgeInsetsDirectional.only(
            start: context.listInsets.leading,
          ),
          trailing: SortHandle(index: index),
          title: EmojiText(profile.realLabel),
        ),
      ),
    );
  }

  void _handleSave() {
    Navigator.of(context).pop();
    final latest = ref.read(profilesProvider);
    final ids = {for (final profile in profiles) profile.id};
    ref.read(profilesProvider.notifier).reorder([
      for (final profile in profiles) ?latest.getProfile(profile.id),
      for (final profile in latest)
        if (!ids.contains(profile.id)) profile,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return Scaffold(
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        onPressed: _handleSave,
        tooltip: context.appLocalizations.save,
      ),
      body: PrismReorderableListView(
        padding: context.listInsets.page(
          top: context.contentTopPadding,
          bottom: 32 + context.bottomInset,
        ),
        proxyDecorator: (child, index, animation) {
          return commonProxyDecorator(_buildItem(index), index, animation);
        },
        onReorderItem: (oldIndex, newIndex) {
          setState(() {
            profiles = profiles.copyAndReorder(oldIndex, newIndex);
          });
        },
        itemBuilder: (_, index) {
          return _buildItem(index);
        },
        itemCount: profiles.length,
      ),
      title: appLocalizations.profilesSort,
    );
  }
}
