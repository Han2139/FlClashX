import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/proxies/list.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'common.dart';
import 'tab.dart';

class ProxiesView extends ConsumerStatefulWidget {
  const ProxiesView({super.key, this.picker = false});

  /// Leaves the bar only its search and delay test, for picking a proxy from a
  /// sheet.
  final bool picker;

  @override
  ConsumerState<ProxiesView> createState() => _ProxiesViewState();
}

class _ProxiesViewState extends ConsumerState<ProxiesView> {
  final GlobalKey<ProxiesTabViewState> _proxiesTabKey = GlobalKey();
  final GlobalKey<ProxiesListViewState> _proxiesListKey = GlobalKey();

  // The same instance on every build, so the bar changing with the current
  // group or its delay test leaves the page alone.
  late final _tabView = ProxiesTabView(key: _proxiesTabKey);
  late final _listView = ProxiesListView(key: _proxiesListKey);
  bool _isTab = false;

  void _updateStyle(
    ProxiesStyleProps Function(ProxiesStyleProps state) update,
  ) {
    ref.read(proxiesStyleSettingProvider.notifier).update(update);
  }

  void _scrollToBundlePrefix(String prefixToken) {
    if (_isTab) {
      _proxiesTabKey.currentState?.scrollToPrefix(prefixToken);
    } else {
      _proxiesListKey.currentState?.scrollToPrefix(prefixToken);
    }
  }

  PopupMenuItem? _buildBundleJumpMenuItem(
    BuildContext context,
    ProxiesStyleProps style,
    ProfileBundle? bundle,
  ) {
    if (bundle == null || bundle.members.isEmpty) {
      return null;
    }
    final profiles = ref.read(profilesProvider);
    final proxies = switch (style.type) {
      ProxiesType.tab => () {
        final tabState = ref.watch(proxiesTabStateProvider);
        final group =
            tabState.groups.getGroup(tabState.currentGroupName ?? '') ??
            tabState.groups.firstOrNull;
        return group?.all ?? const <Proxy>[];
      }(),
      ProxiesType.list => [
        for (final group in ref.watch(
          proxiesListStateProvider.select((state) => state.groups),
        ))
          ...group.all,
      ],
    };
    final subItems = <PopupMenuItem>[];
    for (final member in bundle.members) {
      final target = profiles.getProfile(member.id);
      final label = (target?.realLabel ?? member.prefix ?? '').trim();
      final token = bundleMemberPrefixToken(member, target);
      if (label.isEmpty || token.isEmpty) {
        continue;
      }
      var count = 0;
      for (final proxy in proxies) {
        if (proxy.name.startsWith(token)) {
          count++;
        }
      }
      subItems.add(
        PopupMenuItem(
          label: label,
          detail: count > 0 ? '$count' : null,
          onPressed: count > 0 ? () => _scrollToBundlePrefix(token) : null,
        ),
      );
    }
    if (subItems.isEmpty) {
      return null;
    }
    return PopupMenuItem(
      glyph: AppGlyphs.profiles,
      label: context.appLocalizations.jumpToSubscription,
      subItems: subItems,
    );
  }

  List<PopupMenuItem> _buildMenuItems(
    BuildContext context,
    ProxiesStyleProps style,
    ProfileBundle? bundle,
  ) {
    final appLocalizations = context.appLocalizations;
    return [
      ?_buildBundleJumpMenuItem(context, style, bundle),
      _optionsMenuItem(
        glyph: AppGlyphs.appsList,
        label: appLocalizations.style,
        section: const PopupMenuSection(),
        options: ProxiesType.values,
        value: style.type,
        textOf: (type) => type.label,
        onSelected: (type) =>
            _updateStyle((state) => state.copyWith(type: type)),
      ),
      _optionsMenuItem(
        glyph: AppGlyphs.sort,
        label: appLocalizations.sort,
        options: ProxiesSortType.values,
        value: style.sortType,
        textOf: (type) => switch (type) {
          ProxiesSortType.none => appLocalizations.defaultText,
          ProxiesSortType.delay => appLocalizations.delay,
          ProxiesSortType.name => appLocalizations.name,
        },
        onSelected: (type) =>
            _updateStyle((state) => state.copyWith(sortType: type)),
      ),
      _optionsMenuItem(
        glyph: AppGlyphs.dashboard,
        label: appLocalizations.layout,
        options: ProxiesLayout.values,
        value: style.layout,
        textOf: (layout) => switch (layout) {
          ProxiesLayout.tight => appLocalizations.tight,
          ProxiesLayout.standard => appLocalizations.standard,
          ProxiesLayout.loose => appLocalizations.loose,
        },
        onSelected: (layout) =>
            _updateStyle((state) => state.copyWith(layout: layout)),
      ),
      _optionsMenuItem(
        glyph: AppGlyphs.textSize,
        label: appLocalizations.size,
        options: ProxyCardType.values,
        value: style.cardType,
        textOf: (type) => type.label,
        onSelected: (type) =>
            _updateStyle((state) => state.copyWith(cardType: type)),
      ),
      if (style.type == ProxiesType.list)
        _optionsMenuItem(
          glyph: AppGlyphs.iconTile,
          label: appLocalizations.iconStyle,
          options: ProxiesIconStyle.values,
          value: style.iconStyle,
          textOf: (iconStyle) => switch (iconStyle) {
            ProxiesIconStyle.filled => appLocalizations.iconStyleFilled,
            ProxiesIconStyle.plain => appLocalizations.iconStylePlain,
            ProxiesIconStyle.hidden => appLocalizations.iconStyleHidden,
          },
          onSelected: (iconStyle) =>
              _updateStyle((state) => state.copyWith(iconStyle: iconStyle)),
        ),
      PopupMenuItem(
        glyph: AppGlyphs.eyeOff,
        label: appLocalizations.hideTimeoutProxies,
        checked: style.hideTimeoutProxies,
        section: const PopupMenuSection(),
        onPressed: () => _updateStyle(
          (state) =>
              state.copyWith(hideTimeoutProxies: !state.hideTimeoutProxies),
        ),
      ),
      if (style.hasHiddenProxies)
        PopupMenuItem(
          glyph: AppGlyphs.eye,
          label: appLocalizations.hiddenProxies,
          detail: '${style.totalHiddenEntryCount}',
          onPressed: () => _showHiddenProxiesSheet(context),
        ),
    ];
  }

  void _showHiddenProxiesSheet(BuildContext context) {
    showNestedSheet(context, builder: (_) => const _HiddenProxiesSheet());
  }

  IconButtonData? _buildPrimaryAction() {
    if (!_isTab) {
      return null;
    }
    final isDelayTesting = ref.watch(currentGroupDelayTestingProvider);
    return IconButtonData(
      glyph: AppGlyphs.bolt,
      onPressed: () {
        _proxiesTabKey.currentState?.delayTestCurrentGroup();
      },
      tooltip: context.appLocalizations.delayTest,
      isLoading: isDelayTesting,
    );
  }

  void _onSearch(String value) {
    ref.read(queryProvider(QueryTag.proxies).notifier).value = value;
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      proxiesStyleSettingProvider.select(
        (state) => state.type == ProxiesType.tab,
      ),
      (prev, next) {
        if (prev != next) {
          setState(() {
            _isTab = next;
          });
        }
      },
      fireImmediately: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = ref.watch(proxiesStyleSettingProvider);
    final isLoading = ref.watch(loadingProvider(LoadingTag.proxies));
    final isInit = ref.watch(initProvider);
    final isUnlisted =
        !isInit &&
        ref.watch(
          currentGroupsStateProvider.select((state) => state.value.isEmpty),
        );
    final picker = widget.picker;
    final bundle = picker
        ? null
        : ref.watch(
            currentProfileProvider.select(
              (profile) =>
                  profile?.type == ProfileType.bundle ? profile?.bundle : null,
            ),
          );
    final primaryAction = _buildPrimaryAction();
    return Scaffold(
      isLoading: isLoading || !isInit,
      resizeToAvoidBottomInset: false,
      primaryAction: primaryAction,
      searchActions: [?primaryAction],
      iconActions: [
        if (_isTab && !picker)
          IconButtonData(
            glyph: AppGlyphs.locate,
            onPressed: () {
              _proxiesTabKey.currentState?.scrollToGroupSelected();
            },
            tooltip: context.appLocalizations.scrollToSelected,
          ),
      ],
      menuItems: picker ? const [] : _buildMenuItems(context, style, bundle),
      title: context.appLocalizations.proxies,
      searchState: AppBarSearchState(onSearch: _onSearch),
      body: switch (style.type) {
        _ when isUnlisted => const SizedBox.shrink(),
        ProxiesType.tab => _tabView,
        ProxiesType.list => _listView,
      },
    );
  }
}

PopupMenuItem _optionsMenuItem<T>({
  required Glyph glyph,
  required String label,
  required List<T> options,
  required T value,
  required String Function(T option) textOf,
  required ValueSetter<T> onSelected,
  PopupMenuSection? section,
}) {
  return PopupMenuItem(
    glyph: glyph,
    label: label,
    section: section,
    subItems: [
      for (final option in options)
        PopupMenuItem(
          label: textOf(option),
          checked: option == value,
          onPressed: () => onSelected(option),
        ),
    ],
  );
}

typedef _HiddenEntry = ({String name, String? groupName});

class _HiddenProxiesSheet extends ConsumerWidget {
  const _HiddenProxiesSheet();

  void _applyHiddenChange(WidgetRef ref) {
    if (ref.read(currentProfileIdProvider) != null) {
      unawaited(
        ref.read(setupActionProvider.notifier).applyProfile(silence: true),
      );
    }
  }

  void _unhide(WidgetRef ref, _HiddenEntry entry) {
    ref.read(proxiesStyleSettingProvider.notifier).update((state) {
      final groupName = entry.groupName;
      if (groupName == null) {
        return state.copyWith(
          hiddenProxies: [
            for (final name in state.hiddenProxies)
              if (name != entry.name) name,
          ],
        );
      }
      final nextGroupMap = <String, List<String>>{};
      for (final item in state.hiddenGroupProxies.entries) {
        if (item.key == groupName) {
          final remaining = [
            for (final name in item.value)
              if (name != entry.name) name,
          ];
          if (remaining.isNotEmpty) {
            nextGroupMap[item.key] = remaining;
          }
        } else if (item.value.isNotEmpty) {
          nextGroupMap[item.key] = item.value;
        }
      }
      return state.copyWith(hiddenGroupProxies: nextGroupMap);
    });
    _applyHiddenChange(ref);
  }

  void _restoreAll(WidgetRef ref) {
    ref
        .read(proxiesStyleSettingProvider.notifier)
        .update(
          (state) => state.copyWith(
            hiddenProxies: const [],
            hiddenGroupProxies: const {},
          ),
        );
    _applyHiddenChange(ref);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final style = ref.watch(
      proxiesStyleSettingProvider.select(
        (state) => (
          global: SelectValue(state.hiddenProxies),
          groups: SelectValue(state.hiddenGroupProxies),
          cardType: state.cardType,
          layout: state.layout,
        ),
      ),
    );
    final entries = <_HiddenEntry>[
      for (final name in style.global.value) (name: name, groupName: null),
      for (final entry in style.groups.value.entries)
        for (final name in entry.value) (name: name, groupName: entry.key),
    ];
    final maxLines = switch (style.cardType) {
      ProxyCardType.compact => 1,
      ProxyCardType.standard => 2,
      ProxyCardType.loose => 3,
    };
    final cardHeight = getItemHeight(style.cardType);
    final measure = globalState.measure;
    final subtitleStyle = AppTextStyle.footnote
        .of(context)
        .copyWith(
          overflow: TextOverflow.ellipsis,
          color: colorScheme.onSurface.opacity80,
        );
    return Scaffold(
      title: appLocalizations.hiddenProxies,
      iconActions: [
        if (entries.isNotEmpty)
          IconButtonData(
            glyph: AppGlyphs.reset,
            tooltip: appLocalizations.restoreAllHiddenProxies,
            onPressed: () => _restoreAll(ref),
          ),
      ],
      body: NullStatusSwitcher(
        isEmpty: entries.isEmpty,
        nullStatus: NullStatus(
          illustration: NullStatusIllustration.proxies,
          label: appLocalizations.nullTip(appLocalizations.hiddenProxies),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = getProxiesColumns(
              constraints.maxWidth,
              style.layout,
            );
            return GridView.builder(
              padding: context.listInsets.page(
                top: context.contentTopPadding,
                bottom: 32 + context.bottomInset,
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: proxyGridSpacing,
                crossAxisSpacing: proxyGridSpacing,
                mainAxisExtent: cardHeight,
              ),
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                final scopeLabel =
                    entry.groupName ??
                    appLocalizations.hiddenProxiesScopeGlobal;
                return Card(
                  radius: AppCorner.lg,
                  enterActionsOnRight: true,
                  key: ValueKey(
                    '${entry.groupName ?? '__global__'}:${entry.name}',
                  ),
                  onPressed: () => _unhide(ref, entry),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        height:
                            measure.textHeight(AppTextStyle.subheadline) *
                            maxLines,
                        child: EmojiText(
                          entry.name,
                          maxLines: maxLines,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.subheadline.of(context),
                        ),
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
                              child: EmojiText(
                                scopeLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: subtitleStyle,
                              ),
                            ),
                            GlyphIcon(
                              AppGlyphs.eye,
                              size: 14,
                              color: colorScheme.primary,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
