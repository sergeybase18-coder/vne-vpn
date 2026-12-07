package com.vne.vpn

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import vnecore.Vnecore
import java.security.KeyStore
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONArray
import org.json.JSONObject

class VnePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware, PluginRegistry.ActivityResultListener {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var activity: Activity? = null
    private var binding: ActivityPluginBinding? = null
    private val worker = Executors.newSingleThreadExecutor()
    // stop и status идут мимо очереди worker: «Отключиться» не ждёт долгий start.
    private val control = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: Pair<String, MethodChannel.Result>? = null
    override fun onAttachedToEngine(b: FlutterPlugin.FlutterPluginBinding) {
        context = b.applicationContext
        channel = MethodChannel(b.binaryMessenger, "vne/engine")
        channel.setMethodCallHandler(this)
    }
    private fun background(result: MethodChannel.Result, block: () -> Any?) = run(worker, result, block)
    private fun run(executor: java.util.concurrent.ExecutorService, result: MethodChannel.Result, block: () -> Any?) {
        executor.execute {
            try { val value = block(); main.post { result.success(value) } }
            catch (_: Exception) { main.post { result.error("VPN", "Операция VPN не выполнена", null) } }
        }
    }
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val payload = call.arguments as? String ?: "{}"
        when (call.method) {
            "start", "switchTo" -> {
                if (pending != null) { result.error("BUSY", "Ожидается разрешение VPN", null); return }
                val intent = VpnService.prepare(context)
                if (intent != null) {
                    val a = activity ?: run { result.error("ACTIVITY", "Откройте приложение", null); return }
                    pending = payload to result
                    a.startActivityForResult(intent, 3901)
                } else start(payload, result)
            }
            "stop" -> {
                pending?.second?.error("CANCELLED", "Подключение отменено", null); pending = null
                run(control, result) { VneVpnService.instance?.disconnect() ?: Vnecore.handle("stop", "{}") }
            }
            "status" -> run(control, result) { VneVpnService.instance?.statusJson() ?: Vnecore.handle("status", "{}") }
            "probe" -> background(result) { Vnecore.handle(call.method, payload) }
            // Страна мобильной сети (а не язык системы) — для режима «Авто».
            "country" -> {
                val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as? android.telephony.TelephonyManager
                val iso = (tm?.networkCountryIso ?: "").ifEmpty { tm?.simCountryIso ?: "" }.lowercase()
                result.success(if (iso.length == 2) iso else null)
            }
            "save" -> background(result) { save(payload); true }
            "load" -> background(result) { load() }
            // Отправка приглашения через стандартное меню Android «Поделиться».
            "share" -> {
                val a = activity ?: run { result.error("ACTIVITY", "Откройте приложение", null); return }
                val text = JSONObject(payload).optString("text")
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
                a.startActivity(Intent.createChooser(send, "Отправить приглашение"))
                result.success(null)
            }
            "vpnSettings" -> { activity?.startActivity(Intent(Settings.ACTION_VPN_SETTINGS)); result.success(null) }
            "apps" -> background(result) {
                val pm = context.packageManager
                val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                val apps = pm.queryIntentActivities(intent, 0).distinctBy { it.activityInfo.packageName }
                JSONArray(apps.filter { it.activityInfo.packageName != context.packageName }.map {
                    JSONObject().put("id", it.activityInfo.packageName).put("name", it.loadLabel(pm).toString())
                }).toString()
            }
            else -> result.notImplemented()
        }
    }
    private fun start(payload: String, result: MethodChannel.Result) {
        background(result) {
            if (VneVpnService.instance == null) {
                if (android.os.Build.VERSION.SDK_INT >= 26) context.startForegroundService(Intent(context, VneVpnService::class.java))
                else context.startService(Intent(context, VneVpnService::class.java))
                check(VneVpnService.ready.await(8, TimeUnit.SECONDS))
            }
            VneVpnService.instance!!.startTunnel(payload)
        }
    }
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != 3901) return false
        val p = pending; pending = null
        if (p != null) {
            if (resultCode == Activity.RESULT_OK) start(p.first, p.second)
            else p.second.error("DENIED", "Разрешение VPN отклонено", null)
        }
        return true
    }
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("vne-profiles", null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder("vne-profiles", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    private fun save(text: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val encrypted = cipher.iv + cipher.doFinal(text.toByteArray(Charsets.UTF_8))
        check(context.getSharedPreferences("vne", 0).edit().putString("profiles", Base64.encodeToString(encrypted, Base64.NO_WRAP)).commit())
    }
    private fun load(): String? {
        val text = context.getSharedPreferences("vne", 0).getString("profiles", null) ?: return null
        val bytes = Base64.decode(text, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes.copyOfRange(0, 12))) }
        return String(cipher.doFinal(bytes.copyOfRange(12, bytes.size)), Charsets.UTF_8)
    }
    override fun onAttachedToActivity(b: ActivityPluginBinding) { binding = b; activity = b.activity; b.addActivityResultListener(this) }
    override fun onDetachedFromActivityForConfigChanges() { onDetachedFromActivity() }
    override fun onReattachedToActivityForConfigChanges(b: ActivityPluginBinding) { onAttachedToActivity(b) }
    override fun onDetachedFromActivity() { binding?.removeActivityResultListener(this); binding = null; activity = null }
    override fun onDetachedFromEngine(b: FlutterPlugin.FlutterPluginBinding) { channel.setMethodCallHandler(null) }
}
