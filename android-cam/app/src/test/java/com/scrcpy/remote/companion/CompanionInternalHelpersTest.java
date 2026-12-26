package com.scrcpy.remote.companion;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

import java.util.ArrayList;
import java.util.List;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class CompanionInternalHelpersTest {

    @Before
    public void setUp() {
        CompanionService.resetStateForTest();
    }

    @After
    public void tearDown() {
        CompanionService.resetStateForTest();
    }

    @Test
    public void isIgnoredSelfPackage_filtersAllThreeGenerationsOfSelfPackages() {
        assertTrue(CompanionNotificationListener.isIgnoredSelfPackage(null, "com.fengkaobanli.scrcpylink"));
        assertTrue(CompanionNotificationListener.isIgnoredSelfPackage(null, "com.fengkaobanli.scrcpycam"));
        assertTrue(CompanionNotificationListener.isIgnoredSelfPackage(null, "com.scrcpy.remote.companion"));
        assertTrue(CompanionNotificationListener.isIgnoredSelfPackage(null, ""));
        assertTrue(CompanionNotificationListener.isIgnoredSelfPackage(null, null));
        assertFalse(CompanionNotificationListener.isIgnoredSelfPackage(null, "com.tencent.mm"));
        assertFalse(CompanionNotificationListener.isIgnoredSelfPackage(null, "com.spotify.music"));
    }

    @Test
    public void connectionStateCounters_trackClientsSubscribersAndNotifyListeners() {
        List<CompanionService.ConnectionState> events = new ArrayList<>();
        CompanionService.ConnectionStateListener listener = events::add;
        CompanionService.addConnectionStateListener(listener);

        assertFalse(CompanionService.isRunning());
        assertEquals(0, CompanionService.getActiveClientCount());
        assertEquals(0, CompanionService.getActiveSubscriberCount());

        CompanionService.publishRunningState(true);
        assertTrue(CompanionService.isRunning());
        assertFalse(CompanionService.getConnectionStateSnapshot().isConnected());

        CompanionService.onClientConnected();
        assertEquals(1, CompanionService.getActiveClientCount());
        assertTrue(CompanionService.getConnectionStateSnapshot().isConnected());

        CompanionService.onSubscriberStarted();
        assertEquals(1, CompanionService.getActiveSubscriberCount());
        assertEquals(1, CompanionService.getConnectionStateSnapshot().activeSubscriberCount);

        CompanionService.onClientConnected();
        assertEquals(2, CompanionService.getActiveClientCount());

        CompanionService.onSubscriberEnded();
        CompanionService.onClientDisconnected();
        assertEquals(1, CompanionService.getActiveClientCount());
        assertEquals(0, CompanionService.getActiveSubscriberCount());

        // Underflow guard: disconnecting more times than connected never drops below 0
        CompanionService.onClientDisconnected();
        CompanionService.onClientDisconnected();
        CompanionService.onSubscriberEnded();
        assertEquals(0, CompanionService.getActiveClientCount());
        assertEquals(0, CompanionService.getActiveSubscriberCount());

        // Stopping service resets all active counters to 0
        CompanionService.onClientConnected();
        CompanionService.onSubscriberStarted();
        CompanionService.publishRunningState(false);
        assertFalse(CompanionService.isRunning());
        assertEquals(0, CompanionService.getActiveClientCount());
        assertEquals(0, CompanionService.getActiveSubscriberCount());
        assertFalse(CompanionService.getConnectionStateSnapshot().isConnected());

        assertTrue("Expected state listener callbacks to fire", events.size() >= 6);
        CompanionService.ConnectionState last = events.get(events.size() - 1);
        assertFalse(last.running);
        assertEquals(0, last.activeClientCount);
        assertEquals(0, last.activeSubscriberCount);

        CompanionService.removeConnectionStateListener(listener);
    }
}
