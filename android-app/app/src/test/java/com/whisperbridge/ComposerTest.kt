package com.whisperbridge

import android.content.Context
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Exercise the real XML, ViewBinding, lifecycle and profile store without a radio or a network. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w360dp-h800dp-night")
class ComposerTest {
    private val context get() = RuntimeEnvironment.getApplication()
    private val network = Pairing.Parsed("100.70.1.1", 9877, "fixture", "Air")
    private val bluetooth = Pairing.Parsed("", 9877, "fixture", "Air", bluetooth = true)

    @Before fun resetProfiles() {
        context.getSharedPreferences("bridge_profiles", Context.MODE_PRIVATE).edit().clear().commit()
    }

    @Test fun firstLaunchHasScanAndDraftWithoutLiveControls() {
        val controller = Robolectric.buildActivity(MainActivity::class.java).setup()
        val activity = controller.get()
        assertTrue(activity.findViewById<View>(R.id.scanFirst).isShown)
        assertTrue(activity.findViewById<View>(R.id.etText).isShown)
        assertFalse(activity.findViewById<View>(R.id.btnSend).isShown)
        assertFalse(activity.findViewById<View>(R.id.mouseCard).isShown)
        controller.pause().stop().destroy()
    }

    @Test fun bluetoothKeepsNetworkPairingAndNeverShowsPointerControls() {
        ProfileManager.pair(context, network)
        ProfileManager.pair(context, bluetooth)
        ProfileManager.pair(context, bluetooth)
        assertEquals(2, ProfileManager.getAll(context).size)
        val controller = Robolectric.buildActivity(MainActivity::class.java).setup()
        val activity = controller.get()
        assertEquals("Air · Bluetooth", activity.findViewById<TextView>(R.id.destination).text.toString())
        assertFalse(activity.findViewById<View>(R.id.mouseCard).isShown)
        assertTrue(activity.findViewById<View>(R.id.btnBackspace).isShown)
        assertFalse(activity.findViewById<View>(R.id.btnSend).isEnabled)
        activity.findViewById<EditText>(R.id.etText).setText("Draft for the Mac")
        assertTrue(activity.findViewById<View>(R.id.btnSend).isEnabled)
        controller.recreate()
        val recreated = controller.get()
        assertEquals("Draft for the Mac", recreated.findViewById<EditText>(R.id.etText).text.toString())
        assertEquals("Air · Bluetooth", recreated.findViewById<TextView>(R.id.destination).text.toString())
        controller.pause().stop().destroy()
    }

    @Test
    @Config(qualifiers = "w840dp-h640dp-land-night")
    fun wideNetworkRouteShowsTwoPanes() {
        ProfileManager.pair(context, network)
        val controller = Robolectric.buildActivity(MainActivity::class.java).setup()
        val activity = controller.get()
        assertEquals(LinearLayout.HORIZONTAL, activity.findViewById<LinearLayout>(R.id.workspace).orientation)
        assertTrue(activity.findViewById<View>(R.id.mouseCard).isShown)
        assertEquals("Air · Tailscale", activity.findViewById<TextView>(R.id.destination).text.toString())
        controller.pause().stop().destroy()
    }
}
