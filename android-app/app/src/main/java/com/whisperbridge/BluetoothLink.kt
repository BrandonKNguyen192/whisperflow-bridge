package com.whisperbridge

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import kotlin.random.Random

/**
 * The phone advertises. Each Mac subscribes, but only the Mac with a valid
 * sealed hello for the selected profile can receive notifications. A new
 * instance owns each session. All callbacks and writes run on the main queue.
 */
@SuppressLint("MissingPermission")
internal class BluetoothLink(
    private val context: Context,
    private val profile: ProfileManager.Profile,
    private val status: (String) -> Unit
) {
    companion object {
        val permissions: Array<String> get() = if (Build.VERSION.SDK_INT >= 31)
            arrayOf(Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT)
            else emptyArray()

        fun allowed(context: Context) = permissions.all {
            context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private val wire = BleWire(profile.token)
    private val subscriptions = mutableSetOf<BluetoothDevice>()
    private val mtu = mutableMapOf<BluetoothDevice, Int>()
    private val prepared = mutableMapOf<BluetoothDevice, ByteArray>()
    private var server: BluetoothGattServer? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    private var peer: BluetoothDevice? = null
    private var sent: CompletableDeferred<Boolean>? = null
    private var reply: CompletableDeferred<BridgeClient.Result>? = null
    private var sequence = Random.nextInt(1, 65536)
    private val outgoing = BluetoothGattCharacteristic(BleWire.message,
        BluetoothGattCharacteristic.PROPERTY_NOTIFY, 0)

    private val advertising = object : AdvertiseCallback() {
        override fun onStartFailure(errorCode: Int) = onMain {
            stop("Couldn’t advertise ($errorCode). Tap to retry.")
        }
    }

    private fun onMain(action: () -> Unit) {
        handler.post {
            if (server != null) {
                try { action() } catch (_: SecurityException) { stop("Allow Nearby devices to use Bluetooth") }
            }
        }
    }

    fun start() {
        if (!allowed(context)) return status("Tap to allow Nearby devices")
        val manager = context.getSystemService(BluetoothManager::class.java)
            ?: return status("Bluetooth LE unavailable")
        try {
            val adapter = manager.adapter ?: return status("Bluetooth LE unavailable")
            if (!adapter.isEnabled) return status("Turn on Bluetooth and tap to retry")
            advertiser = adapter.bluetoothLeAdvertiser ?: return status("This phone can’t advertise over Bluetooth")
            val service = BluetoothGattService(BleWire.service, BluetoothGattService.SERVICE_TYPE_PRIMARY)
            outgoing.addDescriptor(BluetoothGattDescriptor(BleWire.cccd,
                BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
            service.addCharacteristic(outgoing)
            service.addCharacteristic(BluetoothGattCharacteristic(BleWire.ack,
                BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE))
            server = manager.openGattServer(context, callback)
            if (server?.addService(service) != true) return stop("Bluetooth unavailable. Tap to retry.")
            status("Waiting for the paired Mac…")
        } catch (_: SecurityException) {
            stop("Allow Nearby devices to use Bluetooth")
        } catch (_: IllegalStateException) {
            stop("Turn on Bluetooth and tap to retry")
        }
    }

    fun stop(reason: String? = null) {
        val current = server
        server = null
        runCatching { advertiser?.stopAdvertising(advertising) }
        runCatching { current?.close() }
        advertiser = null
        subscriptions.clear()
        mtu.clear()
        prepared.clear()
        disconnect()
        if (reason != null) status(reason)
    }

    private fun disconnect() {
        peer = null
        sent?.complete(false)
        reply?.complete(BridgeClient.Result(false, "Delivery unconfirmed. Check the Mac before resending."))
    }

    private fun readAck(device: BluetoothDevice, value: ByteArray) {
        if (device !in subscriptions || (peer != null && peer != device)) return
        val ack = runCatching { JSONObject(wire.openAck(value)) }.getOrNull() ?: return
        val id = ack.optInt("id", -1)
        if (id == 0 && ack.optString("message") == "hello" && ack.optBoolean("ok") && ack.has("mac")) {
            peer = device
            status("Linked to " + ack.optString("mac"))
        } else if (peer == device && id == sequence && ack.has("ok")) {
            reply?.complete(BridgeClient.Result(ack.getBoolean("ok"), ack.optString("message")))
        }
    }

    private val callback = object : BluetoothGattServerCallback() {
        override fun onServiceAdded(code: Int, service: BluetoothGattService) = onMain {
            if (code != BluetoothGatt.GATT_SUCCESS) return@onMain stop("Bluetooth setup failed. Tap to retry.")
            val settings = AdvertiseSettings.Builder().setConnectable(true)
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED).build()
            val data = AdvertiseData.Builder().addServiceUuid(ParcelUuid(BleWire.service)).build()
            advertiser?.startAdvertising(settings, data, advertising)
        }

        override fun onMtuChanged(device: BluetoothDevice, size: Int) = onMain {
            mtu[device] = size.coerceIn(23, 517)
        }

        override fun onConnectionStateChange(device: BluetoothDevice, code: Int, newState: Int) = onMain {
            if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                mtu.remove(device)
                prepared.remove(device)
                unsubscribe(device)
            }
        }

        override fun onDescriptorReadRequest(device: BluetoothDevice, requestId: Int, offset: Int,
                                             descriptor: BluetoothGattDescriptor) = onMain {
            val value = if (device in subscriptions) BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                else BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
            val ok = descriptor.uuid == BleWire.cccd && offset in 0..value.size
            respond(device, requestId, ok, offset, if (ok) value.copyOfRange(offset, value.size) else null)
        }

        override fun onDescriptorWriteRequest(device: BluetoothDevice, requestId: Int,
                descriptor: BluetoothGattDescriptor, prepare: Boolean, response: Boolean,
                offset: Int, value: ByteArray) = onMain {
            val enable = value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
            val valid = !prepare && offset == 0 && descriptor.uuid == BleWire.cccd &&
                (enable || value.contentEquals(BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE))
            if (valid) {
                if (enable) subscriptions.add(device) else unsubscribe(device)
            }
            if (response) respond(device, requestId, valid)
        }

        override fun onCharacteristicWriteRequest(device: BluetoothDevice, requestId: Int,
                characteristic: BluetoothGattCharacteristic, prepare: Boolean, response: Boolean,
                offset: Int, value: ByteArray) = onMain {
            val previous = if (prepare) prepared[device] ?: byteArrayOf() else byteArrayOf()
            val valid = device in subscriptions && characteristic.uuid == BleWire.ack &&
                offset == previous.size && previous.size + value.size <= 512
            if (valid) {
                if (prepare) prepared[device] = previous + value else readAck(device, value)
            } else prepared.remove(device)
            if (response) respond(device, requestId, valid, offset, if (prepare) value else null)
        }

        override fun onExecuteWrite(device: BluetoothDevice, requestId: Int, execute: Boolean) = onMain {
            val value = prepared.remove(device)
            if (execute && value != null) readAck(device, value)
            respond(device, requestId, !execute || value != null)
        }

        override fun onNotificationSent(device: BluetoothDevice, code: Int) = onMain {
            if (device == peer) sent?.complete(code == BluetoothGatt.GATT_SUCCESS)
        }
    }

    private fun unsubscribe(device: BluetoothDevice) {
        subscriptions.remove(device)
        if (device == peer) {
            disconnect()
            status("Waiting for the paired Mac…")
        }
    }

    private fun respond(device: BluetoothDevice, id: Int, ok: Boolean, offset: Int = 0, data: ByteArray? = null) {
        val code = if (ok) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE
        server?.sendResponse(device, id, code, offset, data)
    }

    @Suppress("DEPRECATION")
    private fun notify(device: BluetoothDevice, value: ByteArray): Boolean {
        val gatt = server ?: return false
        if (Build.VERSION.SDK_INT >= 33) {
            return gatt.notifyCharacteristicChanged(device, outgoing, false, value) == BluetoothStatusCodes.SUCCESS
        }
        outgoing.value = value
        return gatt.notifyCharacteristicChanged(device, outgoing, false)
    }

    suspend fun send(text: String, mode: String, enterAfter: Boolean): BridgeClient.Result {
        val device = peer ?: return BridgeClient.Result(false, "Open Whisper Bridge on the paired Mac first.")
        if (reply != null) return BridgeClient.Result(false, "Bluetooth busy")
        val message = JSONObject().put("kind", if (mode == "probe") "probe" else "send")
            .put("text", text).put("mode", if (mode == "probe") "type" else mode)
            .put("enter_after", enterAfter).put("ts", System.currentTimeMillis() / 1000.0)
            .put("source", "android-bluetooth").toString()
        val sealed = wire.seal(message)
        if (sealed.size > 65536) return BridgeClient.Result(false, "Draft exceeds the 64 KB Bluetooth limit")
        sequence = sequence % 65535 + 1
        val response = CompletableDeferred<BridgeClient.Result>()
        reply = response
        val unknown = BridgeClient.Result(false, "Delivery unconfirmed. Check the Mac before resending.")
        return try {
            withTimeoutOrNull(20000L) {
                for (frame in BleWire.frames(sealed, sequence, mtu[device] ?: 23)) {
                    val done = CompletableDeferred<Boolean>()
                    sent = done
                    if (device != peer || !notify(device, frame) || !done.await()) return@withTimeoutOrNull unknown
                }
                response.await()
            } ?: unknown
        } catch (_: SecurityException) {
            stop("Bluetooth access changed. Tap to retry.")
            unknown
        } finally {
            sent = null
            reply = null
        }
    }
}
