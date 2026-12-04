import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import 'clash_config.dart';

part 'generated/profile.freezed.dart';
part 'generated/profile.g.dart';

/// Why the config at the path cannot be used, or null.
typedef ValidateConfig =
    Future<String?> Function(String path, String ageSecretKey);

@freezed
abstract class SubscriptionInfo with _$SubscriptionInfo {
  const factory SubscriptionInfo({
    @Default(0) int upload,
    @Default(0) int download,
    @Default(0) int total,
    @Default(0) int expire,
  }) = _SubscriptionInfo;

  factory SubscriptionInfo.fromJson(Map<String, Object?> json) =>
      _$SubscriptionInfoFromJson(json);

  factory SubscriptionInfo.formHString(String? info) {
    if (info == null) return const SubscriptionInfo();
    final Map<String, int> map = {};
    for (final field in info.split(';')) {
      final separator = field.indexOf('=');
      if (separator == -1) continue;
      final value = _parseCount(field.substring(separator + 1).trim());
      if (value != null) {
        map[field.substring(0, separator).trim().toLowerCase()] = value;
      }
    }
    return SubscriptionInfo(
      upload: map['upload'] ?? 0,
      download: map['download'] ?? 0,
      total: map['total'] ?? 0,
      expire: map['expire'] ?? 0,
    );
  }

  static int? _parseCount(String value) {
    final count = int.tryParse(value);
    if (count != null) return count;
    final decimal = double.tryParse(value);
    return decimal != null && decimal.isFinite ? decimal.truncate() : null;
  }
}

extension SubscriptionInfoExt on SubscriptionInfo {
  double? get usage =>
      total > 0 ? ((upload + download) / total).clamp(0.0, 1.0) : null;

  DateTime? get expireDate =>
      expire > 0 ? DateTime.fromMillisecondsSinceEpoch(expire * 1000) : null;
}

@freezed
abstract class BundleMember with _$BundleMember {
  const factory BundleMember({required int id, String? prefix}) = _BundleMember;

  factory BundleMember.fromJson(Map<String, Object?> json) =>
      _$BundleMemberFromJson(json);
}

@freezed
abstract class BundleReport with _$BundleReport {
  const factory BundleReport({
    @Default(0) int proxies,
    @Default(0) int duplicates,
    @Default(0) int groups,
  }) = _BundleReport;

  factory BundleReport.fromJson(Map<String, Object?> json) =>
      _$BundleReportFromJson(json);
}

@freezed
abstract class ProfileBundle with _$ProfileBundle {
  const factory ProfileBundle({
    @Default([]) List<BundleMember> members,
    @Default(BundleReport()) BundleReport report,
    @Default({}) Map<String, String> failures,
    @Default(true) bool collapsed,
    @Default(false) bool nodesOnly,
    @Default(ProfileUsageStyle.ring) ProfileUsageStyle usageStyle,
  }) = _ProfileBundle;

  factory ProfileBundle.fromJson(Map<String, Object?> json) =>
      _$ProfileBundleFromJson(json);
}

String bundlePrefixOf(String label) {
  final cleaned = label
      .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
      .replaceAll(',', '')
      .trim();
  if (cleaned.length <= 24) return cleaned;
  return cleaned.substring(0, 24).trim();
}

@freezed
abstract class Profile with _$Profile {
  const factory Profile({
    required int id,
    @Default(ProfileType.file) ProfileType type,
    @Default('') String label,
    String? currentGroupName,
    @Default('') String url,
    @Default('') String ageSecretKey,
    DateTime? lastUpdateDate,
    required Duration autoUpdateDuration,
    SubscriptionInfo? subscriptionInfo,
    @Default(true) bool autoUpdate,
    @Default({}) Map<String, String> selectedMap,
    @Default({}) Set<String> unfoldSet,
    int? scriptId,
    @Default({}) Map<String, String> exitTargets,
    int? order,
    @Default(ProfileOverrides())
    @JsonKey(fromJson: ProfileOverrides.safeFromJson)
    ProfileOverrides overrides,
    ProfileBundle? bundle,
  }) = _Profile;

  factory Profile.fromJson(Map<String, Object?> json) =>
      _$ProfileFromJson(json);

  factory Profile.normal({String? label, String url = ''}) {
    final id = snowflake.id;
    return Profile(
      type: url.isEmpty ? ProfileType.file : ProfileType.url,
      label: label ?? '',
      url: url,
      id: id,
      autoUpdateDuration: defaultUpdateDuration,
    );
  }

  factory Profile.custom({String? label}) {
    return Profile(
      id: snowflake.id,
      type: ProfileType.custom,
      label: label ?? '',
      lastUpdateDate: DateTime.now(),
      autoUpdate: false,
      autoUpdateDuration: defaultUpdateDuration,
    );
  }

  factory Profile.bundle({
    String? label,
    required ProfileBundle bundle,
    int? scriptId,
  }) {
    return Profile(
      id: snowflake.id,
      type: ProfileType.bundle,
      label: label ?? '',
      autoUpdate: false,
      autoUpdateDuration: defaultUpdateDuration,
      scriptId: scriptId,
      bundle: bundle,
    );
  }
}

/// A profile leaving out one of the global rules its extension would add.
@freezed
abstract class DisabledRule with _$DisabledRule {
  const factory DisabledRule({required int profileId, required int ruleId}) =
      _DisabledRule;
}

extension ProfilesExt on List<Profile> {
  Profile? getProfile(int? profileId) {
    final index = indexWhere((profile) => profile.id == profileId);
    return index == -1 ? null : this[index];
  }

  List<Profile> bundlesOf(int memberId) {
    return [
      for (final profile in this)
        if (profile.type == ProfileType.bundle &&
            (profile.bundle?.members.any((m) => m.id == memberId) ?? false))
          profile,
    ];
  }

  List<({String name, SubscriptionInfo info})> bundleMemberUsages(
    Profile bundleProfile,
  ) {
    final members = bundleProfile.bundle?.members;
    if (members == null || members.isEmpty) return const [];
    final result = <({String name, SubscriptionInfo info})>[];
    for (final member in members) {
      final target = getProfile(member.id);
      if (target == null) continue;
      final info = target.subscriptionInfo;
      if (info == null) continue;
      if (info.upload + info.download <= 0 &&
          info.total <= 0 &&
          info.expire <= 0) {
        continue;
      }
      result.add((name: target.realLabel, info: info));
    }
    return result;
  }

  SubscriptionInfo? bundleAggregatedInfo(Profile bundleProfile) {
    final usages = bundleMemberUsages(bundleProfile);
    if (usages.isEmpty) return null;
    var upload = 0;
    var download = 0;
    var total = 0;
    var earliestExpire = 0;
    for (final item in usages) {
      upload += item.info.upload;
      download += item.info.download;
      if (item.info.total > 0) {
        total += item.info.total;
      }
      if (item.info.expire > 0 &&
          (earliestExpire == 0 || item.info.expire < earliestExpire)) {
        earliestExpire = item.info.expire;
      }
    }
    return SubscriptionInfo(
      upload: upload,
      download: download,
      total: total,
      expire: earliestExpire,
    );
  }

  Profile optimizeLabel(Profile profile) {
    return profile.copyWith(
      label: uniqueLabelFor(
        profile.label,
        fallback: profile.defaultLabel,
        taken: (label) =>
            any((item) => item.label == label && item.id != profile.id),
      ),
    );
  }
}

extension ProfileExtension on Profile {
  bool get realAutoUpdate => type == ProfileType.url && autoUpdate;

  String get realLabel => label.takeFirstValid([defaultLabel]);

  String get defaultLabel => url.webUri?.host ?? id.toString();

  String get fileName => '$id.yaml';

  String get exportFileName {
    final label = realLabel;
    final lower = label.toLowerCase();
    if (lower.endsWith('.yaml') || lower.endsWith('.yml')) {
      return label;
    }
    return '$label.yaml';
  }

  String get updatingKey => 'profile_$id';

  Future<Profile?> checkAndUpdateAndCopy({
    required ValidateConfig validate,
  }) async {
    if (type != ProfileType.url) {
      return null;
    }
    final mFile = await _getFile(false);
    if (await mFile.exists()) {
      return null;
    }
    return update(validate: validate);
  }

  Future<File> _getFile([bool autoCreate = true]) async {
    final path = await appPath.getProfilePath(id.toString());
    final file = File(path);
    final isExists = await file.exists();
    if (!isExists && autoCreate) {
      return file.create(recursive: true);
    }
    return file;
  }

  Future<File> get file async {
    return _getFile();
  }

  Future<Profile> update({required ValidateConfig validate}) async {
    final response = await request.getFileResponseForUrl(url);
    final disposition = response.headers.value('content-disposition');
    final userinfo = response.headers.value('subscription-userinfo');
    return copyWith(
      label: label.takeFirstValid([
        getFileNameForDisposition(disposition),
        defaultLabel,
      ]),
      subscriptionInfo: SubscriptionInfo.formHString(userinfo),
    ).saveFile(
      decompressUnlabeled(response.data ?? Uint8List(0)),
      validate: validate,
    );
  }

  Future<Profile> saveFile(
    Uint8List bytes, {
    required ValidateConfig validate,
  }) async {
    final path = await appPath.tempFilePath;
    final tempFile = File(path);
    await tempFile.safeWriteAsBytes(bytes);
    if (await validate(path, ageSecretKey) case final issue?) {
      throw MessageException(issue);
    }
    final mFile = await file;
    await tempFile.copy(mFile.path);
    await tempFile.safeDelete();
    return copyWith(lastUpdateDate: DateTime.now());
  }
}
