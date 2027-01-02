package com.b1nary.prompt_vault

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "prompt_vault/install"
        private const val SHARE_CHANNEL = "prompt_vault/share"
        private const val EXPORT_CHANNEL = "prompt_vault/export"
        private const val REQ_EXPORT = 47121
    }

    private var pendingExportPath: String? = null
    private var pendingExportResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "install" -> {
                        val path = call.argument<String>("path") ?: ""
                        result.success(installApk(path))
                    }
                    "canInstall" -> result.success(canInstallNow())
                    "settings" -> result.success(openInstallSettings())
                    else -> result.notImplemented()
                }
            }
        // v1.9.4: share the downloaded package via the system share sheet
        // (ACTION_SEND + FileProvider content:// + FLAG_GRANT_READ_URI_PERMISSION).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "shareFile") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path") ?: ""
                val mime = call.argument<String>("mime") ?: "application/vnd.android.package-archive"
                val title = call.argument<String>("title") ?: "分享安装包"
                result.success(shareFile(path, mime, title))
            }
        // v1.9.3: export a prompt as zip -> system "Save to folder" (SAF) picker.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EXPORT_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "saveFile") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path") ?: ""
                val name = call.argument<String>("name") ?: "prompt-vault-export.zip"
                if (path.isEmpty() || !File(path).exists()) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                // A previous picker still open: answer it so Flutter does not hang.
                pendingExportResult?.success(false)
                pendingExportPath = path
                pendingExportResult = result
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "application/zip"
                    putExtra(Intent.EXTRA_TITLE, name)
                }
                try {
                    startActivityForResult(intent, REQ_EXPORT)
                } catch (_: Exception) {
                    pendingExportPath = null
                    pendingExportResult = null
                    result.success(false)
                }
            }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_EXPORT) {
            val result = pendingExportResult
            val src = pendingExportPath
            pendingExportResult = null
            pendingExportPath = null
            val uri: Uri? = data?.data
            if (resultCode != RESULT_OK || uri == null || src == null) {
                result?.success(false)
                return
            }
            val ok = try {
                contentResolver.openOutputStream(uri)?.use { out ->
                    File(src).inputStream().use { input -> input.copyTo(out) }
                }
                true
            } catch (_: Exception) {
                false
            }
            result?.success(ok)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun canInstallNow(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        return try {
            packageManager.canRequestPackageInstalls()
        } catch (_: Exception) {
            false
        }
    }

    private fun openInstallSettings(): Boolean {
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 唤起系统安装器。返回原因码（不是布尔）：
     * "ok" 已弹安装界面；"permission" 缺「安装未知应用」权限（已跳到授权页）；
     * "missing" 文件不存在/为空；"error:<原因>" 其它异常。
     */
    private fun installApk(path: String): String {
        if (path.isEmpty()) return "missing"
        val file = File(path)
        if (!file.exists() || file.length() <= 0L) return "missing"
        // Android 8+: installing an unknown-source APK needs the user's permission;
        // if it is not granted yet, open the settings page and report "permission".
        if (!canInstallNow()) {
            openInstallSettings()
            return "permission"
        }
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                // ClipData carries the URI grant even on ROMs that ignore the flag alone.
                clipData = ClipData.newRawUri("apk", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            "ok"
        } catch (e: Exception) {
            "error:" + (e.message ?: e.javaClass.simpleName)
        }
    }

    /** 系统分享面板：把已下载的安装包发出去（微信/QQ/文件管理器/AirDrop 对应侧）。 */
    private fun shareFile(path: String, mime: String, title: String): Boolean {
        if (path.isEmpty()) return false
        val file = File(path)
        if (!file.exists() || file.length() <= 0L) return false
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri("package", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(send, title).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(chooser)
            true
        } catch (_: Exception) {
            false
        }
    }
}
