import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';
import 'package:setup_hooks/setup_hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (input.userDefines['build_assets'] == false) {
      stdout.writeln('Skipping the Rust build: user-define build_assets=false');
      return;
    }
    await FlutterRustBridgeNativeAssetsBuilder(
      cratePath: _cratePath,
      extraCargoEnvironmentVariables: {
        ..._bindgenEnvironment(input),
        ..._windowsSdkEnvironment(input),
        ..._trimmedPathEnvironment(input),
      },
    ).run(input: input, output: output);
  });
}

const _cratePath = 'rust';

Map<String, String> _trimmedPathEnvironment(BuildInput input) {
  if (!input.config.buildCodeAssets) return const {};
  return trimmedPathEnvironment(
    checkoutDir: Directory.fromUri(input.packageRoot.resolve('../..')).path,
    toolchainDir: Directory.fromUri(input.packageRoot.resolve(_cratePath)).path,
    targetTriple: rustTargetTriple(input.config.code),
  );
}

// rquickjs runs bindgen on Android, which must load libclang; Linux NDKs before
// r26 keep it under lib64, later ones and macOS NDKs under lib. Windows NDKs do
// not bundle libclang.dll, so respect an explicit LIBCLANG_PATH when provided
// and pass its clang resource-dir so built-in headers like stdbool.h resolve.
Map<String, String> _bindgenEnvironment(BuildInput input) {
  if (!input.config.buildCodeAssets ||
      input.config.code.targetOS != OS.android) {
    return const {};
  }
  final compiler = input.config.code.cCompiler?.compiler;
  final ndkLlvmRoot = compiler == null
      ? null
      : File.fromUri(compiler).parent.parent;
  final envLibclang = Platform.environment['LIBCLANG_PATH'];
  if (envLibclang != null && envLibclang.isNotEmpty) {
    final env = <String, String>{'LIBCLANG_PATH': envLibclang};
    if (ndkLlvmRoot != null) {
      final resourceDir =
          _findClangResourceDir(Directory(envLibclang).parent) ??
          _findClangResourceDir(ndkLlvmRoot);
      if (resourceDir != null) {
        final targetTriple = rustTargetTriple(input.config.code);
        final targetTripleEnvVar = targetTriple.replaceAll('-', '_');
        final sysrootTarget = switch (targetTriple) {
          'armv7-linux-androideabi' => 'arm-linux-androideabi',
          _ => targetTriple,
        };
        final sysroot = '${ndkLlvmRoot.path}/sysroot'.replaceAll(r'\', '/');
        final resDir = resourceDir.replaceAll(r'\', '/');
        env['BINDGEN_EXTRA_CLANG_ARGS_$targetTripleEnvVar'] =
            '--sysroot=$sysroot -I$sysroot/usr/include/$sysrootTarget '
            '-resource-dir=$resDir';
      }
    }
    return env;
  }
  if (ndkLlvmRoot == null) {
    return const {};
  }
  for (final name in const ['lib', 'lib64', 'bin']) {
    final directory = Directory(
      '${ndkLlvmRoot.path}${Platform.pathSeparator}$name',
    );
    if (directory.existsSync() && directory.listSync().any(_isLibclang)) {
      return {'LIBCLANG_PATH': directory.path};
    }
  }
  throw StateError(
    'No libclang under ${ndkLlvmRoot.path} (lib, lib64, or bin) and '
    'LIBCLANG_PATH is not set; install LLVM and set LIBCLANG_PATH to its bin '
    'directory to run bindgen for rquickjs on Android',
  );
}

String? _findClangResourceDir(Directory llvmRoot) {
  final clangDir = Directory(
    '${llvmRoot.path}${Platform.pathSeparator}lib'
    '${Platform.pathSeparator}clang',
  );
  if (!clangDir.existsSync()) return null;
  for (final entry in clangDir.listSync()) {
    if (entry is! Directory) continue;
    final stdbool = File(
      '${entry.path}${Platform.pathSeparator}include'
      '${Platform.pathSeparator}stdbool.h',
    );
    if (stdbool.existsSync()) {
      return entry.path;
    }
  }
  return null;
}

bool _isLibclang(FileSystemEntity entity) {
  return entity.path.split(Platform.pathSeparator).last.startsWith('libclang.');
}

// Flutter's hook runner strips WindowsSdkDir/WindowsSDKVersion from the hook
// environment, so cc-rs falls back to picking the highest numbered SDK folder
// under Windows Kits\10\Lib. Pin to the highest complete SDK (with ucrt,
// shared, um, and kernel32.lib) so a partial SDK install cannot break cl.exe.
Map<String, String> _windowsSdkEnvironment(BuildInput input) {
  if (!input.config.buildCodeAssets ||
      input.config.code.targetOS != OS.windows) {
    return const {};
  }
  final existingDir = Platform.environment['WindowsSdkDir'];
  final existingVer = Platform.environment['WindowsSDKVersion'];
  if (existingDir != null &&
      existingDir.isNotEmpty &&
      existingVer != null &&
      existingVer.isNotEmpty) {
    return const {};
  }
  final arch = input.config.code.targetArchitecture == Architecture.arm64
      ? 'arm64'
      : 'x64';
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
      final parsed = _parseSdkVersion(name);
      if (parsed == null) continue;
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
        versions.add(parsed);
      }
    }
    if (versions.isEmpty) continue;
    versions.sort(_compareSdkVersions);
    final best = versions.last.join('.');
    return {'WindowsSdkDir': '$kitsRoot\\', 'WindowsSDKVersion': '$best\\'};
  }
  return const {};
}

List<int>? _parseSdkVersion(String name) {
  final parts = name.split('.');
  if (parts.length != 4) return null;
  final nums = <int>[];
  for (final part in parts) {
    final value = int.tryParse(part);
    if (value == null) return null;
    nums.add(value);
  }
  return nums;
}

int _compareSdkVersions(List<int> a, List<int> b) {
  for (var i = 0; i < 4; i++) {
    final diff = a[i].compareTo(b[i]);
    if (diff != 0) return diff;
  }
  return 0;
}
