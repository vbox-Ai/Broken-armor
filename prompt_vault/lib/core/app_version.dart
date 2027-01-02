/// 应用版本真源（需求 #11）。
///
/// `pubspec.yaml` 的 `version:` 行是权威；CI 的 bump job 会把这里的两行
/// 与 pubspec 一起改写，本机不要手改，改了也会被下一次发布覆盖。
library;

/// 语义化版本，形如 `1.3.0`。
const String kAppVersion = '1.3.0';

/// build 号，与 pubspec `+N` 同源。
const int kAppBuild = 68;

/// `1.3.0 (build 46)`
String get appVersionLabel => '$kAppVersion (build $kAppBuild)';

/// GitHub Releases API：取 latest，响应里带 assets 列表与 tag。
const String kUpdateApiUrl =
    'https://api.github.com/repos/vbox-Ai/Broken-armor/releases/latest';

/// 无直装包的平台（iOS / 桌面）落到这里。
const String kReleasePageUrl =
    'https://github.com/vbox-Ai/Broken-armor/releases/latest';
