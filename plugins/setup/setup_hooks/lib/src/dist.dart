import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'error.dart';
import 'options.dart';
import 'target.dart';
import 'util.dart';

final _log = Logger('dist');

/// The deployment target of macos/Runner.xcodeproj, for everything the Core loads.
const macosDeploymentTarget = '12.0';

class Dist {
  const Dist(this.out, this.manifest);

  final String out;
  final DistManifest manifest;

  String get core => p.join(out, manifest.core.file);
  String get library => p.join(out, manifest.library);
}

String _cacheDir(String rootDir) =>
    p.join(rootDir, '.dart_tool', 'setup_build_cache');

String distOut(String rootDir, Target target) =>
    p.join(_cacheDir(rootDir), 'dist', target.key);

Future<Dist> runDist({
  required String rootDir,
  required BuildConfig config,
  required Target target,
}) async {
  final out = distOut(rootDir, target);
  final macos = target.os == OS.macOS;
  _log.info('Building the Core: $target');
  await runCommandStream(
    'cargo',
    distArguments(
      rootDir: rootDir,
      target: target,
      out: out,
      infoPlist: macos ? writeInfoPlist(rootDir, config.coreBundleId) : null,
    ),
    workingDirectory: p.join(rootDir, config.concordDir),
    environment: {
      ...distEnvironment(
        config,
        sdkRoot: macos ? macosSdkRoot() : null,
      ),
      ..._windowsSdkEnvironment(target),
    },
  );
  return Dist(out, DistManifest.read(p.join(out, 'dist.json')));
}

List<String> distArguments({
  required String rootDir,
  required Target target,
  required String out,
  String? infoPlist,
}) => [
  'run',
  '--locked',
  '--target',
  'host-tuple',
  '-p',
  'xtask',
  '--',
  'dist',
  '--target',
  target.triple,
  '--out',
  out,
  '--remap',
  '$rootDir=.',
  if (infoPlist != null) ...['--macos-info-plist', infoPlist],
];

Map<String, String> distEnvironment(BuildConfig config, {String? sdkRoot}) => {
  'CONCORD_PRODUCT_NAME': config.productName,
  if (sdkRoot != null) ...{
    'SDKROOT': sdkRoot,
    'MACOSX_DEPLOYMENT_TARGET': macosDeploymentTarget,
  },
};

Map<String, String> _windowsSdkEnvironment(Target target) {
  if (target.os != OS.windows) return const {};
  final existingDir = Platform.environment['WindowsSdkDir'];
  final existingVer = Platform.environment['WindowsSDKVersion'];
  if (existingDir != null &&
      existingDir.isNotEmpty &&
      existingVer != null &&
      existingVer.isNotEmpty) {
    return const {};
  }
  final arch = target.architecture == Architecture.arm64 ? 'arm64' : 'x64';
  final programFilesCandidates = <String>{
    if (Platform.environment['ProgramFiles(x86)'] case final dir?
        when dir.isNotEmpty)
      dir,
    if (Platform.environment['SYSTEMDRIVE'] case final drive?
        when drive.isNotEmpty)
      '$drive\\Program Files (x86)',
    r'C:\Program Files (x86)',
  };
  for (final pf in programFilesCandidates) {
    final kitsRoot = '$pf\\Windows Kits\\10';
    final includeDir = Directory('$kitsRoot\\Include');
    if (!includeDir.existsSync()) continue;
    final versions = <List<int>>[];
    for (final entry in includeDir.listSync()) {
      if (entry is! Directory) continue;
      final name = entry.path.split(Platform.pathSeparator).last;
      final parts = name.split('.');
      if (parts.length != 4) continue;
      final parsed = [for (final part in parts) int.tryParse(part)];
      if (parsed.any((v) => v == null)) continue;
      final hasUcrt = File(
        '$kitsRoot\\Include\\$name\\ucrt\\stdio.h',
      ).existsSync();
      final hasShared = File(
        '$kitsRoot\\Include\\$name\\shared\\sdkddkver.h',
      ).existsSync();
      final hasUm = File(
        '$kitsRoot\\Include\\$name\\um\\Windows.h',
      ).existsSync();
      final hasLib = File(
        '$kitsRoot\\Lib\\$name\\um\\$arch\\kernel32.lib',
      ).existsSync();
      if (hasUcrt && hasShared && hasUm && hasLib) {
        versions.add(parsed.cast<int>());
      }
    }
    if (versions.isEmpty) continue;
    versions.sort((a, b) {
      for (var i = 0; i < 4; i++) {
        final cmp = a[i].compareTo(b[i]);
        if (cmp != 0) return cmp;
      }
      return 0;
    });
    final best = versions.last.join('.');
    final libclang = _findWindowsLibclangDir();
    final bindgenArgs = <String>[
      if (libclang != null) ...?_clangResourceDirArgs(libclang),
      '-isystem',
      '$kitsRoot\\Include\\$best\\ucrt',
      '-isystem',
      '$kitsRoot\\Include\\$best\\shared',
      '-isystem',
      '$kitsRoot\\Include\\$best\\um',
    ];
    return {
      'WindowsSdkDir': '$kitsRoot\\',
      'WindowsSDKVersion': '$best\\',
      'WindowsTargetPlatformVersion': best,
      'CMAKE_GENERATOR': 'Ninja',
      if (libclang != null) 'LIBCLANG_PATH': libclang,
      'BINDGEN_EXTRA_CLANG_ARGS': bindgenArgs
          .map((arg) => arg.contains(' ') ? '"$arg"' : arg)
          .join(' '),
    };
  }
  return const {};
}

List<String>? _clangResourceDirArgs(String libclangDir) {
  final root = Directory(libclangDir).parent;
  final clangLib = Directory('${root.path}\\lib\\clang');
  if (!clangLib.existsSync()) return null;
  final versions = clangLib.listSync().whereType<Directory>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  if (versions.isEmpty) return null;
  return ['-resource-dir=${versions.last.path}'];
}

String? _findWindowsLibclangDir() {
  final env = Platform.environment['LIBCLANG_PATH'];
  if (env != null && env.isNotEmpty) return env;
  for (final candidate in const [
    r'D:\LLVM\LLVM\bin',
    r'D:\LLVM\bin',
    r'C:\Program Files\LLVM\bin',
  ]) {
    if (File('$candidate\\libclang.dll').existsSync()) {
      return candidate;
    }
  }
  return null;
}

/// Rewritten only when the bundle id changes, as the Core relinks on its time.
String writeInfoPlist(String rootDir, String bundleId) {
  final file = File(p.join(_cacheDir(rootDir), 'core-info.plist'));
  final content = coreInfoPlist(bundleId);
  if (!file.existsSync() || file.readAsStringSync() != content) {
    ensureDir(file.parent.path);
    file.writeAsStringSync(content, flush: true);
  }
  return file.path;
}

class DistManifest {
  const DistManifest({
    required this.core,
    required this.library,
    required this.files,
    required this.directories,
  });

  final ({String file, String sha256}) core;
  final String library;
  final List<String> files;
  final List<String> directories;

  static DistManifest read(String path) {
    final Object? json;
    try {
      json = jsonDecode(File(path).readAsStringSync());
    } on FormatException catch (error) {
      throw BuildException('$path is not JSON: ${error.message}');
    }
    if (json case {
      'schema': 1,
      'core': {'file': final String coreFile, 'sha256': final String coreSha},
      'tsnet': {'file': final String library},
      'inputs': {
        'files': final List<Object?> files,
        'directories': final List<Object?> directories,
      },
    } when [...files, ...directories].every((name) => name is String)) {
      return DistManifest(
        core: (file: coreFile, sha256: coreSha),
        library: library,
        files: files.cast<String>(),
        directories: directories.cast<String>(),
      );
    }
    throw BuildException('$path is not a schema 1 dist manifest');
  }
}

/// A non-root Core sees other sockets on macOS 27 only under a dotted id.
String coreInfoPlist(String bundleId) {
  if (!RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$').hasMatch(bundleId)) {
    throw BuildException(
      'core_bundle_id must be a reverse-DNS name with a dot: $bundleId',
    );
  }
  return '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>CFBundleIdentifier</key>
\t<string>$bundleId</string>
</dict>
</plist>
''';
}
