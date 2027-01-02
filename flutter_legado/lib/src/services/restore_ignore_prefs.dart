import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/pref_keys.dart';
import '../models/bookshelf_settings.dart';
import '../models/cover_settings.dart';
import 'reader_theme_service.dart';
import 'settings_service.dart';

/// 备份 JSON 中偏好字段名（Flutter 单文件备份扩展，对齐原版 config.xml）
const kBackupAppPrefsKey = 'appPrefs';

/// 恢复忽略项的偏好备份/恢复（对齐 [BackupConfig.keyIsNotIgnore] + Restore 写 prefs）
///
/// 原版 ZIP 含 SharedPreferences `config`；重构版 JSON 仅有业务表时，
/// 由本助手在备份后注入 / 恢复前应用 `appPrefs`，使 ignore 键除 localBook 外亦可生效。
class RestoreIgnorePrefs {
  RestoreIgnorePrefs._();

  /// 始终不备份/不恢复（对齐 BackupConfig.ignorePrefKeys）
  static const alwaysIgnoreKeys = <String>{
    PrefKeys.webServiceWakeLock,
    PrefKeys.defaultBookTreeUri,
    PrefKeys.bitmapCacheSize,
    // [设置批6b-2] 封面相册选择为设备级（相册图片文件在应用 Support
    // 目录，不随 JSON 备份/跨设备迁移）；恢复备份时保留本机选择，
    // 指向缺失相册的 ID 由 Notifier 加载时清理为内置封面。
    PrefKeys.coverDefaultAlbumId,
    PrefKeys.coverDefaultAlbumIdDark,
    'backupPath',
    // [设备验收 P2] CrashLogService._keyBackupPath：本机备份目录绝对路径，
    // 属设备级配置；随备份往返会改写目标机的本地备份目录
    'app_backup_path',
    'webDavDeviceName',
    'jsSourceApiToken',
    PrefKeys.launcherIcon,
    'readAloudWakeLock',
    'audioPlayWakeLock',
    // 本地密码（应用锁）：只在签发设备上有效，随备份/恢复携带会泄露明文
    // 口令，故既不写入备份 appPrefs，也不被备份值覆盖本机设置
    PrefKeys.localPassword,
    // [批17c P2-3] WebDAV 同步账号密码：同属设备级秘密（原版该值在
    // config.xml 内以备份密码 AES 加密；我方 JSON 备份不加密），整键排除
    SettingsService.webDavPasswordKey,
    SettingsService.restoreIgnoreStorageKey,
    // [批8a] 备份忽略策略：与恢复忽略独立，若随备份往返会被旧值覆盖本机设置
    SettingsService.backupIgnoreStorageKey,
    // [批40] 上次备份时间：对齐原版 LocalConfig（独立 `local` 偏好文件，
    // 不随备份往返）；随备份恢复会让自动备份判定基于旧时间
    PrefKeys.lastBackup,
    // [批10] 已提示过的远端最新备份时间：设备级去重基准，随备份恢复会让
    // 「WebDAV 备份比本地新」判定重复弹出已忽略的备份
    PrefKeys.lastSeenRemoteBackupMtime,
    // [批9a 项5] 上次自动检查更新时间戳：对齐原版 LocalConfig.lastCheckUpdate
    //（设备级，不随备份往返）；随备份恢复会让「每日最多一次」判定基于
    // 旧设备的时间戳，可能重复弹窗或长时间不检查
    PrefKeys.lastCheckUpdate,
    // [应用字体入口 2026-11-11] 应用字体文件位于本机 Support 目录，属
    // 设备级资源、无法随 JSON 备份迁移；偏好标识随备份往返会在目标机
    // 指向缺失文件（首次启动即报加载失败）。整键排除，字体文件本身
    // 也不在任何备份/孤儿清理扫描范围内。
    PrefKeys.appFontPath,
    // [批9b 审查回修] 仅 private_enabled 设备级排除（对齐参考版
    // BackupConfig alwaysIgnore）：旧备份不得在目标设备凭空开启应用锁。
    // 密码凭据只在本机 caches（`config:private_password_*`，不写入
    // appPrefs）；verify_on_* / unlock_scope / grace 允许随备份往返，
    // 恢复后若本机无密码，Notifier 读取时会自动关闭 enabled 兜底。
    PrefKeys.privateEnabled,
    // [验收 2.0.528 | 20261227] 删除源文件开关：对齐原版
    // LocalConfig.deleteBookOriginal（原版存独立 `local` 偏好文件，备份
    // 仅导出 defaultSharedPreferences；参考版备份导出 DataStore settings，
    // 均不含 local 偏好）——属设备级删除习惯，不随备份/恢复往返。
    PrefKeys.deleteBookOriginal,
  };

  /// 需要**值净化**（而非整键排除）的偏好键 → 剥除其中敏感字段
  ///
  /// 批18a 起远程书库服务器改由 servers 表承载（备份 v3+ 的 `servers` 段），
  /// `remote_servers` 旧偏好**不再导出**（见 [backupExcludedKeys]），因此本
  /// 清单已清空；保留机制供后续敏感偏好接入。
  static const _sanitizedKeys = <String>{};

  /// 新备份**不导出**的偏好键（仅备份侧排除；恢复旧备份时仍会读取）
  ///
  /// - `remote_servers`：批18a 起服务器列表以 servers 表为准，新备份由
  ///   `servers` 段承载；旧备份仍可能携带该键，恢复侧继续读取并写入 DB
  ///   （见 `ServerService.migrateLegacyPrefs`）。
  /// - `brightness_mode_migrated_v1b1`（批1b-1 审查回修 P2-3）：亮度条
  ///   旧布尔键一次性迁移标志属**设备级一次性状态**而非用户偏好——随
  ///   备份带到未迁移设备会跳过迁移（旧布尔键值丢失），故仅备份侧排除、
  ///   恢复侧不受影响（旧备份不含该键时目标设备照常执行迁移）。
  ///
  /// 与 [alwaysIgnoreKeys] 的区别：本清单**不影响恢复侧**（旧备份兼容），
  /// 因此不能塞进 [alwaysIgnoreKeys]。
  static const backupExcludedKeys = <String>{
    SettingsService.remoteServersKey,
    'brightness_mode_migrated_v1b1',
    // [批4a] 九宫格迁移标记：设备级一次性状态，随备份携带会跳过迁移
    PrefKeys.clickActionMigratedV2,
    // [设置批6b-2] 封面相册旧路径迁移标记：设备级一次性状态；相册文件
    // 本身不随备份（defaultCover/defaultCoverDark 已在 alwaysIgnoreKeys），
    // 标记随备份带到新设备会让旧路径迁移被跳过。
    PrefKeys.coverAlbumMigrated,
    // [设备验收 P2] ServerService.migratedPrefKey：远程书库一次性迁移标记；
    // 仅备份侧排除，旧备份仍可读取并应用，避免新设备误跳过迁移
    'remote_servers_migrated',
    // [首启 4 页引导] 首启标志：设备级一次性状态（读到即写 false，只显示
    // 一次引导）；对齐参考版 LocalConfig（SP "local" 的 firstOpen 不在
    // settings 导出范围）与原版 privacyPolicyOk 不随备份，仅备份侧排除，
    // 恢复旧备份（无该键）不误改目标机标志
    PrefKeys.firstOpen,
  };

  /// 阅读界面相关键（对齐 BackupConfig.readPrefKeys + Flutter 阅读偏好）
  static const readPrefKeys = <String>{
    'readStyleSelect',
    'comicStyleSelect',
    'shareLayout',
    'hideStatusBar',
    'hideNavigationBar',
    'autoReadSpeed',
    // 旧版自动翻页间隔键（迁移源）：同样归入阅读配置，避免恢复旧备份并
    // 勾选「忽略阅读配置」时写入后被迁移覆盖本机速度
    'reader_adv_auto_interval',
    'clickActionTL',
    'clickActionTC',
    'clickActionTR',
    'clickActionML',
    'clickActionMC',
    'clickActionMR',
    'clickActionBL',
    'clickActionBC',
    'clickActionBR',
    // [批4a] 九宫格点击动作真实键名（读预键 clickActionTL 等为历史误名）
    PrefKeys.clickActionTopLeft,
    PrefKeys.clickActionTopCenter,
    PrefKeys.clickActionTopRight,
    PrefKeys.clickActionMiddleLeft,
    PrefKeys.clickActionMiddleCenter,
    PrefKeys.clickActionMiddleRight,
    PrefKeys.clickActionBottomLeft,
    PrefKeys.clickActionBottomCenter,
    PrefKeys.clickActionBottomRight,
    // [批4a] 旧三区迁移源键（reader_adv_ 内部键）：勾选「忽略阅读配置」
    // 恢复备份时不覆盖本机旧值，保证迁移幂等
    'reader_adv_left_action',
    'reader_adv_center_action',
    'reader_adv_right_action',
    // [批4b] 自定义翻页键（参考 prevKeyCodes/nextKeyCodes）
    PrefKeys.prevKeyCodes,
    PrefKeys.nextKeyCodes,
    // [批②-3 长按菜单 | 审查回修 2027-01-02] 原「批4c」三键
    //（textSelectMenuConfig/expandTextMenu/showSelectMenuIcon）**刻意不加入**
    // 本清单：参考版 `BackupConfig` 的 readPrefKeys 未收录这三键（该清单是
    // 「忽略阅读配置」勾选时的过滤名单，不是导出白名单），且三键不在任何
    // 忽略组内 → 按 `keyIsNotIgnore` 的 `else -> true` 分支，任何忽略组合下
    // 都随 appPrefs 完整导出与恢复。此处保留注释便于后续比对标时定位。
    // [批4d] 滑动书签/角标大小/角标图
    PrefKeys.swipeToAddBookmark,
    PrefKeys.bookmarkBadgeImage,
    PrefKeys.bookmarkBadgeSize,
    'reader_font_size',
    'reader_line_height',
    'reader_bg_color_index',
    'reader_flip_mode',
    'reader_flip_mode_name',
    'reader_brightness',
    'reader_font_family',
    // [批33] 正文上下边距联动（原版 ReadBookConfig 字段名；
    // 属阅读界面偏好，随「忽略阅读配置」开关一并过滤）
    'paddingTopBottomLinked',
    // [批33b | 搜索选项归类] 正文搜索的替换/正则/范围三键视为阅读流程
    // 偏好（阅读器内搜索工具设置），并入「忽略阅读配置」范围：勾选该项
    // 恢复备份时不覆盖本机的搜索习惯（与 clickAction*/reader_* 同口径）。
    'search_content_use_replace',
    'search_content_use_regex',
    'search_content_scope',
    // [批37] 阅读器顶栏动作配置（参考版 title_bar_actions/actions）：
    // 属阅读界面偏好，随「忽略阅读配置」开关一并过滤；默认随备份往返。
    PrefKeys.readerTopBarActions,
    // [批38] 阅读主题库 / 当前主题 id / 网格列数（键名对齐参考版
    // themeGridColumns）：属阅读界面偏好，随备份 appPrefs 往返；
    // 勾选「忽略阅读配置」时恢复备份不覆盖本机主题库。
    ReaderThemeService.themesKey,
    ReaderThemeService.currentIdKey,
    ReaderThemeService.gridColumnsKey,
    // [UI 四项对齐｜审查轮二第一项] 内置主题内容覆盖（面板「恢复 →
    // 应用预设」）：与主题库同属阅读界面偏好，随备份往返、随「忽略阅读
    // 配置」过滤。
    ReaderThemeService.builtinOverridesKey,
    // [阅读主题四项设置 | 2026-12-27] 命名主题背景通道标志（键名=
    // ReaderNotifier.followThemeBgKey；主题日/夜双色背景随备份往返，
    // 勾选「忽略阅读配置」时恢复备份不覆盖本机标志）
    'reader_bg_follow_theme',
    // [批1a 阅读设置页 | 2026-10-31] 阅读设置页读写键（键名=参考版
    // PreferKey / 原版字段名）：属阅读界面偏好，随「忽略阅读配置」
    // 开关一并过滤 — 全栈工程师
    'screenOrientation',
    'keep_light',
    'paddingDisplayCutouts',
    'readBodyToLh',
    'showBrightnessView',
    // [批1b-1] 亮度条模式/位置新键（键名=参考版 PreferKey
    // readBrightnessMode / readBrightnessControlPosition）：取代旧布尔
    // showBrightnessView 的显隐语义，随「忽略阅读配置」一并过滤 —
    // 全栈工程师
    'readBrightnessMode',
    'readBrightnessVwPos',
    'doubleHorizontalPage',
    'progressBarBehavior',
    PrefKeys.readSliderMode,
    'mouseWheelPage',
    'volumeKeyPage',
    'volumeKeyPageOnPlay',
    // [批1b-2a] 按键长按翻页（键名对齐原版 PreferKey keyPageOnLongPress）：
    // 属阅读界面偏好，随「忽略阅读配置」开关一并过滤 — 全栈工程师
    'keyPageOnLongPress',
    'pageTouchSlop',
    'pageTouchClick',
    'useZhLayout',
    'hangingPunctuation',
    'textFullJustify',
    'noAnimScrollPage',
    'autoChangeSource',
    'selectText',
    'showReadTitleAddition',
    'readBarStyleFollowPage',
    'sliderVibrator',
    'selectVibrator',
    'disableReturnKey',
    // [批1b-3] 无目录规则时每章字数（键名=参考版 PreferKey
    // maxLengthWithNoToc）：属阅读界面偏好，随「忽略阅读配置」一并过滤 —
    // 全栈工程师
    'maxLengthWithNoToc',
    // [批1b-2b] 正文图片点击方式（键名=原版 PreferKey clickImgWay）：
    // 属阅读界面偏好，随「忽略阅读配置」开关一并过滤 — 全栈工程师
    'clickImgWay',
    // [批3a] 阅读器菜单系统（键名逐字对齐参考版 PreferKey）：底栏布局、
    // 工具栏样式/配色、顶栏标题模式/胶囊/合并按钮均属阅读界面偏好，
    // 随「忽略阅读配置」开关一并过滤；未勾选时随 appPrefs 备份往返。
    PrefKeys.readMenuIconShowText,
    PrefKeys.readMenuIconItemsPerRow,
    PrefKeys.readMenuIconRowCount,
    PrefKeys.readMenuIconStyle,
    PrefKeys.readMenuFloatingBottomBar,
    PrefKeys.readMenuBottomCornerRadius,
    PrefKeys.readBarStyle,
    PrefKeys.readMenuColorMode,
    PrefKeys.readMenuPaletteStyle,
    PrefKeys.readMenuBgColor,
    PrefKeys.readMenuBgColorNight,
    PrefKeys.readMenuAccentColor,
    PrefKeys.readMenuAccentColorNight,
    PrefKeys.readMenuContainerColor,
    PrefKeys.readMenuContainerColorNight,
    PrefKeys.readMenuTextColor,
    PrefKeys.readMenuTextColorNight,
    PrefKeys.readMenuTopBarTitleCapsule,
    PrefKeys.titleBarMode,
    // titleBarMode 旧 '2' 语义迁移标记：与 titleBarMode 同属阅读配置；
    // 随备份导出/恢复，旧备份缺少标记时由 applyFromBackup 清除本机标记
    PrefKeys.titleBarModeMigrated,
    PrefKeys.readMenuTopBarMergeButtons,
    PrefKeys.titleBarIconStyle,
    // [批3b] 边框 / 模糊 / 液态玻璃按钮 / 紧凑顶栏
    PrefKeys.readMenuBorderWidth,
    PrefKeys.readMenuBorderColor,
    PrefKeys.readMenuBorderColorNight,
    PrefKeys.readMenuBlurRadius,
    PrefKeys.readMenuBlurAlpha,
    PrefKeys.readMenuBlurColor,
    PrefKeys.readMenuBlurColorNight,
    PrefKeys.readMenuTopBarBlurMode,
    PrefKeys.readMenuBottomBarBlurMode,
    PrefKeys.readMenuTopBarBlurStyle,
    PrefKeys.readMenuBottomBarBlurStyle,
    PrefKeys.readMenuTopBarLiquidGlassButtons,
    PrefKeys.readMenuBottomBarLiquidGlassButtons,
    PrefKeys.titleBarCompact,
    PrefKeys.showTitleBarIcons,
    PrefKeys.titleBarIconPosition,
    // [设置批5b] 朗读内容分析（键名逐字对齐参考版 PreferKey）：
    // 内容划分方式/标点集合/段落间隔/章节分片方式/推理级别均属阅读界面
    // 偏好，随「忽略阅读配置」开关一并过滤；未勾选时随 appPrefs 备份往返。
    PrefKeys.readAloudContentSplitMode,
    PrefKeys.readAloudContentSplitSymbols,
    PrefKeys.ttsParagraphInterval,
    PrefKeys.speechAnalysisMode,
    PrefKeys.speechAnalysisReasoningLevel,
  };

  /// 主题颜色相关键（对齐 BackupConfig.themePrefKeys）
  static const themePrefKeys = <String>{
    PrefKeys.cPrimary,
    PrefKeys.cAccent,
    PrefKeys.cBackground,
    PrefKeys.cBBackground,
    PrefKeys.bgImage,
    PrefKeys.bgImageN,
    PrefKeys.cNPrimary,
    PrefKeys.cNAccent,
    PrefKeys.cNBackground,
    PrefKeys.cNBBackground,
    // [批13] 字体色 4 槽：参考版 BackupConfig.themePrefKeys
    // （`help/storage/BackupConfig.kt:303-310`，themePrefKeys 263-317；
    // 参考仓 main@bba5c64）明确收录
    // primaryTextColor/secondaryTextColor 及 Night 变体，勾选「忽略主题配置」
    // 恢复备份时不覆盖本机字体色 — 全栈工程师
    PrefKeys.cPrimaryText,
    PrefKeys.cSecondaryText,
    PrefKeys.cNPrimaryText,
    PrefKeys.cNSecondaryText,
    PrefKeys.transparentNavBar,
    PrefKeys.transparentNavBarNight,
    'themeConfigList',
    // [设置批2b-1a] 修正既有两键：原字面量 'bgImageBlurring'/'bgImageNBlurring'
    // 是参考版**常量名**，真实偏好键为 'backgroundImageBlurring'/
    // 'backgroundImageNightBlurring'（PreferKey.kt:282-283）。本批接入背景图
    // 虚化后按真实键归组，勾选「忽略主题配置」时过滤 — 全栈工程师
    PrefKeys.bgImageBlurring,
    PrefKeys.bgImageNBlurring,
    // [设置批2b-1a] 容器不透明度：参考版 themePrefKeys 成员
    // （BackupConfig.kt:263-317），随「忽略主题配置」过滤。
    // 注意：largeContainerBackgroundImageLight/Dark 不在参考版
    // themePrefKeys 内 → 任何忽略组合下都随 appPrefs 往返（图片缺失时
    // 恢复后按缺失回落），此处刻意不加入。
    PrefKeys.containerOpacity,
    // [设置批2b-1b-2a] appColumnBackgroundOpacity **刻意不加入**：已核对
    // 参考版 BackupConfig.kt:263-317，该键不在 themePrefKeys 内（只有
    // containerOpacity 在内），因此任何忽略组合下都随 appPrefs 往返 —
    // 与参考版一致。— 全栈工程师
    // [设置批2b-1b-1] 卡片圆角/边框/分组圆角/分隔线键**刻意不加入**：
    // 参考版 BackupConfig.themePrefKeys 未收录
    //（overrideBaseCardCornerRadius/baseCardCornerRadius/
    // overrideBaseCardBorder/baseCardBorder*/disableSplicedColumnGroupCornerRadius/
    // enableItemDivider/itemDivider*），因此任何忽略组合下都随 appPrefs
    // 完整往返（与参考版一致）。— 全栈工程师
    // [设置批2b-1b-2b] 项目图 itemBackgroundImageLight/Dark 与
    // glassCardBackgroundOpacity **刻意不加入**：参考版
    // BackupConfig.themePrefKeys（263-317）未收录，任何忽略组合下都随
    // appPrefs 往返（图片缺失时按缺失回落）。— 全栈工程师
    // [设置批2a-1] 护眼模式六键：参考版 BackupConfig.themePrefKeys
    // （`help/storage/BackupConfig.kt:311-316`）归入主题配置组，勾选
    // 「忽略主题配置」恢复备份时不覆盖本机护眼设置 — 全栈工程师
    PrefKeys.eyeProtectionEnabled,
    PrefKeys.colorTemperature,
    PrefKeys.eyeProtectionAutoNight,
    PrefKeys.eyeProtectionSchedule,
    PrefKeys.eyeProtectionStartTime,
    PrefKeys.eyeProtectionEndTime,
    // [设置批2b-2a] 首页与导航键（showHome/showDiscovery/showRss/
    // defaultHomePage/mainNavigationOrder/navIcon*）**刻意不加入**：
    // 参考版 BackupConfig.themePrefKeys（263-317）未收录这些键，任何忽略
    // 组合下都随 appPrefs 完整往返。navIcon* 是设备本地路径，跨设备恢复后
    // 文件不存在时由 NavSpecIcon 回退内置图标（参考版 AsyncImage 同口径），
    // 不因此改变备份范围 — 全栈工程师
    // [设置批2b-2b] multiPaneMode 同样**刻意不加入**：参考版
    // BackupConfig.themePrefKeys 未收录，属窗口布局偏好，任何忽略组合下
    // 都随 appPrefs 往返 — 全栈工程师
  };

  /// 封面规则相关键（对齐 BackupConfig.coverPrefKeys）
  ///
  /// [设置批6b-1] 封面设置 18 项全部纳入本忽略组：勾选「忽略封面配置」
  /// 恢复备份时不覆盖本机任何封面展示/加载策略（含相册 ID 与网络角标
  /// 状态；后两者本期未在 UI 生效，但同属封面配置，需随组过滤）。
  static const coverPrefKeys = <String>{...CoverSettings.prefKeys};

  /// Flutter 侧主题模式存储键（SettingsService）
  static const themeModeStorageKey = 'app_theme_mode';

  /// Flutter 侧书架布局存储键
  static const bookshelfLayoutStorageKey = 'bookshelf_layout';

  /// 判断偏好键是否应写入备份 / 从备份恢复（对齐 BackupConfig.keyIsNotIgnore）
  static bool keyIsNotIgnore(String key, Map<String, bool> ignore) {
    if (alwaysIgnoreKeys.contains(key)) return false;
    if (ignore['readConfig'] == true && readPrefKeys.contains(key)) {
      return false;
    }
    if (ignore['themeConfig'] == true && themePrefKeys.contains(key)) {
      return false;
    }
    if (ignore['coverConfig'] == true && coverPrefKeys.contains(key)) {
      return false;
    }
    if (ignore['themeMode'] == true &&
        (key == 'themeMode' || key == themeModeStorageKey)) {
      return false;
    }
    // [批35] 书架展示标签四键同属「书架布局」忽略项（参考版将标签内容
    // 放在书架配置面板内，恢复备份时不覆盖本机书架展示策略）。
    // [设置批6a-1] 新增书架布局配置全部键同属该忽略项；旧 Android 键
    // `bookshelfLayout`、我方历史键 `bookshelf_layout` 一并覆盖。
    if (ignore['bookshelfLayout'] == true &&
        (key == 'bookshelfLayout' ||
            key == bookshelfLayoutStorageKey ||
            BookshelfSettings.prefKeys.contains(key) ||
            SettingsService.bookshelfTagPrefKeys.contains(key))) {
      return false;
    }
    if (ignore['showRss'] == true && key == PrefKeys.showRss) return false;
    if (ignore['threadCount'] == true && key == PrefKeys.threadCount) {
      return false;
    }
    return true;
  }

  /// 从当前 SharedPreferences 收集可备份偏好（已按 ignore 过滤 + 敏感值净化）
  static Future<Map<String, dynamic>> collectForBackup(
    Map<String, bool> ignore,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, dynamic>{};
    for (final key in prefs.getKeys()) {
      if (backupExcludedKeys.contains(key)) continue;
      if (!keyIsNotIgnore(key, ignore)) continue;
      final value = prefs.get(key);
      if (value == null) continue;
      if (_sanitizedKeys.contains(key)) {
        final sanitized = sanitizePrefValue(key, value);
        // 净化失败（形态非法）时整键不写入——宁可丢非敏感字段，也不把
        // 无法识别的内容原样带进明文备份
        if (sanitized != null) out[key] = sanitized;
        continue;
      }
      out[key] = value;
    }
    return out;
  }

  /// 敏感偏好值净化（备份侧）：剥除秘密字段后返回，非法形态返回 null
  ///
  /// 批18a 起 `remote_servers` 整键不导出，[_sanitizedKeys] 清单当前为空，
  /// 生产备份路径（[collectForBackup]）不会命中本方法；保留给后续需要
  /// 「保留非敏感字段」的敏感偏好。非 JSON 数组形态 → null。
  static String? sanitizePrefValue(String key, Object value) {
    if (key != SettingsService.remoteServersKey) return null;
    final servers = _decodeRemoteServers(value);
    if (servers == null) {
      debugPrint('RestoreIgnorePrefs: $key 形态非法，已从备份中剔除');
      return null;
    }
    return jsonEncode(servers.map(_stripServerSecrets).toList());
  }

  /// 剥除远程书库条目中的秘密字段（`password`），其余键原样保留
  ///
  /// 范围声明：**仅本应用 schema 的顶层 `password`**（`RemoteBook` 服务器条目
  /// 形态 `{id,name,url,username,password}`）。不做递归清洗——嵌套对象里的
  /// 字段不属于本应用约定、无法安全判定敏感面，递归剥除会误改用户自定义
  /// 字段并改变备份结构。
  ///
  /// 键名按**大小写不敏感**匹配：本应用写出的键恒为小写 `password`，但
  /// 手改 / 第三方产物可能出现 `Password`/`PASSWORD`，同样必须剥除（否则
  /// 明文口令随备份落盘，且恢复侧大小写不同会被当成普通字段写回）。
  static Map<String, dynamic> _stripServerSecrets(Map<String, dynamic> server) {
    return <String, dynamic>{
      for (final entry in server.entries)
        if (entry.key.toLowerCase() != 'password') entry.key: entry.value,
    };
  }

  /// 把备份中的远程书库配置合并进本机（恢复侧）
  ///
  /// 语义：备份列表**替换**本机列表（与其它偏好恢复的覆盖语义一致），但
  /// **密码只认本机既有值**——按 `id`（其次 `url`+`username`）匹配本机
  /// 条目取回 password；备份里没有对应本机条目时密码置空（由用户重填）。
  /// 备份侧已净化（无 password 字段），此处仍显式忽略备份中的 password，
  /// 防止旧版备份/第三方备份携带明文口令覆盖本机设置。
  ///
  /// 批18a：本机密码的权威来源是 servers 表。恢复流程传入
  /// [localPasswordsById] / [localPasswordsByEndpoint]（`ServerService`
  /// 读取 DB 生成）；两者均为 null 时回退到旧偏好（兼容直接调用方/测试）。
  static Future<String?> mergeRemoteServersFromBackup(
    Object value, {
    Map<int, String>? localPasswordsById,
    Map<String, String>? localPasswordsByEndpoint,
  }) async {
    final backupServers = _decodeRemoteServers(value);
    if (backupServers == null) return null;
    var passwordsById = localPasswordsById ?? const <int, String>{};
    var passwordsByEndpoint =
        localPasswordsByEndpoint ?? const <String, String>{};
    if (localPasswordsById == null && localPasswordsByEndpoint == null) {
      final prefs = await SharedPreferences.getInstance();
      final localServers =
          _decodeRemoteServers(
            prefs.getString(SettingsService.remoteServersKey) ?? '',
          ) ??
          const [];
      final byId = <int, String>{};
      final byEndpoint = <String, String>{};
      for (final local in localServers) {
        final password = local['password'];
        if (password is! String || password.isEmpty) continue;
        final id = local['id'];
        if (id is int) byId[id] = password;
        byEndpoint[_endpointKeyOf(local['url'], local['username'])] = password;
      }
      passwordsById = byId;
      passwordsByEndpoint = byEndpoint;
    }
    final merged = backupServers.map((server) {
      final out = _stripServerSecrets(server);
      final id = out['id'];
      final localPassword =
          (id is int ? passwordsById[id] : null) ??
          passwordsByEndpoint[_endpointKeyOf(out['url'], out['username'])];
      if (localPassword != null && localPassword.isNotEmpty) {
        out['password'] = localPassword;
      }
      return out;
    }).toList();
    return jsonEncode(merged);
  }

  static String _endpointKeyOf(Object? url, Object? username) =>
      '${url ?? ''}\u0000${username ?? ''}';

  /// 解析远程书库服务器 JSON（`[{id,name,url,username,password}]`）
  ///
  /// 宽容形态：JSON 字符串 / List 均可；非数组或元素非对象 → null
  /// （调用方按「不写入备份」处理）。元素内非敏感字段原样保留。
  static List<Map<String, dynamic>>? _decodeRemoteServers(Object? value) {
    Object? decoded = value;
    if (decoded is String) {
      final text = decoded.trim();
      if (text.isEmpty) return const [];
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        return null;
      }
    }
    if (decoded is! List) return null;
    final out = <Map<String, dynamic>>[];
    for (final item in decoded) {
      if (item is! Map) return null;
      out.add(Map<String, dynamic>.from(item));
    }
    return out;
  }

  /// 将备份中的 appPrefs 写入 SharedPreferences（按 ignore 过滤）
  ///
  /// [localPasswordsById] / [localPasswordsByEndpoint] 供 `remote_servers`
  /// 恢复时取回本机（servers 表）既有密码；不传时回退旧偏好。
  static Future<void> applyFromBackup(
    Map<String, dynamic>? appPrefs,
    Map<String, bool> ignore, {
    Map<int, String>? localPasswordsById,
    Map<String, String>? localPasswordsByEndpoint,
  }) async {
    if (appPrefs == null || appPrefs.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    // 迁移标记随备份导出/恢复：仅当备份确实带来「旧语义的 titleBarMode」
    // 时才清除本机标记，使备份里的 titleBarMode='2'（旧含义）在下一次读取
    // 时被迁移。三个前提缺一不可：
    // - 备份里含 titleBarMode：备份不含该键时本机值原样保留，清标记会让
    //   本机已有的新语义 '2' 被误迁移；
    // - 备份里不含迁移标记：含标记说明备份已按新语义导出，无需迁移；
    // - 未被「忽略阅读配置」过滤：勾选后 titleBarMode 不恢复，清标记同样
    //   会让本机值被误迁移。
    if (appPrefs.containsKey(PrefKeys.titleBarMode) &&
        !appPrefs.containsKey(PrefKeys.titleBarModeMigrated) &&
        keyIsNotIgnore(PrefKeys.titleBarMode, ignore) &&
        keyIsNotIgnore(PrefKeys.titleBarModeMigrated, ignore)) {
      await prefs.remove(PrefKeys.titleBarModeMigrated);
    }
    for (final entry in appPrefs.entries) {
      final key = entry.key;
      if (!keyIsNotIgnore(key, ignore)) continue;
      final value = entry.value;
      try {
        // 批17c P2-3 / 批18a：远程书库只恢复非敏感字段，密码保留本机
        //（备份值即使携带 password 也一律忽略）
        if (key == SettingsService.remoteServersKey) {
          final merged = await mergeRemoteServersFromBackup(
            value,
            localPasswordsById: localPasswordsById,
            localPasswordsByEndpoint: localPasswordsByEndpoint,
          );
          if (merged != null) {
            await prefs.setString(key, merged);
          }
          continue;
        }
        if (value is bool) {
          await prefs.setBool(key, value);
        } else if (value is int) {
          await prefs.setInt(key, value);
        } else if (value is double) {
          await prefs.setDouble(key, value);
        } else if (value is String) {
          await prefs.setString(key, value);
        } else if (value is List) {
          await prefs.setStringList(key, value.map((e) => '$e').toList());
        } else if (value is num) {
          if (value == value.roundToDouble()) {
            await prefs.setInt(key, value.toInt());
          } else {
            await prefs.setDouble(key, value.toDouble());
          }
        }
      } catch (e) {
        debugPrint('RestoreIgnorePrefs.applyFromBackup($key) 异常: $e');
      }
    }
  }

  /// 向备份 JSON 注入 appPrefs
  static Future<void> injectAppPrefsIntoBackupFile(
    String backupPath,
    Map<String, bool> ignore,
  ) async {
    if (!backupPath.toLowerCase().endsWith('.json')) return;
    try {
      final file = await _readJsonMap(backupPath);
      if (file == null) return;
      file[kBackupAppPrefsKey] = await collectForBackup(ignore);
      await File(
        backupPath,
      ).writeAsString(const JsonEncoder.withIndent('  ').convert(file));
    } catch (e) {
      debugPrint('RestoreIgnorePrefs.injectAppPrefsIntoBackupFile 异常: $e');
    }
  }

  /// 从备份 JSON 读取并应用 appPrefs（不改动供 Rust restore 的文件）
  static Future<void> applyAppPrefsFromBackupFile(
    String backupPath,
    Map<String, bool> ignore, {
    Map<int, String>? localPasswordsById,
    Map<String, String>? localPasswordsByEndpoint,
  }) async {
    if (!backupPath.toLowerCase().endsWith('.json')) return;
    try {
      final file = await _readJsonMap(backupPath);
      if (file == null) return;
      final raw = file[kBackupAppPrefsKey];
      Map<String, dynamic>? appPrefs;
      if (raw is Map<String, dynamic>) {
        appPrefs = raw;
      } else if (raw is Map) {
        appPrefs = raw.map((k, v) => MapEntry('$k', v));
      }
      await applyFromBackup(
        appPrefs,
        ignore,
        localPasswordsById: localPasswordsById,
        localPasswordsByEndpoint: localPasswordsByEndpoint,
      );
    } catch (e) {
      debugPrint('RestoreIgnorePrefs.applyAppPrefsFromBackupFile 异常: $e');
    }
  }

  static Future<Map<String, dynamic>?> _readJsonMap(String path) async {
    final raw = await File(path).readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) {
      return decoded.map((k, v) => MapEntry('$k', v));
    }
    return null;
  }
}
