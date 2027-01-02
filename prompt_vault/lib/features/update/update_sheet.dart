import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_version.dart';
import '../../core/motion/haptics.dart';
import '../../core/motion/spring.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/update/installer.dart';
import '../../core/update/package_share.dart';
import '../../core/update/update_models.dart';
import '../../core/update/update_prefs.dart';
import '../../core/update/update_service.dart';
import '../../core/util/design_scale.dart';
import '../../glass/glass_chip.dart';
import '../../glass/sheet_scaffold.dart';

/// 打开「发现新版本」弹层（需求 #11）：一进来就测 5 条线路。
Future<void> showUpdateSheet(
  BuildContext context,
  UpdateInfo info, {
  SharedPreferences? prefs,
}) {
  Haptics.instance.confirm();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (BuildContext ctx) => UpdateSheet(info: info, prefs: prefs),
  );
}

class UpdateSheet extends StatefulWidget {
  const UpdateSheet({super.key, required this.info, this.prefs});

  final UpdateInfo info;

  /// 由 `UpdateGate` 传入，用于记住「稍后再说」。测试可不传。
  final SharedPreferences? prefs;

  @override
  State<UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<UpdateSheet> with WidgetsBindingObserver {
  final UpdateService _service = UpdateService();

  List<RouteProbe> _probes = const <RouteProbe>[];
  bool _probing = true;
  int _picked = 0;
  DownloadProgress? _progress;
  StreamSubscription<DownloadProgress>? _sub;
  bool _installing = false;

  /// 临时目录里上次没下完的同版本字节数：>0 时主键显示「继续下载（已 X）」。
  int _resumeBytes = 0;

  /// 刚被系统「安装未知应用」授权页弹走：回到前台且已授权就自动继续安装。
  bool _awaitingPermission = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_checkPartial());
    unawaited(_probe());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final StreamSubscription<DownloadProgress>? sub = _sub;
    if (sub != null) unawaited(sub.cancel());
    super.dispose();
  }

  /// 看临时目录里有没有上次没下完的同版本安装包。
  Future<void> _checkPartial() async {
    final int have = await _service.partialBytes(widget.info);
    if (!mounted) return;
    if (have == _resumeBytes) return;
    setState(() => _resumeBytes = have);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_awaitingPermission) return;
    unawaited(_retryAfterPermission());
  }

  /// 用户从「安装未知应用」设置页返回：已授权就把刚才的安装自动接着做完，不用再点一次。
  Future<void> _retryAfterPermission() async {
    final DownloadProgress? p = _progress;
    if (p == null || !p.done) {
      _awaitingPermission = false;
      return;
    }
    final bool can = await ApkInstaller.canInstall();
    if (!mounted || !can) return;
    _awaitingPermission = false;
    await _install(p);
  }

  Future<void> _probe() async {
    final List<RouteProbe> probes = await _service.probeRoutes(widget.info.apkUrl);
    if (!mounted) return;
    setState(() {
      _probes = probes;
      _probing = false;
      _picked = 0;
    });
  }

  /// 当前选中线路；列表已按「成功 → 时延升序」排好，0 号就是最快的。
  RouteProbe? get _route {
    if (_probes.isEmpty) return null;
    final int last = _probes.length - 1;
    final int index = _picked < 0 ? 0 : (_picked > last ? last : _picked);
    return _probes[index];
  }

  bool get _downloading {
    final DownloadProgress? p = _progress;
    return p != null && !p.done && !p.failed;
  }

  bool get _canStart {
    final DownloadProgress? p = _progress;
    if (_installing || _downloading) return false;
    // 已下完：主键只负责安装 / 打开下载页，不再受线路状态影响
    if (p != null && p.done) return true;
    final RouteProbe? route = _route;
    return route != null && route.ok;
  }

  String get _primaryLabel {
    final DownloadProgress? p = _progress;
    if (_installing) return '正在唤起安装…';
    if (p != null && p.failed) return _resumeBytes > 0 ? '继续下载' : '重试';
    if (p != null && p.done) return ApkInstaller.supported ? '安装' : '前往下载页';
    if (_downloading) {
      final double? value = p?.value;
      return value == null ? '下载中…' : '下载中 ${(value * 100).round()}%';
    }
    if (_probing) return '测速中…';
    if (!ApkInstaller.supported && widget.info.apkUrl.isEmpty) return '前往下载页';
    if (_route == null || !(_route?.ok ?? false)) return '暂无可用线路';
    if (_resumeBytes > 0) return '继续下载（已 ${formatBytes(_resumeBytes)}）';
    return ApkInstaller.supported ? '下载并安装' : '下载安装包';
  }

  void _start() {
    final RouteProbe? route = _route;
    if (route == null || !route.ok || _sub != null) return;
    Haptics.instance.tap();
    setState(() {
      _progress = DownloadProgress(
        received: 0,
        total: widget.info.apkBytes,
        rate: 0,
        label: route.shortLabel,
      );
    });
    final StreamSubscription<DownloadProgress> sub =
        _service.download(widget.info, route).listen(
      (DownloadProgress p) {
        if (!mounted) return;
        setState(() {
          _progress = p;
          if (p.done) _resumeBytes = 0;
          // 失败 / 完成都是流的最后一张快照：立刻放开 _sub，否则「重试 / 继续下载」会被挡住
          if (p.done || p.failed) _sub = null;
        });
        if (p.done) unawaited(_onDownloaded(p));
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _progress = DownloadProgress.failed('下载失败：$error', label: route.shortLabel);
          _sub = null;
        });
        unawaited(_checkPartial());
      },
      onDone: () {
        if (!mounted) return;
        setState(() => _sub = null);
        // 流收尾（sink 已 close）后再读一次磁盘，界面才能显示「继续下载（已 X）」
        unawaited(_checkPartial());
      },
    );
    _sub = sub;
  }

  /// 主键：已下完 → 安装 / 打开下载页；否则开始（或继续）下载。
  void _primaryAction() {
    final DownloadProgress? p = _progress;
    if (p != null && p.done) {
      if (ApkInstaller.supported) {
        unawaited(_install(p));
      } else {
        unawaited(_openRelease());
      }
      return;
    }
    _start();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 5),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _onDownloaded(DownloadProgress p) async {
    Haptics.instance.confirm();
    final String path = p.filePath;
    if (path.isEmpty) {
      _toast('下载完成但没拿到文件路径，请重试');
      return;
    }
    if (!ApkInstaller.supported) {
      // iOS / 桌面：下完直接把安装包交给系统分享面板（AirDrop / 存到「文件」/ 发出去）
      final bool shared = await PackageShare.shareFile(
        path,
        mime: 'application/octet-stream',
        title: '分享安装包',
      );
      if (!mounted) return;
      if (!shared) _toast('下载完成：$path');
      return;
    }
    await _install(p);
  }

  /// Android 直装。缺「安装未知应用」权限时原生会跳到授权页，回前台已授权就自动重试；
  /// 其它失败（没安装器 / 文件不在 / 原生异常）自动退回系统分享面板。
  Future<void> _install(DownloadProgress p) async {
    if (_installing) return;
    setState(() => _installing = true);
    final InstallOutcome outcome = await ApkInstaller.installDetailed(p.filePath);
    if (!mounted) return;
    setState(() => _installing = false);
    if (outcome == InstallOutcome.ok) {
      _awaitingPermission = false;
      Navigator.of(context).maybePop();
      return;
    }
    if (outcome == InstallOutcome.needPermission) {
      _awaitingPermission = true;
      _toast('请在系统设置里打开「允许安装未知应用」，返回后会自动继续安装');
      return;
    }
    final bool shared = await PackageShare.shareFile(p.filePath);
    if (!mounted) return;
    String why = '无法唤起系统安装器';
    if (outcome == InstallOutcome.missing) why = '安装包文件不存在';
    if (outcome == InstallOutcome.unsupported) why = '当前平台不支持直装';
    _toast(shared ? '$why，已打开系统分享' : '$why（包在 ${p.filePath}）');
  }

  /// 手动分享已下载的安装包（进度块出现后底栏左键变成「分享安装包」）。
  Future<void> _share() async {
    final DownloadProgress? p = _progress;
    if (p == null || !p.done) return;
    final bool shared = await PackageShare.shareFile(p.filePath);
    if (!mounted) return;
    if (!shared) _toast('未能打开系统分享（包在 ${p.filePath}）');
  }

  Future<void> _openRelease() async {
    final String url =
        widget.info.releaseUrl.isNotEmpty ? widget.info.releaseUrl : kReleasePageUrl;
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // 没有可用浏览器时保持弹层不动
    }
  }

  Future<void> _skip() async {
    final SharedPreferences? prefs = widget.prefs;
    if (prefs != null) {
      await prefs.setString(UpdatePrefs.skippedTag, widget.info.tag);
    }
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final DownloadProgress? progress = _progress;
    final String notes = plainReleaseNotes(widget.info.notes);

    return DraggableScrollableSheet(
      initialChildSize: 0.78,
      minChildSize: 0.55,
      maxChildSize: 0.95,
      expand: false,
      builder: (BuildContext ctx, ScrollController scroll) => SheetScaffold(
        title: '发现新版本',
        subtitle: '$appVersionLabel → ${widget.info.label}',
        controller: scroll,
        footer: Row(
          children: <Widget>[
            Expanded(
              flex: 2,
              child: GlassPillButton(
                label: progress != null && progress.done ? '分享安装包' : '稍后再说',
                height: 56 * s,
                onTap: progress != null && progress.done ? _share : _skip,
              ),
            ),
            SizedBox(width: 12 * s),
            Expanded(
              flex: 3,
              child: FilledMintButton(
                label: _primaryLabel,
                height: 56 * s,
                icon: Icons.download_rounded,
                onTap: _canStart ? _primaryAction : null,
              ),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _infoCard(t, s),
            if (notes.isNotEmpty) ...<Widget>[
              SizedBox(height: 18 * s),
              Text('更新说明', style: AppType.tracked('更新说明', 15 * s, t.dim, 1.4 * s)),
              SizedBox(height: 8 * s),
              Text(
                notes,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: AppType.note(s, t.dim),
              ),
            ],
            SizedBox(height: 20 * s),
            Row(
              children: <Widget>[
                Text('下载线路', style: AppType.tracked('下载线路', 15 * s, t.dim, 1.4 * s)),
                const Spacer(),
                Text(
                  _probing ? '测速中…' : '${_probes.where((RouteProbe p) => p.ok).length}/5 可用',
                  style: AppType.note(s, t.dim2),
                ),
              ],
            ),
            SizedBox(height: 10 * s),
            for (int i = 0; i < _probes.length; i++)
              Padding(
                padding: EdgeInsetsDirectional.only(bottom: 8 * s),
                child: _RouteRow(
                  probe: _probes[i],
                  selected: i == _picked,
                  fastest: i == 0 && _probes[i].ok,
                  onTap: _probes[i].ok
                      ? () {
                          Haptics.instance.select();
                          setState(() => _picked = i);
                        }
                      : null,
                ),
              ),
            if (_probing) _probingRows(t, s),
            if (progress != null) ...<Widget>[
              SizedBox(height: 14 * s),
              _progressBlock(progress, t, s),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoCard(AppTokens t, double s) {
    return Container(
      padding: EdgeInsetsDirectional.fromSTEB(18 * s, 14 * s, 18 * s, 14 * s),
      decoration: BoxDecoration(
        color: t.glassTint,
        borderRadius: BorderRadius.circular(R.tile * s),
        border: Border.all(color: t.line.withValues(alpha: 0.45)),
      ),
      child: Column(
        children: <Widget>[
          _InfoLine(label: '当前版本', value: appVersionLabel, t: t, s: s),
          SizedBox(height: 10 * s),
          _InfoLine(label: '最新版本', value: widget.info.label, t: t, s: s, accent: t.mint),
          SizedBox(height: 10 * s),
          _InfoLine(
            label: '安装包',
            value: widget.info.sizeText.isEmpty ? '大小未知' : widget.info.sizeText,
            t: t,
            s: s,
          ),
          SizedBox(height: 10 * s),
          _InfoLine(
            label: '平台',
            value: ApkInstaller.supported ? 'Android · 下载后直接安装 / 分享' : 'iOS / 桌面 · 下载后系统分享',
            t: t,
            s: s,
          ),
        ],
      ),
    );
  }

  Widget _probingRows(AppTokens t, double s) {
    return Column(
      children: <Widget>[
        for (int i = 0; i < 3; i++)
          Padding(
            padding: EdgeInsetsDirectional.only(bottom: 8 * s),
            child: Container(
              height: 56 * s,
              decoration: BoxDecoration(
                color: t.glassTint,
                borderRadius: BorderRadius.circular(R.tile * s),
                border: Border.all(color: t.line.withValues(alpha: 0.3)),
              ),
            ),
          ),
      ],
    );
  }

  Widget _progressBlock(DownloadProgress p, AppTokens t, double s) {
    final Color accent = p.failed ? t.rose : (p.done ? t.teal : t.mint);
    return Container(
      padding: EdgeInsetsDirectional.fromSTEB(16 * s, 14 * s, 16 * s, 14 * s),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(R.tile * s),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  p.failed ? '下载失败' : (p.done ? '下载完成' : '正在下载'),
                  style: AppType.cardTitle(s, accent),
                ),
              ),
              if (p.rateLine.isNotEmpty)
                Text(p.rateLine, style: AppType.monoSmall(s, t.dim)),
            ],
          ),
          SizedBox(height: 10 * s),
          ClipRRect(
            borderRadius: BorderRadius.circular(6 * s),
            child: LinearProgressIndicator(
              value: p.failed ? null : p.value,
              minHeight: 8 * s,
              backgroundColor: t.line.withValues(alpha: 0.32),
              valueColor: AlwaysStoppedAnimation<Color>(accent),
            ),
          ),
          SizedBox(height: 8 * s),
          Row(
            children: <Widget>[
              Text(p.sizeLine, style: AppType.monoSmall(s, t.dim2)),
              const Spacer(),
              if (p.label.isNotEmpty)
                Text('线路 ${p.label}', style: AppType.monoSmall(s, t.dim2)),
            ],
          ),
          if (p.failed) ...<Widget>[
            SizedBox(height: 6 * s),
            Text(p.error, style: AppType.note(s, t.rose)),
          ],
        ],
      ),
    );
  }
}

/// 版本信息的一行：左标签右值。
class _InfoLine extends StatelessWidget {
  const _InfoLine({
    required this.label,
    required this.value,
    required this.t,
    required this.s,
    this.accent,
  });

  final String label;
  final String value;
  final AppTokens t;
  final double s;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 92 * s,
          child: Text(label, style: AppType.note(s, t.dim2)),
        ),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppType.monoSmall(s, accent ?? t.ink)
                .copyWith(fontSize: 19 * kTypeBoost * s),
          ),
        ),
      ],
    );
  }
}

/// 一条线路：选中描 mint，最快那条带小徽章。
class _RouteRow extends StatelessWidget {
  const _RouteRow({
    required this.probe,
    required this.selected,
    required this.fastest,
    this.onTap,
  });

  final RouteProbe probe;
  final bool selected;
  final bool fastest;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final s = context.s;
    final Color edge = selected
        ? t.mint.withValues(alpha: 0.55)
        : t.line.withValues(alpha: probe.ok ? 0.45 : 0.25);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: Dur.capsule,
        curve: Curves2.tab,
        height: 56 * s,
        padding: EdgeInsetsDirectional.fromSTEB(14 * s, 0, 14 * s, 0),
        decoration: BoxDecoration(
          color: selected ? t.mint.withValues(alpha: 0.10) : t.glassTint,
          borderRadius: BorderRadius.circular(R.tile * s),
          border: Border.all(color: edge),
        ),
        child: Row(
          children: <Widget>[
            CheckDot(selected: selected, size: 22 * s),
            SizedBox(width: 12 * s),
            Expanded(
              child: Row(
                children: <Widget>[
                  Flexible(
                    child: Text(
                      probe.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.cardTitle(s, probe.ok ? t.ink : t.dim2),
                    ),
                  ),
                  if (fastest) ...<Widget>[
                    SizedBox(width: 8 * s),
                    Container(
                      padding: EdgeInsetsDirectional.symmetric(horizontal: 7 * s, vertical: 2 * s),
                      decoration: BoxDecoration(
                        color: t.mint.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '最快',
                        style: AppType.note(s, t.mint)
                            .copyWith(fontSize: 13 * kTypeBoost * s),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(width: 8 * s),
            Text(
              probe.latencyText,
              style: AppType.monoSmall(
                s,
                probe.ok ? (fastest ? t.mint : t.dim) : t.dim2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
