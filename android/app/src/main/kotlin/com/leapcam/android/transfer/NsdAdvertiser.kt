package com.leapcam.android.transfer

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.net.Inet4Address
import java.net.NetworkInterface

object LanNetworkUtils {
    /**
     * 查找当前局域网 IPv4 地址（优先 Wi-Fi wlan 接口，忽略回环与虚拟网卡）。
     */
    fun detectLocalIpv4(): String? {
        val interfaces = runCatching { NetworkInterface.getNetworkInterfaces()?.toList() }
            .getOrNull()
            .orEmpty()
            .filter { it.isUp && !it.isLoopback }
            .sortedByDescending { if (it.name.startsWith("wlan") || it.name.startsWith("en")) 1 else 0 }

        for (iface in interfaces) {
            val addr = iface.inetAddresses.toList()
                .filterIsInstance<Inet4Address>()
                .firstOrNull { !it.isLoopbackAddress && it.isSiteLocalAddress }
            if (addr != null) return addr.hostAddress
        }
        return null
    }
}

/**
 * 通过 Android 原生 NsdManager 广播 _sportcamera._tcp. 服务，与桌面端 mdns-sd 直接互通。
 */
class NsdAdvertiser(context: Context) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private var registrationListener: NsdManager.RegistrationListener? = null

    fun register(serviceName: String, port: Int, deviceId: String) {
        unregister()
        val manager = nsdManager ?: return
        val info = NsdServiceInfo().apply {
            this.serviceName = serviceName
            this.serviceType = "_sportcamera._tcp."
            this.port = port
            setAttribute("apiVersion", "2")
            setAttribute("platform", "android")
            setAttribute("deviceId", deviceId)
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) = Unit
            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) = Unit
            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
        }
        registrationListener = listener
        runCatching {
            manager.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
        }
    }

    fun unregister() {
        val listener = registrationListener ?: return
        registrationListener = null
        runCatching {
            nsdManager?.unregisterService(listener)
        }
    }
}
