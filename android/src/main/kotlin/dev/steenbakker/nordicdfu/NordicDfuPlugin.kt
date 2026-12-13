package dev.steenbakker.nordicdfu

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import java.io.File
import java.util.*

/**
 * Flutter plugin for Nordic DFU
 * Handles Flutter-specific concerns and delegates DFU logic to NordicDfu
 */
class NordicDfuPlugin : FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler, DfuCallback {

    private var mContext: Context? = null
    private var nordicDfu: NordicDfu? = null

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var sink: EventChannel.EventSink? = null

    // Track pending results for each device address
    private val pendingResults: MutableMap<String, MethodChannel.Result> = mutableMapOf()

    // Track the temporary copies made for assets, so they can be deleted once the DFU ends
    private val tempFirmwareFiles: MutableMap<String, File> = mutableMapOf()

    override fun onAttachedToEngine(binding: FlutterPluginBinding) {
        mContext = binding.applicationContext
        nordicDfu = NordicDfu(binding.applicationContext, this)

        methodChannel = MethodChannel(binding.binaryMessenger, "dev.steenbakker.nordic_dfu/method")
        methodChannel!!.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, "dev.steenbakker.nordic_dfu/event")
        eventChannel!!.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPluginBinding) {
        // Unregisters the progress listeners, which the DFU library holds statically.
        nordicDfu?.dispose()
        nordicDfu = null
        mContext = null
        pendingResults.clear()
        tempFirmwareFiles.values.forEach { it.delete() }
        tempFirmwareFiles.clear()
        methodChannel = null
        eventChannel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startDfu" -> initiateDfu(call, result)
            "abortDfu" -> abortDfu(call, result)
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        this.sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    private fun initiateDfu(call: MethodCall, result: MethodChannel.Result) {
        val address = call.argument<String>("address")
        val name = call.argument<String>("name")
        var filePath = call.argument<String>("filePath")
        var fileInAsset = call.argument<Boolean>("fileInAsset")
        val forceDfu = call.argument<Boolean>("forceDfu")
        val enableUnsafeExperimentalButtonlessServiceInSecureDfu =
            call.argument<Boolean>("enableUnsafeExperimentalButtonlessServiceInSecureDfu")
        val disableNotification = call.argument<Boolean>("disableNotification")
        val keepBond = call.argument<Boolean>("keepBond")
        val packetReceiptNotificationsEnabled =
            call.argument<Boolean>("packetReceiptNotificationsEnabled")
        val restoreBond = call.argument<Boolean>("restoreBond")
        val startAsForegroundService = call.argument<Boolean>("startAsForegroundService")
        val numberOfPackets = call.argument<Int>("numberOfPackets")
        val dataDelay = call.argument<Int>("dataDelay")
        val executeInitDelay = call.argument<Int>("executeInitDelay")
        val numberOfRetries = call.argument<Int>("numberOfRetries")

        val rebootTime = call.argument<Int>("rebootTime")?.toLong()
        val mbrSize = call.argument<Int>("mbrSize")
        val scope = call.argument<Int>("scope")
        val currentMtu = call.argument<Int>("currentMtu")
        val disableMtuRequest = call.argument<Boolean>("disableMtuRequest")

        if (fileInAsset == null) fileInAsset = false
        if (address == null || filePath == null) {
            result.error("ABNORMAL_PARAMETER", "address and filePath are required", null)
            return
        }
        // The DFU service looks the device up with this address on its own thread, where an
        // invalid address or a missing permission would crash the app instead of failing the DFU.
        if (!BluetoothAdapter.checkBluetoothAddress(address.uppercase(Locale.US))) {
            result.error("DEVICE_ADDRESS_ERROR", "Not a valid Bluetooth address: $address", address)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            mContext!!.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            result.error("PERMISSION_DENIED", "BLUETOOTH_CONNECT permission has not been granted", null)
            return
        }
        if (nordicDfu?.hasActiveDfu(address) == true) {
            result.error("DFU_ALREADY_RUNNING", "A DFU is already running for $address", address)
            return
        }
        nordicDfu?.adjacentActiveDfu(address)?.let { adjacent ->
            result.error(
                "ADJACENT_DFU_RUNNING",
                "A DFU is running for $adjacent, whose address is adjacent to $address. " +
                    "Update these devices one after another.",
                adjacent
            )
            return
        }

        // Handle asset files
        var tempFirmwareFile: File? = null
        if (fileInAsset) {
            val loader = FlutterInjector.instance().flutterLoader()
            val assetKey = loader.getLookupKeyForAsset(filePath)
            // The DFU library needs a real file, and a `.zip` extension, so copy the asset into the
            // internal cache directory. That directory is always available, unlike external cache.
            val tempFile = File(mContext!!.cacheDir, UUID.randomUUID().toString() + ".zip")
            if (!ResourceUtils.copyFileFromAssets(assetKey, tempFile.absolutePath, mContext!!)) {
                result.error("FILE_NOT_FOUND", "Asset not found: $filePath", assetKey)
                return
            }

            // now, the path is an absolute path, and can pass it to nordic dfu library
            filePath = tempFile.absolutePath
            tempFirmwareFile = tempFile
        } else if (!File(filePath).exists()) {
            result.error("FILE_NOT_FOUND", "Firmware file not found", filePath)
            return
        }

        // Create DFU configuration
        val config = DfuConfig(
            address = address,
            name = name,
            filePath = filePath,
            forceDfu = forceDfu,
            enableUnsafeExperimentalButtonlessServiceInSecureDfu = enableUnsafeExperimentalButtonlessServiceInSecureDfu,
            disableNotification = disableNotification,
            keepBond = keepBond,
            packetReceiptNotificationsEnabled = packetReceiptNotificationsEnabled,
            restoreBond = restoreBond,
            startAsForegroundService = startAsForegroundService,
            numberOfPackets = numberOfPackets,
            dataDelay = dataDelay,
            executeInitDelay = executeInitDelay,
            numberOfRetries = numberOfRetries,
            rebootTime = rebootTime,
            mbrSize = mbrSize,
            scope = scope,
            currentMtu = currentMtu,
            disableMtuRequest = disableMtuRequest
        )

        // Store pending result for this address
        pendingResults[address] = result
        tempFirmwareFile?.let { tempFirmwareFiles[address] = it }

        // Start DFU
        nordicDfu?.startDfu(config)?.onFailure { error ->
            result.error("DFU_START_ERROR", error.message, null)
            pendingResults.remove(address)
            deleteTempFirmwareFile(address)
        }
    }

    // Aborts ongoing DFU processes.
    //
    // If `call.argument("address")` is null, the abort command will be sent to all active DFU controllers
    // If `call.argument("address")` is provided, the abort command will be sent to the specific DFU controller
    //
    // Note: the underlying controller implementation does not currently support individual aborts;
    // all active DFU processes are affected. See: https://github.com/NordicSemiconductor/Android-DFU-Library/blob/0c559244b34ebd27a4f51f045c067b965f918b73/lib/dfu/src/main/java/no/nordicsemi/android/dfu/DfuServiceController.java#L31-L39
    //
    // Per-address abort handling is included here for cross-platform consistency and future compatibility.
    private fun abortDfu(call: MethodCall, result: MethodChannel.Result) {
        val address = call.argument<String>("address")

        nordicDfu?.abortDfu(address)?.onSuccess {
            result.success(null)
        }?.onFailure { error ->
            result.error("ABORT_ERROR", error.message, null)
        }
    }

    // DfuCallback interface implementations
    override fun onDeviceConnected(deviceAddress: String) {
        sink?.success(mapOf("onDeviceConnected" to deviceAddress))
    }

    override fun onDeviceConnecting(deviceAddress: String) {
        sink?.success(mapOf("onDeviceConnecting" to deviceAddress))
    }

    override fun onDeviceDisconnected(deviceAddress: String) {
        sink?.success(mapOf("onDeviceDisconnected" to deviceAddress))
    }

    override fun onDeviceDisconnecting(deviceAddress: String) {
        sink?.success(mapOf("onDeviceDisconnecting" to deviceAddress))
    }

    override fun onDfuProcessStarting(deviceAddress: String) {
        sink?.success(mapOf("onDfuProcessStarting" to deviceAddress))
    }

    override fun onDfuProcessStarted(deviceAddress: String) {
        sink?.success(mapOf("onDfuProcessStarted" to deviceAddress))
    }

    override fun onEnablingDfuMode(deviceAddress: String) {
        sink?.success(mapOf("onEnablingDfuMode" to deviceAddress))
    }

    override fun onFirmwareValidating(deviceAddress: String) {
        sink?.success(mapOf("onFirmwareValidating" to deviceAddress))
    }

    override fun onProgressChanged(
        deviceAddress: String,
        percent: Int,
        speed: Float,
        avgSpeed: Float,
        currentPart: Int,
        partsTotal: Int
    ) {
        val parameters = mutableMapOf<String, Any>()
        parameters["deviceAddress"] = deviceAddress
        parameters["percent"] = percent
        parameters["speed"] = speed
        parameters["avgSpeed"] = avgSpeed
        parameters["currentPart"] = currentPart
        parameters["partsTotal"] = partsTotal

        sink?.success(mapOf("onProgressChanged" to parameters))
    }

    override fun onError(deviceAddress: String, error: Int, errorType: Int, message: String) {
        val parameters = mutableMapOf<String, Any>()
        parameters["deviceAddress"] = deviceAddress
        parameters["error"] = error
        parameters["errorType"] = errorType
        parameters["message"] = message
        sink?.success(mapOf("onError" to parameters))

        pendingResults[deviceAddress]?.error(
            "$error",
            "DFU FAILED: $message",
            "Address: $deviceAddress, Error Type: $errorType"
        )
        pendingResults.remove(deviceAddress)
        deleteTempFirmwareFile(deviceAddress)
    }

    override fun onDfuCompleted(deviceAddress: String) {
        sink?.success(mapOf("onDfuCompleted" to deviceAddress))
        pendingResults[deviceAddress]?.success(deviceAddress)
        pendingResults.remove(deviceAddress)
        deleteTempFirmwareFile(deviceAddress)
    }

    override fun onDfuAborted(deviceAddress: String) {
        sink?.success(mapOf("onDfuAborted" to deviceAddress))
        pendingResults[deviceAddress]?.error(
            "DFU_ABORTED", "DFU ABORTED by user", "device address: $deviceAddress"
        )
        pendingResults.remove(deviceAddress)
        deleteTempFirmwareFile(deviceAddress)
    }

    // Removes the temporary copy made for an asset, once the DFU it was made for has ended.
    private fun deleteTempFirmwareFile(deviceAddress: String) {
        tempFirmwareFiles.remove(deviceAddress)?.delete()
    }
}
