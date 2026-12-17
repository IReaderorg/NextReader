import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    await const FlutterRustBridgeNativeAssetsBuilder(
      cratePath: '../engine',
      assetName: 'bridge/generated/frb_generated.io.dart',
      extraCargoBuildArgs: ['--locked', '--jobs=3'],
    ).run(input: input, output: output);
  });
}
