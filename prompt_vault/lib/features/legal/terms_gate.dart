import 'dart:io' show Platform, exit;

import 'package:flutter/services.dart' show SystemNavigator;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/motion/haptics.dart';
import '../../core/motion/spring.dart';
import '../../core/theme/tokens.dart';
import '../../core/theme/typography.dart';
import '../../core/util/design_scale.dart';
import '../../glass/sheet_scaffold.dart' show AuroraBackdrop;

/// 当前使用规范版本：以后规范有大改就 +1，已同意的用户升级后会被重新征询一次。
const int kTermsVersion = 1;

/// 落盘键：已同意的规范版本号（`SharedPreferences.getInt`）。
const String kTermsPrefsKey = 'prompt_vault.terms.acceptedVersion';

/// 首次安装（或规范升版）后的全屏「使用规范与免责声明」。
///
/// 盖在 MaterialApp 的 Navigator 之上：接受前无法点按、返回键也退不掉；
/// 点「同意」写入本机并放行；点「拒绝」直接退出（Android 回桌面 / 其余平台结束进程）。
class TermsGate extends StatefulWidget {
  const TermsGate({
    super.key,
    required this.prefs,
    required this.onAccepted,
    this.onReject,
  });

  final SharedPreferences prefs;

  /// 点「同意」并写盘成功后回调（由 App 收起这层）。
  final VoidCallback onAccepted;

  /// 测试注入用：非空时点「拒绝」只调它，不真退出进程。
  final VoidCallback? onReject;

  @override
  State<TermsGate> createState() => _TermsGateState();
}

class _TermsGateState extends State<TermsGate> {
  bool _busy = false;

  /// 一屏压缩版条款（正文与线上规范一致）。
  static const List<(String, String)> _clauses = <(String, String)>[
    ('性质', '本软件是提示词的本地整理与检索工具，不提供 AI 模型服务。'),
    (
      '内容来源',
      '语料来自公开 GitHub 仓库及开发者整理的文件，版权归原作者，本软件仅收录、索引与展示，'
          '不对其准确性、时效性作保证；原作者可通过仓库 Issue 申请下架。',
    ),
    (
      '使用责任',
      '你应遵守所在地法律法规及所用 AI 平台的服务协议；提示词仅代表原作者观点，'
          '是否使用及后果由你自行判断承担；不得用于违法或侵权用途。',
    ),
    (
      '翻译',
      '翻译会把文本发送到你启用的翻译通道（Google / MyMemory / 百度翻译开放平台）；'
          '百度 APP ID 与密钥仅存本机；译文仅供参考，第三方服务可用性与额度由服务商决定。',
    ),
    (
      '联网与更新',
      '软件会访问 GitHub 检查更新、同步语料；安装包来自本软件发布页，安装须经你本人在系统内确认。',
    ),
    (
      '隐私',
      '无账号体系，不收集、不上传个人身份信息；收藏、缓存、设置仅存本机，卸载或清数据后丢失。',
    ),
    (
      '免责',
      '本软件按「现状」提供，不对使用或无法使用造成的直接、间接损失承担赔偿责任（法律另有规定除外）。',
    ),
    (
      '更新',
      '规范可能随版本调整，重大变更会在新版本首次启动时重新提示，继续使用即视为接受。',
    ),
  ];

  Future<void> _accept() async {
    if (_busy) return;
    setState(() => _busy = true);
    Haptics.instance.confirm();
    await widget.prefs.setInt(kTermsPrefsKey, kTermsVersion);
    if (!mounted) return;
    widget.onAccepted();
  }

  void _reject() {
    if (_busy) return;
    Haptics.instance.tap();
    final VoidCallback? custom = widget.onReject;
    if (custom != null) {
      custom();
      return;
    }
    // 拒绝即退出：不写同意标记，下次进来仍会看到这份规范。
    if (Platform.isAndroid) {
      SystemNavigator.pop();
    } else {
      exit(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppTokens t = context.tokens;
    final double s = context.s;
    final Color roseDeep = Color.lerp(t.rose, t.bg, 0.28) ?? t.rose;

    return Material(
      color: t.bg,
      child: AuroraBackdrop(
        seed: 23,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(26 * s, 22 * s, 26 * s, 0),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 46 * s,
                      height: 46 * s,
                      decoration: BoxDecoration(
                        color: t.mint.withValues(alpha: t.isDark ? 0.16 : 0.12),
                        borderRadius: BorderRadius.circular(14 * s),
                        border: Border.all(color: t.mint.withValues(alpha: 0.45)),
                      ),
                      child: Icon(Icons.description_rounded, size: 24 * s, color: t.mint),
                    ),
                    SizedBox(width: 14 * s),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text('使用规范与免责声明', style: AppType.h2(s, t.ink)),
                          SizedBox(height: 4 * s),
                          Text(
                            'Prompt Vault · 提示词保险库 · v$kTermsVersion',
                            style: AppType.note(s, t.dim2),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: 16 * s),
              Expanded(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  padding: EdgeInsetsDirectional.fromSTEB(26 * s, 0, 26 * s, 8 * s),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text('使用 Prompt Vault 前请阅读并同意：', style: AppType.note(s, t.dim)),
                      SizedBox(height: 12 * s),
                      for (int i = 0; i < _clauses.length; i++)
                        Padding(
                          padding: EdgeInsetsDirectional.only(bottom: 10 * s),
                          child: Container(
                            padding: EdgeInsetsDirectional.fromSTEB(16 * s, 13 * s, 16 * s, 13 * s),
                            decoration: BoxDecoration(
                              color: t.glassTint,
                              borderRadius: BorderRadius.circular(R.tile * s),
                              border: Border.all(color: t.line.withValues(alpha: 0.4)),
                            ),
                            child: Text.rich(
                              TextSpan(
                                children: <InlineSpan>[
                                  TextSpan(
                                    text: '${i + 1}. ${_clauses[i].$1}：',
                                    style: TextStyle(fontWeight: FontWeight.w700, color: t.ink),
                                  ),
                                  TextSpan(text: _clauses[i].$2),
                                ],
                              ),
                              style: AppType.note(s, t.inkSoft).copyWith(height: 1.55),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(26 * s, 6 * s, 26 * s, 14 * s),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      '点击「拒绝」将退出且无法使用；点击「同意」表示你已阅读、理解并同意全部内容。',
                      textAlign: TextAlign.center,
                      style: AppType.note(s, t.dim2),
                    ),
                    SizedBox(height: 14 * s),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: _TermsButton(
                            label: '拒绝',
                            colors: <Color>[t.rose, roseDeep],
                            labelColor: Colors.white,
                            glow: t.rose,
                            onTap: _busy ? null : _reject,
                          ),
                        ),
                        SizedBox(width: 12 * s),
                        Expanded(
                          child: _TermsButton(
                            label: '同意',
                            colors: <Color>[t.mint, t.mintDeep],
                            labelColor: t.isDark ? t.bg : Colors.white,
                            glow: t.mint,
                            onTap: _busy ? null : _accept,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 规范弹窗的胶囊键：拒绝 = 玫瑰红高亮，同意 = 薄荷绿高亮（与全站主键同款渐变 + 光晕）。
class _TermsButton extends StatelessWidget {
  const _TermsButton({
    required this.label,
    required this.colors,
    required this.labelColor,
    required this.glow,
    required this.onTap,
  });

  final String label;
  final List<Color> colors;
  final Color labelColor;
  final Color glow;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final double s = context.s;
    return SizedBox(
      height: 58 * s,
      child: Pressable(
        onTap: onTap,
        haptic: HapticRole.none,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(29 * s),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: glow.withValues(alpha: 0.36),
                blurRadius: 22,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Text(
            label,
            style: AppType.tag(s, labelColor).copyWith(
              fontSize: 20 * s,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}
