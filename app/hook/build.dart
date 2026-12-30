import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    final env = Platform.environment;
    final jobsEnv = env['CARGO_BUILD_JOBS']?.trim();
    final jobs = jobsEnv != null && RegExp(r'^[1-9][0-9]*$').hasMatch(jobsEnv)
        ? jobsEnv
        : '3';
    final cargo = ['--locked', '--jobs=$jobs'];
    final environment = <String, String>{};
    if (Platform.isMacOS) {
      final config = input.json['config'];
      final extensions = config is Map ? config['extensions'] : null;
      final codeAssets = extensions is Map ? extensions['code_assets'] : null;
      if (codeAssets is Map && codeAssets['target_os'] == 'ios') {
        final ios = codeAssets['ios'];
        final targetVersion = ios is Map ? ios['target_version'] : null;
        final configured = env['IPHONEOS_DEPLOYMENT_TARGET']?.trim();
        environment['IPHONEOS_DEPLOYMENT_TARGET'] =
            (configured != null && configured.isNotEmpty)
            ? configured
            : (targetVersion is int ? '$targetVersion.0' : '15.0');
      }
    }
    if (input.config.linkingEnabled) {
      final home = env[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
      final roots = {
        if (home != null && home.isNotEmpty) home: 'home',
        Directory.fromUri(input.packageRoot).parent.path: 'src',
        if (env['CARGO_HOME'] case final String path when path.isNotEmpty)
          Directory(path).absolute.path: 'cargo',
      };
      // rustc chooses the last matching prefix. Keep nested checkouts readable
      // in diagnostics without exposing the machine's user or cache paths.
      final paths = roots.keys.toList()
        ..sort((a, b) => a.length.compareTo(b.length));
      final flags = [
        for (final path in paths)
          if (Directory(path).parent.path != path)
            '--remap-path-prefix=$path=${roots[path]}',
      ];
      final encoded = env['CARGO_ENCODED_RUSTFLAGS'];
      if (encoded != null) {
        environment['CARGO_ENCODED_RUSTFLAGS'] = [
          if (encoded.isNotEmpty) encoded,
          ...flags,
        ].join('\x1f');
      } else {
        // Cargo selects target flags before build flags. Append to the
        // Android toolchain's target set so its 16 KiB linker flag survives.
        final value = jsonEncode(flags);
        cargo.addAll([
          '--config',
          'build.rustflags=$value',
          if (!env.containsKey('CARGO_BUILD_RUSTFLAGS')) ...[
            '--config',
            '''target.'cfg(target_os = "android")'.rustflags=$value''',
          ],
        ]);
      }
    }
    await FlutterRustBridgeNativeAssetsBuilder(
      cratePath: '../engine',
      assetName: 'bridge/generated/frb_generated.io.dart',
      extraCargoBuildArgs: cargo,
      extraCargoEnvironmentVariables: environment,
    ).run(input: input, output: output);
  });
}
