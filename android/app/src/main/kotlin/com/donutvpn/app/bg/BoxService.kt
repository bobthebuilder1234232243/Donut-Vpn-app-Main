package com.donutvpn.app.bg

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.MutableLiveData
import com.donutvpn.app.Application
import com.donutvpn.app.R
import com.donutvpn.app.Settings
import com.donutvpn.app.constant.Action
import com.donutvpn.app.constant.Alert
import com.donutvpn.app.constant.Status
import com.donutvpn.core.mobile.SetupOptions

import go.Seq
import com.donutvpn.core.libbox.Libbox
import com.donutvpn.core.mobile.Mobile


import com.donutvpn.core.libbox.CommandServer
import com.donutvpn.core.libbox.CommandServerHandler
import com.donutvpn.core.libbox.Notification
import com.donutvpn.core.libbox.PlatformInterface
import com.donutvpn.core.libbox.SystemProxyStatus
import com.donutvpn.app.BuildConfig
import com.donutvpn.app.MainActivity
import com.donutvpn.app.constant.Bugs
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import java.io.File

class BoxService(
        private val service: Service,
        private val platformInterface: PlatformInterface
)  {

    companion object {
        private const val TAG = "A/BoxService"

        /** How long the Go core gets to release its session before teardown moves on. */
        private const val CORE_CLOSE_TIMEOUT_MS = 4_000L

        /** Time the OS needs to release the tun interface after its fd is closed. */
        private const val TEARDOWN_SETTLE_MS = 500L

        private var initializeOnce = false
        private lateinit var workingDir: File
        private fun initialize() {
            System.setProperty("GODEBUG", "efence=1,stacktraceback=2");
            System.setProperty("GOGC", "off");
            if (initializeOnce) return
            val baseDir = Application.application.filesDir

            baseDir.mkdirs()
            workingDir = Application.application.getExternalFilesDir(null) ?: return
            workingDir.mkdirs()
            val tempDir = Application.application.cacheDir
            tempDir.mkdirs()
            Log.d(TAG, "base dir: ${baseDir.path}")
            Log.d(TAG, "working dir: ${workingDir.path}")
            Log.d(TAG, "temp dir: ${tempDir.path}")

//
            //Mobile.setup(baseDir.path, workingDir.path, tempDir.path,  2L ,"127.0.0.1:{Setting}","",false,this)
//            Libbox.setup(baseDir.path, workingDir.path, tempDir.path, false)

//            Libbox.setup(SetupOptions().also {
//                it.basePath = baseDir.path
//                it.workingPath = workingDir.path
//                it.tempPath = tempDir.path
//                it.fixAndroidStack = Bugs.fixAndroidStack
//
//            })
            Libbox.redirectStderr(File(Settings.workingDir, "stderr.log").path)
            initializeOnce = true
            return
        }

        fun start() {
            val intent = runBlocking {
                withContext(Dispatchers.IO) {
                    Intent(Application.application, Settings.serviceClass())
                }
            }
            ContextCompat.startForegroundService(Application.application, intent)
        }

        fun stop() {
            Application.application.sendBroadcast(
                    Intent(Action.SERVICE_CLOSE).setPackage(
                            Application.application.packageName
                    )
            )
        }


    }

    var fileDescriptor: ParcelFileDescriptor? = null

    /** True when no session owns the tunnel; the VpnService may then be released. */
    val isStopped: Boolean get() = status.value == Status.Stopped

    private val status = MutableLiveData(Status.Stopped)
    /** Teardown in flight: a start must wait for it before touching the tunnel. */
    private var stopJob: Job? = null
    private var startJob: Job? = null
    /** A start arrived while a stop was unwinding, so do not stopSelf() under it. */
    private var startRequested = false
    private val binder = ServiceBinder(status)
    private val notification = ServiceNotification(status, service)
//    private var boxService: BoxService? = null
    private var commandServer: CommandServer? = null
    private var receiverRegistered = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Action.SERVICE_CLOSE -> {
                    stopService()
                }

                PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        serviceUpdateIdleMode()
                    }
                }
            }
        }
    }
    


    private var activeProfileName = ""
    private suspend fun startService() {
        try {
            status.postValue(Status.Starting)
            Log.d(TAG, "starting service")
            withContext(Dispatchers.Main) {
                notification.show(activeProfileName, R.string.status_starting)
            }

            val selectedConfigPath = Settings.activeConfigPath
            if (selectedConfigPath.isBlank()) {
                stopAndAlert(Alert.EmptyConfiguration)
                return
            }

            activeProfileName = Settings.activeProfileName

            withContext(Dispatchers.Main) {
                notification.show(activeProfileName, R.string.status_starting)
                binder.broadcast {
                    it.onServiceResetLogs(listOf())
                }
            }

            DefaultNetworkMonitor.start()
            Libbox.setMemoryLimit(!Settings.disableMemoryLimit)
            val newService = try {
                Mobile.setup(
                    SetupOptions().also {
                        it.basePath = Settings.baseDir
                        it.workingDir = Settings.workingDir
                        it.tempDir = Settings.tempDir
                        it.fixAndroidStack = com.donutvpn.app.bg.Bugs.fixAndroidStack
                        it.mode=4L//mode.toLong()
                        it.listen= "127.0.0.1:${Settings.grpcServiceModePort}"
                        it.secret=""
                        it.debug = Settings.debugMode
                    },platformInterface)


//                Libbox.newService(content,platformInterface)

            } catch (e: Exception) {
                stopAndAlert(Alert.CreateService, e.message)
                return
            }
            status.postValue(Status.Started)

            if (Settings.startCoreAfterStartingService){
                Mobile.start("","")
                }
//            if (delayStart) {
//                delay(1000L)
//            }

//            newService.start()
//            boxService = newService
//            commandServer?.setService(boxService)


            withContext(Dispatchers.Main) {
                notification.show(activeProfileName, R.string.status_started)
            }
            notification.start()
        } catch (e: Exception) {
            stopAndAlert(Alert.StartService, e.message)
            return
        }
    }

    fun serviceReload() {
        runBlocking {
            serviceReload0()
        }
    }

    suspend fun serviceReload0() {
        notification.close()
        status.postValue(Status.Starting)

        // Closes both the session fd and the descriptor tracked by VPNService, so
        // the restarted core establishes a fresh interface.
        closeTunnel()
        
//        boxService?.apply {
//            runCatching {
//                close()
//            }.onFailure {
//                writeLog("service: error when closing: $it")
//            }
//            Seq.destroyRef(refnum)
//        }
        Mobile.stop()
//        boxService = null
        // The interface must be released before the core re-establishes it.
        delay(TEARDOWN_SETTLE_MS)

            startService()
        
    }

    fun getSystemProxyStatus(): SystemProxyStatus {
        val status = SystemProxyStatus()
        if (service is VPNService) {
            status.available = service.systemProxyAvailable
            status.enabled = service.systemProxyEnabled
        }
        return status
    }

    fun setSystemProxyEnabled(isEnabled: Boolean) {
        serviceReload()
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun serviceUpdateIdleMode() {
        if (Application.powerManager.isDeviceIdleMode) {
//            boxService?.pause()
            //Mobile.pause()
        } else {
            Mobile.wake()
//            boxService?.wake()
        }
    }

    private fun stopService() {
        // Never return early on status == Stopped: a failed start leaves the
        // status Stopped while the VpnService (tun fd) and the Go core are still
        // alive, and skipping the teardown is what made reconnects fail.
        if (stopJob?.isActive == true) return
        status.value = Status.Stopping

        // One fail-safe block: a throw before stopSelf() used to leave the status
        // stuck on Stopping. onStartCommand then dropped every later connect, so
        // the tun fd, the core on 17079 and this instance all stayed alive and
        // the UI kept reporting createService.
        stopJob = GlobalScope.launch(Dispatchers.IO) {
            val teardownStartedAt = System.currentTimeMillis()
            Log.d(TAG, "teardown started, status: ${status.value}")
            try {
                if (receiverRegistered) {
                    runCatching { service.unregisterReceiver(receiver) }
                    receiverRegistered = false
                }
                runCatching { notification.close() }
                teardownSession()
            } catch (t: Throwable) {
                Log.e(TAG, "service teardown failed", t)
            } finally {
                withContext(Dispatchers.Main) {
                    status.value = Status.Stopped
                    stopServiceInstance()
                }
                runCatching { notification.close() }
                Log.d(TAG, "Teardown complete, status: ${status.value}")
                Log.d(TAG, "teardown took ${System.currentTimeMillis() - teardownStartedAt}ms")
            }
        }
    }

    /**
     * Releases everything the session owns: the tun fd (closing it is what frees
     * the OS tunnel interface), the Go core and its gRPC server on 17079.
     */
    private suspend fun teardownSession() {
        // Close the tun fd first: the descriptor, not the status flag, is what
        // keeps the old OS tunnel alive and blocks the next establish().
        closeTunnel()
        DefaultNetworkMonitor.stop()
        Settings.startedByUser = false
        stopCore()
        // establish() on an interface the OS has not finished tearing down fails,
        // and the core reports that as `createService` on the next connect.
        delay(TEARDOWN_SETTLE_MS)
        Log.d(TAG, "tun released, core closed, settled ${TEARDOWN_SETTLE_MS}ms")
    }

    /** Closes the tun fd held by this session; VpnService releases the interface. */
    private fun closeTunnel() {
        fileDescriptor = null
        (service as? VPNService)?.closeTunnel()
    }

    /** Stops the Go core. A throw must never abort the teardown (it did before). */
    private suspend fun stopCore() {
        val startedAt = System.currentTimeMillis()
        // Mobile.close(4L) is a blocking Go call: on the main thread it could ANR,
        // and if it never returns the old core keeps 17079 bound and every later
        // Mobile.setup fails with `createService`. Run it on its own thread so the
        // teardown can time it out and still reach stopSelf().
        val worker = Thread({
            runCatching { Mobile.close(4L) }
                .onFailure { Log.w(TAG, "Mobile.close failed", it) }
        }, "donut-core-close")
        worker.isDaemon = true
        worker.start()
        withContext(Dispatchers.IO) {
            worker.join(CORE_CLOSE_TIMEOUT_MS)
        }
        if (worker.isAlive) {
            Log.e(TAG, "Mobile.close(4L) did not return within ${CORE_CLOSE_TIMEOUT_MS}ms; abandoning it so teardown can finish")
        } else {
            Log.d(TAG, "Mobile.close(4L) returned in ${System.currentTimeMillis() - startedAt}ms")
        }
    }

    /** Stops the Android service, keeping the ProxyService mode working too. */
    private fun stopServiceInstance() {
        // A start that arrived while this stop was unwinding already owns the
        // service (onStartCommand joins the stop first): destroying it here would
        // make that start establish on a dead VpnService and fail createService.
        if (startRequested) {
            startRequested = false
            return
        }
        if (service is VPNService) service.releaseTunnel() else service.stopSelf()
    }

    private suspend fun stopAndAlert(type: Alert, message: String? = null) {
        Settings.startedByUser = false
        // The failure can happen after establish(): release the tunnel and the
        // core, otherwise every later connect dies with CREATE_SERVICE.
        closeTunnel()
        stopCore()
        // A failed start may already have established the tun: same settle time,
        // otherwise the retry hits the interface the OS is still releasing.
        delay(TEARDOWN_SETTLE_MS)
        withContext(Dispatchers.Main) {
            if (receiverRegistered) {
                service.unregisterReceiver(receiver)
                receiverRegistered = false
            }
            notification.close()
            binder.broadcast { callback ->
                callback.onServiceAlert(type.ordinal, message)
            }
            status.value = Status.Stopped
            Log.d(TAG, "Teardown complete, status: ${status.value} (alert: $type)")
        }
    }

    @OptIn(DelicateCoroutinesApi::class)
    @Suppress("SameReturnValue")
    internal fun onStartCommand(): Int {
        // A live session already owns the tunnel.
        if (status.value == Status.Starting || status.value == Status.Started) {
            return Service.START_NOT_STICKY
        }
        if (startJob?.isActive == true) return Service.START_NOT_STICKY
        // The previous session may still be releasing the tun fd and the core on
        // 17079. Flag this start so that teardown does not stopSelf() under it.
        if (status.value == Status.Stopping) startRequested = true
        status.value = Status.Starting

        if (!receiverRegistered) {
            ContextCompat.registerReceiver(service, receiver, IntentFilter().apply {
                addAction(Action.SERVICE_CLOSE)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
                }
            }, ContextCompat.RECEIVER_NOT_EXPORTED)
            receiverRegistered = true
        }

        startJob = GlobalScope.launch(Dispatchers.IO) {
            // Starting on top of a core whose gRPC server is still bound makes
            // Mobile.setup return early ("grpcServer already started"): the new
            // session never binds 17079 and the UI reports createService.
            stopJob?.join()
            startRequested = false
            try {
                Settings.startedByUser = true
                initialize()
                startService()
            } catch (t: Throwable) {
                // Never stay on Starting: onStartCommand would drop every later
                // connect and cleanup() could not release the wedged instance.
                Log.e(TAG, "starting the service failed", t)
                stopAndAlert(Alert.StartService, t.message)
            }
        }
        return Service.START_NOT_STICKY
    }

    fun onBind(intent: Intent): IBinder {
        return binder
    }

    fun onDestroy() {
        binder.close()
        // The OS can destroy the service without a stop broadcast: an fd left
        // behind would block the next establish() with CREATE_SERVICE.
        closeTunnel()
        // A session that was still live here never ran the stop path, so the Go
        // core would keep port 17079 open and break the next connect.
        if (status.value != Status.Stopped) {
            status.value = Status.Stopped
            GlobalScope.launch(Dispatchers.IO) {
                runCatching { Mobile.close(4L) }
                    .onFailure { Log.w(TAG, "Mobile.close failed on destroy", it) }
            }
        }
    }

    fun onRevoke() {
        stopService()
    }

    internal fun sendNotification(notification: Notification) {
        return
        val builder =
            NotificationCompat.Builder(service, notification.identifier).setShowWhen(false)
                .setContentTitle(notification.title).setContentText(notification.body)
                .setOnlyAlertOnce(true).setSmallIcon(R.drawable.ic_launcher_foreground)
                .setCategory(NotificationCompat.CATEGORY_EVENT)
                .setPriority(NotificationCompat.PRIORITY_HIGH).setAutoCancel(true)
        if (!notification.subtitle.isNullOrBlank()) {
            builder.setContentInfo(notification.subtitle)
        }
        if (!notification.openURL.isNullOrBlank()) {
            builder.setContentIntent(
                PendingIntent.getActivity(
                    service,
                    0,
                    Intent(
                        service,
                        MainActivity::class.java,
                    ).apply {
                        setAction(Action.SERVICE).setData(Uri.parse(notification.openURL))
                        setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    },
                    ServiceNotification.flags,
                ),
            )
        }
        GlobalScope.launch(Dispatchers.Main) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Application.notification.createNotificationChannel(
                    NotificationChannel(
                        notification.identifier,
                        notification.typeName,
                        NotificationManager.IMPORTANCE_HIGH,
                    ),
                )
            }
            Application.notification.notify(notification.typeID, builder.build())
        }
    }

     fun writeDebugMessage(message: String?) {
        Log.d("BoxService", message!!)
        binder.broadcast {
            it.onServiceWriteLog(message)
        }
    }

}