package com.fengkaobanli.scrcpycam.ui

import com.fengkaobanli.scrcpycam.stream.VirtualCamEngine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TabAndEngineUiPolicyTest {

    @Test
    fun coldStartAndCompanionTab_neverTriggerRootProbe() {
        val policy = TabAndRootProbePolicy()
        assertEquals(MainTab.COMPANION, policy.currentTab)
        assertFalse(policy.rootProbed)

        assertFalse(policy.onColdStart())
        assertEquals(MainTab.COMPANION, policy.currentTab)
        assertFalse(policy.onResume(virtualCamRunning = false))
        assertFalse(policy.onExplicitRefresh(virtualCamRunning = false))
        assertFalse(policy.onSelectTab(MainTab.COMPANION, virtualCamRunning = false))
        assertFalse(policy.onDetectEnvironmentClicked())
        assertFalse(policy.rootProbed)
    }

    @Test
    fun enteringRootTabAndActions_triggerOnDemandRootProbeCorrectly() {
        val policy = TabAndRootProbePolicy()

        // First switch to Root Enhance triggers probe
        assertTrue(policy.onSelectTab(MainTab.ROOT_ENHANCE, virtualCamRunning = false))
        assertEquals(MainTab.ROOT_ENHANCE, policy.currentTab)

        // While probe is in flight, duplicate triggers are blocked
        policy.markProbeStarted()
        assertFalse(policy.onResume(virtualCamRunning = false))
        assertFalse(policy.onExplicitRefresh(virtualCamRunning = false))
        assertFalse(policy.onDetectEnvironmentClicked())

        policy.markProbeCompleted()
        assertTrue(policy.rootProbed)

        // Switching back to Companion and returning to Root Enhance does not re-probe automatically on tab switch
        assertFalse(policy.onSelectTab(MainTab.COMPANION, virtualCamRunning = false))
        assertFalse(policy.onResume(virtualCamRunning = false))
        assertFalse(policy.onSelectTab(MainTab.ROOT_ENHANCE, virtualCamRunning = false))

        // On Root Enhance tab: resume, toolbar refresh, and explicit Detect button trigger probe
        assertTrue(policy.onResume(virtualCamRunning = false))
        assertTrue(policy.onExplicitRefresh(virtualCamRunning = false))
        assertTrue(policy.onDetectEnvironmentClicked())

        // If virtual cam receiver service is already running, passive resume/refresh defer to live service ticks
        assertFalse(policy.onResume(virtualCamRunning = true))
        assertFalse(policy.onExplicitRefresh(virtualCamRunning = true))
        // Explicit Detect button remains allowed when user taps it directly
        assertTrue(policy.onDetectEnvironmentClicked())
    }

    @Test
    fun engineUiPolicy_adaptsHapticSwitchAndPreviewVisibilityByEngine() {
        // ReCam without live local preview frame: haptic enabled, preview black box collapsed
        val recamIdle = VirtualCamUiPolicy.resolve(
            engine = VirtualCamEngine.SYSTEM_RECAM,
            hasLivePreviewFrame = false,
        )
        assertTrue(recamIdle.hapticSwitchEnabled)
        assertFalse(recamIdle.hapticOnlyRecamHintVisible)
        assertFalse(recamIdle.previewCardVisible)

        // ReCam if a real preview frame is ever supplied: preview can display
        val recamWithFrame = VirtualCamUiPolicy.resolve(
            engine = VirtualCamEngine.SYSTEM_RECAM,
            hasLivePreviewFrame = true,
        )
        assertTrue(recamWithFrame.hapticSwitchEnabled)
        assertFalse(recamWithFrame.hapticOnlyRecamHintVisible)
        assertTrue(recamWithFrame.previewCardVisible)

        // LSPosed: haptic switch disabled & dimmed with hint, preview card visible
        val lsposed = VirtualCamUiPolicy.resolve(
            engine = VirtualCamEngine.LSPOSED,
            hasLivePreviewFrame = false,
        )
        assertFalse(lsposed.hapticSwitchEnabled)
        assertTrue(lsposed.hapticOnlyRecamHintVisible)
        assertTrue(lsposed.previewCardVisible)
    }
}
