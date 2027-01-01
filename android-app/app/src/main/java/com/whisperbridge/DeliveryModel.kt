package com.whisperbridge

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.LiveData
import androidx.lifecycle.MutableLiveData
import kotlinx.coroutines.*

/** Retained across folds/rotation. Never automatically retry a key or a paste. */
class DeliveryModel(application: Application) : AndroidViewModel(application) {
    data class Outcome(val mode: String, val payload: String, val result: BridgeClient.Result)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _busy = MutableLiveData(false)
    private val _outcome = MutableLiveData<Outcome?>(null)
    private val _link = MutableLiveData("")
    val busy: LiveData<Boolean> = _busy
    val outcome: LiveData<Outcome?> = _outcome
    val link: LiveData<String> = _link
    private var radio: BluetoothLink? = null
    private var target: ProfileManager.Profile? = null
    private var activeRadio: ProfileManager.Profile? = null

    fun select(profile: ProfileManager.Profile?, retry: Boolean = false) {
        if (profile != target) {
            _outcome.value = null
            target = profile
        }
        val selected = profile?.takeIf { it.bluetooth && it.configured }
        if (activeRadio == selected && !retry) return
        stop()
        if (selected != null) {
            activeRadio = selected
            radio = BluetoothLink(getApplication(), selected) { _link.value = it }.also { it.start() }
        }
    }

    fun stop() {
        activeRadio = null
        radio?.stop()
        radio = null
        _link.value = ""
    }

    fun send(profile: ProfileManager.Profile, draft: String, mode: String, enter: Boolean, source: String) {
        if (_busy.value == true || !profile.configured || profile != target) return
        val key = mode in setOf("tab", "backspace", "enter")
        val payload = if (key) "" else draft
        if (!key && payload.isBlank()) return
        _busy.value = true
        _outcome.value = null
        scope.launch {
            try {
                val result = if (profile.bluetooth) {
                    bluetooth(payload, mode, enter && mode == "type")
                } else {
                    BridgeClient.sendText(profile.host, profile.port, payload, mode, source,
                        profile.token, enterAfter = enter && mode == "type")
                }
                if (profile == target) _outcome.value = Outcome(mode, payload, result)
            } finally {
                _busy.value = false
            }
        }
    }

    suspend fun probe(): BridgeClient.Result = bluetooth("", "probe", false)

    private suspend fun bluetooth(text: String, mode: String, enter: Boolean): BridgeClient.Result =
        try {
            radio?.send(text, mode, enter) ?: BridgeClient.Result(false, "Select a paired Bluetooth computer.")
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            BridgeClient.Result(false, "Delivery unconfirmed. Check the Mac before resending.")
        }

    fun consume() { _outcome.value = null }

    override fun onCleared() {
        stop()
        scope.cancel()
    }
}
