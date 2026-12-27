package com.fengkaobanli.scrcpycam.companion

import android.content.Context
import android.content.ContextWrapper
import com.fengkaobanli.scrcpycam.stream.RecamRuntimeStatus
import com.fengkaobanli.scrcpycam.stream.StreamStatusSnapshot
import com.fengkaobanli.scrcpycam.stream.VirtualCamConfig
import com.fengkaobanli.scrcpycam.stream.VirtualCamEngine
import com.scrcpy.remote.companion.CompanionLaunchActivity
import com.scrcpy.remote.companion.CompanionTelemetryCollector
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class CompanionRemoteCamAndTelemetryTest {

    private class FakeRuntimeAdapter(
        var now: Long = 10_000L,
        var status: StreamStatusSnapshot = StreamStatusSnapshot(),
        var config: VirtualCamConfig = VirtualCamConfig(),
        var lsposedActive: Boolean = false,
        var onStartDirect: (Context) -> Unit = {},
        var onStopDirect: (Context) -> Unit = {},
        var onLaunchTrampoline: (Context, String) -> Unit = { _, _ -> },
    ) : CompanionRemoteCamController.RuntimeAdapter {
        var directStartCalls = 0
        var directStopCalls = 0
        var trampolineCalls = 0

        override fun nowMs(): Long = now
        override fun sleepMs(ms: Long) {
            now += ms
        }

        override fun currentStatus(): StreamStatusSnapshot = status
        override fun readConfig(context: Context?): VirtualCamConfig = config
        override fun isLsposedActive(): Boolean = lsposedActive

        override fun startRemoteCamDirect(context: Context) {
            directStartCalls++
            onStartDirect(context)
        }

        override fun stopRemoteCamDirect(context: Context) {
            directStopCalls++
            onStopDirect(context)
        }

        override fun launchRemoteCamTrampoline(context: Context, token: String) {
            trampolineCalls++
            onLaunchTrampoline(context, token)
        }
    }

    private val dummyContext: Context = ContextWrapper(null)

    @Before
    fun setUp() {
        CompanionRemoteCamController.resetForTest()
        CompanionRemoteCamController.confirmTimeoutOverrideMs = 50L
    }

    @After
    fun tearDown() {
        CompanionRemoteCamController.resetForTest()
    }

    @Test
    fun remoteCamStatus_isStrictlyReadOnlyAndNeverTriggersStartOrSu() {
        val fake = FakeRuntimeAdapter(
            status = StreamStatusSnapshot(
                serviceRunning = false,
                listenPort = 19527,
            ),
            config = VirtualCamConfig(
                listenPort = 19666,
                engine = VirtualCamEngine.SYSTEM_RECAM,
                hapticSyncEnabled = true,
            ),
            lsposedActive = false,
        )
        CompanionRemoteCamController.adapter = fake

        val res = CompanionRemoteCamController.handleRemoteCamStatus(dummyContext)
        assertTrue(res.ok)
        assertEquals("remote_cam_status", res.op)
        assertFalse(res.running)
        assertEquals(19666, res.port)
        assertEquals("system_recam", res.engine)
        assertFalse(res.streaming)
        assertTrue(res.hapticEnabled)
        assertEquals(0, fake.directStartCalls)
        assertEquals(0, fake.trampolineCalls)

        val json = res.toJsonString()
        assertTrue(json.contains("\"ok\":true"))
        assertTrue(json.contains("\"op\":\"remote_cam_status\""))
        assertTrue(json.contains("\"action\":\"remote_cam_status\""))
        assertTrue(json.contains("\"running\":false"))
        assertTrue(json.contains("\"port\":19666"))
        assertTrue(json.contains("\"engine\":\"system_recam\""))
        assertTrue(json.contains("\"streaming\":false"))
        assertTrue(json.contains("\"haptic_enabled\":true"))
    }

    @Test
    fun startRemoteCam_directStartSucceedsAndAlreadyRunningIsIdempotent() {
        val fake = FakeRuntimeAdapter(
            config = VirtualCamConfig(listenPort = 19527, engine = VirtualCamEngine.SYSTEM_RECAM),
        )
        fake.onStartDirect = {
            fake.status = StreamStatusSnapshot(
                serviceRunning = true,
                listenPort = 19527,
                config = fake.config,
            )
        }
        CompanionRemoteCamController.adapter = fake

        val started = CompanionRemoteCamController.handleStartRemoteCam(dummyContext)
        assertTrue(started.ok)
        assertTrue(started.running)
        assertFalse(started.starting)
        assertEquals(19527, started.port)
        assertEquals("system_recam", started.engine)
        assertEquals(CompanionRemoteCamController.LAUNCHED_VIA_DIRECT, started.launchedVia)
        assertEquals("", started.errorCode)
        assertEquals(1, fake.directStartCalls)

        val second = CompanionRemoteCamController.handleStartRemoteCam(dummyContext)
        assertTrue(second.ok)
        assertTrue(second.running)
        assertEquals(CompanionRemoteCamController.LAUNCHED_VIA_ALREADY_RUNNING, second.launchedVia)
        assertEquals(1, fake.directStartCalls)
    }

    @Test
    fun startRemoteCam_reportsReadableErrorsForLsposedInactiveAndMissingRoot() {
        val lsposedFake = FakeRuntimeAdapter(
            config = VirtualCamConfig(engine = VirtualCamEngine.LSPOSED),
            lsposedActive = false,
        )
        CompanionRemoteCamController.adapter = lsposedFake
        val lsposedRes = CompanionRemoteCamController.handleStartRemoteCam(dummyContext)
        assertFalse(lsposedRes.ok)
        assertFalse(lsposedRes.running)
        assertEquals(CompanionRemoteCamController.ERROR_LSPOSED_INACTIVE, lsposedRes.errorCode)
        assertTrue(lsposedRes.error.contains("LSPosed"))
        assertEquals(0, lsposedFake.directStartCalls)

        val noRootFake = FakeRuntimeAdapter(
            config = VirtualCamConfig(engine = VirtualCamEngine.SYSTEM_RECAM),
        )
        noRootFake.onStartDirect = {
            noRootFake.status = StreamStatusSnapshot(
                serviceRunning = true,
                listenPort = 19527,
                config = noRootFake.config,
                recamStatus = RecamRuntimeStatus(
                    rootAvailable = false,
                    errorMessage = "未检测到 Root 权限，请授权本应用 Root 或切换为 LSPosed 模式",
                ),
            )
        }
        CompanionRemoteCamController.adapter = noRootFake
        val rootRes = CompanionRemoteCamController.handleStartRemoteCam(dummyContext)
        assertFalse(rootRes.ok)
        assertEquals(CompanionRemoteCamController.ERROR_ROOT_UNAVAILABLE, rootRes.errorCode)
        assertTrue(rootRes.error.contains("Root"))
    }

    @Test
    fun startRemoteCam_fgsRestrictionFallsBackToAuthenticatedTrampoline() {
        val fake = FakeRuntimeAdapter(
            config = VirtualCamConfig(listenPort = 19527, engine = VirtualCamEngine.SYSTEM_RECAM),
        )
        fake.onStartDirect = {
            throw IllegalStateException("Background foreground service start not allowed")
        }
        fake.onLaunchTrampoline = { _, token ->
            // Simulate CompanionLaunchActivity consuming the single-use in-process token
            val target = CompanionLaunchActivity.resolveLaunchTarget(
                CompanionLaunchActivity.LAUNCH_MODE_REMOTE_CAM,
                token,
            )
            assertEquals(CompanionLaunchActivity.LaunchTarget.REMOTE_CAM_SERVICE, target)
            fake.status = StreamStatusSnapshot(
                serviceRunning = true,
                listenPort = 19527,
                config = fake.config,
            )
        }
        CompanionRemoteCamController.adapter = fake

        val res = CompanionRemoteCamController.handleStartRemoteCam(dummyContext)
        assertTrue(res.ok)
        assertTrue(res.running)
        assertEquals(CompanionRemoteCamController.LAUNCHED_VIA_TRAMPOLINE, res.launchedVia)
        assertEquals("", res.errorCode)
        assertEquals(1, fake.directStartCalls)
        assertEquals(1, fake.trampolineCalls)
    }

    @Test
    fun startRemoteCam_fgsTrampolineSuppressedOrThrowingReturnsFgsBlockedAndRevokesToken() {
        var issuedToken = ""
        val suppressedFake = FakeRuntimeAdapter(
            config = VirtualCamConfig(listenPort = 19527, engine = VirtualCamEngine.SYSTEM_RECAM),
        )
        suppressedFake.onStartDirect = {
            throw IllegalStateException("Background foreground service start not allowed")
        }
        suppressedFake.onLaunchTrampoline = { _, token ->
            // Simulate OEM silently dropping background startActivity (token never consumed)
            issuedToken = token
        }
        CompanionRemoteCamController.adapter = suppressedFake

        val suppressedRes = CompanionRemoteCamController.handleStartRemoteCam(dummyContext)
        assertFalse(suppressedRes.ok)
        assertFalse(suppressedRes.running)
        assertEquals(CompanionRemoteCamController.ERROR_FGS_START_BLOCKED, suppressedRes.errorCode)
        assertEquals(CompanionRemoteCamController.LAUNCHED_VIA_TRAMPOLINE_FAILED, suppressedRes.launchedVia)
        assertTrue(issuedToken.isNotEmpty())
        assertFalse(
            "Suppressed trampoline token must be revoked immediately",
            CompanionRemoteCamController.consumeInternalLaunchToken(issuedToken),
        )

        val throwingFake = FakeRuntimeAdapter()
        throwingFake.onStartDirect = {
            throw SecurityException("FGS background start not allowed")
        }
        throwingFake.onLaunchTrampoline = { _, token ->
            issuedToken = token
            throw SecurityException("Background activity launch blocked")
        }
        CompanionRemoteCamController.adapter = throwingFake

        val throwRes = CompanionRemoteCamController.handleStartRemoteCam(dummyContext)
        assertFalse(throwRes.ok)
        assertEquals(CompanionRemoteCamController.ERROR_FGS_START_BLOCKED, throwRes.errorCode)
        assertFalse(CompanionRemoteCamController.consumeInternalLaunchToken(issuedToken))
    }

    @Test
    fun stopRemoteCam_stopsRunningServiceAndIsIdempotentWhenStopped() {
        val fake = FakeRuntimeAdapter(
            status = StreamStatusSnapshot(serviceRunning = true, listenPort = 19527, streamActive = true),
        )
        fake.onStopDirect = {
            fake.status = StreamStatusSnapshot(serviceRunning = false, listenPort = 19527, streamActive = false)
        }
        CompanionRemoteCamController.adapter = fake

        val stopped = CompanionRemoteCamController.handleStopRemoteCam(dummyContext)
        assertTrue(stopped.ok)
        assertFalse(stopped.running)
        assertFalse(stopped.streaming)
        assertEquals(1, fake.directStopCalls)

        val again = CompanionRemoteCamController.handleStopRemoteCam(dummyContext)
        assertTrue(again.ok)
        assertFalse(again.running)
        assertEquals(1, fake.directStopCalls)
    }

    @Test
    fun launchActivityTrampoline_preservesLegacyDefaultAndRejectsForgedOrReplayedTokens() {
        val fake = FakeRuntimeAdapter(now = 50_000L)
        CompanionRemoteCamController.adapter = fake

        // Legacy behavior: no extra / empty / "companion" always launches CompanionService
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.COMPANION_SERVICE,
            CompanionLaunchActivity.resolveLaunchTarget(null, null),
        )
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.COMPANION_SERVICE,
            CompanionLaunchActivity.resolveLaunchTarget("", null),
        )
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.COMPANION_SERVICE,
            CompanionLaunchActivity.resolveLaunchTarget(CompanionLaunchActivity.LAUNCH_MODE_COMPANION, null),
        )

        // External forgery attempts without valid in-process token MUST be rejected
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.REJECTED,
            CompanionLaunchActivity.resolveLaunchTarget(CompanionLaunchActivity.LAUNCH_MODE_REMOTE_CAM, null),
        )
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.REJECTED,
            CompanionLaunchActivity.resolveLaunchTarget(CompanionLaunchActivity.LAUNCH_MODE_REMOTE_CAM, "forged-token"),
        )
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.REJECTED,
            CompanionLaunchActivity.resolveLaunchTarget("unknown_mode", "anything"),
        )

        // Valid single-use token succeeds once, replay fails
        val token = CompanionRemoteCamController.issueInternalLaunchToken()
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.REMOTE_CAM_SERVICE,
            CompanionLaunchActivity.resolveLaunchTarget(CompanionLaunchActivity.LAUNCH_MODE_REMOTE_CAM, token),
        )
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.REJECTED,
            CompanionLaunchActivity.resolveLaunchTarget(CompanionLaunchActivity.LAUNCH_MODE_REMOTE_CAM, token),
        )

        // Expired token fails
        val expiringToken = CompanionRemoteCamController.issueInternalLaunchToken()
        fake.now += 20_000L
        assertEquals(
            CompanionLaunchActivity.LaunchTarget.REJECTED,
            CompanionLaunchActivity.resolveLaunchTarget(CompanionLaunchActivity.LAUNCH_MODE_REMOTE_CAM, expiringToken),
        )
    }

    @Test
    fun telemetryPermissions_reportsAllFiveReadOnlyFieldsWithoutInvokingSu() {
        // Android 12 and below: post_notifications is always true
        assertTrue(CompanionTelemetryCollector.resolvePostNotificationsGranted(32, false))
        assertTrue(CompanionTelemetryCollector.resolvePostNotificationsGranted(26, false))
        // Android 13+: reflects runtime POST_NOTIFICATIONS permission
        assertFalse(CompanionTelemetryCollector.resolvePostNotificationsGranted(33, false))
        assertTrue(CompanionTelemetryCollector.resolvePostNotificationsGranted(33, true))
        assertFalse(CompanionTelemetryCollector.resolvePostNotificationsGranted(35, false))
        assertTrue(CompanionTelemetryCollector.resolvePostNotificationsGranted(35, true))

        val fake = FakeRuntimeAdapter(
            status = StreamStatusSnapshot(serviceRunning = true, listenPort = 19528),
        )
        CompanionRemoteCamController.adapter = fake

        val collected = CompanionTelemetryCollector.collectPermissionsSnapshot(null)
        assertTrue(collected.remoteCamRunning)
        assertEquals(19528, collected.remoteCamPort)
        assertEquals(3, collected.companionVersion)
        assertEquals(0, fake.directStartCalls)

        val serialized = CompanionTelemetryCollector.serializePermissionsJson(
            CompanionTelemetryCollector.PermissionsSnapshot(
                true,
                false,
                true,
                true,
                19527,
                3,
            ),
        )
        assertEquals(
            """{"type":"permissions","notification_listener":true,"post_notifications":false,"ignoring_battery_optimizations":true,"remote_cam_running":true,"remote_cam_port":19527,"companion_version":3}""",
            serialized,
        )
    }
}
