package com.fastpix.videoplayer

import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.drm.DrmSession
import androidx.media3.exoplayer.drm.DrmSessionEventListener
import androidx.media3.exoplayer.drm.DrmSessionManager
import com.fastpix.videoplayer.FastPixDrmGateRegistry.OpenDecision
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A gate opens only when asked (adoption) and once the player's SurfaceView is
 * bound, and a player is parked and unparked exactly once.
 */
class FastPixDrmGateRegistryTest {

    private object NoSessions : DrmSessionManager {
        override fun setPlayer(playbackLooper: Looper, playerId: PlayerId) = Unit
        override fun acquireSession(
            eventDispatcher: DrmSessionEventListener.EventDispatcher?,
            format: Format,
        ): DrmSession? = null
        override fun getCryptoType(format: Format): Int = C.CRYPTO_TYPE_NONE
    }

    private fun gated() = FastPixGatedDrmSessionManager(NoSessions, FastPixDrmGate())

    @Test
    fun `an unknown player is not gated`() {
        val registry = FastPixDrmGateRegistry()
        assertEquals(OpenDecision.NOT_GATED, registry.requestOpen(1, surfaceBound = true))
        assertFalse(registry.isClosed(1))
        assertFalse(registry.isPending(1))
        assertNull(registry.manager(1))
    }

    @Test
    fun `a gate opens at once when the SurfaceView is already bound`() {
        val registry = FastPixDrmGateRegistry()
        registry.register(1, gated())
        assertTrue(registry.isClosed(1))

        assertEquals(OpenDecision.OPEN_NOW, registry.requestOpen(1, surfaceBound = true))
        registry.open(1)
        assertFalse(registry.isClosed(1))
        assertEquals(OpenDecision.ALREADY_OPEN, registry.requestOpen(1, surfaceBound = true))
    }

    @Test
    fun `a gate requested before its SurfaceView binds waits for it`() {
        val registry = FastPixDrmGateRegistry()
        registry.register(1, gated())
        assertFalse(registry.isPending(1))

        assertEquals(OpenDecision.WAIT_FOR_SURFACE, registry.requestOpen(1, surfaceBound = false))
        assertTrue(registry.isPending(1))

        registry.open(1)
        assertFalse(registry.isPending(1))
    }

    @Test
    fun `a gate never asked for stays closed when a surface binds`() {
        val registry = FastPixDrmGateRegistry()
        registry.register(1, gated())
        // The factory asks isPending on every bind; a warm player has no view,
        // but nothing here may open it without adoption either way.
        assertFalse(registry.isPending(1))
        assertTrue(registry.isClosed(1))
    }

    @Test
    fun `a new source or disposal forgets the gate`() {
        val registry = FastPixDrmGateRegistry()
        registry.register(1, gated())
        registry.onNewSource(1)
        assertEquals(OpenDecision.NOT_GATED, registry.requestOpen(1, surfaceBound = true))

        registry.register(2, gated())
        registry.park(2)
        registry.forget(2)
        assertEquals(OpenDecision.NOT_GATED, registry.requestOpen(2, surfaceBound = true))
        assertFalse(registry.isParked(2))
    }

    @Test
    fun `a player is unparked exactly once`() {
        val registry = FastPixDrmGateRegistry()
        assertFalse(registry.unpark(3))
        registry.park(3)
        assertTrue(registry.isParked(3))
        assertTrue(registry.unpark(3))
        assertFalse(registry.unpark(3))
    }
}
