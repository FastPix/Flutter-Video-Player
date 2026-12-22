package com.fastpix.videoplayer

import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.Format
import androidx.media3.common.util.UnstableApi
import androidx.media3.decoder.CryptoConfig
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.drm.DrmSession
import androidx.media3.exoplayer.drm.DrmSessionEventListener
import androidx.media3.exoplayer.drm.DrmSessionManager
import java.util.IdentityHashMap
import java.util.UUID

/**
 * Whether a gated Widevine warm player may create its decoder yet.
 *
 * Closed when the warm player is built; opened once, at adoption, and never
 * closed again. Read on the playback thread, written on the main thread.
 */
internal class FastPixDrmGate {
    @Volatile
    var isOpen: Boolean = false
        private set

    fun open() {
        isOpen = true
    }
}

/**
 * A Widevine session that hides itself from the decoder until [gate] opens.
 *
 * ## Why
 *
 * At L1 every decoder of protected video is a hardware-secure one, drawn from a
 * small pool of secure memory. A warm player that creates its decoder while
 * another video plays can exhaust that pool and fail the visible video (moto
 * g71: `DECODER_INIT_FAILED`, QC2 err -12). Everything else a warm player
 * does — playlists, the licence, buffering segments — costs no secure memory.
 *
 * ## How
 *
 * media3 creates a decoder for protected content only once the content's DRM
 * session hands over its `CryptoConfig`; while that is null and there is no
 * error, `MediaCodecRenderer` waits and asks again on every playback loop
 * (`initMediaCryptoIfDrmSessionReady`, media3 1.10.0). Loading does not wait:
 * only reading encrypted samples out of the buffer does
 * (`SampleQueue.mayReadSample`). So until the gate opens this reports the
 * session as still opening and hands over no `CryptoConfig`, while [delegate]
 * — the real session — opens underneath and acquires the licence. When the
 * gate opens, everything passes straight through, and the renderer creates its
 * decoder on its next loop from data that is already buffered.
 *
 * Errors are never hidden: a failed [delegate] reports its failure at once, so
 * a warm that cannot play fails the warm, not the later playback.
 */
@OptIn(UnstableApi::class)
internal class FastPixGatedDrmSession(
    val delegate: DrmSession,
    private val gate: FastPixDrmGate,
) : DrmSession {

    override fun getState(): Int {
        val state = delegate.state
        if (gate.isOpen) return state
        return when (state) {
            DrmSession.STATE_ERROR, DrmSession.STATE_RELEASED -> state
            else -> DrmSession.STATE_OPENING
        }
    }

    override fun playClearSamplesWithoutKeys(): Boolean =
        gate.isOpen && delegate.playClearSamplesWithoutKeys()

    override fun getError(): DrmSession.DrmSessionException? = delegate.error

    override fun getSchemeUuid(): UUID = delegate.schemeUuid

    override fun getCryptoConfig(): CryptoConfig? =
        if (gate.isOpen) delegate.cryptoConfig else null

    override fun queryKeyStatus(): Map<String, String>? = delegate.queryKeyStatus()

    override fun getOfflineLicenseKeySetId(): ByteArray? = delegate.offlineLicenseKeySetId

    override fun requiresSecureDecoder(mimeType: String): Boolean =
        delegate.requiresSecureDecoder(mimeType)

    override fun acquire(eventDispatcher: DrmSessionEventListener.EventDispatcher?) =
        delegate.acquire(eventDispatcher)

    override fun release(eventDispatcher: DrmSessionEventListener.EventDispatcher?) =
        delegate.release(eventDispatcher)
}

/**
 * A session manager whose sessions are [FastPixGatedDrmSession]s behind [gate].
 *
 * Everything else is [delegate]'s: the licence server, headers, security level
 * and session reuse are exactly those of an ungated L1 player.
 *
 * media3 compares sessions by identity — a different object reads as a DRM
 * change, which can rebuild the decoder — so the same underlying session is
 * always handed out as the same wrapper.
 */
@OptIn(UnstableApi::class)
internal class FastPixGatedDrmSessionManager(
    private val delegate: DrmSessionManager,
    val gate: FastPixDrmGate,
) : DrmSessionManager {

    private val wrappers = IdentityHashMap<DrmSession, FastPixGatedDrmSession>()

    override fun setPlayer(playbackLooper: Looper, playerId: PlayerId) =
        delegate.setPlayer(playbackLooper, playerId)

    override fun prepare() = delegate.prepare()

    override fun release() = delegate.release()

    override fun preacquireSession(
        eventDispatcher: DrmSessionEventListener.EventDispatcher?,
        format: Format,
    ): DrmSessionManager.DrmSessionReference = delegate.preacquireSession(eventDispatcher, format)

    override fun acquireSession(
        eventDispatcher: DrmSessionEventListener.EventDispatcher?,
        format: Format,
    ): DrmSession? {
        // Null for a clear format; there is nothing to gate.
        val session = delegate.acquireSession(eventDispatcher, format) ?: return null
        synchronized(wrappers) {
            wrappers.keys.removeAll { it.state == DrmSession.STATE_RELEASED }
            return wrappers.getOrPut(session) { FastPixGatedDrmSession(session, gate) }
        }
    }

    override fun getCryptoType(format: Format): Int = delegate.getCryptoType(format)

    /** Whether a real session underneath holds its keys: the licence is in. */
    fun keysLoaded(): Boolean = synchronized(wrappers) {
        wrappers.keys.any { it.state == DrmSession.STATE_OPENED_WITH_KEYS }
    }

    /** The first failure of a real session underneath, or null. */
    fun error(): Throwable? = synchronized(wrappers) {
        wrappers.keys.firstNotNullOfOrNull { session ->
            if (session.state == DrmSession.STATE_ERROR) session.error else null
        }
    }
}
