package com.pureread.pureread

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale

/**
 * Zero-plugin MethodChannel handler (`com.pureread.app/update`) exposing runtime
 * version/ABI metadata, external HTTPS links, unknown-sources settings, and
 * scoped FileProvider APK installation on Android.
 */
class AppUpdateChannelHandler(
    context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        private const val UPDATE_CHANNEL = "com.pureread.app/update"
        private const val APK_MIME_TYPE = "application/vnd.android.package-archive"
    }

    private val appContext: Context = context.applicationContext
    private val methodChannel = MethodChannel(messenger, UPDATE_CHANNEL).apply {
        setMethodCallHandler(this@AppUpdateChannelHandler)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getRuntimeInfo" -> handleGetRuntimeInfo(result)
            "openExternalUrl" -> {
                val url = call.argument<String>("url").orEmpty()
                result.success(handleOpenExternalUrl(url))
            }
            "openUnknownSourcesSettings" -> result.success(handleOpenUnknownSourcesSettings())
            "installAndroidApk" -> {
                val apkPath = call.argument<String>("apkPath").orEmpty()
                result.success(handleInstallAndroidApk(apkPath))
            }
            "revealFileInExplorer" -> result.success(false)
            "launchWindowsUpdater" -> result.success(
                mapOf(
                    "outcome" to "unsupported",
                    "message" to "Windows updater is not supported on Android.",
                ),
            )
            "requestAppExit" -> result.success(null)
            else -> result.notImplemented()
        }
    }

    private fun handleGetRuntimeInfo(result: MethodChannel.Result) {
        try {
            val packageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.packageManager.getPackageInfo(
                    appContext.packageName,
                    PackageManager.PackageInfoFlags.of(0L),
                )
            } else {
                @Suppress("DEPRECATION")
                appContext.packageManager.getPackageInfo(appContext.packageName, 0)
            }

            val rawVersion = packageInfo.versionName?.takeIf { it.isNotBlank() } ?: "0.7.0"
            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                packageInfo.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                packageInfo.versionCode.toLong()
            }
            val canInstall = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                appContext.packageManager.canRequestPackageInstalls()
            } else {
                true
            }
            val abis = Build.SUPPORTED_ABIS?.toList().orEmpty()

            result.success(
                mapOf(
                    "rawVersion" to rawVersion,
                    "versionName" to rawVersion,
                    "versionCode" to versionCode,
                    "platform" to "android",
                    "supportedAbis" to abis,
                    "canRequestPackageInstalls" to canInstall,
                ),
            )
        } catch (e: Exception) {
            result.error("RUNTIME_INFO_ERROR", e.message, null)
        }
    }

    private fun handleOpenExternalUrl(rawUrl: String): Boolean {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return false
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return false
        if (!"https".equals(uri.scheme, ignoreCase = true) || uri.host.isNullOrBlank()) {
            return false
        }
        return try {
            val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun handleOpenUnknownSourcesSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return true
        }
        return try {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${appContext.packageName}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun handleInstallAndroidApk(apkPath: String): Map<String, String> {
        val trimmed = apkPath.trim()
        if (trimmed.isEmpty()) {
            return mapOf(
                "outcome" to "failed",
                "message" to "APK 文件路径为空",
            )
        }

        val apkFile = try {
            File(trimmed).canonicalFile
        } catch (e: Exception) {
            return mapOf(
                "outcome" to "failed",
                "message" to "无效的 APK 路径：${e.message}",
            )
        }

        val allowedRoot = try {
            File(appContext.cacheDir, "cache/updates").canonicalFile
        } catch (e: Exception) {
            return mapOf(
                "outcome" to "failed",
                "message" to "无法解析更新缓存目录：${e.message}",
            )
        }

        val allowedPrefix = allowedRoot.path.let { path ->
            if (path.endsWith(File.separator)) path else path + File.separator
        }
        if (!apkFile.path.startsWith(allowedPrefix)) {
            return mapOf(
                "outcome" to "failed",
                "message" to "安全检查拦截：仅允许安装更新缓存目录中的 APK",
            )
        }
        if (!apkFile.exists() || !apkFile.isFile || !apkFile.name.lowercase(Locale.ROOT).endsWith(".apk")) {
            return mapOf(
                "outcome" to "failed",
                "message" to "待安装的 APK 文件不存在或格式无效",
            )
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !appContext.packageManager.canRequestPackageInstalls()
        ) {
            handleOpenUnknownSourcesSettings()
            return mapOf(
                "outcome" to "permissionRequired",
                "message" to "请在系统设置中允许 PureRead 安装未知应用后返回继续安装",
            )
        }

        return try {
            val authority = "${appContext.packageName}.fileprovider"
            val contentUri = FileProvider.getUriForFile(appContext, authority, apkFile)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, APK_MIME_TYPE)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            appContext.startActivity(intent)
            mapOf(
                "outcome" to "launched",
                "message" to "已拉起系统安装器",
            )
        } catch (e: Exception) {
            mapOf(
                "outcome" to "failed",
                "message" to "拉起系统安装器失败：${e.message}",
            )
        }
    }

    fun dispose() {
        methodChannel.setMethodCallHandler(null)
    }
}
