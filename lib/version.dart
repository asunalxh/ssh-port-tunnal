/// 当前应用版本。
///
/// 构建时通过 `--dart-define=APP_VERSION=<x.y.z>` 注入（CI 与本地脚本都会传，
/// 值取自 pubspec.yaml）。未注入时退化为 0.0.0，更新检查会始终认为有新版本。
const String kAppVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '0.0.0',
);

/// 应用托管的 GitHub 仓库，用于「检查更新」。
const String kUpdateRepository = 'asunalxh/ssh-port-tunnal';
