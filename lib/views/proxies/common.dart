import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/typography.dart';

const proxyGridSpacing = 8.0;

double get listHeaderHeight {
  final measure = globalState.measure;
  return 20 +
      measure.textHeight(AppTextStyle.callout) +
      2 +
      measure.textHeight(AppTextStyle.caption1) +
      2;
}

double getItemHeight(ProxyCardType proxyCardType) {
  final measure = globalState.measure;
  final baseHeight =
      16 +
      measure.textHeight(AppTextStyle.subheadline) * 2 +
      measure.textHeight(AppTextStyle.footnote) +
      8 +
      4;
  return switch (proxyCardType) {
    ProxyCardType.loose =>
      baseHeight + measure.textHeight(AppTextStyle.subheadline),
    ProxyCardType.standard => baseHeight,
    ProxyCardType.compact =>
      baseHeight - measure.textHeight(AppTextStyle.subheadline),
  };
}

double getRowExtent(ProxyCardType proxyCardType) =>
    getItemHeight(proxyCardType) + proxyGridSpacing;

class GroupOffsets {
  const GroupOffsets(this.groups, this.offsets);

  static const empty = GroupOffsets(<Group>[], <double>[]);

  final List<Group> groups;
  final List<double> offsets;

  bool get isEmpty => offsets.isEmpty;

  double offsetOf(String groupName) {
    final index = groups.indexWhere((group) => group.name == groupName);
    if (index < 0 || index >= offsets.length) {
      return 0;
    }
    return offsets[index];
  }
}

String bundleMemberPrefixToken(BundleMember member, Profile? target) {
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

double? proxyRowOffsetWhere({
  required List<Proxy> proxies,
  required bool Function(Proxy proxy) predicate,
  required int columns,
  required double rowExtent,
}) {
  final index = proxies.indexWhere(predicate);
  if (index < 0) {
    return null;
  }
  return (index ~/ columns) * rowExtent;
}

double? selectedRowOffset({
  required List<Proxy> proxies,
  required String? selectedProxyName,
  required int columns,
  required double rowExtent,
}) {
  return proxyRowOffsetWhere(
    proxies: proxies,
    predicate: (proxy) => proxy.name == selectedProxyName,
    columns: columns,
    rowExtent: rowExtent,
  );
}

/// Finds a card keyed `ValueKey(proxy.name)` in [proxies] once a refresh
/// moved it, so its element is kept rather than built again.
ChildIndexGetter proxyIndexFinder(List<Proxy> proxies) {
  Map<String, int>? indexes;
  return (key) {
    if (key case ValueKey<String>(:final value)) {
      indexes ??= {
        for (final (index, proxy) in proxies.indexed) proxy.name: index,
      };
      return indexes![value];
    }
    return null;
  };
}

void animateScrollTo(ScrollController controller, double offset) {
  if (!controller.hasClients) {
    return;
  }
  final position = controller.position;
  controller.animateTo(
    offset.clamp(position.minScrollExtent, position.maxScrollExtent),
    duration: const Duration(milliseconds: 300),
    curve: Curves.easeOutCubic,
  );
}
