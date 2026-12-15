// GENERATED CODE - DO NOT MODIFY BY HAND

part of '../profile.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_SubscriptionInfo _$SubscriptionInfoFromJson(Map<String, dynamic> json) =>
    _SubscriptionInfo(
      upload: (json['upload'] as num?)?.toInt() ?? 0,
      download: (json['download'] as num?)?.toInt() ?? 0,
      total: (json['total'] as num?)?.toInt() ?? 0,
      expire: (json['expire'] as num?)?.toInt() ?? 0,
    );

Map<String, dynamic> _$SubscriptionInfoToJson(_SubscriptionInfo instance) =>
    <String, dynamic>{
      'upload': instance.upload,
      'download': instance.download,
      'total': instance.total,
      'expire': instance.expire,
    };

_BundleMember _$BundleMemberFromJson(Map<String, dynamic> json) =>
    _BundleMember(
      id: (json['id'] as num).toInt(),
      prefix: json['prefix'] as String?,
    );

Map<String, dynamic> _$BundleMemberToJson(_BundleMember instance) =>
    <String, dynamic>{'id': instance.id, 'prefix': instance.prefix};

_BundleReport _$BundleReportFromJson(Map<String, dynamic> json) =>
    _BundleReport(
      proxies: (json['proxies'] as num?)?.toInt() ?? 0,
      duplicates: (json['duplicates'] as num?)?.toInt() ?? 0,
      groups: (json['groups'] as num?)?.toInt() ?? 0,
    );

Map<String, dynamic> _$BundleReportToJson(_BundleReport instance) =>
    <String, dynamic>{
      'proxies': instance.proxies,
      'duplicates': instance.duplicates,
      'groups': instance.groups,
    };

_ProfileBundle _$ProfileBundleFromJson(Map<String, dynamic> json) =>
    _ProfileBundle(
      members:
          (json['members'] as List<dynamic>?)
              ?.map((e) => BundleMember.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      report: json['report'] == null
          ? const BundleReport()
          : BundleReport.fromJson(json['report'] as Map<String, dynamic>),
      failures:
          (json['failures'] as Map<String, dynamic>?)?.map(
            (k, e) => MapEntry(k, e as String),
          ) ??
          const {},
      collapsed: json['collapsed'] as bool? ?? true,
      nodesOnly: json['nodesOnly'] as bool? ?? false,
      usageStyle:
          $enumDecodeNullable(_$ProfileUsageStyleEnumMap, json['usageStyle']) ??
          ProfileUsageStyle.ring,
    );

Map<String, dynamic> _$ProfileBundleToJson(_ProfileBundle instance) =>
    <String, dynamic>{
      'members': instance.members,
      'report': instance.report,
      'failures': instance.failures,
      'collapsed': instance.collapsed,
      'nodesOnly': instance.nodesOnly,
      'usageStyle': _$ProfileUsageStyleEnumMap[instance.usageStyle]!,
    };

const _$ProfileUsageStyleEnumMap = {
  ProfileUsageStyle.ring: 'ring',
  ProfileUsageStyle.bar: 'bar',
  ProfileUsageStyle.concentric: 'concentric',
};

_Profile _$ProfileFromJson(Map<String, dynamic> json) => _Profile(
  id: (json['id'] as num).toInt(),
  type:
      $enumDecodeNullable(_$ProfileTypeEnumMap, json['type']) ??
      ProfileType.file,
  label: json['label'] as String? ?? '',
  currentGroupName: json['currentGroupName'] as String?,
  url: json['url'] as String? ?? '',
  ageSecretKey: json['ageSecretKey'] as String? ?? '',
  lastUpdateDate: json['lastUpdateDate'] == null
      ? null
      : DateTime.parse(json['lastUpdateDate'] as String),
  autoUpdateDuration: Duration(
    microseconds: (json['autoUpdateDuration'] as num).toInt(),
  ),
  subscriptionInfo: json['subscriptionInfo'] == null
      ? null
      : SubscriptionInfo.fromJson(
          json['subscriptionInfo'] as Map<String, dynamic>,
        ),
  autoUpdate: json['autoUpdate'] as bool? ?? true,
  trustInbounds: json['trustInbounds'] as bool? ?? false,
  selectedMap:
      (json['selectedMap'] as Map<String, dynamic>?)?.map(
        (k, e) => MapEntry(k, e as String),
      ) ??
      const {},
  unfoldSet:
      (json['unfoldSet'] as List<dynamic>?)?.map((e) => e as String).toSet() ??
      const {},
  scriptId: (json['scriptId'] as num?)?.toInt(),
  exitTargets:
      (json['exitTargets'] as Map<String, dynamic>?)?.map(
        (k, e) => MapEntry(k, e as String),
      ) ??
      const {},
  order: (json['order'] as num?)?.toInt(),
  overrides: json['overrides'] == null
      ? const ProfileOverrides()
      : ProfileOverrides.safeFromJson(
          json['overrides'] as Map<String, Object?>,
        ),
  bundle: json['bundle'] == null
      ? null
      : ProfileBundle.fromJson(json['bundle'] as Map<String, dynamic>),
);

Map<String, dynamic> _$ProfileToJson(_Profile instance) => <String, dynamic>{
  'id': instance.id,
  'type': _$ProfileTypeEnumMap[instance.type]!,
  'label': instance.label,
  'currentGroupName': instance.currentGroupName,
  'url': instance.url,
  'ageSecretKey': instance.ageSecretKey,
  'lastUpdateDate': instance.lastUpdateDate?.toIso8601String(),
  'autoUpdateDuration': instance.autoUpdateDuration.inMicroseconds,
  'subscriptionInfo': instance.subscriptionInfo,
  'autoUpdate': instance.autoUpdate,
  'trustInbounds': instance.trustInbounds,
  'selectedMap': instance.selectedMap,
  'unfoldSet': instance.unfoldSet.toList(),
  'scriptId': instance.scriptId,
  'exitTargets': instance.exitTargets,
  'order': instance.order,
  'overrides': instance.overrides,
  'bundle': instance.bundle,
};

const _$ProfileTypeEnumMap = {
  ProfileType.file: 'file',
  ProfileType.url: 'url',
  ProfileType.custom: 'custom',
  ProfileType.bundle: 'bundle',
};
