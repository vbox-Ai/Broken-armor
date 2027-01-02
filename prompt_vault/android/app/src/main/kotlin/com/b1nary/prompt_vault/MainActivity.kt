package com.b1nary.prompt_vault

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
        private const val EXPORT_CHANNEL = "prompt_vault/export"
        private const val REQ_EXPORT = 47121
    }

    private var pendingExportPath: String? = null
    private var pendingExportResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "install") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path") ?: ""
                result.success(installApk(path))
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

    private fun installApk(path: String): Boolean {
        if (path.isEmpty()) return false
        val file = File(path)
        if (!file.exists()) return false
        // Android 8+: installing an unknown-source APK needs the user's permission;
        // if it is not granted yet, open the settings page and return false this time.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            val settings = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName")
            )
            startActivity(settings)
            return false
        }
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }
}
