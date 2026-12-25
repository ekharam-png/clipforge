// Builds the photo engine (native/photo_engine, Rust) into the desktop app.
// Flutter runs this by itself for `flutter build`, `flutter run` and
// `flutter test`; the first time takes some minutes, later ones a moment.
//
// Phones have no Photos page: nothing is built for them. A computer without
// Rust (https://rustup.rs) still gets a working app; its Photos page then
// says that editing is not part of this build. CI checks that the released
// apps have it.

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

const _name = 'photo_engine';

void main(List<String> args) => build(args, (input, output) async {
      if (!input.config.buildCodeAssets) return;
      final code = input.config.code;
      final target = switch ((code.targetOS, code.targetArchitecture)) {
        (OS.windows, Architecture.x64) => 'x86_64-pc-windows-msvc',
        (OS.windows, Architecture.arm64) => 'aarch64-pc-windows-msvc',
        (OS.macOS, Architecture.arm64) => 'aarch64-apple-darwin',
        (OS.macOS, Architecture.x64) => 'x86_64-apple-darwin',
        (OS.linux, Architecture.x64) => 'x86_64-unknown-linux-gnu',
        (OS.linux, Architecture.arm64) => 'aarch64-unknown-linux-gnu',
        _ => null,
      };
      if (target == null) return;

      final crate = input.packageRoot.resolve('native/$_name/');
      for (final f in ['Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml', 'hdr_merge/Cargo.toml', 'models/face_detection_yunet_2023mar.onnx']) {
        output.dependencies.add(crate.resolve(f));
      }
      for (final dir in ['src/', 'hdr_merge/src/']) {
        for (final f in Directory.fromUri(crate.resolve(dir)).listSync()) {
          output.dependencies.add(f.uri);
        }
      }
      final cargo = _tool('cargo');
      if (cargo == null) {
        stderr.writeln('Rust is not installed: the Photos page gets no editing.');
        return;
      }
      final rustup = _tool('rustup');
      if (rustup != null) {
        // Never rustup itself: while it is replaced, Windows does not start
        // it, and it is not ours to update.
        await _run(rustup, ['toolchain', 'install', '--no-self-update'], crate);
        await _run(rustup, ['target', 'add', target], crate);
      }

      final out = input.outputDirectoryShared.resolve('cargo/');
      await _run(cargo, ['build', '--release', '--locked', '--target', target], crate, {
        'CARGO_TARGET_DIR': out.toFilePath(),
        if (code.targetOS == OS.windows)
          // No other runtime files needed next to the app.
          'RUSTFLAGS': '-C target-feature=+crt-static',
        if (code.targetOS == OS.macOS) ...{
          'MACOSX_DEPLOYMENT_TARGET': '${code.macOS.deploymentVersion.major}.${code.macOS.deploymentVersion.minor}',
          // Flutter writes the final place of the library into it.
          'RUSTFLAGS': '-C link-arg=-Wl,-headerpad_max_install_names',
        },
      });
      output.assets.code.add(CodeAsset(
        package: input.packageName,
        name: _name,
        linkMode: DynamicLoadingBundled(),
        file: out.resolve('$target/release/${code.targetOS.dylibFileName(_name)}'),
      ));
    });

/// Where [name] is: on the PATH, else where Rust's installer puts it.
String? _tool(String name) {
  final env = Platform.environment;
  final file = Platform.isWindows ? '$name.exe' : name;
  final home = env['CARGO_HOME'] ??
      '${env['HOME'] ?? env['USERPROFILE'] ?? ''}${Platform.pathSeparator}.cargo';
  for (final dir in [
    ...(env['PATH'] ?? '').split(Platform.isWindows ? ';' : ':'),
    '$home${Platform.pathSeparator}bin',
  ]) {
    final f = File('$dir${Platform.pathSeparator}$file');
    if (dir.isNotEmpty && f.existsSync()) return f.path;
  }
  return null;
}

Future<void> _run(String tool, List<String> args, Uri dir,
    [Map<String, String>? environment]) async {
  final p = await Process.start(tool, args,
      workingDirectory: dir.toFilePath(), environment: environment);
  p.stdout.listen(stdout.add);
  p.stderr.listen(stderr.add);
  final code = await p.exitCode;
  if (code != 0) throw ProcessException(tool, args, 'failed', code);
}
