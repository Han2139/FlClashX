import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:path/path.dart' show join;

const _maxSpeedTestRecords = 50;

class SpeedTestStore {
  Future<File> _file() async {
    final home = await appPath.homeDirPath;
    return File(join(home, 'speed_test.json'));
  }

  Future<SpeedTestData> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return const SpeedTestData();
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return const SpeedTestData();
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return SpeedTestData.fromJson(Map<String, Object?>.from(decoded));
      }
    } catch (_) {}
    return const SpeedTestData();
  }

  Future<void> save(SpeedTestData data) async {
    final trimmed = data.records.length > _maxSpeedTestRecords
        ? data.copyWith(
            records: data.records.take(_maxSpeedTestRecords).toList(),
          )
        : data;
    try {
      final file = await _file();
      await file.safeWriteAsString(jsonEncode(trimmed.toJson()));
    } catch (_) {}
  }
}

final speedTestStore = SpeedTestStore();
