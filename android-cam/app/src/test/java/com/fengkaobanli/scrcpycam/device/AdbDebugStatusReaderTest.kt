package com.fengkaobanli.scrcpycam.device

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AdbDebugStatusReaderTest {

    @Test
    fun resolve_handlesAllUsbAndWirelessDebugCombinations() {
        assertEquals(
            AdbDebugState.USB_AND_WIRELESS_ENABLED,
            AdbDebugStatusReader.resolve(adbEnabled = 1, adbWifiEnabled = 1),
        )
        assertEquals(
            AdbDebugState.WIRELESS_ENABLED,
            AdbDebugStatusReader.resolve(adbEnabled = 0, adbWifiEnabled = 1),
        )
        assertEquals(
            AdbDebugState.WIRELESS_ENABLED,
            AdbDebugStatusReader.resolve(adbEnabled = null, adbWifiEnabled = 1),
        )
        assertEquals(
            AdbDebugState.USB_ONLY_ENABLED,
            AdbDebugStatusReader.resolve(adbEnabled = 1, adbWifiEnabled = 0),
        )
        assertEquals(
            AdbDebugState.USB_ONLY_ENABLED,
            AdbDebugStatusReader.resolve(adbEnabled = 1, adbWifiEnabled = null),
        )
        assertEquals(
            AdbDebugState.DISABLED,
            AdbDebugStatusReader.resolve(adbEnabled = 0, adbWifiEnabled = 0),
        )
        assertEquals(
            AdbDebugState.DISABLED,
            AdbDebugStatusReader.resolve(adbEnabled = 0, adbWifiEnabled = null),
        )
        assertEquals(
            AdbDebugState.DISABLED,
            AdbDebugStatusReader.resolve(adbEnabled = null, adbWifiEnabled = 0),
        )
        assertEquals(
            AdbDebugState.UNKNOWN,
            AdbDebugStatusReader.resolve(adbEnabled = null, adbWifiEnabled = null),
        )
    }

    @Test
    fun wirelessReadinessAndDiagnosticsLabels_areAccurate() {
        assertTrue(AdbDebugStatusReader.isWirelessReady(AdbDebugState.USB_AND_WIRELESS_ENABLED))
        assertTrue(AdbDebugStatusReader.isWirelessReady(AdbDebugState.WIRELESS_ENABLED))
        assertFalse(AdbDebugStatusReader.isWirelessReady(AdbDebugState.USB_ONLY_ENABLED))
        assertFalse(AdbDebugStatusReader.isWirelessReady(AdbDebugState.DISABLED))
        assertFalse(AdbDebugStatusReader.isWirelessReady(AdbDebugState.UNKNOWN))

        assertTrue(AdbDebugStatusReader.diagnosticsLabel(AdbDebugState.WIRELESS_ENABLED).contains("无线调试"))
        assertTrue(AdbDebugStatusReader.diagnosticsLabel(AdbDebugState.USB_ONLY_ENABLED).contains("USB"))
        assertTrue(AdbDebugStatusReader.diagnosticsLabel(AdbDebugState.DISABLED).contains("未开启"))
        assertTrue(AdbDebugStatusReader.diagnosticsLabel(AdbDebugState.UNKNOWN).contains("未知"))
    }
}
