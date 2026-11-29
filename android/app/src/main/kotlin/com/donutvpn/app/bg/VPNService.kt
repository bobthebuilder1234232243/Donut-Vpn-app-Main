package com.donutvpn.app.bg
import android.util.Log

import com.donutvpn.app.Settings
import android.content.Intent
import android.content.pm.PackageManager.NameNotFoundException
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.donutvpn.core.libbox.Notification
import com.donutvpn.app.constant.PerAppProxyMode
import com.donutvpn.app.ktx.toIpPrefix
import com.donutvpn.core.libbox.TunOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext

class VPNService : VpnService(), PlatformInterfaceWrapper {

    companion object {
        private const val TAG = "A/VPNService"

        // Android allows a single VPN tunnel per app. A descriptor left open by a
        // previous session makes the next Builder.establish() fail, and the core
        // then reports `createService`. Track the instance and its tunnel so every
        // start begins from a clean state.
        @Volatile
        private var instance: VPNService? = null

        @Volatile
        private var tunnelDescriptor: ParcelFileDescriptor? = null

        private fun closeTunnelDescriptor() {
            val descriptor = tunnelDescriptor
            tunnelDescriptor = null
            if (descriptor != null) {
                runCatching { descriptor.close() }
                    .onFailure { Log.w(TAG, "closing tun descriptor failed", it) }
                Log.d(TAG, "tun descriptor closed")
            }
        }

        /**
         * Releases a tunnel orphaned by a finished or failed session. A live
         * session (service not stopped) is left untouched so a background VPN
         * keeps running. Safe to call repeatedly and from any thread; call it
         * from the Activity's onPause/onDestroy to avoid leaked tunnels.
         */
        fun cleanup() {
            val vpn = instance
            if (vpn == null) {
                closeTunnelDescriptor()
                return
            }
            if (!vpn.service.isStopped) return
            vpn.releaseTunnel()
        }
    }

    private val service = BoxService(this, this)

    override fun onCreate() {
        super.onCreate()
        // A new instance must never inherit a descriptor from a previous one.
        closeTunnelDescriptor()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // A stopped instance can be reused while a client is still bound: always
        // point the static owner at the session that is about to run.
        instance = this
        return service.onStartCommand()
    }

    override fun onBind(intent: Intent): IBinder {
        val binder = super.onBind(intent)
        if (binder != null) {
            return binder
        }
        return service.onBind(intent)
    }

    override fun onDestroy() {
        closeTunnel()
        if (instance === this) instance = null
        service.onDestroy()
        super.onDestroy()
    }

    override fun onRevoke() {
        runBlocking {
            withContext(Dispatchers.Main) {
                service.onRevoke()
            }
        }
        // The OS already revoked the tunnel: drop the descriptor and the instance
        // reference so the next connect can establish a fresh interface.
        releaseTunnel()
    }

    /** Closes the tun fd, which is what actually releases the OS tunnel interface. */
    fun closeTunnel() {
        closeTunnelDescriptor()
        service.fileDescriptor = null
        systemProxyAvailable = false
        systemProxyEnabled = false
    }

    /** Closes the tunnel, stops this service and clears the static reference. */
    fun releaseTunnel() {
        closeTunnel()
        if (instance === this) instance = null
        Log.d(TAG, "releasing tunnel and calling stopSelf()")
        stopSelf()
    }

    override fun cancelNotification(identifier: String, typeID: Int) {
    }

    override fun autoDetectInterfaceControl(fd: Int) {
        try {
            protect(fd)
        } catch (t: Throwable) {
            Log.e(TAG, "protect($fd) failed", t)
        }
    }

    var systemProxyAvailable = false
    var systemProxyEnabled = false
    fun addIncludePackage(builder: Builder, packageName: String) {
        if (packageName == this.packageName) { 
            Log.d("VpnService","Cannot include myself: $packageName")
            return
        }
        try {     
            Log.d("VpnService","Including $packageName")
            builder.addAllowedApplication(packageName)
        } catch (e: NameNotFoundException) {
        }
    }

    fun addExcludePackage(builder: Builder, packageName: String) {
        try {     
            Log.d("VpnService","Excluding $packageName")
            builder.addDisallowedApplication(packageName)
        } catch (e: NameNotFoundException) {
        }
    }

    override fun openTun(options: TunOptions): Int =
        try {
            createTun(options)
        } catch (t: Throwable) {
            Log.e(TAG, "openTun failed, returning -1", t)
            // Never leave a half-open interface behind after a failed start.
            closeTunnel()
            -1
        }

    private fun createTun(options: TunOptions): Int {
        // Establishing on top of a descriptor from a previous session fails, and
        // that failure surfaces in the core as `createService`.
        closeTunnel()

        // Consent must be granted before the service starts (MainActivity does
        // that). A non-null Intent here means no consent yet and no UI can be
        // shown from a service, so fail the start instead of calling establish().
        var permissionIntent: Intent? = null
        for (i in 0 until 20) {
            permissionIntent = prepare(this)
            if (permissionIntent == null) break
            Log.w(TAG, "android: missing vpn permission")
            Thread.sleep(50)
        }
        if (permissionIntent != null) {
            error("android: missing vpn permission")
        }
//        service.fileDescriptor?.close()

        val builder = Builder()
            .setSession("donutvpn")
            .setMtu(options.mtu)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setMetered(false)
        }

        val inet4Address = options.inet4Address
        while (inet4Address.hasNext()) {
            val address = inet4Address.next()
            builder.addAddress(address.address(), address.prefix())
        }

        val inet6Address = options.inet6Address
        while (inet6Address.hasNext()) {
            val address = inet6Address.next()
            builder.addAddress(address.address(), address.prefix())
        }

        if (options.autoRoute) {
            val dnsServers = options.dnsServerAddress
            while (dnsServers.hasNext()) {
                builder.addDnsServer(dnsServers.next())
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val inet4RouteAddress = options.inet4RouteAddress
                if (inet4RouteAddress.hasNext()) {
                    while (inet4RouteAddress.hasNext()) {
                        builder.addRoute(inet4RouteAddress.next().toIpPrefix())
                    }
                } else {
                    builder.addRoute("0.0.0.0", 0)
                }

                val inet6RouteAddress = options.inet6RouteAddress
                if (inet6RouteAddress.hasNext()) {
                    while (inet6RouteAddress.hasNext()) {
                        builder.addRoute(inet6RouteAddress.next().toIpPrefix())
                    }
                } else {
                    builder.addRoute("::", 0)
                }

                val inet4RouteExcludeAddress = options.inet4RouteExcludeAddress
                while (inet4RouteExcludeAddress.hasNext()) {
                    builder.excludeRoute(inet4RouteExcludeAddress.next().toIpPrefix())
                }

                val inet6RouteExcludeAddress = options.inet6RouteExcludeAddress
                while (inet6RouteExcludeAddress.hasNext()) {
                    builder.excludeRoute(inet6RouteExcludeAddress.next().toIpPrefix())
                }
            } else {
                val inet4RouteAddress = options.inet4RouteRange
                if (inet4RouteAddress.hasNext()) {
                    while (inet4RouteAddress.hasNext()) {
                        val address = inet4RouteAddress.next()
                        builder.addRoute(address.address(), address.prefix())
                    }
                }

                val inet6RouteAddress = options.inet6RouteRange
                if (inet6RouteAddress.hasNext()) {
                    while (inet6RouteAddress.hasNext()) {
                        val address = inet6RouteAddress.next()
                        builder.addRoute(address.address(), address.prefix())
                    }
                }
            }

            if (Settings.perAppProxyEnabled) {
                val appList = Settings.perAppProxyList
                if (Settings.perAppProxyMode == PerAppProxyMode.INCLUDE) {
                    appList.forEach {
                        addIncludePackage(builder,it)
                    }
//                    addIncludePackage(builder,packageName)
                } else {
                    appList.forEach {
                        addExcludePackage(builder,it)
                    }
                    addExcludePackage(builder,packageName)
                }
            } else {
                val includePackage = options.includePackage
                if (includePackage.hasNext()) {
                    while (includePackage.hasNext()) {
                        addIncludePackage(builder,includePackage.next())
                    }
                    //                    addIncludePackage(builder,packageName)
                }else {
                    val excludePackage = options.excludePackage
                    if (excludePackage.hasNext()) {
                        while (excludePackage.hasNext()) {
                            addExcludePackage(builder, excludePackage.next())
                        }
                    }

                    addExcludePackage(builder, packageName)
                }
                
            }
        }

        if (options.isHTTPProxyEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            systemProxyAvailable = true
            systemProxyEnabled = Settings.systemProxyEnabled
            if (systemProxyEnabled) builder.setHttpProxy(
                ProxyInfo.buildDirectProxy(
                    options.httpProxyServer, options.httpProxyServerPort
                )
            )
        } else {
            systemProxyAvailable = false
            systemProxyEnabled = false
        }

        val pfd = builder.establish() ?: error("android: the application is not prepared or is revoked")
        // Keep the descriptor so stop/cleanup can always release the interface.
        tunnelDescriptor = pfd
        service.fileDescriptor = pfd
        Log.d(TAG, "tunnel established, mtu: ${options.mtu}, fd: ${pfd.fd}")
        return pfd.fd
    }

//    override fun writeLog(message: String) = service.writeLog(message)

    override fun sendNotification(notification: Notification) {
//        service.sendNotification(notification)
    }
}