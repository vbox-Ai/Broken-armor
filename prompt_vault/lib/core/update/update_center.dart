import 'package:flutter/foundation.dart' show ChangeNotifier, visibleForTesting;

import 'update_models.dart';

/// 更新状态单例：启动自动检查与设置页「检查更新」的结果都写在这里。
///
/// * [available] 非空 → 首页浮出「发现新版本」小悬浮窗、设置页「检查更新」行红色高亮；
/// * 两次检查结果一致（同 tag）不重复通知，避免浮窗反复重建。
class UpdateCenter extends ChangeNotifier {
  UpdateCenter();

  static final UpdateCenter instance = UpdateCenter();

  UpdateInfo? _available;
  bool _checking = false;

  /// 仓库里比当前安装版本更新的那个 release；没有则为 null。
  UpdateInfo? get available => _available;

  bool get hasUpdate => _available != null;

  bool get checking => _checking;

  set checking(bool value) {
    if (_checking == value) return;
    _checking = value;
    notifyListeners();
  }

  void setAvailable(UpdateInfo info) {
    final UpdateInfo? old = _available;
    if (old != null && old.tag == info.tag) return;
    _available = info;
    notifyListeners();
  }

  void clear() {
    if (_available == null) return;
    _available = null;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _available = null;
    _checking = false;
  }
}
