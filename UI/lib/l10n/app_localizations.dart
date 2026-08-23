import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

/// Lightweight application translations. Chinese is the fallback language.
class AppLocalizations {
  const AppLocalizations(this.locale);

  final Locale locale;

  static const supportedLocales = [Locale('zh'), Locale('en')];
  static const localizationsDelegates = <LocalizationsDelegate<dynamic>>[
    delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ];
  static const delegate = _AppLocalizationsDelegate();

  static AppLocalizations of(BuildContext context) =>
      Localizations.of<AppLocalizations>(context, AppLocalizations)!;

  String text(String key) {
    final lang = _values[locale.languageCode] ?? _values['zh']!;
    if (lang.containsKey(key)) return lang[key]!;
    final lowerKey = key.isNotEmpty
        ? key[0].toLowerCase() + key.substring(1)
        : key;
    if (lang.containsKey(lowerKey)) return lang[lowerKey]!;
    final upperKey = key.isNotEmpty
        ? key[0].toUpperCase() + key.substring(1)
        : key;
    if (lang.containsKey(upperKey)) return lang[upperKey]!;
    final zh = _values['zh']!;
    return zh[key] ?? zh[lowerKey] ?? zh[upperKey] ?? key;
  }
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => ['zh', 'en'].contains(locale.languageCode);

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale));

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

extension AppLocalizationsContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

const _values = <String, Map<String, String>>{
  'zh': {
    // -------------------------------------------------------------
    // 通用与导航
    // -------------------------------------------------------------
    'subDevice': '从设备',
    'settings': '设置',
    'generalSettings': '通用设置',
    'language': '语言',
    'theme': '外观与主题',
    'about': '关于',
    'aboutHyperUsb': '关于 HyperUSB',
    'version': '版本',
    'developer': '开发者选项',
    'logLevel': '日志级别',
    'confirm': '确定',
    'cancel': '取消',
    'save': '保存',
    'edit': '编辑',
    'delete': '删除',
    'deleteConfirm': '确认删除此磁盘配置？',
    'refresh': '刷新',
    'enabled': '已启用',
    'disabled': '已禁用',
    'commonReady': '已就绪',
    'commonNotEnabled': '未就绪',

    // -------------------------------------------------------------
    // 控制中心主页与环境信息
    // -------------------------------------------------------------
    'controllerTitle': 'USB 设备控制器',
    'running': '运行中',
    'stopped': '已停止',
    'usbControlled': 'HyperUSB 正在控制此 USB 设备',
    'usbManaged': 'USB 由 Android 系统管理',
    'virtualDisks': '虚拟磁盘',
    'virtualHid': '虚拟 HID',
    'virtualNetwork': '虚拟网卡',
    'virtualWebcam': '虚拟摄像头',
    'virtualSerial': '虚拟串口',
    'environment': '设备与环境',
    'environmentInfo': '设备与环境信息',
    'managerVersion': '管理器版本',
    'controllerState': '控制器状态',
    'platform': '平台',
    'systemVersion': '系统版本',
    'coreIntegration': 'Core 集成',
    'connected': '已连接',
    'notConnected': '未连接',
    'connecting': '连接中',
    'disconnecting': '断开中',
    'connectionError': '连接错误',
    'usbOperationFailed': 'USB 控制操作失败: %s',

    // -------------------------------------------------------------
    // 主题与外观设置
    // -------------------------------------------------------------
    'themeSettings': '主题设置',
    'themeSettingsDesc': '外观模式、主色调与色彩调色板',
    'displayMode': '显示模式',
    'systemMode': '系统',
    'lightMode': '浅色',
    'darkMode': '深色',
    'colorSchemeTitle': '配色方案',
    'colorSchemeDesc': '选择喜欢的主题基色，系统将自动计算全套 Material 3 调色板',
    'dynamicColor': '动态取色',
    'dynamicColorDesc': '从壁纸提取软件的主题色',
    'predictiveBack': '预测性返回手势',
    'predictiveBackDesc': '为返回手势加入实时的反馈效果（实验性功能）',
    'disableAnimations': '移除所有动画',
    'disableAnimationsDesc': '禁用界面切换过渡与控件动效',
    'features': '动画',
    'themePresetDefault': '默认紫蓝',
    'themePresetOcean': '深海湛蓝',
    'themePresetEmerald': '翡翠墨绿',
    'themePresetSunset': '日落暖橙',
    'themePresetRose': '玫瑰绯红',
    'themePresetPurple': '幽夜雅紫',
    'themePresetSlate': '玄武沉灰',

    // -------------------------------------------------------------
    // USB Core 管理
    // -------------------------------------------------------------
    'usbCoreSettings': 'USB Core 管理',
    'usbCoreSettingsDesc': '安装或管理能力核心',
    'usbCoreInstalled': 'USB Core 已安装！',
    'usbCoreNotInstalled': 'USB Core 未安装！',
    'deployUsbCore': '释放 USB Core',
    'removeUsbCore': '移除 USB Core',
    'coreVersion': '版本',
    'buildTime': '构建时间',
    'mountPath': '挂载路径',
    'socketPipe': '套接字管道',
    'coreRunning': 'Core 守护进程运行中',
    'coreStopped': 'Core 服务已停止',
    'coreRunningDesc': '本地通信套接字正常 · IPC 已就绪',
    'coreStoppedDesc': '无法连接至后台 USB 核心进程',
    'serviceConfig': '服务配置',
    'autoStartCore': '应用启动时自动启动 Core',
    'autoStartCoreDesc': '确保虚拟 USB 设备驱动保持可用',
    'useRootPermission': '使用 Root / 系统特权权限',
    'useRootPermissionDesc': '访问 ConfigFS 与 FunctionFS 接口所必需',
    'daemonLogLevel': '守护进程日志等级',
    'currentLogLevel': '当前日志等级',
    'current': '当前',
    'processControl': '进程控制',
    'restartCore': '重启 Core',
    'restartCoreSignalSent': '已发送重启 Core 服务信号',
    'startService': '启动服务',
    'stopService': '停止服务',

    // -------------------------------------------------------------
    // 关于 HyperUSB
    // -------------------------------------------------------------
    'aboutSettingsDesc': 'HyperUSB 版本信息与架构说明',
    'buildVersion': '版本 1.0.0 (Build 2026.08)',
    'projectIntro': '项目简介',
    'projectIntroDesc':
        'HyperUSB 是一款针对 Android 与 Linux 平台的 USB 外设模拟与控制器。借助内核 ConfigFS / FunctionFS 架构，支持将移动设备模拟为虚拟磁盘、HID 键盘鼠标、虚拟网卡、UVC 摄像头与虚拟串口。',
    'technicalArchitecture': '技术架构',
    'frontendUi': '前端 UI 界面',
    'coreEngine': '核心引擎 Core',
    'openSourceLicense': '开源许可证',
    'developerName': 'Orynnx',
    'developerSlogan': '凛野想要，凛野得到！',
    'easterEggNotice': '补药点了！！！',
    'versionInfo': '版本信息',
    'currentVersion': '当前版本',
    'usbCoreVersion': 'USB Core 版本',
    'thankYouTitle': '致谢与反馈',
    'thankYouMsg1': '感谢你使用我开发的HyperUSB！',
    'thankYouMsg2': '希望这个软件能帮上你忙！',
    'thankYouMsg3': '如果你有任何问题和建议，可以通过以下渠道联系我：',
    'copiedToClipboard': '已复制到剪贴板',

    // -------------------------------------------------------------
    // 虚拟磁盘模块 (Virtual Disk)
    // -------------------------------------------------------------
    'diskMode': '磁盘模式',
    'virtualFlash': '虚拟 U 盘',
    'bootDrive': '启动盘',
    'activeDevices': '活动设备',
    'virtualBootDrive': '虚拟启动盘',
    'mounted': '0 / 0 已挂载',
    'noIso': '未挂载 ISO',
    'storageOptions': '存储选项',
    'addImage': '添加现有镜像',
    'imageFormats': 'IMG、RAW、ISO',
    'formatSize': '格式与容量配置',
    'editDisk': '编辑磁盘',
    'diskName': '名称',
    'diskNameHint': '输入存储设备名称',
    'filePath': '路径',
    'filePathHint': '输入或选择镜像路径 (.img / .iso)',
    'selectFile': '选择文件',
    'accessMode': '访问模式',
    'readOnly': '只读',
    'filterReadOnly': '只读',
    'readWrite': '读写',
    'enableFua': '启用 FUA',
    'enableFuaDesc': '写入时强制直达介质',
    'removableMedia': '视为可移动介质',
    'removableMediaDesc': '报告该驱动器为可插拔移动存储',
    'addDisk': '添加新存储设备',
    'addNewStorageDevice': '添加新存储设备',
    'noDisksMounted': '当前没有设备挂载',
    'mountedDisksCount': '当前挂载了 %d 个设备',
    'fileSize': '文件大小',
    'fileSystem': '文件系统',
    'deleteDisk': '删除设备',
    'stopAll': '正在模拟为存储介质',
    'startAll': '未模拟为存储介质',
    'storageDeviceSection': '存储设备',
    'storageEnabled': '已启用',
    'storageDisabled': '未启用',
    'devicesSharing': '%d 个设备正在共享给主机',
    'noDevicesSharing': '未向主机共享任何设备',
    'addStorageDevice': '添加存储设备',
    'importImage': '导入镜像',
    'createImage': '新建镜像',
    'newDisk': '新建磁盘',
    'diskCapacity': '容量',
    'diskCapacityHint': '输入磁盘容量大小',
    'storageDirectory': '存储目录',
    'storageDirectoryHint': '选择或输入保存文件夹路径',
    'create': '新建',
    'stop': '停止',
    'diskTypeUsb': 'U 盘',
    'diskTypeCdrom': 'DVD 光盘',
    'rawImageTitle': 'RAW 稀疏格式镜像',
    'rawImageDescription': '新建镜像为稀疏文件，仅在实际写入时占用设备物理存储空间',
    'selectDestinationFolder': '请选择有效的保存目录',
    'deleteConfirmTitle': '删除存储设备',
    'deleteConfigDescription': '删除“%s”的磁盘配置。',
    'DeleteConfigDescription': '确定要从列表中移除设备“%s”吗？',
    'deleteConfirmDescription': '确定要从列表中移除设备“%s”吗？',
    'deleteImageFile': '同时从存储中删除镜像文件',
    'deleteImageFileDescription': '彻底从设备存储空间中删除该底层镜像',
    'invalidImportDestination': '无效的镜像导入保存目标路径',
    'selectInternalStorageDirectory': '请在内部存储目录（/storage/emulated/0）中选择保存位置',
    'missingFilePermission': '缺少文件访问权限',
    'copyRequiredTitle': '需要复制镜像',
    'copyRequiredBody': '此文件来源无法直接作为 USB 磁盘使用，是否复制到内部存储？',
    'selectAndCopy': '选择位置并复制',
    'copyingImage': '正在复制镜像',
    'preparingCopy': '正在准备复制…',
    'insufficientSpace': '内部存储空间不足',
    'importFailedTitle': '无法导入镜像',
    'importPathNotFound': '找不到镜像文件：\n%s',
    'importPathNotFile': '所选路径不是普通文件：\n%s',
    'importPathInvalid': '镜像路径无效：\n%s',
    'cannotEnableDisk': '无法启用此磁盘',
    'reasonCorruptedImage': '损坏的镜像文件',
    'reasonFileNotFound': '未找到磁盘文件',
    'reasonInternalError': '系统内部错误',
    'nameCannotBeEmpty': '名称不能为空',
    'pathCannotBeEmpty': '路径不能为空',
    'fileNotSupported': '文件格式不支持',
    'pathNotExist': '文件路径不存在',
    'errorReason': '原因',
    'importFailed': '导入镜像失败: %s',
    'createFailed': '创建镜像失败: %s',
    'deleteFailed': '删除设备失败: %s',
    'stopDiskBeforeEditing': '请先停止该磁盘的挂载模拟后再进行编辑',

    // -------------------------------------------------------------
    // HID 键盘服务
    // -------------------------------------------------------------
    'hidService': 'HID 键盘服务',
    'hostReady': '已就绪，可向主机输入',
    'keyboardInput': '键盘输入',
    'inputHint': '输入要发送到 USB 主机的文本或按键序列',
    'sendHost': '发送到主机',
    'keyboardStatusSending': '正在向主机发送击键序列',
    'keyboardStatusReady': 'HID 键盘已就绪',
    'keyboardStatusStopped': 'HID 键盘服务已停用',
    'keyboardStatusReadySub': 'USB HID 接口正常 · 可接收按键输入并向主机发送',
    'keyboardStatusStoppedSub': '开启服务后可模拟为标准 USB 键盘向主机发送文本与快捷键',
    'keyboardInputLabel': '键盘文本输入',
    'keyboardClear': '清空',
    'keyboardInputPlaceholder': '在此输入要直接“敲击”输入到主机的文本或脚本命令...',
    'keyboardQuickCommandsLabel': '快捷预设按键序列',
    'keyboardSendingProgress': '发送进度',
    'keyboardBtnCancelSend': '中断发送',
    'keyboardBtnSend': '发送至主机',
    'keyboardIntervalLabel': '按键发送间隔',
    'keyboardIntervalSub': '每个字符按键之间的延迟时间',
    'keyboardLandscapeTitle': '87 键标准键盘',
    'keyboardLandscapeSub': '支持组合键与功能键直通输入',
    'keyboardFullscreenAction': '全屏虚拟键盘',
    'keyboardSectionSendTitle': '文本与命令发送',
    'keyboardSectionIntervalTitle': '击键速率配置',
    'keyboardSection87Title': '虚拟键盘布局',
    'keyboard87Desc': '点击右上角或下方按钮可展开全屏键盘，向电脑主机发送 Ctrl+C、Win+R、Alt+Tab 等复杂系统热键',

    // -------------------------------------------------------------
    // 虚拟串口服务 (Serial)
    // -------------------------------------------------------------
    'serialService': '串口服务',
    'serialConnected': '/dev/ttyGS0 · 已连接',
    'parameters': '通信参数',
    'baudRate': '波特率',
    'serialFormat': '8 数据位 · 无校验 · 1 停止位',
    'monitor': '监视器',
    'noSerialData': '未收到串口数据',
    'usbSerial': 'USB 虚拟串口',
    'serialInputHint': '输入要发送到串口终端的文本/指令...',
    'serialOff': '关闭',
    'serialUser': '用户',
    'serialShell': 'Shell',
    'serialSwitchFailed': '切换串口工作模式失败',
    'serialSendFailed': '发送串口数据失败',
    'serialShellWarningTitle': '高特权 Root Shell 风险警示',
    'serialShellWarningBody':
        '当前串口已直接向 USB 主机暴露 Android Root 终端，主机可通过串口获得完整的系统最高控制权限。请确保仅在受信任的主机连接环境中使用。',

    // -------------------------------------------------------------
    // UVC 摄像头服务 (Webcam)
    // -------------------------------------------------------------
    'cameraService': 'UVC 摄像头服务',
    'videoReady': '视频流已就绪',
    'viewfinder': '实时取景',
    'videoSource': '视频源',
    'selectVideoSource': '选择视频源',
    'select': '选择',
    'back': '后置',
    'front': '前置',
    'screen': '屏幕',
    'outputSpec': '输出规格',
    'resolution': '分辨率',
    'usbWebcam': 'USB 摄像头',
    'videoFile': '视频文件',
    'uvcSwitching': '正在切换模式与核心配置...',
    'uvcStreaming': '正在向 USB 主机推流视频',
    'uvcStopped': 'UVC 摄像头服务未开启',
    'startUvc': '开启摄像头推流',
    'stopUvc': '停止摄像头推流',
    'noVideoFileSelected': '未选择视频文件',
    'videoFileDescription': '循环将 MP4 本地视频推流至 UVC 摄像头',
    'realtimeStatus': '实时流状态',
    'mp4FileRequired': '仅支持选择 MP4 格式的视频文件',
    'cameraPermissionDenied': '相机权限已被拒绝，无法开启摄像头',
    'screenPermissionDenied': '录屏权限已被拒绝，无法推流屏幕',
    'videoFileRequired': '请先选择要推流的视频文件',
    'uvcCapabilityDesc': '启用USB摄像头能力支持',
    'enableStreaming': '启用传输',
    'rotateCamera': '旋转相机',
    'rotateCameraDesc': '将相机顺时针旋转90°',
    'rotateAction': '旋转 90°',
    'supportedResolutionsFps': '支持的分辨率和刷新率',
    'cameraCapabilityFetch': '获取相机的输出能力列表',

    // -------------------------------------------------------------
    // USB 网卡 (Network Adapter)
    // -------------------------------------------------------------
    'networkAdapter': 'USB 网卡',
    'networkActive': 'RNDIS / CDC-ECM 已启用',
    'networkMode': '网络模式',
    'ncmNetworkAdapter': 'NCM 虚拟网卡',
    'ncmNetworkDesc': '为计算机提供 DHCP 与网络共享的 USB 网络通道',
    'networkSettings': '网卡设置',
    'androidMacAddress': '手机端 MAC 地址',
    'usbMacAddress': '电脑端 MAC 地址',
    'refreshMac': '刷新 MAC 地址',
    'dhcp': 'DHCP',
    'dhcpSummary': '按电脑端 MAC 地址固定分配 IP 地址',
    'accessDeviceFromAndroid': '从 Android 访问设备',
    'accessAndroidFromDevice': '从设备访问 Android',
    'editIp': '编辑 IP',
    'editIpTitle': '编辑 IP',
    'ipAddress': 'IP 地址',
    'ipAddressHint': '例如 192.168.42.2',
    'invalidIpAddress': '请输入有效的 IPv4 地址',
    'editMac': '编辑 MAC',
    'editMacTitle': '编辑 MAC 地址',
    'macAddress': 'MAC 地址',
    'macAddressHint': '例如 02:42:AC:11:00:02',
    'invalidMacAddress': '请输入有效的 MAC 地址 (如 02:42:AC:11:00:02)',
    'trafficProxy': '流量代理',
    'trafficProxyDesc': '也一并使用安卓的代理',
    'hostAddress': '主机地址',
    'dnsForwarding': 'DNS 转发',
    'dnsSummary': '使用 Android 上游网络',
    'hostConnection': '主机连接',
    'noHost': '未连接 USB 主机',
    'clashTunnel': '使用 Clash 隧道',
    'clashTunnelDesc': '将 Windows 的 TCP、UDP 与 DNS 流量透明路由到 Clash',
    'clashTunnelWarning': '关闭 Clash 后，设备可能无法联网。请先关闭 NCM，或重新启用 Clash。',
    'clashUnavailable': '未检测到正在运行的 Clash VPN',
    'networkSharingActive': '网络共享已启用',
    'networkInterface': 'NCM 接口',
    'networkSubnet': '主机网段',
    'networkGateway': '手机端 IP',
    'networkEgress': '网络出口',
    'ncmGatewayIp': '手机端 IP',
    'dhcpLeaseStart': 'DHCP 地址池起始地址',
    'dhcpLeaseEnd': 'DHCP 地址池结束地址',
    'ipAddressSettings': 'IP 地址设置',
    'phoneIpAddress': '手机端 IP',
    'computerIpAddress': '电脑端 IP',
    'dhcpFixedLease': '固定分配',
    'dhcpDisabledManual': '已关闭（电脑端手动配置）',
    'dhcpFixedLeaseDesc': '按电脑端 MAC 地址固定分配电脑端 IP',
    'computerDhcpIpDesc': 'DHCP 将为这台电脑固定分配此地址',
    'computerStaticIpDesc': '请在电脑的 NCM 网卡中手动设置此地址',
  },
  'en': {
    // -------------------------------------------------------------
    // Common & Navigation
    // -------------------------------------------------------------
    'subDevice': 'Sub Device',
    'settings': 'Settings',
    'generalSettings': 'General Settings',
    'language': 'Language',
    'theme': 'Theme & Appearance',
    'about': 'About',
    'aboutHyperUsb': 'About HyperUSB',
    'version': 'Version',
    'developer': 'Developer Options',
    'logLevel': 'Log Level',
    'confirm': 'Confirm',
    'cancel': 'Cancel',
    'save': 'Save',
    'edit': 'Edit',
    'delete': 'Delete',
    'deleteConfirm': 'Are you sure you want to delete this disk configuration?',
    'refresh': 'Refresh',
    'enabled': 'Enabled',
    'disabled': 'Disabled',
    'commonReady': 'Ready',
    'commonNotEnabled': 'Not Ready',

    // -------------------------------------------------------------
    // Main Dashboard & Environment Info
    // -------------------------------------------------------------
    'controllerTitle': 'USB Device Controller',
    'running': 'Running',
    'stopped': 'Stopped',
    'usbControlled': 'HyperUSB controls this USB device',
    'usbManaged': 'USB managed by Android OS',
    'virtualDisks': 'Virtual Disks',
    'virtualHid': 'Virtual HID',
    'virtualNetwork': 'Virtual Network',
    'virtualWebcam': 'Virtual Webcam',
    'virtualSerial': 'Virtual Serial Port',
    'environment': 'DEVICE & ENVIRONMENT',
    'environmentInfo': 'Device & Environment Info',
    'managerVersion': 'Manager Version',
    'controllerState': 'Controller State',
    'platform': 'Platform',
    'systemVersion': 'System Version',
    'coreIntegration': 'Core Integration',
    'connected': 'Connected',
    'notConnected': 'Not connected',
    'connecting': 'Connecting',
    'disconnecting': 'Disconnecting',
    'connectionError': 'Connection Error',
    'usbOperationFailed': 'USB operation failed: %s',

    // -------------------------------------------------------------
    // Theme Settings
    // -------------------------------------------------------------
    'themeSettings': 'Theme Settings',
    'themeSettingsDesc': 'Appearance mode, primary color and palette',
    'displayMode': 'Display Mode',
    'systemMode': 'System',
    'lightMode': 'Light',
    'darkMode': 'Dark',
    'colorSchemeTitle': 'Color Scheme',
    'colorSchemeDesc':
        'Choose a primary seed color to dynamically generate Material 3 palette',
    'dynamicColor': 'Dynamic Color (Material You)',
    'dynamicColorDesc': 'Extract Material 3 palette from system wallpaper',
    'predictiveBack': 'Predictive Back Gesture',
    'predictiveBackDesc':
        'Live preview and scale transition when navigating back (Experimental)',
    'disableAnimations': 'Remove All Animations',
    'disableAnimationsDesc': 'Disable page transitions and UI motion effects',
    'features': 'Animations',
    'themePresetDefault': 'Default Lavender Blue',
    'themePresetOcean': 'Ocean Blue',
    'themePresetEmerald': 'Emerald Green',
    'themePresetSunset': 'Sunset Orange',
    'themePresetRose': 'Crimson Rose',
    'themePresetPurple': 'Deep Purple',
    'themePresetSlate': 'Slate Grey',

    // -------------------------------------------------------------
    // USB Core Management
    // -------------------------------------------------------------
    'usbCoreSettings': 'USB Core Management',
    'usbCoreSettingsDesc': 'Core daemon, service control and log level',
    'usbCoreInstalled': 'USB Core Installed!',
    'usbCoreNotInstalled': 'USB Core Not Installed!',
    'deployUsbCore': 'Deploy USB Core',
    'removeUsbCore': 'Remove USB Core',
    'coreVersion': 'Version',
    'buildTime': 'Build Time',
    'mountPath': 'Mount Path',
    'socketPipe': 'Socket Pipe',
    'coreRunning': 'Core Daemon Running',
    'coreStopped': 'Core Service Stopped',
    'coreRunningDesc': 'Local socket normal · IPC ready',
    'coreStoppedDesc': 'Unable to connect to background USB core process',
    'serviceConfig': 'Service Configuration',
    'autoStartCore': 'Auto-start Core on App Launch',
    'autoStartCoreDesc': 'Ensure virtual USB device drivers remain available',
    'useRootPermission': 'Use Root / Privileged Permission',
    'useRootPermissionDesc': 'Required for ConfigFS and FunctionFS access',
    'daemonLogLevel': 'Daemon Log Level',
    'currentLogLevel': 'Current Log Level',
    'current': 'Current',
    'processControl': 'Process Control',
    'restartCore': 'Restart Core',
    'restartCoreSignalSent': 'Restart Core signal sent',
    'startService': 'Start Service',
    'stopService': 'Stop Service',

    // -------------------------------------------------------------
    // About HyperUSB
    // -------------------------------------------------------------
    'aboutSettingsDesc': 'HyperUSB version info and architecture',
    'buildVersion': 'Version 1.0.0 (Build 2026.08)',
    'projectIntro': 'Project Introduction',
    'projectIntroDesc':
        'HyperUSB is a USB gadget emulator and controller for Android and Linux. Utilizing kernel ConfigFS / FunctionFS architecture, it supports emulating mobile devices as virtual disks, HID keyboard/mouse, virtual network adapter, UVC camera, and virtual serial port.',
    'technicalArchitecture': 'Technical Architecture',
    'frontendUi': 'Frontend UI',
    'coreEngine': 'Core Engine',
    'openSourceLicense': 'Open Source License',
    'developerName': 'Orynnx',
    'developerSlogan': 'Rinya wants it, Rinya gets it!',
    'easterEggNotice': 'DOONNNTTT CLICK ME!!!!!!!',
    'versionInfo': 'Version Information',
    'currentVersion': 'Current Version',
    'usbCoreVersion': 'USB Core Version',
    'thankYouTitle': 'Acknowledgements & Feedback',
    'thankYouMsg1': 'Thank you for using HyperUSB!',
    'thankYouMsg2': 'Hope this software helps you out!',
    'thankYouMsg3':
        'If you have any questions or suggestions, feel free to contact me via:',
    'copiedToClipboard': 'Copied to clipboard',

    // -------------------------------------------------------------
    // Virtual Disk Module
    // -------------------------------------------------------------
    'diskMode': 'Disk Mode',
    'virtualFlash': 'Virtual Flash',
    'bootDrive': 'Boot Drive',
    'activeDevices': 'ACTIVE DEVICES',
    'virtualBootDrive': 'Virtual Boot Drive',
    'mounted': '0 / 0 mounted',
    'noIso': 'No ISO mounted',
    'storageOptions': 'STORAGE OPTIONS',
    'addImage': 'Add existing image',
    'imageFormats': 'IMG, RAW, ISO',
    'formatSize': 'Format and size configuration',
    'editDisk': 'Edit Disk',
    'diskName': 'Name',
    'diskNameHint': 'Enter storage device name',
    'filePath': 'Path',
    'filePathHint': 'Enter or select image path (.img / .iso)',
    'selectFile': 'Select File',
    'accessMode': 'Access Mode',
    'readOnly': 'Read Only',
    'filterReadOnly': 'Read-Only',
    'readWrite': 'Read / Write',
    'enableFua': 'Enable FUA (Force Unit Access)',
    'enableFuaDesc':
        'Force writes directly to storage media, bypassing write cache',
    'removableMedia': 'Removable Media',
    'removableMediaDesc':
        'Report drive as hot-pluggable removable storage to host',
    'addDisk': 'Add New Storage Device',
    'addNewStorageDevice': 'Add New Storage Device',
    'noDisksMounted': 'No devices currently mounted',
    'mountedDisksCount': 'Currently %d device(s) mounted',
    'fileSize': 'Size',
    'fileSystem': 'File System',
    'deleteDisk': 'Delete Device',
    'stopAll': 'Emulating as Storage Media',
    'startAll': 'Not Emulated as Storage Media',
    'storageDeviceSection': 'Storage Devices',
    'storageEnabled': 'Enabled',
    'storageDisabled': 'Disabled',
    'devicesSharing': '%d device(s) sharing with host',
    'noDevicesSharing': 'No devices sharing with host',
    'addStorageDevice': 'Add Storage Device',
    'importImage': 'Import Image',
    'createImage': 'New Image',
    'newDisk': 'New Disk',
    'diskCapacity': 'Capacity',
    'diskCapacityHint': 'Enter disk capacity',
    'storageDirectory': 'Storage Directory',
    'storageDirectoryHint': 'Select or enter folder path',
    'create': 'Create',
    'stop': 'Stop',
    'diskTypeUsb': 'USB Drive',
    'diskTypeCdrom': 'DVD / ISO',
    'rawImageTitle': 'RAW Sparse Image',
    'rawImageDescription':
        'Created as a sparse file, only consuming physical storage when written',
    'selectDestinationFolder': 'Please select a valid destination folder',
    'deleteConfirmTitle': 'Delete Storage Device',
    'deleteConfigDescription': 'Delete the disk configuration for “%s”.',
    'DeleteConfigDescription': 'Are you sure you want to remove device "%s"?',
    'deleteConfirmDescription': 'Are you sure you want to remove device "%s"?',
    'deleteImageFile': 'Also delete image file from storage',
    'deleteImageFileDescription':
        'Permanently delete the backing image from device storage',
    'invalidImportDestination': 'Invalid import destination path',
    'selectInternalStorageDirectory':
        'Please select a location in internal storage (/storage/emulated/0)',
    'missingFilePermission': 'Missing file access permission',
    'copyRequiredTitle': 'Copy Image Required',
    'copyRequiredBody':
        'This source cannot be used directly as a USB disk. Copy it to internal storage?',
    'selectAndCopy': 'Choose Location and Copy',
    'copyingImage': 'Copying Image',
    'preparingCopy': 'Preparing copy…',
    'insufficientSpace': 'Not enough internal storage space',
    'importFailedTitle': 'Unable to Import Image',
    'importPathNotFound': 'Image file not found:\n%s',
    'importPathNotFile': 'The selected path is not a regular file:\n%s',
    'importPathInvalid': 'Invalid image path:\n%s',
    'cannotEnableDisk': 'Cannot Enable This Disk',
    'reasonCorruptedImage': 'Corrupted image file',
    'reasonFileNotFound': 'Disk file not found',
    'reasonInternalError': 'HyperUSB internal error',
    'nameCannotBeEmpty': 'Name cannot be empty',
    'pathCannotBeEmpty': 'Path cannot be empty',
    'fileNotSupported':
        'Unsupported file format (only .img / .iso / .bin / .raw supported)',
    'pathNotExist': 'File path does not exist',
    'errorReason': 'Failure Reason',
    'importFailed': 'Failed to import image: %s',
    'createFailed': 'Failed to create image: %s',
    'deleteFailed': 'Failed to delete device: %s',
    'stopDiskBeforeEditing': 'Please stop this disk before editing it',

    // -------------------------------------------------------------
    // HID Keyboard Service
    // -------------------------------------------------------------
    'hidService': 'HID Keyboard Service',
    'hostReady': 'Ready for host input',
    'keyboardInput': 'KEYBOARD INPUT',
    'inputHint': 'Type text or a key sequence to send to the USB host',
    'sendHost': 'Send to host',
    'keyboardStatusSending': 'Sending keystroke sequence to host',
    'keyboardStatusReady': 'HID Keyboard Ready',
    'keyboardStatusStopped': 'HID Keyboard Disabled',
    'keyboardStatusReadySub':
        'USB HID interface active · Ready to send keystrokes to host',
    'keyboardStatusStoppedSub':
        'Enable service to emulate a standard USB keyboard for text and shortcuts',
    'keyboardInputLabel': 'Keyboard Text Input',
    'keyboardClear': 'Clear',
    'keyboardInputPlaceholder':
        'Type text or script commands to type directly into host...',
    'keyboardQuickCommandsLabel': 'Quick Key Sequences',
    'keyboardSendingProgress': 'Sending Progress',
    'keyboardBtnCancelSend': 'Cancel Sending',
    'keyboardBtnSend': 'Send to Host',
    'keyboardIntervalLabel': 'Keystroke Interval',
    'keyboardIntervalSub': 'Delay between consecutive keystrokes',
    'keyboardLandscapeTitle': '87-Key Standard Keyboard',
    'keyboardLandscapeSub':
        'Supports key combinations and direct function key input',
    'keyboardFullscreenAction': 'Full Virtual Keyboard',
    'keyboardSectionSendTitle': 'Text & Command Dispatch',
    'keyboardSectionIntervalTitle': 'Typing Speed Configuration',
    'keyboardSection87Title': 'Virtual Keyboard Layout',
    'keyboard87Desc':
        'Tap the button to open full keyboard and send system hotkeys like Ctrl+C, Win+R, Alt+Tab to host',

    // -------------------------------------------------------------
    // Virtual Serial Port Service
    // -------------------------------------------------------------
    'serialService': 'Serial Service',
    'serialConnected': '/dev/ttyGS0 · Connected',
    'parameters': 'COMMUNICATION PARAMETERS',
    'baudRate': 'Baud rate',
    'serialFormat': '8 data bits · No parity · 1 stop bit',
    'monitor': 'MONITOR',
    'noSerialData': 'No serial data received',
    'usbSerial': 'USB Virtual Serial',
    'serialInputHint': 'Enter text/command to send to serial terminal...',
    'serialOff': 'Off',
    'serialUser': 'User',
    'serialShell': 'Root Shell',
    'serialSwitchFailed': 'Failed to switch serial mode',
    'serialSendFailed': 'Failed to send serial data',
    'serialShellWarningTitle': 'Privileged Root Shell Warning',
    'serialShellWarningBody':
        'Android root shell is exposed to USB host over serial, granting full system control to the connected computer. Use only in trusted environments.',

    // -------------------------------------------------------------
    // UVC Camera Service (Webcam)
    // -------------------------------------------------------------
    'cameraService': 'UVC Camera Service',
    'videoReady': 'Video stream ready',
    'viewfinder': 'LIVE VIEWFINDER',
    'videoSource': 'VIDEO SOURCE',
    'selectVideoSource': 'Select video source',
    'select': 'Select',
    'back': 'Back',
    'front': 'Front',
    'screen': 'Screen',
    'outputSpec': 'OUTPUT SPECIFICATION',
    'resolution': 'Resolution',
    'usbWebcam': 'USB Webcam',
    'videoFile': 'Video File',
    'uvcSwitching': 'Switching mode and core configuration...',
    'uvcStreaming': 'Streaming video to USB host',
    'uvcStopped': 'UVC camera service stopped',
    'startUvc': 'Start Webcam Stream',
    'stopUvc': 'Stop Webcam Stream',
    'noVideoFileSelected': 'No video file selected',
    'videoFileDescription': 'Loop local MP4 video into UVC camera stream',
    'realtimeStatus': 'Real-time Stream Status',
    'mp4FileRequired': 'Only MP4 video files are supported',
    'cameraPermissionDenied':
        'Camera permission denied, unable to start webcam',
    'screenPermissionDenied':
        'Screen capture permission denied, unable to stream screen',
    'videoFileRequired': 'Please select a video file to stream first',
    'uvcCapabilityDesc': 'Enable USB webcam capability support',
    'enableStreaming': 'Enable Streaming',
    'rotateCamera': 'Rotate Camera',
    'rotateCameraDesc': 'Rotate camera 90° clockwise',
    'rotateAction': 'Rotate 90°',
    'supportedResolutionsFps': 'Supported Resolutions & Frame Rates',
    'cameraCapabilityFetch': 'Camera Output Capabilities',

    // -------------------------------------------------------------
    // USB Network Adapter
    // -------------------------------------------------------------
    'networkAdapter': 'USB Network Adapter',
    'networkActive': 'RNDIS / CDC-ECM active',
    'networkMode': 'NETWORK MODE',
    'ncmNetworkAdapter': 'NCM Virtual Network Adapter',
    'ncmNetworkDesc':
        'Provide a USB network channel with DHCP and Internet sharing',
    'networkSettings': 'Network Adapter Settings',
    'androidMacAddress': 'Phone-side MAC Address',
    'usbMacAddress': 'Computer-side MAC Address',
    'refreshMac': 'Refresh MAC Address',
    'dhcp': 'DHCP',
    'dhcpSummary': 'Assign a fixed IP address by computer-side MAC address',
    'accessDeviceFromAndroid': 'From Android to Device',
    'accessAndroidFromDevice': 'From Device to Android',
    'editIp': 'Edit IP',
    'editIpTitle': 'Edit IP',
    'ipAddress': 'IP Address',
    'ipAddressHint': 'e.g. 192.168.42.2',
    'invalidIpAddress': 'Please enter a valid IPv4 address',
    'editMac': 'Edit MAC',
    'editMacTitle': 'Edit MAC Address',
    'macAddress': 'MAC Address',
    'macAddressHint': 'e.g. 02:42:AC:11:00:02',
    'invalidMacAddress':
        'Please enter a valid MAC address (e.g. 02:42:AC:11:00:02)',
    'trafficProxy': 'Traffic Proxy',
    'trafficProxyDesc': 'Route traffic through Android system proxy',
    'hostAddress': 'Host address',
    'dnsForwarding': 'DNS forwarding',
    'dnsSummary': 'Use Android upstream network',
    'hostConnection': 'HOST CONNECTION',
    'noHost': 'No USB host connected',
    'clashTunnel': 'Use Clash tunnel',
    'clashTunnelDesc':
        'Route Windows TCP, UDP and DNS traffic transparently through Clash',
    'clashTunnelWarning':
        'If Clash is stopped, the connected device may lose Internet access. Turn off NCM first or restart Clash.',
    'clashUnavailable': 'No running Clash VPN was detected',
    'networkSharingActive': 'Internet sharing is active',
    'networkInterface': 'NCM interface',
    'networkSubnet': 'Host subnet',
    'networkGateway': 'Phone-side IP',
    'networkEgress': 'Network egress',
    'ncmGatewayIp': 'Phone-side IP',
    'dhcpLeaseStart': 'DHCP pool start',
    'dhcpLeaseEnd': 'DHCP pool end',
    'ipAddressSettings': 'IP Address Settings',
    'phoneIpAddress': 'Phone-side IP',
    'computerIpAddress': 'Computer-side IP',
    'dhcpFixedLease': 'Fixed assignment',
    'dhcpDisabledManual': 'Off (configure computer manually)',
    'dhcpFixedLeaseDesc': 'Assign the computer-side IP by its NCM MAC address',
    'computerDhcpIpDesc':
        'DHCP will always assign this address to this computer',
    'computerStaticIpDesc':
        'Set this address manually on the computer NCM adapter',
  },
};
