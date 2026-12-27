// [UI-fix v2.0.5 | 2026-08-08] 其他设置页对齐原版 pref_config_other.xml +
// OtherConfigFragment：语言 + 主界面分组（自动刷新/仅更新已读/
// 默认进入阅读）+ 其他分组（本地密码/UserAgent/
// Web 服务唤醒锁/默认书籍保存位置/源编辑最大行数/抗锯齿/图片缓存/图片保留/
// 预下载/替换净化默认/媒体按钮 ×2/自动清除过期/加书架提示/变种更新/漫画界面/
// Web 端口/缓存管理/线程数/文本菜单/记录日志 ×3）。
// [复核 P3 | 2026-11-02] 显示发现/显示订阅/默认主页已迁至外观页
// 「首页与导航」Sheet（参考版唯一入口），本页不再重复；
// Web 端口经 BookApi.setServerPort 接通；记录日志经 CrashLogService 接通；
// Android 专属项持久化并以灰字"仅 Android 生效"标注；
// customHosts/mcpPort 已于 Task #74 接线（契约 §2.20.3/§2.22.5，
// 回读经 BookApi.getConfig 读 Rust 持久化 config:customHosts/config:mcpPort）；
// videoSetting / jsSourceApiToken / clearWebViewData：2026-08-12 已接线；
// uploadRule（直链上传规则）：批16b 已接通（§2.51 directLinkUpload，规则配置
// Sheet + 默认 3 条预置）；Cronet：缺引擎支撑，诚实不展示空壳；
// [Task #40 | 2026-08-09] checkSource 配置入口已接线（§5.13-2，
// 「校验书源配置」对话框经 CheckSourceNotifier 持久化并入 configJson）；
// [Task #52 | 2026-08-10] 压缩数据库已接线（§5.13-9，经 BookApi.shrinkDatabase
// 接通 cacheShrinkDatabase FFI，契约 §2.16.6） — Qoder
import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/legado_app_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../constants/pref_keys.dart';
import '../bridge/ffi.dart';
import '../l10n/app_strings.dart';
import 'direct_link_upload_settings_sheet.dart';
import '../providers/providers.dart';
import '../providers/source_check/check_source_notifier.dart';
import '../providers/ui_settings/ui_settings_notifier.dart';
import '../services/crash_log_service.dart';
import '../services/process_text_service.dart';
import '../services/replace_default_sync.dart';
import '../services/settings_service.dart';
import '../services/web_service_wake_lock_service.dart';
import '../utils/book_open_utils.dart';
import '../utils/image_paint_utils.dart';
import '../widgets/ios_widgets.dart';
import '../widgets/video_settings_dialog.dart';
import '../utils/error_message.dart';

/// 其他设置页面（对齐原版 OtherConfigFragment）
///
/// 分组与排序严格对齐原版 pref_config_other.xml：语言 → 主界面 → 其他。
/// 已移除原版不存在的「默认阅读设置 / 网络设置」创意分组。
/// Cronet：F4-5 按 RESIDUAL「不做」销记，不展示空壳控件。
/// 直链上传规则：批16b 接通（规则配置 Sheet + 测试上传，契约 §2.51）。
class OtherSettingsScreen extends ConsumerStatefulWidget {
  const OtherSettingsScreen({super.key});

  @override
  ConsumerState<OtherSettingsScreen> createState() =>
      _OtherSettingsScreenState();
}

class _OtherSettingsScreenState extends ConsumerState<OtherSettingsScreen> {
  SettingsService get _settingsService => ref.read(settingsProvider);
  String _localeValue = 'system'; // system / zh / en

  // ===== 主界面分组（对齐原版 auto_refresh 等键）=====
  bool _autoRefresh = false;
  bool _onlyUpdateRead = false;
  bool _defaultToRead = false;

  // ===== 其他分组 =====
  String _localPassword = '';
  String _userAgent = '';
  bool _webServiceWakeLock = false;
  String _defaultBookTreeUri = '';
  int _sourceEditMaxLine = 99;
  bool _antiAlias = false;
  int _bitmapCacheSize = 50;
  // [批9b-3] 默认 0 = 不清理（对齐原版 AppConfig.imageRetainNum 默认值；
  // 存量已保存值保留，仅改缺省）
  int _imageRetainNum = 0;
  int _preDownloadNum = 10;
  bool _replaceEnableDefault = true;
  /// 替换净化总开关写库串行链（审查 P3：连点防 prefs/config 落库乱序）
  Future<void> _replaceSaveChain = Future<void>.value();
  bool _mediaButtonOnExit = true;
  bool _readAloudByMediaButton = false;
  bool _autoClearExpired = true;
  bool _showAddToShelfAlert = true;
  bool _autoUpdateVariant = true;
  bool _showMangaUi = true;
  String _jsSourceApiToken = '';
  int _webPort = 1122;

  /// [D5 Web 服务自启 | 2026-12-27] 「启动应用时打开Web服务」开关
  /// （参考版 `webServiceAutoStart`，默认关）：只写偏好，冷启动生效
  bool _webServiceAutoStart = false;
  int _threadCount = 16;
  bool _processText = true;

  /// `process_text` 原生组件可用性：非 Android 置灰并标注，Android 桥异常
  /// 时也不留可点却无效的死开关（首帧先按平台判定，避免非 Android 闪现可点态）
  ProcessTextAvailability _processTextAvailability =
      ProcessTextMenuService.isSupported
          ? ProcessTextAvailability.supported
          : ProcessTextAvailability.unsupportedPlatform;
  bool _blockSourceBrowser = false;
  bool _recordLog = false;
  bool _recordHttpLog = false;
  bool _recordHeapDump = false;

  /// 自定义 hosts 当前配置 JSON（Rust 持久化 config:customHosts 回读；
  /// 空串=未配置；Task #74 §5.13-1）
  String _customHostsJson = '';

  /// 独立 MCP 服务端口（Rust 持久化 config:mcpPort 回读；
  /// ≤0=停止/未配置，默认 1236 对齐原版；Task #74 §5.13-6）
  int _mcpPort = 0;

  /// 校验书源配置（经 CheckSourceNotifier 持久化，字段对齐契约 §2.3
  /// CheckerConfig；Task #40 §5.13-2）
  Map<String, dynamic> _checkSourceConfig = {};

  /// Android 专属项统一灰字标注（与阅读设置面板刘海项先例一致）
  static String get _androidOnly => AppStrings.androidOnlyLabel;

  @override
  void initState() {
    super.initState();
    _loadLocale();
    _loadOtherSettings();
  }

  Future<void> _loadLocale() async {
    _localeValue = await _settingsService.getLocale();
    // 'system' 跟随系统语言（对齐原版 AppContextWrapper：未显式选语言时读系统
    // locale，中文环境 zh、其余 en）；zh/en 直通；脏值按 startupLocaleOf 兜底。
    AppStrings.setLocale(AppStrings.startupLocaleOf(_localeValue));
    if (mounted) setState(() {});
  }

  /// 加载原版对齐新增项（键名对齐 PreferKey）
  Future<void> _loadOtherSettings() async {
    final s = _settingsService;
    _autoRefresh =
        await s.getBoolPref(PrefKeys.autoRefreshBook, defaultValue: false);
    _onlyUpdateRead =
        await s.getBoolPref(PrefKeys.onlyUpdateRead, defaultValue: false);
    _defaultToRead =
        await s.getBoolPref(PrefKeys.defaultToRead, defaultValue: false);
    _localPassword = await s.getStringPref(PrefKeys.localPassword);
    _userAgent = await s.getStringPref(PrefKeys.userAgent);
    _webServiceWakeLock =
        await s.getBoolPref(PrefKeys.webServiceWakeLock, defaultValue: false);
    _defaultBookTreeUri = await s.getStringPref(PrefKeys.defaultBookTreeUri);
    _sourceEditMaxLine =
        await s.getIntPref(PrefKeys.sourceEditMaxLine, defaultValue: 99);
    _antiAlias = await s.getBoolPref(PrefKeys.antiAlias, defaultValue: false);
    _bitmapCacheSize =
        await s.getIntPref(PrefKeys.bitmapCacheSize, defaultValue: 50);
    _imageRetainNum =
        await s.getIntPref(PrefKeys.imageRetainNum, defaultValue: 0);
    _preDownloadNum =
        await s.getIntPref(PrefKeys.preDownloadNum, defaultValue: 10);
    _replaceEnableDefault =
        await s.getBoolPref(PrefKeys.replaceEnableDefault, defaultValue: true);
    _mediaButtonOnExit =
        await s.getBoolPref(PrefKeys.mediaButtonOnExit, defaultValue: true);
    _readAloudByMediaButton = await s.getBoolPref(
      PrefKeys.readAloudByMediaButton,
      defaultValue: false,
    );
    _autoClearExpired =
        await s.getBoolPref(PrefKeys.autoClearExpired, defaultValue: true);
    _showAddToShelfAlert =
        await s.getBoolPref(PrefKeys.showAddToShelfAlert, defaultValue: true);
    _autoUpdateVariant =
        await s.getBoolPref(PrefKeys.autoUpdateVariant, defaultValue: true);
    _showMangaUi =
        await s.getBoolPref(PrefKeys.showMangaUi, defaultValue: true);
    _webPort = await s.getIntPref(PrefKeys.webPort, defaultValue: 1122);
    // [D5] 「启动应用时打开Web服务」（默认关；随备份 appPrefs 往返）
    _webServiceAutoStart = await s.getBoolPref(
      PrefKeys.webServiceAutoStart,
      defaultValue: false,
    );
    // 批9b-2 审查回修：缺省 16（对齐参考版）；存量 >256 仅夹逼显示（见下）
    final rawThreadCount =
        await s.getIntPref(PrefKeys.threadCount, defaultValue: 16);
    _threadCount = rawThreadCount.clamp(1, 256);
    _processText =
        await s.getBoolPref(PrefKeys.processText, defaultValue: true);
    // 文字操作显示搜索：以原生组件实际状态为准回写偏好（对齐原版
    // OtherConfigFragment.kt:76 `putPrefBoolean(processText, isProcessTextEnabled())`），
    // 避免备份恢复/旧版本残留导致「偏好开但系统菜单不显示」；非 Android
    // 无系统文字操作菜单，置灰并标注。
    _processTextAvailability = await ProcessTextMenuService.availability();
    if (_processTextAvailability == ProcessTextAvailability.supported) {
      _processText = await ProcessTextMenuService.isEnabled();
      await s.setBoolPref(PrefKeys.processText, _processText);
    }
    _blockSourceBrowser = await s.getBoolPref(
      PrefKeys.blockSourceBrowser,
      defaultValue: false,
    );
    // 日志开关经 CrashLogService（已接通日志记录行为）
    _recordLog = await CrashLogService.instance.getRecordLog();
    // HTTP 日志开关：prefs 仅作旧版本兼容回退，真源为 Rust caches
    // config:recordHttpLog（见下方回读/一次性迁移，2026-10-26 批11）
    _recordHttpLog = await CrashLogService.instance.getRecordHttpLog();
    _recordHeapDump = await CrashLogService.instance.getRecordHeapDump();
    // [Task #40 | 2026-08-09] §5.13-2：校验书源配置（含默认值回落） — Qoder
    _checkSourceConfig =
        await ref.read(checkSourceNotifierProvider.notifier).loadCheckConfig();
    // [Task #74 | 2026-08-10] §5.13-1/§5.13-6：customHosts/mcpPort 回读——
    // Rust 侧持久化于 caches 表 config:customHosts / config:mcpPort，
    // 经既有 BookApi.getConfig 回读（最小改动，无需 SP 镜像） — Qoder
    try {
      final api = ref.read(bookApiProvider);
      _customHostsJson = await api.getConfig('customHosts') ?? '';
      _mcpPort = int.tryParse(await api.getConfig('mcpPort') ?? '') ?? 0;
      _jsSourceApiToken = await api.getConfig('jsSourceApiToken') ?? '';
      // 批11：HTTP 日志开关以 Rust 为准。旧版本只写 SharedPreferences，
      // 首次读到空值即用 prefs 值迁移一次（此后 prefs 仅作兼容写入）。
      final rustRecordHttpLog = await api.getConfig('recordHttpLog') ?? '';
      if (rustRecordHttpLog.isEmpty) {
        await api.setHttpLogRecording(_recordHttpLog);
      } else {
        _recordHttpLog =
            rustRecordHttpLog == 'true' || rustRecordHttpLog == '1';
      }
    } catch (e) {
      debugPrint('OtherSettingsScreen 回读 customHosts/mcpPort 异常: $e');
    }
    if (mounted) setState(() {});
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// 「文字操作显示搜索」副标题：按平台/桥可用性诚实标注
  String get _processTextSubtitle {
    switch (_processTextAvailability) {
      case ProcessTextAvailability.supported:
        return AppStrings.processTextMenuLabelNoSuffix;
      case ProcessTextAvailability.unsupportedPlatform:
        return AppStrings.processTextMenuLabel(_androidOnly);
      case ProcessTextAvailability.bridgeUnavailable:
        return AppStrings.processTextMenuUnsupported;
    }
  }

  /// 切换系统文字操作菜单入口（写偏好 + 启停 Android 组件）
  Future<void> _setProcessText(bool value) async {
    setState(() => _processText = value);
    await _settingsService.setBoolPref(PrefKeys.processText, value);
    final applied = await ProcessTextMenuService.setEnabled(value);
    if (!mounted) return;
    if (applied != value) {
      // 系统拒绝（极少数定制 ROM 限制组件启停）：回滚 UI 与偏好并提示
      setState(() => _processText = !value);
      await _settingsService.setBoolPref(PrefKeys.processText, !value);
      _toast(AppStrings.processTextMenuSystemLimited);
    }
  }

  @override
  Widget build(BuildContext context) {
    // [GLOBALCOMP B4] 页壳统一：AppScaffold（行为等价直通 Scaffold）
    return AppScaffold(
      topBar: LegadoAppBar(title: Text(AppStrings.otherSettingsTitle)),
      body: IosGroupedBody(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            // ===== 语言（对齐原版 language，无独立 category）=====
            IosGroup(flat: true, // [LAYOUT_MOTION_AUDIT L2] 设置拆扁平
                children: [
              IosListTile(
                icon: Symbols.language_rounded,
                title: AppStrings.language,
                value: _localeLabel,
                onTap: () => _showLocalePicker(context),
              ),
            ]),

            // ===== 主界面 =====
            IosSectionHeader(AppStrings.mainInterfaceSection),
            IosGroup(flat: true, // [LAYOUT_MOTION_AUDIT L2] 设置拆扁平
                children: [
              SettingSwitchRow(
                title: AppStrings.autoRefreshLabel,
                subtitle: AppStrings.autoRefreshLabelDesc,
                value: _autoRefresh,
                onChanged: (v) {
                  setState(() => _autoRefresh = v);
                  _settingsService.setBoolPref(PrefKeys.autoRefreshBook, v);
                },
              ),
              if (_autoRefresh)
                SettingSwitchRow(
                  title: AppStrings.onlyUpdateReadLabel,
                  subtitle: AppStrings.onlyUpdateReadLabelDesc,
                  value: _onlyUpdateRead,
                  onChanged: (v) {
                    setState(() => _onlyUpdateRead = v);
                    _settingsService.setBoolPref(PrefKeys.onlyUpdateRead, v);
                  },
                ),
              SettingSwitchRow(
                title: AppStrings.defaultToReadLabel,
                subtitle: AppStrings.defaultToReadLabelDesc,
                value: _defaultToRead,
                onChanged: (v) {
                  setState(() => _defaultToRead = v);
                  _settingsService.setBoolPref(PrefKeys.defaultToRead, v);
                },
              ),
              // [复核 P3 | 2026-11-02] 显示发现/显示订阅/默认主页已移至
              // 外观页「首页与导航」Sheet（参考版唯一入口），此处不再重复。
            ]),

            // ===== 其他（顺序严格对齐 pref_config_other.xml）=====
            IosSectionHeader(AppStrings.otherSettingsTitle),
            IosGroup(flat: true, // [LAYOUT_MOTION_AUDIT L2] 设置拆扁平
                children: [
              IosListTile(
                title: AppStrings.setLocalPasswordLabel,
                subtitle: AppStrings.localPasswordSummary,
                value: _localPassword.isEmpty
                    ? AppStrings.notSetLabel
                    : AppStrings.isSetLabel,
                onTap: _showLocalPasswordDialog,
              ),
              IosListTile(
                title: AppStrings.userAgentLabel,
                subtitle: _userAgent.isEmpty
                    ? AppStrings.defaultLabel
                    : _userAgent,
                onTap: _showUserAgentDialog,
              ),
              IosListTile(
                title: AppStrings.customHostsLabel,
                subtitle: _customHostsSummary.isEmpty
                    ? AppStrings.domainToIpMapping
                    : _customHostsSummary,
                onTap: _showCustomHostsDialog,
              ),
              SettingSwitchRow(
                title: AppStrings.webServiceWakeLockLabel,
                subtitle: _androidOnly,
                value: _webServiceWakeLock,
                // 批9b-6 审查回修：非 Android 无平台实现 → 开关置灰
                //（副题已说明「仅 Android 生效」，不新增平台文案）
                onChanged: WebServiceWakeLockService.instance.isSupported
                    ? (v) {
                        setState(() => _webServiceWakeLock = v);
                        _settingsService.setBoolPref(
                          PrefKeys.webServiceWakeLock,
                          v,
                        );
                        // 运行中切换即时 acquire/release；未运行只更新偏好
                        //（非 Android 不触通道）
                        WebServiceWakeLockService.instance
                            .onPreferenceChanged(v);
                      }
                    : null,
              ),
              IosListTile(
                title: AppStrings.bookSaveLocationLabel,
                subtitle: _defaultBookTreeUri.isEmpty
                    ? AppStrings.bookSaveLocationLabelDesc
                    : _defaultBookTreeUri,
                onTap: _showBookTreeUriDialog,
              ),
              IosListTile(
                title: AppStrings.sourceEditMaxLineLabel,
                value: '$_sourceEditMaxLine',
                onTap: () => _editIntPref(
                  title: AppStrings.sourceEditMaxLineLabel,
                  key: PrefKeys.sourceEditMaxLine,
                  current: _sourceEditMaxLine,
                  min: 10,
                  max: 99999,
                  apply: (v) => setState(() => _sourceEditMaxLine = v),
                ),
              ),
              IosListTile(
                title: AppStrings.checkSettingsLabel,
                subtitle: _checkSourceConfigSummary,
                onTap: _showCheckSourceConfigDialog,
              ),
              // 批16b：直链上传规则（规则配置 Sheet + 测试上传，契约 §2.51）
              IosListTile(
                title: AppStrings.directLinkUploadRulesLabel,
                subtitle: AppStrings.directLinkUploadRulesLabelDesc,
                onTap: () => DirectLinkUploadSettingsSheet.show(context),
              ),
              SettingSwitchRow(
                title: AppStrings.antiAliasLabel,
                subtitle: AppStrings.antiAliasLabelDesc,
                value: _antiAlias,
                onChanged: (v) {
                  setState(() => _antiAlias = v);
                  _settingsService.setBoolPref(PrefKeys.antiAlias, v);
                  // 批9a：刷新绘制镜像，翻页 painter/漫画绘制即时生效
                  //（P3-3：显式 unawaited 标注 fire-and-forget）
                  unawaited(ImagePaintPrefs.refresh());
                },
              ),
              IosListTile(
                title: AppStrings.imageCacheLabel,
                subtitle: AppStrings.currentImageCache(_bitmapCacheSize),
                onTap: () => _editIntPref(
                  title: AppStrings.imageCacheMbLabel,
                  key: PrefKeys.bitmapCacheSize,
                  current: _bitmapCacheSize,
                  min: 1,
                  max: 1024,
                  apply: (v) {
                    setState(() => _bitmapCacheSize = v);
                    // 批9a：同步全局解码缓存上限（越界回落 50 由镜像钳制）
                    //（P3-3：显式 unawaited 标注 fire-and-forget）
                    unawaited(ImagePaintPrefs.refresh());
                    ImagePaintPrefs.applyImageCacheLimit();
                  },
                ),
              ),
              IosListTile(
                title: AppStrings.mangaRetainCountLabel,
                subtitle: _imageRetainNum == 0
                    ? AppStrings.mangaRetainNone
                    : AppStrings.mangaRetainSummary(_imageRetainNum),
                onTap: () => _editIntPref(
                  title: AppStrings.mangaRetainCountLabel,
                  key: PrefKeys.imageRetainNum,
                  current: _imageRetainNum,
                  min: 0,
                  max: 999,
                  apply: (v) => setState(() => _imageRetainNum = v),
                ),
              ),
              IosListTile(
                title: AppStrings.preDownloadLabel,
                subtitle: AppStrings.preDownloadSummary(_preDownloadNum),
                onTap: () => _editIntPref(
                  title: AppStrings.preDownloadCountLabel,
                  key: PrefKeys.preDownloadNum,
                  current: _preDownloadNum,
                  min: 0,
                  max: 9999,
                  apply: (v) => setState(() => _preDownloadNum = v),
                ),
              ),
              SettingSwitchRow(
                title: AppStrings.replacePurifyDefaultLabel,
                subtitle: AppStrings.replacePurifyDefaultLabelDesc,
                value: _replaceEnableDefault,
                onChanged: _setReplaceEnableDefault,
              ),
              SettingSwitchRow(
                title: AppStrings.headsetKeysAlwaysLabel,
                subtitle: AppStrings.headsetKeysAlwaysLabelDesc,
                value: _mediaButtonOnExit,
                onChanged: (v) {
                  setState(() => _mediaButtonOnExit = v);
                  _settingsService.setBoolPref(PrefKeys.mediaButtonOnExit, v);
                },
              ),
              SettingSwitchRow(
                title: AppStrings.headsetKeyReadAloudLabel,
                subtitle: AppStrings.headsetKeyReadAloudLabelDesc,
                value: _readAloudByMediaButton,
                onChanged: (v) {
                  setState(() => _readAloudByMediaButton = v);
                  _settingsService.setBoolPref(
                      PrefKeys.readAloudByMediaButton, v);
                },
              ),
              SettingSwitchRow(
                title: AppStrings.autoClearExpiredSearchLabel,
                subtitle: AppStrings.autoClearExpiredSearchLabelDesc,
                value: _autoClearExpired,
                onChanged: (v) {
                  setState(() => _autoClearExpired = v);
                  _settingsService.setBoolPref(PrefKeys.autoClearExpired, v);
                },
              ),
              SettingSwitchRow(
                title: AppStrings.promptAddToShelfOnBackLabel,
                subtitle: AppStrings.promptAddToShelfOnBackLabelDesc,
                value: _showAddToShelfAlert,
                onChanged: (v) {
                  setState(() => _showAddToShelfAlert = v);
                  _settingsService.setBoolPref(
                      PrefKeys.showAddToShelfAlert, v);
                },
              ),
              SettingSwitchRow(
                title: AppStrings.autoUpdateLabel,
                subtitle: AppStrings.autoUpdateLabelDesc,
                value: _autoUpdateVariant,
                onChanged: (v) {
                  setState(() => _autoUpdateVariant = v);
                  _settingsService.setBoolPref(PrefKeys.autoUpdateVariant, v);
                },
              ),
              SettingSwitchRow(
                title: AppStrings.mangaBrowseLabel,
                value: _showMangaUi,
                onChanged: (v) {
                  setState(() => _showMangaUi = v);
                  _settingsService.setBoolPref(PrefKeys.showMangaUi, v);
                  // 批9a：刷新开书分流镜像（在线图片书即时按新开关分流）
                  //（P3-3：显式 unawaited 标注 fire-and-forget）
                  unawaited(BookOpenUtils.refreshShowMangaUi());
                },
              ),
              IosListTile(
                title: AppStrings.videoSettingsLabel,
                subtitle: AppStrings.videoSettingsLabelDesc,
                onTap: () => showVideoSettingsDialog(context),
              ),
              IosListTile(
                title: AppStrings.webPortLabel,
                subtitle: AppStrings.currentPort(_webPort),
                onTap: _showWebPortDialog,
              ),
              // [D5 Web 服务自启 | 2026-12-27] 「启动应用时打开Web服务」
              // （对齐参考版 `OtherConfigScreen.kt:78-82` web_service_auto_start
              // 开关：仅标题、无副题）。切换只写设置（对齐参考版
              // `OtherConfigViewModel.WebServiceAutoStartChanged`：不即时启停
              // Web 服务），下次冷启动生效（main.dart 启动步骤 5g）；
              // 「我的」页手动开关与本开关相互独立（我方无通知停止入口，
              // 参考版「我的」页开关停止同样不清自启标志）。
              SettingSwitchRow(
                title: AppStrings.webServiceAutoStartLabel,
                value: _webServiceAutoStart,
                onChanged: (v) {
                  setState(() => _webServiceAutoStart = v);
                  _settingsService.setBoolPref(
                    PrefKeys.webServiceAutoStart,
                    v,
                  );
                },
              ),
              IosListTile(
                title: AppStrings.mcpPortLabel,
                subtitle: _mcpPort > 0
                    ? AppStrings.currentPort(_mcpPort)
                    : AppStrings.currentPortStopped(0),
                onTap: _showMcpPortDialog,
              ),
              IosListTile(
                title: AppStrings.webSourceTokenLabel,
                subtitle: _jsSourceApiToken.isEmpty
                    ? AppStrings.saveTokenDesc
                    : AppStrings.configuredLabel,
                onTap: _editJsSourceApiToken,
              ),
              IosListTile(
                title: AppStrings.clearCacheTitle,
                // 批37 收尾：实测范围 = cached_chapters + DB caches +
                // cache_store（JS 书源缓存），不含字体缓存与 js_files 下载文件
                subtitle: AppStrings.clearCacheSummary,
                onTap: _cleanCache,
              ),
              IosListTile(
                title: AppStrings.clearWebViewDataLabel,
                subtitle: AppStrings.clearWebViewDataLabelDesc,
                onTap: _clearWebViewData,
              ),
              // [批39] 拦截书源打开浏览器（对齐参考版 blockSourceBrowser）
              SettingSwitchRow(
                title: AppStrings.blockSourceBrowserLabel,
                subtitle: AppStrings.blockSourceBrowserLabelDesc,
                value: _blockSourceBrowser,
                onChanged: (v) {
                  setState(() => _blockSourceBrowser = v);
                  // 经 UiSettingsNotifier 写入偏好并同步全局镜像，
                  // 桥接层（PlatformBridgeService）即时生效
                  ref
                      .read(uiSettingsProvider.notifier)
                      .setBlockSourceBrowser(v);
                },
              ),
              IosListTile(
                title: AppStrings.compressDatabaseLabel,
                subtitle: AppStrings.compressDatabaseLabelDesc,
                onTap: _shrinkDatabase,
              ),
              IosListTile(
                title: AppStrings.threadCountLabel,
                subtitle: AppStrings.threadCountLabelDesc,
                value: '$_threadCount',
                onTap: () => _editIntPref(
                  title: AppStrings.threadCountShortLabel,
                  key: PrefKeys.threadCount,
                  current: _threadCount,
                  // 批9b-2 审查回修：UI 范围保持参考版 1..256；
                  // 运行期搜索有效上限 32、下载上限 8 由 Rust 夹逼（契约 §2.10）
                  min: 1,
                  max: 256,
                  apply: (v) => setState(() => _threadCount = v),
                  // 批9b-2：保存即同步 Rust caches config:threadCount，
                  // 下一次搜索/下载任务按新值执行（无需重启）
                  onSaved: _syncThreadCountToRust,
                ),
              ),
              SettingSwitchRow(
                title: AppStrings.processTextSearchLabel,
                subtitle: _processTextSubtitle,
                value: _processText,
                // 非 Android / 原生桥不可用的构建置灰：不留「可点但无效果」的
                // 死开关（原版该能力本身就是 Android 组件启停）
                onChanged: _processTextAvailability ==
                        ProcessTextAvailability.supported
                    ? _setProcessText
                    : null,
              ),
              SettingSwitchRow(
                title: AppStrings.recordLogLabel,
                subtitle: AppStrings.recordLogLabelDesc,
                value: _recordLog,
                onChanged: (v) {
                  setState(() => _recordLog = v);
                  CrashLogService.instance.setRecordLog(v);
                },
              ),
              SettingSwitchRow(
                title: AppStrings.recordHttpLogLabel,
                subtitle: AppStrings.recordHttpLogLabelDesc,
                value: _recordHttpLog,
                onChanged: (v) {
                  setState(() => _recordHttpLog = v);
                  // 保留 prefs 写入兼容旧版本；同时经 FFI 同步 Rust 持久化
                  // （config:recordHttpLog）与 legado-net 运行期采集开关
                  CrashLogService.instance.setRecordHttpLog(v);
                  ref
                      .read(bookApiProvider)
                      .setHttpLogRecording(v)
                      .catchError((Object e) {
                    debugPrint('同步 HTTP 日志采集开关失败: $e');
                    return _recordHttpLog;
                  });
                },
              ),
              SettingSwitchRow(
                title: AppStrings.recordHeapDumpLabel,
                subtitle: AppStrings.recordHeapDumpLabelDesc,
                value: _recordHeapDump,
                onChanged: (v) {
                  setState(() => _recordHeapDump = v);
                  CrashLogService.instance.setRecordHeapDump(v);
                },
              ),
            ]),
          ],
        ),
      ),
    );
  }

  String get _localeLabel {
    switch (_localeValue) {
      case 'zh':
        return AppStrings.langChinese;
      case 'en':
        return AppStrings.langEnglish;
      default:
        return AppStrings.langSystem;
    }
  }

  /// 本地密码编辑（对齐原版 localPassword EditTextPreference）
  Future<void> _showLocalPasswordDialog() async {
    final value = await _showTextInputDialog(
      title: AppStrings.localPasswordLabel,
      hint: AppStrings.localPasswordLabelHint,
      current: _localPassword,
      obscure: true,
    );
    // 异步对话框返回后先检查 mounted，再 setState/持久化
    if (value == null || !mounted) return;
    setState(() => _localPassword = value);
    if (value.isEmpty) {
      await _settingsService.removePref(PrefKeys.localPassword);
    } else {
      await _settingsService.setStringPref(PrefKeys.localPassword, value);
    }
  }

  /// 「默认启用替换净化」开关（批7a 闭环）
  ///
  /// 此前只写 SharedPreferences，Rust 阅读链读 caches
  /// `config:replaceEnableDefault` 恒缺省 true；现切换时同步写 config
  /// （键名同名，值 "true"/"false"），保存即影响阅读净化判定。
  ///
  /// [审查 P3] 快速连点时经 [_replaceSaveChain] 串行化，保证 prefs/config
  /// 都按点击顺序落库；写失败不回滚偏好，仅中性提示（不声称「已保存」）。
  void _setReplaceEnableDefault(bool value) {
    setState(() => _replaceEnableDefault = value);
    final api = ref.read(bookApiProvider);
    // 捕获 app 级 ProviderContainer：prefs 写入后立即失效 provider，
    // 不受 config 成败与页面后续 mounted 状态影响（审查 P3）。
    final container = ProviderScope.containerOf(context, listen: false);
    _replaceSaveChain = _replaceSaveChain.then((_) async {
      try {
        await saveReplaceEnableDefault(
          api,
          value,
          onPrefsWritten: () =>
              container.invalidate(replaceEnableDefaultProvider),
        );
      } catch (e) {
        if (mounted) {
          _toast(AppStrings.replacePurifySyncFailed(errorMessage(e)));
        }
      }
    });
  }

  /// UserAgent 编辑（对齐原版 userAgent 对话框，留空恢复默认）
  ///
  /// 批9b-4：SharedPreferences 写入后经既有 `BookApi.setConfig` 同步到
  /// Rust（caches `config:userAgent` + `legado-net` 进程级默认 UA），
  /// 保存/清空即时影响所有未显式设置 UA 的网络请求；同步失败不回收
  /// 偏好（UI 真源已保存），仅提示网络层未更新。
  Future<void> _showUserAgentDialog() async {
    final value = await _showTextInputDialog(
      title: AppStrings.browserUserAgentLabel,
      hint: AppStrings.browserUserAgentLabelHint,
      current: _userAgent,
      maxLines: 3,
    );
    // 异步对话框返回后先检查 mounted，再 setState/持久化
    if (value == null || !mounted) return;
    setState(() => _userAgent = value);
    if (value.isEmpty) {
      await _settingsService.removePref(PrefKeys.userAgent);
    } else {
      await _settingsService.setStringPref(PrefKeys.userAgent, value);
    }
    try {
      // 空值同样写空串（清除 Rust 侧旧值 → 回落内置默认）
      await ref.read(bookApiProvider).setConfig(PrefKeys.userAgent, value);
    } catch (e) {
      if (mounted) {
        _toast(AppStrings.prefsSavedNetworkSyncFailed(errorMessage(e)));
      }
    }
  }

  /// 默认书籍保存位置（对齐原版 defaultBookTreeUri 目录选择）
  Future<void> _showBookTreeUriDialog() async {
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(AppStrings.defaultBookSaveLocationLabel),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'select'),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(AppStrings.chooseFolderLabel),
            ),
          ),
          if (_defaultBookTreeUri.isNotEmpty)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'clear'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(AppStrings.clear),
              ),
            ),
        ],
      ),
    );
    // 异步对话框/文件选择器返回后先检查 mounted，再 setState/持久化
    if (!mounted) return;
    if (action == 'select') {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: AppStrings.defaultBookSaveLocationLabel,
      );
      if (dir == null || !mounted) return;
      setState(() => _defaultBookTreeUri = dir);
      await _settingsService.setStringPref(PrefKeys.defaultBookTreeUri, dir);
    } else if (action == 'clear') {
      setState(() => _defaultBookTreeUri = '');
      await _settingsService.removePref(PrefKeys.defaultBookTreeUri);
    }
  }

  /// Web 服务端口设置（对齐原版 webPort 1024~60000；
  /// 经 BookApi.setServerPort 写入引擎配置，重启 Web 服务后生效）
  Future<void> _showWebPortDialog() async {
    final value = await _showNumberInputDialog(
      title: AppStrings.webPortTitle,
      current: _webPort,
      min: 1024,
      max: 60000,
    );
    // 异步对话框返回后先检查 mounted，再 setState/持久化与引擎同步
    if (value == null || value == _webPort || !mounted) return;
    setState(() => _webPort = value);
    await _settingsService.setIntPref(PrefKeys.webPort, value);
    // 行为接通：同步到 Rust 引擎配置（对齐原版 webPort 变更重启 WebService）
    try {
      await ref.read(bookApiProvider).setServerPort(value);
      _toast(AppStrings.mcpPortSavedRestart);
    } catch (e) {
      debugPrint('OtherSettingsScreen 设置 Web 端口异常: $e');
      _toast(AppStrings.mcpPortSavedSyncFailed);
    }
  }

  /// 可读错误消息（BridgeError 取 message，其余 toString）
  /// [Task #74 | 2026-08-10] — Qoder
  String _errMsg(Object e) => e is BridgeError ? e.message : e.toString();

  /// 自定义 hosts 配置摘要（副标题：已配置 N 条/未配置；
  /// Task #74 §5.13-1） — Qoder
  String get _customHostsSummary {
    final trimmed = _customHostsJson.trim();
    if (trimmed.isEmpty) return AppStrings.notConfiguredLabel;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) return AppStrings.configuredCount(decoded.length);
    } catch (_) {
      // 解析失败仍显示已配置（保存路径已校验，此处仅兑底）
    }
    return AppStrings.configuredLabel;
  }

  /// MCP 服务端口设置（契约 §2.22.5，对齐原版 AppConfig.mcpPort：
  /// 默认 1236、区间 1024..65530；0/留空=停止独立服务；
  /// 端口占用等失败 Toast 可读错误）
  /// [Task #74 | 2026-08-10] — Qoder
  Future<void> _showMcpPortDialog() async {
    final value = await showDialog<int>(
      context: context,
      builder: (_) => _McpPortDialog(currentPort: _mcpPort),
    );
    // Task #76 Min1：去掉同端口短路（Rust 侧幂等重启语义），
    // 保证服务异常后可用同端口重启
    if (value == null || !mounted) return;
    try {
      await ref.read(bookApiProvider).setMcpPort(value);
      if (!mounted) return;
      setState(() => _mcpPort = value);
      _toast(
        value > 0
            ? AppStrings.mcpPortSaved(value)
            : AppStrings.mcpServiceStopped,
      );
    } catch (e) {
      debugPrint('OtherSettingsScreen 设置 MCP 端口异常: $e');
      if (mounted) _toast(AppStrings.mcpPortSaveFailed(_errMsg(e)));
    }
  }

  /// 自定义 hosts 编辑对话框（对齐原版 OtherConfigFragment
  /// .showCustomHostsDialog：预填当前配置，合法 JSON 对象才保存、
  /// 空=清除、非法 JSON 提示不保存；契约 §2.20.3）
  /// [Task #74 | 2026-08-10] — Qoder
  Future<void> _showCustomHostsDialog() async {
    final input = await showDialog<String>(
      context: context,
      builder: (_) => _CustomHostsDialog(initialText: _customHostsJson),
    );
    if (input == null || !mounted) return;
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      // 空内容=清除映射恢复系统 DNS（契约 §2.20.3）
      try {
        await ref.read(bookApiProvider).setCustomHosts('');
        if (!mounted) return;
        setState(() => _customHostsJson = '');
        _toast(AppStrings.customHostsCleared);
      } catch (e) {
        debugPrint('OtherSettingsScreen 清除 customHosts 异常: $e');
        if (mounted) _toast(AppStrings.customHostsClearFailed(_errMsg(e)));
      }
      return;
    }
    // 合法 JSON 对象才保存；非法 JSON 提示不保存（对齐原版）
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      _toast(AppStrings.invalidJsonNotSaved);
      return;
    }
    if (decoded is! Map) {
      _toast(AppStrings.hostsMustBeJsonObject);
      return;
    }
    try {
      await ref.read(bookApiProvider).setCustomHosts(trimmed);
      if (!mounted) return;
      setState(() => _customHostsJson = trimmed);
      _toast(AppStrings.customHostsSaved(decoded.length));
    } catch (e) {
      debugPrint('OtherSettingsScreen 保存 customHosts 异常: $e');
      if (mounted) _toast(AppStrings.customHostsSaveFailed(_errMsg(e)));
    }
  }


  Future<void> _editJsSourceApiToken() async {
    final ctrl = TextEditingController(text: _jsSourceApiToken);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.jsSourceApiTokenLabel),
        content: TextField(
          controller: ctrl,
          decoration: InputDecoration(
            hintText: AppStrings.jsSourceApiTokenLabelDesc,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(AppStrings.save),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    try {
      final api = ref.read(bookApiProvider);
      if (result.isEmpty) {
        await api.deleteConfig('jsSourceApiToken');
      } else {
        await api.setConfig('jsSourceApiToken', result);
      }
      setState(() => _jsSourceApiToken = result);
      _toast(
        result.isEmpty ? AppStrings.tokenCleared : AppStrings.tokenSaved,
      );
    } catch (e) {
      _toast(AppStrings.saveFailedMsg(errorMessage(e)));
    }
  }

  /// 清理缓存（对齐原版 cleanCache）
  Future<void> _cleanCache() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.clearCacheTitle),
        // 批37 收尾：与列表副标题同口径，不宣称清理字体缓存
        content: Text(AppStrings.clearCacheConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppStrings.clearLabelShort),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(bookApiProvider).clearCache();
      if (mounted) _toast(AppStrings.cacheClearedOk);
    } catch (e) {
      if (mounted) _toast(AppStrings.clearFailed(errorMessage(e)));
    }
  }

  Future<void> _clearWebViewData() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.clearWebViewDataLabel),
        content: Text(AppStrings.clearWebViewConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppStrings.clear),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await WebViewCookieManager().clearCookies();
      _toast(AppStrings.webViewCookiesCleared);
    } catch (e) {
      _toast(AppStrings.webViewClearFailed(errorMessage(e)));
    }
  }

  /// 压缩数据库（对齐原版 OtherConfigFragment.shrinkDatabase：
  /// 确认对话框 → VACUUM → Toast 提示）
  /// [Task #52 | 2026-08-10] §5.13-9，契约 §2.16.6 — Qoder
  Future<void> _shrinkDatabase() async {
    // 原版确认对话框（alert(sure, shrink_database)）
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.confirmLabel),
        content: Text(AppStrings.compressDatabaseConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppStrings.confirm),
          ),
        ],
      ),
    );
    // 异步对话框返回后先检查 mounted，再执行压缩
    if (confirmed != true || !mounted) return;
    _toast(AppStrings.compressingDatabase);
    try {
      final freed = await ref.read(bookApiProvider).shrinkDatabase();
      if (!mounted) return;
      if (freed <= 0) {
        // 契约约定：失败/未初始化降级返回 0
        _toast(AppStrings.nothingToCompress);
      } else {
        _toast(AppStrings.compressDoneFreed(_formatBytes(freed)));
      }
    } catch (e) {
      debugPrint('OtherSettingsScreen 压缩数据库异常: $e');
      if (mounted) _toast(AppStrings.compressFailed(errorMessage(e)));
    }
  }

  /// 字节数格式化（KB/MB 展示，对齐任务要求的释放空间提示格式）
  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }

  /// 校验书源配置摘要（对齐原版 CheckSource.summary：超时 + 已启用校验项）
  /// [Task #40 | 2026-08-09] §5.13-2 — Qoder
  String get _checkSourceConfigSummary {
    if (_checkSourceConfig.isEmpty) return '';
    final ms = (_checkSourceConfig['step_timeout_ms'] as num?)?.toInt() ??
        CheckSourceNotifier.defaultStepTimeoutMs;
    final items = <String>[
      if (_checkSourceConfig['check_search'] == true)
        AppStrings.checkStepSearch,
      if (_checkSourceConfig['check_toc'] == true) AppStrings.checkStepToc,
      if (_checkSourceConfig['check_content'] == true)
        AppStrings.checkStepContent,
    ];
    final itemText = items.isEmpty
        ? AppStrings.noStepsToCheck
        : AppStrings.checkItemsSummary(items);
    return AppStrings.timeoutItemSummary(ms ~/ 1000, itemText);
  }

  /// 校验书源配置对话框（对齐原版 CheckSourceConfig：搜索关键词、校验超时、
  /// 各校验步骤开关；字段映射到既有 checkSource configJson 契约 §2.3）
  ///
  /// 级联约束对齐原版：校验搜索 → 目录 → 正文 逐级依赖，
  /// 关闭上级步骤时同步关闭下级。
  /// [Task #40 | 2026-08-09] §5.13-2 — Qoder
  /// [Task #54 | 2026-08-10] 缺陷②修复：对话框提取为自持 StatefulWidget
  /// （_CheckSourceConfigDialog），controller 在 State 内创建/dispose 中释放，
  /// 确认回传值而非 controller，消除退场动画期间 dispose 引发的框架断言红屏 — Qoder
  Future<void> _showCheckSourceConfigDialog() async {
    final result = await showDialog<_CheckSourceConfigResult>(
      context: context,
      builder: (_) => _CheckSourceConfigDialog(
        initialKeyword: (_checkSourceConfig['keyword'] ?? '').toString(),
        initialSeconds:
            ((_checkSourceConfig['step_timeout_ms'] as num?)?.toInt() ??
                    CheckSourceNotifier.defaultStepTimeoutMs) ~/
                1000,
        initialCheckSearch: _checkSourceConfig['check_search'] == true,
        initialCheckToc: _checkSourceConfig['check_toc'] == true,
        initialCheckContent: _checkSourceConfig['check_content'] == true,
        initialDetectCaptcha: _checkSourceConfig['detect_captcha'] == true,
        initialDetectRedirect: _checkSourceConfig['detect_redirect'] == true,
      ),
    );
    // 异步对话框返回后先检查 mounted，再 setState/持久化
    if (result == null || !mounted) return;
    // 字段映射到契约 §2.3 CheckerConfig（step_timeout_ms 以毫秒传递）
    final config = <String, dynamic>{
      'keyword': result.keyword,
      'step_timeout_ms': result.seconds * 1000,
      'check_search': result.checkSearch,
      'check_toc': result.checkToc,
      'check_content': result.checkContent,
      'detect_captcha': result.detectCaptcha,
      'detect_redirect': result.detectRedirect,
    };
    await ref
        .read(checkSourceNotifierProvider.notifier)
        .saveCheckConfig(config);
    if (!mounted) return;
    setState(() => _checkSourceConfig = config);
    _toast(AppStrings.configSavedNextCheck);
  }

  /// 通用整数偏好编辑（输入校验 + 持久化 + 回写状态）
  Future<void> _editIntPref({
    required String title,
    required String key,
    required int current,
    required int min,
    required int max,
    required ValueChanged<int> apply,
    /// 保存成功后的可选同步钩子（如批9b-2 线程数同步 Rust 配置）
    Future<void> Function(int value)? onSaved,
  }) async {
    final value = await _showNumberInputDialog(
      title: title,
      current: current,
      min: min,
      max: max,
    );
    // 异步对话框返回后先检查 mounted，apply 内部会调用 setState
    if (value == null || !mounted) return;
    apply(value);
    await _settingsService.setIntPref(key, value);
    if (onSaved != null) {
      await onSaved(value);
    }
  }

  /// 批9b-2：线程数保存后同步 Rust（caches `config:threadCount`）
  ///
  /// Rust 在每次搜索/批量下载入口读取该值（缺省 16；搜索有效上限 32、
  /// 下载夹逼 1..=8），故保存后无需重启，下一次任务即生效。SharedPreferences
  /// 仍是 UI 真源；同步失败仅提示，不回滚已保存的偏好（下次启动会重试同步）。
  Future<void> _syncThreadCountToRust(int value) async {
    try {
      await ref.read(bookApiProvider).setConfig(
            PrefKeys.threadCount,
            '$value',
          );
      if (mounted) _toast(AppStrings.threadCountSaved);
    } catch (e) {
      debugPrint('OtherSettingsScreen 同步线程数到 Rust 失败: $e');
      if (mounted) _toast(AppStrings.threadCountSavedSyncFailed);
    }
  }

  /// 通用数字输入对话框（返回 null 表示取消）
  Future<int?> _showNumberInputDialog({
    required String title,
    required int current,
    required int min,
    required int max,
  }) async {
    final controller = TextEditingController(text: '$current');
    return showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: '$min ~ $max'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () {
              final parsed = int.tryParse(controller.text.trim());
              if (parsed == null || parsed < min || parsed > max) {
                _toast(AppStrings.numberRangeHint(min, max));
                return;
              }
              Navigator.pop(ctx, parsed);
            },
            child: Text(AppStrings.confirm),
          ),
        ],
      ),
    );
  }

  /// 通用文本输入对话框（返回 null 表示取消，返回空串表示清除）
  Future<String?> _showTextInputDialog({
    required String title,
    required String hint,
    required String current,
    bool obscure = false,
    int maxLines = 1,
  }) async {
    final controller = TextEditingController(text: current);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: obscure,
          maxLines: obscure ? 1 : maxLines,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(AppStrings.confirm),
          ),
        ],
      ),
    );
  }

  void _showLocalePicker(BuildContext context) {
    showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(AppStrings.language),
        children: [
          _buildLocaleOption(ctx, 'system', AppStrings.langSystem),
          _buildLocaleOption(ctx, 'zh', AppStrings.langChinese),
          _buildLocaleOption(ctx, 'en', AppStrings.langEnglish),
        ],
      ),
    ).then((selectedLocale) async {
      // 进入 .then 回调后第一时间检查 mounted，再 setState/持久化
      if (selectedLocale == null || !mounted) return;
      setState(() => _localeValue = selectedLocale);
      await _settingsService.setLocale(selectedLocale);
      // 对齐原版 AppContextWrapper.getSetLocale：'system' 跟随系统语言
      // （PlatformDispatcher.locale，中文环境 zh、其余 en），zh/en 直通。
      // 启动路径 main.dart 与 _loadLocale 共用 startupLocaleOf 同一口径。
      AppStrings.setLocale(AppStrings.startupLocaleOf(selectedLocale));
      if (mounted) setState(() {});
    });
  }

  Widget _buildLocaleOption(BuildContext ctx, String value, String label) {
    final isSelected = value == _localeValue;
    return ListTile(
      leading: Icon(
        isSelected ? Symbols.radio_button_checked_rounded : Symbols.radio_button_unchecked_rounded,
        color: isSelected ? Theme.of(ctx).colorScheme.primary : null,
      ),
      title: Text(label),
      onTap: () => Navigator.pop(ctx, value),
    );
  }

}

/// 校验书源配置对话框确认结果（回传值而非 controller）
/// [Task #54 | 2026-08-10] — Qoder
class _CheckSourceConfigResult {
  final String keyword;
  final int seconds;
  final bool checkSearch;
  final bool checkToc;
  final bool checkContent;
  final bool detectCaptcha;
  final bool detectRedirect;

  const _CheckSourceConfigResult({
    required this.keyword,
    required this.seconds,
    required this.checkSearch,
    required this.checkToc,
    required this.checkContent,
    required this.detectCaptcha,
    required this.detectRedirect,
  });
}

/// 校验书源配置对话框（自持 StatefulWidget，照 _TextPromptDialog 模式）：
/// controller 在 State 内创建、dispose 中随子树卸载统一释放，
/// 避免 Navigator.pop 后立即 dispose 在退场动画期间触发
/// framework.dart _dependents.isEmpty 断言红屏。
/// [Task #54 | 2026-08-10] — Qoder
class _CheckSourceConfigDialog extends StatefulWidget {
  final String initialKeyword;
  final int initialSeconds;
  final bool initialCheckSearch;
  final bool initialCheckToc;
  final bool initialCheckContent;
  final bool initialDetectCaptcha;
  final bool initialDetectRedirect;

  const _CheckSourceConfigDialog({
    required this.initialKeyword,
    required this.initialSeconds,
    required this.initialCheckSearch,
    required this.initialCheckToc,
    required this.initialCheckContent,
    required this.initialDetectCaptcha,
    required this.initialDetectRedirect,
  });

  @override
  State<_CheckSourceConfigDialog> createState() =>
      _CheckSourceConfigDialogState();
}

class _CheckSourceConfigDialogState extends State<_CheckSourceConfigDialog> {
  late final TextEditingController _keywordController =
      TextEditingController(text: widget.initialKeyword);
  late final TextEditingController _timeoutController =
      TextEditingController(text: '${widget.initialSeconds}');
  late bool _checkSearch = widget.initialCheckSearch;
  late bool _checkToc = widget.initialCheckToc;
  late bool _checkContent = widget.initialCheckContent;
  late bool _detectCaptcha = widget.initialDetectCaptcha;
  late bool _detectRedirect = widget.initialDetectRedirect;

  /// 超时输入校验错误回显（非空且 > 0 秒，对齐原版 CheckSourceConfig.tvOk）
  String? _timeoutError;

  @override
  void dispose() {
    _keywordController.dispose();
    _timeoutController.dispose();
    super.dispose();
  }

  void _onConfirm() {
    final text = _timeoutController.text.trim();
    final seconds = int.tryParse(text);
    if (text.isEmpty) {
      setState(() => _timeoutError = AppStrings.checkTimeoutEmpty);
      return;
    }
    if (seconds == null || seconds <= 0) {
      setState(() => _timeoutError = AppStrings.checkTimeoutPositive);
      return;
    }
    Navigator.pop(
      context,
      _CheckSourceConfigResult(
        keyword: _keywordController.text.trim(),
        seconds: seconds,
        checkSearch: _checkSearch,
        checkToc: _checkToc,
        checkContent: _checkContent,
        detectCaptcha: _detectCaptcha,
        detectRedirect: _detectRedirect,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(AppStrings.checkSourceConfigLabel),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _keywordController,
                decoration: InputDecoration(
                  labelText: AppStrings.searchKeywordLabel,
                  hintText: AppStrings.defaultMineLabel,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _timeoutController,
                keyboardType: TextInputType.number,
                onChanged: (_) {
                  if (_timeoutError != null) {
                    setState(() => _timeoutError = null);
                  }
                },
                decoration: InputDecoration(
                  labelText: AppStrings.checkTimeoutSecondsLabel,
                  hintText: AppStrings.stepTimeoutHint,
                  border: const OutlineInputBorder(),
                  errorText: _timeoutError,
                ),
              ),
              const SizedBox(height: 8),
              // 校验步骤级联（对齐原版 checkSearch→checkInfo→checkCategory
              // →checkContent 依赖链，映射到 Rust 侧三步开关）
              SwitchListTile(
                title: Text(AppStrings.checkSearchLabel),
                subtitle: Text(AppStrings.checkSearchLabelDesc),
                value: _checkSearch,
                onChanged: (v) => setState(() {
                  _checkSearch = v;
                  if (!v) {
                    _checkToc = false;
                    _checkContent = false;
                  }
                }),
              ),
              SwitchListTile(
                title: Text(AppStrings.checkTocLabel),
                subtitle: Text(AppStrings.checkTocLabelDesc),
                value: _checkToc,
                // 上级步骤关闭时下级不可切换（对齐原版 isEnabled 联动）
                onChanged: !_checkSearch
                    ? null
                    : (v) => setState(() {
                          _checkToc = v;
                          if (!v) _checkContent = false;
                        }),
              ),
              SwitchListTile(
                title: Text(AppStrings.checkContentLabel),
                subtitle: Text(AppStrings.checkContentLabelDesc),
                value: _checkContent,
                onChanged: (!_checkSearch || !_checkToc)
                    ? null
                    : (v) => setState(() => _checkContent = v),
              ),
              SwitchListTile(
                title: Text(AppStrings.checkCaptchaLabel),
                subtitle: Text(AppStrings.checkCaptchaLabelDesc),
                value: _detectCaptcha,
                onChanged: (v) => setState(() => _detectCaptcha = v),
              ),
              SwitchListTile(
                title: Text(AppStrings.checkRedirectLabel),
                subtitle: Text(AppStrings.checkRedirectLabelDesc),
                value: _detectRedirect,
                onChanged: (v) => setState(() => _detectRedirect = v),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        FilledButton(
          onPressed: _onConfirm,
          child: Text(AppStrings.confirm),
        ),
      ],
    );
  }
}

/// MCP 端口输入对话框（自持 StatefulWidget，照 _TextPromptDialog 范式）：
/// controller 在 State 内创建、dispose 中随子树卸载统一释放，
/// 确定先取值再 pop 回传，规避退场动画期间 dispose 引发的框架断言红屏。
/// 留空/0=停止独立服务；>0 校验区间 1024..65530，越界内联报错不 pop。
/// [Task #74 | 2026-08-10] — Qoder
class _McpPortDialog extends StatefulWidget {
  final int currentPort;

  const _McpPortDialog({required this.currentPort});

  @override
  State<_McpPortDialog> createState() => _McpPortDialogState();
}

class _McpPortDialogState extends State<_McpPortDialog> {
  /// 未配置时预填默认端口 1236（Task #76 Med3：落实契约 §2.22.5
  /// 缺省语义，对齐原版 AppConfig.mcpPort 默认值）
  static const int _defaultMcpPort = 1236;

  late final TextEditingController _controller = TextEditingController(
    text: widget.currentPort > 0 ? '${widget.currentPort}' : '$_defaultMcpPort',
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      Navigator.pop(context, 0); // 留空=停止独立服务
      return;
    }
    final parsed = int.tryParse(text);
    if (parsed == null || parsed < 0) {
      setState(() => _error = AppStrings.nonNegativeNumberHint);
      return;
    }
    if (parsed > 0 && (parsed < 1024 || parsed > 65530)) {
      setState(() => _error = AppStrings.portRangeHint);
      return;
    }
    Navigator.pop(context, parsed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(AppStrings.mcpPortTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${AppStrings.mcpStandalonePortDesc}'
            '${AppStrings.mcpStandalonePortDesc2}',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              hintText: AppStrings.portRangeHintShort,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        FilledButton(
          onPressed: _confirm,
          child: Text(AppStrings.confirm),
        ),
      ],
    );
  }
}

/// 自定义 hosts JSON 编辑对话框（自持 StatefulWidget，照 _TextPromptDialog
/// 范式）：多行编辑 + 预填当前配置，确定回传原始文本，调用方做 JSON 对象
/// 校验（对齐原版 保存/清除/非法不保存 语义）。
/// [Task #74 | 2026-08-10] — Qoder
class _CustomHostsDialog extends StatefulWidget {
  final String initialText;

  const _CustomHostsDialog({required this.initialText});

  @override
  State<_CustomHostsDialog> createState() => _CustomHostsDialogState();
}

class _CustomHostsDialogState extends State<_CustomHostsDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(AppStrings.customHostsTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${AppStrings.customHostsJsonHint}'
            '${AppStrings.customHostsSaveHint}',
          ),
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: TextField(
              controller: _controller,
              autofocus: true,
              minLines: 5,
              maxLines: 12,
              decoration: const InputDecoration(
                hintText: '{"example.com": "1.2.3.4"}',
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(AppStrings.confirm),
        ),
      ],
    );
  }
}
