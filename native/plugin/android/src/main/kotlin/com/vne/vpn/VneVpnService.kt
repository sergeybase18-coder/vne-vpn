package com.vne.vpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import org.json.JSONObject
import vnecore.Vnecore
import vnecore.Protector
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.Executors

class VneVpnService : VpnService() {
    private var tunnel: ParcelFileDescriptor? = null
    // true — интерфейс создан системой (Always-on / перезапуск) без ядра:
    // трафик заблокирован, исключения приложений не применены.
    @Volatile var blockingOnly = false
        private set
    private val notices = Executors.newSingleThreadScheduledExecutor()
    private var lastNotice = ""
    companion object {
        @Volatile var instance: VneVpnService? = null
        @Volatile var ready = CountDownLatch(1)
    }
    override fun onCreate() {
        super.onCreate()
        instance = this
        Vnecore.setProtector(object : Protector {
            override fun protect(fd: Long): Boolean = this@VneVpnService.protect(fd.toInt())
        })
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel("vne-vpn", "VPN VNE", NotificationManager.IMPORTANCE_LOW))
        startForeground(39, notification("Подготовка VPN"))
        notices.scheduleAtFixedRate({
            try {
                val state = JSONObject(statusJson())
                val text = when (state.optString("status")) {
                    "running" -> "Защищённое соединение установлено"
                    "starting", "switching" -> "Подключение. Защита трафика включена."
                    "failed" -> if (state.optBoolean("killSwitch")) "Нет связи с сервером. Трафик заблокирован." else "Защита не подтверждена. Откройте VNE."
                    "blocked" -> "Трафик заблокирован VNE. Откройте приложение."
                    else -> "Ожидание подключения"
                }
                if (text != lastNotice) { lastNotice = text; manager.notify(39, notification(text)) }
            } catch (_: Exception) { }
        }, 1, 3, TimeUnit.SECONDS)
        ready.countDown()
    }
    private fun notification(text: String): Notification {
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "vne-vpn") else Notification.Builder(this)
        return builder.setContentTitle("VNE VPN").setContentText(text)
            .setSmallIcon(android.R.drawable.ic_lock_lock).setOngoing(true).build()
    }
    private fun buildTunnel(args: JSONObject): ParcelFileDescriptor? {
        val builder = Builder().setSession("VNE").setMtu(1280)
            .addAddress("172.29.0.2", 30).addAddress("fd39:766e::2", 126)
            .addRoute("0.0.0.0", 0).addRoute("::", 0)
            .addDnsServer("1.1.1.1").addDnsServer("1.0.0.1")
        // All apps are captured unless the owner explicitly excluded them.
        // VNE itself uses protect(fd), never addDisallowedApplication(VNE).
        val excluded = args.optJSONArray("excludedApps")
        if (excluded != null) for (i in 0 until excluded.length()) {
            val pkg = excluded.getString(i)
            // Список российских приложений (D-028) содержит и не установленные пакеты.
            if (pkg != packageName) try { builder.addDisallowedApplication(pkg) } catch (_: Exception) { }
        }
        // setMetered(false) не вызываем: на мобильной сети VPN должен оставаться лимитным.
        return builder.establish()
    }
    /** Статус ядра; если есть только системный блокирующий интерфейс — честно «blocked». */
    fun statusJson(): String {
        val raw = Vnecore.handle("status", "{}")
        if (!blockingOnly) return raw
        return JSONObject(raw).put("status", "failed").put("killSwitch", true)
            .put("blocked", true).put("error", "Трафик заблокирован VNE").toString()
    }
    @Synchronized fun startTunnel(payload: String): String {
        val args = JSONObject(payload)
        if (blockingOnly) {
            // Пересобрать интерфейс с полной конфигурацией (исключения приложений, DNS).
            // Новый establish() заменяет старый без окна без защиты; старый закрываем после.
            val old = tunnel; tunnel = null; blockingOnly = false
            val fresh = buildTunnel(args)
            old?.close()
            tunnel = fresh ?: return "{\"ok\":false,\"error\":\"Нет разрешения на VPN\"}"
        }
        if (tunnel == null) {
            tunnel = buildTunnel(args) ?: return "{\"ok\":false,\"error\":\"Нет разрешения на VPN\"}"
        }
        args.put("tunFd", tunnel!!.fd)
        // Keep the OS descriptor even after a failed handshake or protocol change.
        return Vnecore.handle("start", args.toString())
    }
    // Без @Synchronized: команда stop должна прервать идущий startTunnel
    // (ядро отменяет текущую проверку), а не ждать его завершения.
    fun disconnect(): String {
        val response = Vnecore.handle("stop", "{}")
        synchronized(this) { tunnel?.close(); tunnel = null; blockingOnly = false }
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        return response
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Always-on restarts first create a blocking interface, then the owner
        // can reconnect from the UI; there is never a fake connected status.
        if ((intent == null || intent.action == "android.net.VpnService") && tunnel == null) {
            tunnel = Builder().setSession("VNE • защита").setMtu(1280)
                .addAddress("172.29.0.2", 30).addAddress("fd39:766e::2", 126)
                .addRoute("0.0.0.0", 0).addRoute("::", 0).addDnsServer("1.1.1.1").establish()
            blockingOnly = tunnel != null
        }
        return START_STICKY
    }
    override fun onRevoke() { disconnect(); super.onRevoke() }
    override fun onDestroy() {
        notices.shutdownNow()
        Vnecore.handle("stop", "{}")
        tunnel?.close(); tunnel = null
        instance = null; ready = CountDownLatch(1)
        super.onDestroy()
    }
}
