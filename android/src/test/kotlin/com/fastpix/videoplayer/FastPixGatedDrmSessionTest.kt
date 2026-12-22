package com.fastpix.videoplayer

import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.PlaybackException
import androidx.media3.decoder.CryptoConfig
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.drm.DrmSession
import androidx.media3.exoplayer.drm.DrmSessionEventListener
import androidx.media3.exoplayer.drm.DrmSessionManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

/**
 * Until its gate opens, a gated session must look "still opening" to media3 —
 * no `CryptoConfig`, so no decoder — while every failure stays visible. Once
 * open, it is the real session in every respect.
 */
class FastPixGatedDrmSessionTest {

    private class FakeSession : DrmSession {
        var sessionState = DrmSession.STATE_OPENED_WITH_KEYS
        var sessionError: DrmSession.DrmSessionException? = null
        val crypto = object : CryptoConfig {}
        var references = 0

        override fun getState(): Int = sessionState
        override fun playClearSamplesWithoutKeys(): Boolean = true
        override fun getError(): DrmSession.DrmSessionException? = sessionError
        override fun getSchemeUuid(): UUID = C.WIDEVINE_UUID
        override fun getCryptoConfig(): CryptoConfig = crypto
        override fun queryKeyStatus(): Map<String, String> = mapOf("k" to "v")
        override fun getOfflineLicenseKeySetId(): ByteArray? = null
        override fun requiresSecureDecoder(mimeType: String): Boolean = true
        override fun acquire(eventDispatcher: DrmSessionEventListener.EventDispatcher?) {
            references++
        }
        override fun release(eventDispatcher: DrmSessionEventListener.EventDispatcher?) {
            references--
        }
    }

    private class FakeManager : DrmSessionManager {
        var next: DrmSession? = FakeSession()
        override fun setPlayer(playbackLooper: Looper, playerId: PlayerId) = Unit
        override fun acquireSession(
            eventDispatcher: DrmSessionEventListener.EventDispatcher?,
            format: Format,
        ): DrmSession? = next
        override fun getCryptoType(format: Format): Int = C.CRYPTO_TYPE_FRAMEWORK
    }

    private val format: Format = Format.Builder().build()

    @Test
    fun `a closed gate hides the session from the decoder`() {
        val real = FakeSession()
        val gated = FastPixGatedDrmSession(real, FastPixDrmGate())

        assertEquals(DrmSession.STATE_OPENING, gated.state)
        assertNull(gated.cryptoConfig)
        assertFalse(gated.playClearSamplesWithoutKeys())

        // Licence still in progress underneath: still opening.
        real.sessionState = DrmSession.STATE_OPENED
        assertEquals(DrmSession.STATE_OPENING, gated.state)
    }

    @Test
    fun `a closed gate never hides a failure or a release`() {
        val real = FakeSession()
        val gated = FastPixGatedDrmSession(real, FastPixDrmGate())
        val failure = DrmSession.DrmSessionException(
            IllegalStateException("licence refused"),
            PlaybackException.ERROR_CODE_DRM_LICENSE_ACQUISITION_FAILED,
        )
        real.sessionState = DrmSession.STATE_ERROR
        real.sessionError = failure

        assertEquals(DrmSession.STATE_ERROR, gated.state)
        assertSame(failure, gated.error)

        real.sessionState = DrmSession.STATE_RELEASED
        assertEquals(DrmSession.STATE_RELEASED, gated.state)
    }

    @Test
    fun `an open gate passes everything through`() {
        val real = FakeSession()
        val gate = FastPixDrmGate()
        val gated = FastPixGatedDrmSession(real, gate)
        gate.open()

        assertEquals(DrmSession.STATE_OPENED_WITH_KEYS, gated.state)
        assertSame(real.crypto, gated.cryptoConfig)
        assertTrue(gated.playClearSamplesWithoutKeys())
        assertEquals(C.WIDEVINE_UUID, gated.schemeUuid)
        assertEquals(mapOf("k" to "v"), gated.queryKeyStatus())
        assertTrue(gated.requiresSecureDecoder("video/avc"))
    }

    @Test
    fun `references are the real session's`() {
        val real = FakeSession()
        val gated = FastPixGatedDrmSession(real, FastPixDrmGate())
        gated.acquire(null)
        gated.acquire(null)
        gated.release(null)
        assertEquals(1, real.references)
    }

    @Test
    fun `the manager hands out one wrapper per real session`() {
        val delegate = FakeManager()
        val manager = FastPixGatedDrmSessionManager(delegate, FastPixDrmGate())

        val first = manager.acquireSession(null, format)
        val again = manager.acquireSession(null, format)
        assertTrue(first is FastPixGatedDrmSession)
        assertSame(first, again)

        delegate.next = FakeSession()
        assertNotSame(first, manager.acquireSession(null, format))
    }

    @Test
    fun `a clear format gets no session`() {
        val delegate = FakeManager().apply { next = null }
        val manager = FastPixGatedDrmSessionManager(delegate, FastPixDrmGate())
        assertNull(manager.acquireSession(null, format))
    }

    @Test
    fun `the manager reports the licence and failures of its real sessions`() {
        val delegate = FakeManager()
        val real = delegate.next as FakeSession
        real.sessionState = DrmSession.STATE_OPENED
        val manager = FastPixGatedDrmSessionManager(delegate, FastPixDrmGate())
        manager.acquireSession(null, format)

        assertFalse(manager.keysLoaded())
        assertNull(manager.error())

        real.sessionState = DrmSession.STATE_OPENED_WITH_KEYS
        assertTrue(manager.keysLoaded())

        val failure = DrmSession.DrmSessionException(
            IllegalStateException("licence refused"),
            PlaybackException.ERROR_CODE_DRM_LICENSE_ACQUISITION_FAILED,
        )
        real.sessionState = DrmSession.STATE_ERROR
        real.sessionError = failure
        assertSame(failure, manager.error())
    }
}
