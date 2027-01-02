package com.fqapp.fqapp

import android.annotation.SuppressLint
import android.app.Dialog
import android.graphics.Bitmap
import android.graphics.Color
import android.net.http.SslError
import android.os.Build
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.HttpAuthHandler
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.net.URI

/** A human-operated official page. It has no JavaScript bridge, DOM extraction,
 * cookie export, credential collection, success detection or SMS retry action. */
class MusicSecurityVerificationPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private var activityBinding: ActivityPluginBinding? = null
    private var pending: MethodChannel.Result? = null
    private var dialog: Dialog? = null
    private var browser: WebView? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "fqapp/music_security_verification")
        channel.setMethodCallHandler(this)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) { activityBinding = binding }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)
    override fun onDetachedFromActivityForConfigChanges() { finish(); activityBinding = null }
    override fun onDetachedFromActivity() = onDetachedFromActivityForConfigChanges()
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        finish()
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> {
                val url = call.argument<String>("url").orEmpty()
                if (!MusicSecurityVerificationPolicy.allowsNavigation(url)) {
                    result.error("INVALID_URL", "安全验证地址无效", null)
                    return
                }
                if (pending != null) {
                    result.error("BUSY", "安全验证页已经打开", null)
                    return
                }
                if (activityBinding?.activity == null) {
                    result.error("NO_ACTIVITY", "应用窗口不可用", null)
                    return
                }
                pending = result
                try {
                    show(url, call.argument<Boolean>("dark") == true, call.argument<Boolean>("eink") == true)
                } catch (_: Exception) {
                    finish("UNAVAILABLE", "应用内安全验证页不可用")
                }
            }
            "cancel" -> { finish(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    @Suppress("DEPRECATION")
    private fun show(url: String, preferredDark: Boolean, eink: Boolean) {
        val activity = activityBinding!!.activity
        fun dp(value: Int) = (value * activity.resources.displayMetrics.density).toInt()
        val dark = preferredDark && !eink
        val canvas = Color.parseColor(if (dark) "#151517" else "#FFFFFF")
        val ink = Color.parseColor(if (dark) "#F5F1EB" else "#000000")
        val muted = Color.parseColor(if (eink) "#000000" else if (dark) "#C7C3BE" else "#555555")
        val layout = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(canvas)
            fitsSystemWindows = true
        }
        val toolbar = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), dp(4), dp(4), dp(4))
        }
        fun button(label: String, action: () -> Unit) = Button(activity).apply {
            text = label
            isAllCaps = false
            setTextColor(ink)
            setBackgroundColor(Color.TRANSPARENT)
            minWidth = dp(48)
            minimumHeight = dp(48)
            textSize = 14f
            setOnClickListener { action() }
        }
        fun back() {
            val web = browser
            if (web?.canGoBack() == true) web.goBack() else finish()
        }
        toolbar.addView(button("返回", ::back))
        toolbar.addView(TextView(activity).apply {
            text = "QQ 音乐安全验证"
            textSize = 17f
            setTextColor(ink)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        toolbar.addView(button("关闭") { finish() })
        layout.addView(toolbar)
        val host = TextView(activity).apply {
            text = URI(url).host
            textSize = 12f
            setTextColor(muted)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.MIDDLE
            setPadding(dp(16), 0, dp(16), dp(6))
        }
        layout.addView(host)
        val hint = TextView(activity).apply {
            text = "请自行完成官方验证。关闭后请主动重新获取验证码，应用不会自动判定验证成功。"
            textSize = 12f
            setTextColor(muted)
            setPadding(dp(16), 0, dp(16), dp(8))
            maxLines = 4
        }
        layout.addView(hint)
        val progress = ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal).apply {
            isIndeterminate = false
            visibility = if (eink) View.GONE else View.VISIBLE
        }
        layout.addView(progress, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(2)))
        val web = WebView(activity).apply {
            setBackgroundColor(Color.WHITE)
            contentDescription = "QQ 音乐官方安全验证"
            settings.apply {
                // The provider's interactive puzzle requires JavaScript. No
                // addJavascriptInterface/evaluateJavascript hooks are installed.
                javaScriptEnabled = true
                domStorageEnabled = true
                databaseEnabled = false
                allowFileAccess = false
                allowContentAccess = false
                allowFileAccessFromFileURLs = false
                allowUniversalAccessFromFileURLs = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                javaScriptCanOpenWindowsAutomatically = false
                setSupportMultipleWindows(false)
                mediaPlaybackRequiresUserGesture = true
                cacheMode = WebSettings.LOAD_NO_CACHE
                useWideViewPort = true
                loadWithOverviewMode = true
                setSupportZoom(true)
                builtInZoomControls = true
                displayZoomControls = false
                if (Build.VERSION.SDK_INT >= 26) safeBrowsingEnabled = true
            }
            removeJavascriptInterface("searchBoxJavaBridge_")
            removeJavascriptInterface("accessibility")
            removeJavascriptInterface("accessibilityTraversal")
            CookieManager.getInstance().setAcceptThirdPartyCookies(this, false)
            setDownloadListener { _, _, _, _, _ -> hint.text = "安全验证页不允许下载文件。" }
            webChromeClient = object : WebChromeClient() {
                override fun onProgressChanged(view: WebView, value: Int) {
                    progress.progress = value
                    progress.visibility = if (eink || value >= 100) View.GONE else View.VISIBLE
                }
                override fun onPermissionRequest(request: PermissionRequest) { request.deny() }
                override fun onGeolocationPermissionsShowPrompt(origin: String?, callback: GeolocationPermissions.Callback) {
                    callback.invoke(origin, false, false)
                }
                override fun onShowFileChooser(view: WebView, callback: ValueCallback<Array<android.net.Uri>>, params: FileChooserParams): Boolean {
                    callback.onReceiveValue(null)
                    hint.text = "安全验证页不允许访问本机文件。"
                    return true
                }
            }
            webViewClient = object : WebViewClient() {
                private fun block(target: String): Boolean {
                    if (MusicSecurityVerificationPolicy.allowsNavigation(target)) return false
                    hint.text = "已阻止非官方安全页面或外部应用跳转。"
                    return true
                }
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                    if (request.isForMainFrame) block(request.url.toString())
                    else !MusicSecurityVerificationPolicy.allowsResource(request.url.toString())
                @Deprecated("Used by older Android WebView implementations")
                override fun shouldOverrideUrlLoading(view: WebView, target: String): Boolean = block(target)
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                    val allowed = if (request.isForMainFrame) {
                        MusicSecurityVerificationPolicy.allowsNavigation(request.url.toString())
                    } else {
                        MusicSecurityVerificationPolicy.allowsResource(request.url.toString())
                    }
                    return if (allowed) null else WebResourceResponse(
                        "text/plain", "UTF-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)),
                    )
                }
                override fun onPageStarted(view: WebView, target: String?, favicon: Bitmap?) {
                    if (target == null || !MusicSecurityVerificationPolicy.allowsNavigation(target)) {
                        view.stopLoading()
                        hint.text = "已阻止非官方安全页面或外部应用跳转。"
                        return
                    }
                    host.text = URI(target).host
                    if (!eink) progress.visibility = View.VISIBLE
                }
                override fun onPageFinished(view: WebView, target: String?) {
                    progress.visibility = View.GONE
                    // The official site may keep its own verification session.
                    // Cookies never cross this channel or enter app credentials.
                    CookieManager.getInstance().flush()
                }
                override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
                    handler.cancel()
                    progress.visibility = View.GONE
                    hint.text = "官方页面安全连接失败，请关闭后重试或切换登录方式。"
                }
                override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String?, realm: String?) {
                    handler.cancel()
                }
                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame) {
                        progress.visibility = View.GONE
                        hint.text = "官方验证页加载失败，可刷新重试或关闭后切换登录方式。"
                    }
                }
                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    finish("UNAVAILABLE", "系统网页组件已停止")
                    return true
                }
            }
        }
        browser = web
        layout.addView(web, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        layout.addView(button("刷新官方验证页") { web.reload() })
        dialog = object : Dialog(activity, if (dark) android.R.style.Theme_Material_NoActionBar else android.R.style.Theme_Material_Light_NoActionBar) {
            @Deprecated("Dialog back handling")
            override fun onBackPressed() { back() }
        }.apply {
            setContentView(layout)
            setOnCancelListener { finish() }
            setOnDismissListener { if (pending != null) finish() }
            show()
            window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        web.loadUrl(url)
    }

    private fun finish(code: String? = null, message: String? = null) {
        val result = pending
        pending = null
        val oldDialog = dialog
        val oldBrowser = browser
        dialog = null
        browser = null
        oldDialog?.dismiss()
        oldBrowser?.apply {
            stopLoading()
            (parent as? ViewGroup)?.removeView(this)
            webChromeClient = WebChromeClient()
            webViewClient = WebViewClient()
            clearHistory()
            removeAllViews()
            destroy()
        }
        if (code == null) result?.success(null) else result?.error(code, message, null)
    }
}
