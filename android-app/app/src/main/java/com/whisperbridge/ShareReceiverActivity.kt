package com.whisperbridge

import android.content.Intent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.lifecycle.ViewModelProvider
import android.content.res.ColorStateList
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.view.View
import android.view.ViewGroup
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import com.google.android.material.button.MaterialButton
import com.whisperbridge.databinding.ActivityShareReceiverBinding
import kotlinx.coroutines.launch

class ShareReceiverActivity : AppCompatActivity() {

    private lateinit var binding: ActivityShareReceiverBinding
    private var sharedText: String = ""
    private val delivery by lazy { ViewModelProvider(this)[DeliveryModel::class.java] }
    private val permission = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        delivery.select(ProfileManager.getActive(this), retry = true)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        ThemeManager.apply(this)
        super.onCreate(savedInstanceState)
        binding = ActivityShareReceiverBinding.inflate(layoutInflater)
        setContentView(binding.root)

        applyAccentToView(binding.root)
        ThemeManager.applyEarthPalette(binding.root)

        // Expressive entrance + spring press physics on every button.
        MotionKit.revealRise(binding.shareCard, startDelay = 60L)
        MotionKit.growFromStart(binding.accentLine, startDelay = 200L)
        MotionKit.installSpringPressRecursive(binding.root)

        sharedText = when (intent?.action) {
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT) ?: ""
            else -> ""
        }

        binding.btnDismiss.setOnClickListener { finish() }
        if (sharedText.isBlank()) {
            binding.btnEnter.isEnabled = false
            binding.btnClipboard.isEnabled = false
            binding.tvPreview.text = "No text received"
            binding.btnSend.isEnabled = false
            return
        }

        binding.tvPreview.text = sharedText
        binding.tvCharCount.text = "${sharedText.length} characters"

        binding.btnSend.setOnClickListener { forward("type") }
        binding.btnClipboard.setOnClickListener { forward("clipboard") }
        binding.btnEnter.setOnClickListener { forward("enter") }
        delivery.link.observe(this) { state ->
            val profile = ProfileManager.getActive(this)
            if (profile?.bluetooth == true) binding.shareDestination.text = profile.label + "\n" + state
        }
        delivery.busy.observe(this) { busy ->
            val ready = !busy && delivery.outcome.value?.result?.ok != true
            listOf(binding.btnSend, binding.btnEnter, binding.btnClipboard).forEach { it.isEnabled = ready }
            binding.progress.visibility = if (busy) View.VISIBLE else View.GONE
            if (busy) binding.tvStatus.text = "Sending…"
        }
        delivery.outcome.observe(this) { outcome ->
            if (outcome == null) return@observe
            binding.tvStatus.text = outcome.result.message
            binding.tvStatus.setTextColor(ThemeManager.color(this,
                if (outcome.result.ok) R.color.text_primary else R.color.status_err))
            if (outcome.result.ok) {
                vibrate()
                binding.root.postDelayed({ finish() }, 1200)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        val profile = ProfileManager.getActive(this)
        binding.shareDestination.text = profile?.label ?: "Open Whisper Bridge to pair a computer"
        delivery.select(profile)
    }

    override fun onStop() {
        if (!isChangingConfigurations) delivery.stop()
        super.onStop()
    }

    private fun applyAccentToView(root: View) {
        val accent = ThemeManager.getAccentColor(this)
        applyAccentRecursive(root, accent)
    }

    private fun applyAccentRecursive(view: View, accent: Int) {
        if (view is MaterialButton) {
            val defaultAccent = ContextCompat.getColor(view.context, R.color.accent)
            if (view.backgroundTintList?.defaultColor == defaultAccent) {
                // Filled primary action (Type) — recolor the fill.
                view.backgroundTintList = ColorStateList.valueOf(accent)
                view.iconTint = ColorStateList.valueOf(ThemeManager.onAccent(accent))
                view.setTextColor(ThemeManager.onAccent(accent))
            } else {
                // Tonal/neutral button — retint any accent-colored label or icon.
                if (view.currentTextColor == defaultAccent) view.setTextColor(accent)
                if (view.iconTint?.defaultColor == defaultAccent) {
                    view.iconTint = ColorStateList.valueOf(accent)
                }
            }
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                applyAccentRecursive(view.getChildAt(i), accent)
            }
        }
    }

    private fun forward(mode: String) {
        val profile = ProfileManager.getActive(this)
        if (profile?.configured != true) {
            binding.tvStatus.text = "Open Whisper Bridge to pair a computer first."
            return
        }
        if (profile.bluetooth && !BluetoothLink.allowed(this)) {
            permission.launch(BluetoothLink.permissions)
            return
        }
        delivery.send(profile, sharedText, mode, binding.cbEnterAfter.isChecked, "whisperflow-share")
    }

    private fun vibrate() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = getSystemService(VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vm.defaultVibrator.vibrate(
                    VibrationEffect.createOneShot(80, VibrationEffect.DEFAULT_AMPLITUDE)
                )
            } else {
                @Suppress("DEPRECATION")
                val v = getSystemService(VIBRATOR_SERVICE) as Vibrator
                v.vibrate(VibrationEffect.createOneShot(80, VibrationEffect.DEFAULT_AMPLITUDE))
            }
        } catch (_: Exception) {}
    }
}
