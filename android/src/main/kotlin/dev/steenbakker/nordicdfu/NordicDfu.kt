package dev.steenbakker.nordicdfu

import android.app.ActivityManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import no.nordicsemi.android.dfu.DfuBaseService
import no.nordicsemi.android.dfu.DfuBaseService.NOTIFICATION_ID
import no.nordicsemi.android.dfu.DfuProgressListener
import no.nordicsemi.android.dfu.DfuProgressListenerAdapter
import no.nordicsemi.android.dfu.DfuServiceInitiator
import no.nordicsemi.android.dfu.DfuServiceListenerHelper
import java.util.Locale

/**
 * Core Nordic DFU logic handler
 * Manages DFU processes independently of Flutter
 *
 * A device rebooting into its bootloader commonly advertises with its address incremented by one,
 * and the DFU library reports callbacks with the address of the phase currently connected. Device
 * identity is therefore carried by the listener instance rather than the address argument: each DFU
 * gets a [ScopedDfuProgressListener] bound to the address it was started with. Bootloaders using
 * some other address are picked up by [fallbackListener].
 */
class NordicDfu(private val context: Context, private val callback: DfuCallback) {

    private val activeDfuMap: MutableMap<String, DfuProcess> = mutableMapOf()
    private var hasCreatedNotification = false

    /** Per-DFU listeners, keyed by original address, kept so they can be unregistered again. */
    private val scopedListeners: MutableMap<String, DfuProgressListener> = mutableMapOf()

    /** Bootloader address -> original address, learned at runtime by [fallbackListener]. */
    private val addressAliases: MutableMap<String, String> = mutableMapOf()

    /**
     * Every address form of recently finished processes, so late events are not re-attributed,
     * mapped to the original address it belonged to.
     */
    private val recentlyFinished: MutableMap<String, String> = LinkedHashMap()

    private var fallbackListenerRegistered = false

    private var runningServices: Set<String> = emptySet()
    private var runningServicesCheckedAt = 0L

    /** Unknown addresses already logged as dropped, so progress events don't flood the log. */
    private val loggedDrops: MutableSet<String> = mutableSetOf()

    companion object {
        private const val TAG = "[NordicDfu]"

        /** Bounds [recentlyFinished] to roughly one entry per parallel DFU slot. */
        private const val RECENTLY_FINISHED_LIMIT = 32

        /** How long the running services may be reused for while resolving unknown addresses. */
        private const val RUNNING_SERVICES_MAX_AGE_MS = 1000L

        /**
         * Addresses of DFUs started by any instance in this process whose last event no listener
         * has seen yet. A DFU service outlives the engine that started it, and its final event can
         * arrive after a new engine already started a DFU of its own.
         */
        private val startedAddresses: MutableSet<String> = mutableSetOf()

        /** DFUs started in this process, by any instance, so a resent abort can tell if it is stale. */
        private var dfuStarts = 0L

        private val DFU_SERVICE_CLASSES = arrayListOf(
            DfuService::class.java,
            DfuService2::class.java,
            DfuService3::class.java,
            DfuService4::class.java,
            DfuService5::class.java,
            DfuService6::class.java,
            DfuService7::class.java,
            DfuService8::class.java,
            // more service classes can be added here to support more parallel DFU processes
            // (make sure to also update AndroidManifest.xml)
        )
    }

    /**
     * Start a DFU process with the given configuration
     * @return true if started successfully, false otherwise
     */
    fun startDfu(config: DfuConfig): Result<Unit> = runCatching {
        // Starting the service can throw, for example when no slot is free. This is reported
        // through the returned Result, so no exception reaches the method channel.
        try {
            start(config)
        } catch (throwable: Throwable) {
            finish(config.address)
            throw throwable
        }
    }

    private fun start(config: DfuConfig) {
        // Android only accepts upper case addresses. Callbacks keep the caller's form.
        val deviceAddress = config.address.uppercase(Locale.US)
        val starter = DfuServiceInitiator(deviceAddress).setZip(config.filePath)

        // Configure DFU service initiator
        config.name?.let { starter.setDeviceName(it) }
        config.enableUnsafeExperimentalButtonlessServiceInSecureDfu?.let {
            starter.setUnsafeExperimentalButtonlessServiceInSecureDfuEnabled(it)
        }
        config.forceDfu?.let { starter.setForceDfu(it) }
        config.disableNotification?.let { starter.setDisableNotification(it) }
        config.startAsForegroundService?.let { starter.setForeground(it) }
        config.keepBond?.let { starter.setKeepBond(it) }
        config.restoreBond?.let { starter.setRestoreBond(it) }
        // The library ignores the PRN value unless PRNs are enabled explicitly. A top-level
        // numberOfPackets of 0 disables them, as it does on iOS.
        val prnEnabled = config.packetReceiptNotificationsEnabled
            ?: config.numberOfPackets?.let { it > 0 }
        prnEnabled?.let {
            starter.setPacketsReceiptNotificationsEnabled(it)
        }
        config.numberOfPackets?.let {
            starter.setPacketsReceiptNotificationsValue(it)
        }
        config.dataDelay?.let {
            starter.setPrepareDataObjectDelay(it.toLong())
        }
        config.executeInitDelay?.let {
            starter.setExecuteInitDelay(it.toLong())
        }
        config.numberOfRetries?.let {
            starter.setNumberOfRetries(it)
        }
        config.rebootTime?.let {
            starter.setRebootTime(it)
        }
        config.mbrSize?.let {
            starter.setMbrSize(it)
        }
        config.scope?.let {
            starter.setScope(it)
        }
        config.currentMtu?.let {
            starter.setCurrentMtu(it)
        }
        if (config.disableMtuRequest == true) {
            starter.disableMtuRequest()
        }

        // A retry of the same device may use the bootloader address its last run did.
        recentlyFinished.values.removeAll { it.equals(config.address, ignoreCase = true) }

        // Registers under both this address and the incremented one, so the listener keeps
        // receiving events after the device reboots into its bootloader.
        val scopedListener = ScopedDfuProgressListener(config.address)
        scopedListeners[config.address] = scopedListener
        DfuServiceListenerHelper.registerProgressListener(context, scopedListener, deviceAddress)

        if (!fallbackListenerRegistered) {
            DfuServiceListenerHelper.registerProgressListener(context, fallbackListener)
            fallbackListenerRegistered = true
        }

        // Create notification channel if needed (Android 8+)
        if (config.startAsForegroundService != false) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !hasCreatedNotification) {
                DfuServiceInitiator.createDfuNotificationChannel(context)
                hasCreatedNotification = true
            }
        }

        // Get available DFU service class
        val serviceClass = getAvailableDfuServiceClass()
            ?: throw IllegalStateException("No available DFU service slots")

        // Start DFU service
        val controller = starter.start(context, serviceClass)
        dfuStarts++

        // Store active DFU process
        activeDfuMap[config.address] = DfuProcess(
            deviceAddress = config.address,
            controller = controller,
            serviceClass = serviceClass
        )
        startedAddresses.add(config.address.uppercase(Locale.US))
    }

    /**
     * Abort DFU process for a specific address or all processes if address is null
     */
    fun abortDfu(address: String?): Result<Unit> {
        if (address == null) {
            // Abort all DFU processes
            if (activeDfuMap.isEmpty()) {
                return Result.failure(Exception("No active DFU processes to abort"))
            }
            activeDfuMap.values.forEach { abort(it) }
            return Result.success(Unit)
        }

        // Abort DFU process for the specified address
        val process = activeDfuMap[address]
            ?: return Result.failure(Exception("No DFU process found for address: $address"))

        // Log a warning if multiple DFU processes are active
        if (activeDfuMap.size > 1) {
            Log.w(TAG, "abortDfu will abort all DFU processes")
        }

        abort(process)
        return Result.success(Unit)
    }

    private fun abort(process: DfuProcess) {
        // The abort is a local broadcast, which is lost if the service has not registered its
        // receiver yet. It is sent again once the service reports that it is connecting.
        if (!process.hasStartedConnecting) process.abortPendingSince = dfuStarts
        process.controller.abort()
    }

    private fun resendPendingAbort(originalAddress: String) {
        val process = activeDfuMap[originalAddress] ?: return
        process.hasStartedConnecting = true
        val abortedAt = process.abortPendingSince ?: return
        process.abortPendingSince = null

        // The resend reaches every DFU service, so it would also abort a DFU started since.
        if (abortedAt != dfuStarts) {
            Log.w(TAG, "Not resending the abort for $originalAddress, another DFU started since.")
            return
        }

        // The controller sends an abort only once, so use the broadcast the notification's
        // abort action uses, which the service receives as well.
        context.sendBroadcast(
            Intent(DfuBaseService.BROADCAST_ACTION)
                .setPackage(context.packageName)
                .putExtra(DfuBaseService.EXTRA_ACTION, DfuBaseService.ACTION_ABORT)
        )
    }

    /**
     * Check if there's an active DFU process for the given address
     */
    fun hasActiveDfu(address: String): Boolean {
        return activeDfuMap.keys.any { it.equals(address, ignoreCase = true) }
    }

    /**
     * Get the number of active DFU processes
     */
    fun getActiveDfuCount(): Int {
        return activeDfuMap.size
    }

    /**
     * Unregisters every progress listener and drops all tracking state. Listeners live in a static
     * map inside `DfuServiceListenerHelper`, so not unregistering them leaks this instance and its
     * context. Running DFU services are unaffected.
     */
    fun dispose() {
        scopedListeners.values.forEach {
            DfuServiceListenerHelper.unregisterProgressListener(context, it)
        }
        scopedListeners.clear()

        if (fallbackListenerRegistered) {
            DfuServiceListenerHelper.unregisterProgressListener(context, fallbackListener)
            fallbackListenerRegistered = false
        }

        activeDfuMap.clear()
        addressAliases.clear()
        recentlyFinished.clear()
        loggedDrops.clear()
    }

    private fun getAvailableDfuServiceClass(): Class<out DfuBaseService>? {
        val running = runningServiceClassNames()
        return DFU_SERVICE_CLASSES.firstOrNull { serviceClass ->
            activeDfuMap.values.none { it.serviceClass == serviceClass } &&
                serviceClass.name !in running
        }
    }

    /**
     * A DFU service keeps running when the Flutter engine that started it is destroyed, so one
     * started by an earlier engine may still be updating a device this instance knows nothing of.
     */
    @Suppress("DEPRECATION") // still returns the app's own services
    private fun runningServiceClassNames(maxAgeMs: Long = 0): Set<String> {
        val now = SystemClock.elapsedRealtime()
        if (runningServicesCheckedAt == 0L || now - runningServicesCheckedAt > maxAgeMs) {
            val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            runningServices =
                manager.getRunningServices(Int.MAX_VALUE).map { it.service.className }.toSet()
            runningServicesCheckedAt = now
        }
        return runningServices
    }

    /** True if [reportedAddress] belongs to a DFU some other instance started. */
    private fun isStartedElsewhere(reportedAddress: String): Boolean =
        startedAddresses.any { started ->
            started.equals(reportedAddress, ignoreCase = true) ||
                incrementedAddress(started).equals(reportedAddress, ignoreCase = true)
        }

    /** Called for every last event, whichever instance it belongs to. */
    private fun forgetStarted(reportedAddress: String) {
        startedAddresses.removeAll { started ->
            started.equals(reportedAddress, ignoreCase = true) ||
                incrementedAddress(started).equals(reportedAddress, ignoreCase = true)
        }
    }

    private fun cancelNotification() {
        // Wait a bit before canceling the notification to prevent it from being recreated by the service
        Handler(Looper.getMainLooper()).postDelayed({
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(NOTIFICATION_ID)
        }, 200)
    }

    /**
     * The address a bootloader conventionally advertises with. Mirrors the DFU library's
     * `BootloaderScannerFactory.getIncrementedAddress()`, which lives in its `internal` package and
     * is therefore reimplemented rather than imported. Wrapping the last octet without carrying is
     * deliberate: deviating would disagree with the library's own listener registration.
     */
    private fun incrementedAddress(address: String): String {
        // Expects the canonical "00:11:22:33:44:55" form Android reports.
        if (address.length != 17) return address
        val lastOctet = address.substring(15).toIntOrNull(16) ?: return address
        val incremented = String.format(Locale.US, "%02X", (lastOctet + 1) and 0xFF)
        return address.substring(0, 15) + incremented
    }

    /**
     * The running DFU whose address is adjacent to [address], if any. The DFU library keys scoped
     * listeners in a single map, so two devices with adjacent addresses overwrite each other's
     * bootloader entry and one of them would get the other's result.
     */
    fun adjacentActiveDfu(address: String): String? =
        activeDfuMap.keys.firstOrNull { active ->
            incrementedAddress(active).equals(address, ignoreCase = true) ||
                incrementedAddress(address).equals(active, ignoreCase = true)
        }

    /**
     * The DFU whose scoped listener already covers [reportedAddress]. The DFU library dispatches to
     * it alongside [fallbackListener], so without this check events would be reported twice.
     */
    private fun claimingDfu(reportedAddress: String): String? =
        scopedListeners.keys.firstOrNull { original ->
            original.equals(reportedAddress, ignoreCase = true) ||
                incrementedAddress(original).equals(reportedAddress, ignoreCase = true)
        }

    /**
     * Resolves an address no scoped listener covers, or null if the event should be dropped. Only
     * reached for bootloaders using something other than the incremented address, where the only
     * unambiguous attribution is a single running DFU. The attribution is remembered, so it stays
     * stable once another DFU starts; with several already running the event is dropped rather
     * than risk resolving another device's result. The same goes for a DFU that has not reported
     * anything itself yet, while a DFU service this instance did not start is still running, and
     * for events of a DFU another instance started.
     */
    private fun resolveUnclaimedAddress(reportedAddress: String): String? {
        claimingDfu(reportedAddress)?.let { original ->
            activeDfuMap[original]?.hasReported = true
            return null
        }

        if (isStartedElsewhere(reportedAddress)) return null

        val key = reportedAddress.uppercase(Locale.US)

        addressAliases[key]?.let { original ->
            if (activeDfuMap.containsKey(original)) return original
        }

        if (recentlyFinished.containsKey(key)) return null

        if (activeDfuMap.size != 1) {
            Log.w(
                TAG,
                "Dropping DFU callback for unknown address $reportedAddress: ${activeDfuMap.size} " +
                    "DFUs are running, so it cannot be attributed to one of them."
            )
            return null
        }

        val inFlight = activeDfuMap.keys.first()
        val process = activeDfuMap.getValue(inFlight)
        val foreignServiceRunning =
            runningServiceClassNames(RUNNING_SERVICES_MAX_AGE_MS).any { running ->
                running != process.serviceClass.name &&
                    DFU_SERVICE_CLASSES.any { it.name == running }
            }
        if (!process.hasReported || foreignServiceRunning) {
            if (loggedDrops.add(key)) {
                Log.w(TAG, "Dropping DFU callbacks for unknown address $reportedAddress.")
            }
            return null
        }

        Log.w(
            TAG,
            "DFU callback reported unknown address $reportedAddress. Its bootloader does not use " +
                "the incremented address, attributing it to the DFU on $inFlight."
        )
        addressAliases[key] = inFlight
        return inFlight
    }

    /** Forgets a finished process and every address that resolved to it. */
    private fun finish(originalAddress: String) {
        activeDfuMap.remove(originalAddress)
        forgetStarted(originalAddress)

        scopedListeners.remove(originalAddress)?.let {
            DfuServiceListenerHelper.unregisterProgressListener(context, it)
        }

        // Remember every form this address could still arrive as, so a late event is dropped
        // instead of being attributed to whichever DFU runs next.
        rememberFinished(originalAddress.uppercase(Locale.US), originalAddress)
        rememberFinished(incrementedAddress(originalAddress).uppercase(Locale.US), originalAddress)
        addressAliases.entries
            .filter { it.value.equals(originalAddress, ignoreCase = true) }
            .map { it.key }
            .forEach {
                rememberFinished(it, originalAddress)
                addressAliases.remove(it)
            }
    }

    private fun rememberFinished(address: String, originalAddress: String) {
        recentlyFinished.remove(address) // re-insert so it counts as the most recent entry
        recentlyFinished[address] = originalAddress
        while (recentlyFinished.size > RECENTLY_FINISHED_LIMIT) {
            recentlyFinished.remove(recentlyFinished.keys.first())
        }
    }

    // Terminal events, shared by the scoped and fallback listeners. [address] is always the
    // address the DFU was started with.

    private fun dispatchDfuCompleted(address: String) {
        cancelNotification()
        callback.onDfuCompleted(address)
        finish(address)
    }

    private fun dispatchDfuAborted(address: String) {
        cancelNotification()
        callback.onDfuAborted(address)
        finish(address)
    }

    private fun dispatchError(address: String, error: Int, errorType: Int, message: String) {
        cancelNotification()
        callback.onError(address, error, errorType, message)
        finish(address)
    }

    /** Reports one DFU's callbacks with the address it was started with. */
    private inner class ScopedDfuProgressListener(
        private val originalAddress: String
    ) : DfuProgressListenerAdapter() {

        override fun onDeviceConnected(deviceAddress: String) =
            callback.onDeviceConnected(originalAddress)

        override fun onDeviceConnecting(deviceAddress: String) {
            resendPendingAbort(originalAddress)
            callback.onDeviceConnecting(originalAddress)
        }

        override fun onDeviceDisconnected(deviceAddress: String) =
            callback.onDeviceDisconnected(originalAddress)

        override fun onDeviceDisconnecting(deviceAddress: String) =
            callback.onDeviceDisconnecting(originalAddress)

        override fun onDfuProcessStarting(deviceAddress: String) =
            callback.onDfuProcessStarting(originalAddress)

        override fun onDfuProcessStarted(deviceAddress: String) =
            callback.onDfuProcessStarted(originalAddress)

        override fun onEnablingDfuMode(deviceAddress: String) =
            callback.onEnablingDfuMode(originalAddress)

        override fun onFirmwareValidating(deviceAddress: String) =
            callback.onFirmwareValidating(originalAddress)

        override fun onDfuCompleted(deviceAddress: String) =
            dispatchDfuCompleted(originalAddress)

        override fun onDfuAborted(deviceAddress: String) =
            dispatchDfuAborted(originalAddress)

        override fun onError(
            deviceAddress: String, error: Int, errorType: Int, message: String
        ) = dispatchError(originalAddress, error, errorType, message)

        override fun onProgressChanged(
            deviceAddress: String,
            percent: Int,
            speed: Float,
            avgSpeed: Float,
            currentPart: Int,
            partsTotal: Int
        ) = callback.onProgressChanged(
            originalAddress, percent, speed, avgSpeed, currentPart, partsTotal
        )
    }

    /**
     * Handles bootloaders advertising with something other than the incremented address, which no
     * scoped listener covers. Addresses a scoped listener already reported are ignored here.
     */
    private val fallbackListener: DfuProgressListener = object : DfuProgressListenerAdapter() {

        override fun onDeviceConnected(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onDeviceConnected(it) }
        }

        override fun onDeviceConnecting(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onDeviceConnecting(it) }
        }

        override fun onDeviceDisconnected(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onDeviceDisconnected(it) }
        }

        override fun onDeviceDisconnecting(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onDeviceDisconnecting(it) }
        }

        override fun onDfuProcessStarting(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onDfuProcessStarting(it) }
        }

        override fun onDfuProcessStarted(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onDfuProcessStarted(it) }
        }

        override fun onEnablingDfuMode(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onEnablingDfuMode(it) }
        }

        override fun onFirmwareValidating(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { callback.onFirmwareValidating(it) }
        }

        override fun onDfuCompleted(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { dispatchDfuCompleted(it) }
            forgetStarted(deviceAddress)
        }

        override fun onDfuAborted(deviceAddress: String) {
            resolveUnclaimedAddress(deviceAddress)?.let { dispatchDfuAborted(it) }
            forgetStarted(deviceAddress)
        }

        override fun onError(
            deviceAddress: String, error: Int, errorType: Int, message: String
        ) {
            resolveUnclaimedAddress(deviceAddress)?.let {
                dispatchError(it, error, errorType, message)
            }
            forgetStarted(deviceAddress)
        }

        override fun onProgressChanged(
            deviceAddress: String,
            percent: Int,
            speed: Float,
            avgSpeed: Float,
            currentPart: Int,
            partsTotal: Int
        ) {
            resolveUnclaimedAddress(deviceAddress)?.let {
                callback.onProgressChanged(it, percent, speed, avgSpeed, currentPart, partsTotal)
            }
        }
    }
}
