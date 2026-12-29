/// 应用基础元信息与构建渠道定义。
library;

/// 应用版本风味：`official`（本体）或 `ce`（社区版）。
///
/// 通过 `--dart-define=APP_EDITION=ce` 等编译期参数切换，确保本体与社区版共享同一套
/// 业务源码而零合并冲突，并拥有完全独立的更新源与包名共存能力。
const String kAppEdition = String.fromEnvironment(
  'APP_EDITION',
  defaultValue: 'official',
);

/// 当前构建是否为社区维护版（CE）。
const bool kIsCommunityEdition = kAppEdition == 'ce';

/// 应用显示名称（本体：`AHPU Next`；社区版：`AHPU Next CE`）。
const String _envAppName = String.fromEnvironment('APP_NAME');
const String kAppName = _envAppName != ''
    ? _envAppName
    : (kIsCommunityEdition ? 'AHPU Next CE' : 'AHPU Next');

/// 应用内置版本号（与 pubspec.yaml 保持同步，作为离线/测试兜底版本）。
const String kAppVersion = '0.3.1';

/// 应用开发者 / 维护团队署名。
const String _envAppAuthor = String.fromEnvironment('APP_AUTHOR');
const String kAppAuthor = _envAppAuthor != ''
    ? _envAppAuthor
    : (kIsCommunityEdition ? 'AHPU-Open 社区维护团队' : 'GoesBlank');

/// 应用开源协议名称。
const String kAppLicenseName = 'GNU GPL v3.0';

/// 非官方开源声明。
const String kAppDisclaimer = '非安徽工程大学官方出品 · 第三方本地优先开源校园客户端';

/// 源代码与视觉素材版权边界说明。
const String kAppAssetLicenseNotice =
    '原创源代码依据 GNU GPL v3.0 协议开放；校徽变体、吉祥物及双校区手绘地图等非原创视觉素材版权归原权利人所有，不包含在 GPL 再授权范围内。';

/// 上游本体仓库坐标（社区版用于致谢与溯源）。
const String kUpstreamRepoOwner = 'goesblank';
const String kUpstreamRepoName = 'AHPU_NEXT';
const String kUpstreamRepoUrl =
    'https://github.com/$kUpstreamRepoOwner/$kUpstreamRepoName';

/// 社区版（CE）仓库主页地址。
const String kCommunityEditionRepoUrl =
    'https://github.com/AHPU-Open/AHPU_NEXT-CE';

/// 当前发行版对应的仓库主页地址（用于更新检查、皮肤广场与开源声明）。
const String _envRepoOwner = String.fromEnvironment('APP_REPO_OWNER');
const String kRepoOwner = _envRepoOwner != ''
    ? _envRepoOwner
    : (kIsCommunityEdition ? 'AHPU-Open' : 'goesblank');
const String _envRepoName = String.fromEnvironment('APP_REPO_NAME');
const String kRepoName = _envRepoName != ''
    ? _envRepoName
    : (kIsCommunityEdition ? 'AHPU_NEXT-CE' : 'AHPU_NEXT');
const String kRepoUrl = 'https://github.com/$kRepoOwner/$kRepoName';

/// 默认 iOS SideStore / AltStore 订阅源地址（直连源与国内镜像源）。
const String kDefaultAltStoreSourceUrl =
    'https://cdn.jsdelivr.net/gh/$kRepoOwner/$kRepoName@release-meta/altstore-source.json';
const String kDefaultAltStoreSourceCnUrl =
    'https://fastly.jsdelivr.net/gh/$kRepoOwner/$kRepoName@release-meta/altstore-source-cn.json';

/// 官方 SideInstaller 唯一正版中转入口（严禁指向钓鱼站 .com）。
const String kSideInstallerOpenBaseUrl = 'https://sideinstaller.net/open.html';

/// 官方 QQ 交流反馈群信息（仅展示公开群号与二维码，无任何后端采集）。
const String kQqGroupNumber = '190749704';
const String kQqGroupName = 'AHPU Next 交流反馈群';
const String kQqGroupJoinUrl = '';
const String kQqGroupDeepLink =
    'mqqapi://card/show_pslcard?src_type=internal&version=1&card_type=group&uin=$kQqGroupNumber';

/// 构建渠道（本地与调试默认为 `dev`，CI 为 `ci`，正式发版为 `release`）。
const String kAppChannel = String.fromEnvironment(
  'APP_CHANNEL',
  defaultValue: 'dev',
);

/// 固定双校区坐标（用于免定位校园天气查询）。
abstract final class CampusCoordinates {
  /// 校本部（芜湖市鸠江区北京中路）。
  static const double mainLat = 31.3516;
  static const double mainLon = 118.4147;

  /// 国际工程师学院（芜湖市鸠江区梦溪路）。
  static const double iecLat = 31.3842;
  static const double iecLon = 118.4488;
}
