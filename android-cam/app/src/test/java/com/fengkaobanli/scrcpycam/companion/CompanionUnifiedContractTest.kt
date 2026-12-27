package com.fengkaobanli.scrcpycam.companion

import android.media.AudioManager
import com.fengkaobanli.scrcpycam.BuildConfig
import com.fengkaobanli.scrcpycam.device.AdbDebugState
import com.fengkaobanli.scrcpycam.device.DeviceBrandInfo
import com.fengkaobanli.scrcpycam.device.DeviceCardPresentation
import com.fengkaobanli.scrcpycam.device.DeviceInfo
import com.fengkaobanli.scrcpycam.hook.VirtualCamHookEntry
import com.fengkaobanli.scrcpycam.stream.LocalEndpointInfo
import com.fengkaobanli.scrcpycam.stream.RecamRuntimeStatus
import com.fengkaobanli.scrcpycam.stream.RemoteCamForegroundService
import com.fengkaobanli.scrcpycam.stream.StreamStatusSnapshot
import com.scrcpy.remote.companion.CompanionAppScanner
import com.scrcpy.remote.companion.CompanionNotificationListener
import com.scrcpy.remote.companion.CompanionService
import com.scrcpy.remote.companion.CompanionTelemetryCollector
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CompanionUnifiedContractTest {

    @Test
    fun unifiedComponentConstants_matchManifestAndProtocolContract() {
        assertEquals("com.fengkaobanli.scrcpylink", CompanionBridge.PACKAGE_NAME)
        assertEquals("com.fengkaobanli.scrcpylink", BuildConfig.APPLICATION_ID)
        assertEquals(4, BuildConfig.VERSION_CODE)
        assertEquals("1.2.1", BuildConfig.VERSION_NAME)
        assertEquals("com.fengkaobanli.scrcpylink", VirtualCamHookEntry.SELF_PACKAGE)
        assertEquals("scrcpy_companion", CompanionBridge.SOCKET_NAME)
        assertEquals("localabstract:scrcpy_companion", CompanionBridge.ABSTRACT_SOCKET_ADDRESS)
        assertEquals(3, CompanionBridge.PROTOCOL_VERSION)

        assertEquals(
            "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService",
            CompanionBridge.SERVICE_COMPONENT,
        )
        assertEquals(
            "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener",
            CompanionBridge.NOTIFICATION_LISTENER_COMPONENT,
        )
        assertEquals(
            "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity",
            CompanionBridge.LAUNCH_ACTIVITY_COMPONENT,
        )
    }

    @Test
    fun manifestContract_keepsRemoteCamForegroundServiceNonExported() {
        val manifestFile = listOf(
            java.io.File("src/main/AndroidManifest.xml"),
            java.io.File("app/src/main/AndroidManifest.xml"),
        ).firstOrNull { it.isFile }
        assertTrue("Expected AndroidManifest.xml to exist", manifestFile != null)
        val xml = manifestFile!!.readText(Charsets.UTF_8)
        val serviceMatch = Regex(
            """<service\b[^>]*android:name="\.stream\.RemoteCamForegroundService"[^>]*/>""",
            setOf(RegexOption.DOT_MATCHES_ALL),
        ).find(xml)
        assertTrue("Expected RemoteCamForegroundService declaration in manifest", serviceMatch != null)
        assertTrue(
            "RemoteCamForegroundService MUST stay android:exported=\"false\"",
            serviceMatch!!.value.contains("""android:exported="false""""),
        )
    }

    @Test
    fun cmdExtraction_supportsBothOpAndLegacyActionKeys() {
        assertEquals(
            "start_remote_cam",
            CompanionService.extractCommandName("""{"op":"start_remote_cam"}""", null),
        )
        assertEquals(
            "stop_remote_cam",
            CompanionService.extractCommandName("""{"op":"stop_remote_cam"}""", null),
        )
        assertEquals(
            "remote_cam_status",
            CompanionService.extractCommandName("""{"op":"remote_cam_status"}""", null),
        )
        assertEquals(
            "set_volume",
            CompanionService.extractCommandName("""{"action":"set_volume","stream":"music","value":8}""", null),
        )
        assertEquals(
            "start_remote_cam",
            CompanionService.extractCommandName("""{"action":"start_remote_cam"}""", null),
        )
        assertEquals(
            "",
            CompanionService.extractCommandName("""{}""", null),
        )
    }

    @Test
    fun actionContracts_upgradeToScrcpyLinkWhilePreservingLegacyCompatibility() {
        assertEquals("com.fengkaobanli.scrcpylink.action.COMPANION_START", CompanionService.ACTION_START)
        assertEquals("com.fengkaobanli.scrcpylink.action.COMPANION_STOP", CompanionService.ACTION_STOP)
        assertEquals("com.fengkaobanli.scrcpycam.action.COMPANION_START", CompanionService.LEGACY_ACTION_START)
        assertEquals("com.fengkaobanli.scrcpycam.action.COMPANION_STOP", CompanionService.LEGACY_ACTION_STOP)

        assertTrue(CompanionService.isStartAction(CompanionService.ACTION_START))
        assertTrue(CompanionService.isStartAction(CompanionService.LEGACY_ACTION_START))
        assertTrue(CompanionService.isStartAction(null))
        assertTrue(CompanionService.isStartAction(""))
        assertFalse(CompanionService.isStartAction(CompanionService.ACTION_STOP))

        assertTrue(CompanionService.isStopAction(CompanionService.ACTION_STOP))
        assertTrue(CompanionService.isStopAction(CompanionService.LEGACY_ACTION_STOP))
        assertFalse(CompanionService.isStopAction(CompanionService.ACTION_START))

        assertEquals("com.fengkaobanli.scrcpylink.action.START", RemoteCamForegroundService.ACTION_START)
        assertEquals("com.fengkaobanli.scrcpylink.action.STOP", RemoteCamForegroundService.ACTION_STOP)
        assertEquals("com.fengkaobanli.scrcpylink.action.RESTART", RemoteCamForegroundService.ACTION_RESTART)
        assertTrue(RemoteCamForegroundService.isStartAction(RemoteCamForegroundService.ACTION_START))
        assertTrue(RemoteCamForegroundService.isStartAction(RemoteCamForegroundService.LEGACY_ACTION_START))
        assertTrue(RemoteCamForegroundService.isStopAction(RemoteCamForegroundService.ACTION_STOP))
        assertTrue(RemoteCamForegroundService.isStopAction(RemoteCamForegroundService.LEGACY_ACTION_STOP))
        assertTrue(RemoteCamForegroundService.isRestartAction(RemoteCamForegroundService.ACTION_RESTART))
        assertTrue(RemoteCamForegroundService.isRestartAction(RemoteCamForegroundService.LEGACY_ACTION_RESTART))
    }

    @Test
    fun companionNotificationChannelAndId_doNotCollideWithRemoteCam() {
        assertNotEquals("scrcpy_cam_receiver_channel", CompanionService.CHANNEL_ID)
        assertNotEquals(19527, CompanionService.NOTIFICATION_ID)
        assertEquals("scrcpy_companion_channel", CompanionService.CHANNEL_ID)
        assertEquals(41021, CompanionService.NOTIFICATION_ID)
    }

    @Test
    fun buildPongLine_matchesProtocolV3WireFormat() {
        assertEquals("PONG\t3\tOPPO\t35\n", CompanionService.buildPongLine("OPPO", 35))
        assertEquals(
            "PONG\t3\tOne Plus\t34\n",
            CompanionService.buildPongLine("One\tPlus\r\n", 34),
        )
        assertEquals("PONG\t3\t\t33\n", CompanionService.buildPongLine(null, 33))
    }

    @Test
    fun commandOptionAndPayloadParsing_handlesAllWireCases() {
        val tokens = "ICONS mode=custom:com.demo.pack size=144 system=1 extra_clones=com.tencent.mm,bad pkg,com.eg.android.AlipayGphone"
            .split(Regex("\\s+"))
            .toTypedArray()
        val opts = CompanionService.parseOpts(tokens, 1)
        assertEquals("custom:com.demo.pack", opts["mode"])
        assertEquals("144", opts["size"])
        assertEquals("1", opts["system"])

        val clones = CompanionService.parseExtraClones("com.tencent.mm, invalid pkg, x, com.eg.android.AlipayGphone")
        assertEquals(setOf("com.tencent.mm", "com.eg.android.AlipayGphone"), clones)

        assertEquals(112, CompanionService.parseIconSize(emptyMap()))
        assertEquals(48, CompanionService.parseIconSize(mapOf("size" to "12")))
        assertEquals(192, CompanionService.parseIconSize(mapOf("size" to "512")))
        assertEquals(112, CompanionService.parseIconSize(mapOf("size" to "not-a-number")))

        val cmdPayload = CompanionService.extractCmdJsonPayload(
            """CMD {"action":"set_volume","stream":"music","value":8}""",
        )
        assertEquals("""{"action":"set_volume","stream":"music","value":8}""", cmdPayload)
        assertEquals("", CompanionService.extractCmdJsonPayload("CMD"))
    }

    @Test
    fun notificationListenerFlatListCheck_matchesScrcpyLinkComponentWithoutLegacyFalsePositive() {
        val currentEntry = "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener"
        val legacyCamEntry = "com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionNotificationListener"
        val legacyCompanionEntry = "com.scrcpy.remote.companion/.CompanionNotificationListener"
        val otherEntry = "com.android.systemui/.NotificationListener"

        assertTrue(
            CompanionNotificationListener.isNotificationAccessEnabledInFlatList(
                "$otherEntry:$currentEntry",
                CompanionBridge.PACKAGE_NAME,
                CompanionBridge.NOTIFICATION_LISTENER_CLASS_NAME,
            ),
        )
        assertFalse(
            CompanionNotificationListener.isNotificationAccessEnabledInFlatList(
                "$otherEntry:$legacyCamEntry:$legacyCompanionEntry",
                CompanionBridge.PACKAGE_NAME,
                CompanionBridge.NOTIFICATION_LISTENER_CLASS_NAME,
            ),
        )
        assertFalse(
            CompanionNotificationListener.isNotificationAccessEnabledInFlatList(
                "",
                CompanionBridge.PACKAGE_NAME,
                CompanionBridge.NOTIFICATION_LISTENER_CLASS_NAME,
            ),
        )
    }

    @Test
    fun scannerAndTelemetryHelpers_validatePackagesSsidAndVolumeStreams() {
        assertTrue(CompanionAppScanner.isValidPkg("com.tencent.mm"))
        assertTrue(CompanionAppScanner.isValidPkg("com.fengkaobanli.scrcpylink"))
        assertFalse(CompanionAppScanner.isValidPkg("no_dot"))
        assertFalse(CompanionAppScanner.isValidPkg("com.has space"))
        assertFalse(CompanionAppScanner.isValidPkg("com.bad-char"))
        assertEquals("Hello World", CompanionAppScanner.sanitizeSingleLine("Hello\tWorld\n"))

        assertEquals(AudioManager.STREAM_MUSIC, CompanionTelemetryCollector.resolveStreamType("music"))
        assertEquals(AudioManager.STREAM_RING, CompanionTelemetryCollector.resolveStreamType(" RING "))
        assertEquals(AudioManager.STREAM_NOTIFICATION, CompanionTelemetryCollector.resolveStreamType("notification"))
        assertEquals(AudioManager.STREAM_ALARM, CompanionTelemetryCollector.resolveStreamType("alarm"))
        assertEquals(Int.MIN_VALUE, CompanionTelemetryCollector.resolveStreamType("unknown"))

        assertEquals(0, CompanionTelemetryCollector.clampVolume(-3, 0, 15))
        assertEquals(15, CompanionTelemetryCollector.clampVolume(99, 0, 15))
        assertEquals(7, CompanionTelemetryCollector.clampVolume(7, 0, 15))

        assertEquals("HomeWiFi_5G", CompanionTelemetryCollector.sanitizeWifiSsid("\"HomeWiFi_5G\""))
        assertEquals("", CompanionTelemetryCollector.sanitizeWifiSsid("<unknown ssid>"))
        assertEquals("", CompanionTelemetryCollector.sanitizeWifiSsid("0x"))
        assertEquals("", CompanionTelemetryCollector.sanitizeWifiSsid(null))
    }

    @Test
    fun diagnosticsSummary_includesPackageVersionCompanionCountsAdbAndRootProbeState() {
        val info = DeviceInfo(
            deviceName = "Find X8",
            brand = DeviceBrandInfo("OPPO", "OP", "oppo", true),
            marketName = "OPPO Find X8",
            modelCode = "PKX110",
            rawManufacturer = "OPPO",
            rawBrand = "OPPO",
            androidVersionLabel = "Android 15 (API 35)",
            sdkInt = 35,
            primaryAbi = "arm64-v8a",
        )
        val diagRootFree = DeviceCardPresentation.buildDiagnosticsSummary(
            deviceInfo = info,
            snapshot = StreamStatusSnapshot(serviceRunning = false),
            probedRecam = RecamRuntimeStatus(),
            endpoints = listOf(LocalEndpointInfo("wlan0", "192.168.1.88", "Wi-Fi", 2)),
            notificationsGranted = true,
            ignoringBatteryOptimizations = true,
            companionRunning = true,
            notificationListenerGranted = true,
            companionActiveClients = 2,
            companionActiveSubscribers = 1,
            adbDebugState = AdbDebugState.WIRELESS_ENABLED,
            rootProbed = false,
        )
        assertTrue(diagRootFree.contains("com.fengkaobanli.scrcpylink · v1.2.1 (4)"))
        assertTrue(diagRootFree.contains("伴生服务：运行中 · localabstract:scrcpy_companion · 协议 v3 · 活跃订阅 1 / 连接 2"))
        assertTrue(diagRootFree.contains("调试开关：无线调试已开启"))
        assertTrue(diagRootFree.contains("Root / LSPosed：未探测"))
        assertTrue(diagRootFree.contains("通知使用权已授权"))
    }
}
