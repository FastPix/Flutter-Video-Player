package com.fastpix.videoplayer

import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.embedding.engine.FlutterEngine

/**
 * Which players are gated Widevine warms, and when each gate may open.
 *
 * Pure — no Android types — so every rule is unit-testable. [FastPixDrmGates]
 * does the Android side.
 *
 * ## When a gate opens
 *
 * Only after Dart asks (the warm player was adopted) *and* the player's
 * SurfaceView has bound its surface, so the secure decoder is configured on
 * the view that shows it rather than created without one and moved. A view
 * that never binds is covered by a timeout in [FastPixDrmGates].
 *
 * ## Parked players
 *
 * Before a gate opens, another L1 player that is alive but not playing has its
 * video track turned off, which releases its secure decoder; it is "parked"
 * until it is asked to play or given a new source.
 */
internal class FastPixDrmGateRegistry {

    enum class OpenDecision { NOT_GATED, ALREADY_OPEN, OPEN_NOW, WAIT_FOR_SURFACE }

    private class Entry(val manager: FastPixGatedDrmSessionManager) {
        var openRequested = false
    }

    private val entries = HashMap<Long, Entry>()
    private val parked = HashSet<Long>()

    fun register(textureId: Long, manager: FastPixGatedDrmSessionManager) {
        entries[textureId] = Entry(manager)
    }

    fun manager(textureId: Long): FastPixGatedDrmSessionManager? = entries[textureId]?.manager

    /** Whether [textureId] is a gated warm whose gate is still closed. */
    fun isClosed(textureId: Long): Boolean = entries[textureId]?.manager?.gate?.isOpen == false

    /** Dart asks to open [textureId]'s gate; [surfaceBound] says whether its view is ready. */
    fun requestOpen(textureId: Long, surfaceBound: Boolean): OpenDecision {
        val entry = entries[textureId] ?: return OpenDecision.NOT_GATED
        if (entry.manager.gate.isOpen) return OpenDecision.ALREADY_OPEN
        entry.openRequested = true
        return if (surfaceBound) OpenDecision.OPEN_NOW else OpenDecision.WAIT_FOR_SURFACE
    }

    /** Whether [textureId]'s gate is requested and still closed: open it now. */
    fun isPending(textureId: Long): Boolean {
        val entry = entries[textureId] ?: return false
        return entry.openRequested && !entry.manager.gate.isOpen
    }

    fun open(textureId: Long) {
        entries[textureId]?.manager?.gate?.open()
    }

    fun park(textureId: Long) {
        parked.add(textureId)
    }

    /** True when [textureId] was parked; it no longer is. */
    fun unpark(textureId: Long): Boolean = parked.remove(textureId)

    fun isParked(textureId: Long): Boolean = textureId in parked

    /** [textureId] has a new source: it is no longer a gated warm. */
    fun onNewSource(textureId: Long) {
        entries.remove(textureId)
    }

    /** [textureId]'s player is gone. */
    fun forget(textureId: Long) {
        entries.remove(textureId)
        parked.remove(textureId)
    }
}

/**
 * The Android side of gated Widevine warm players: registration from the
 * session patch, status and opening for Dart, surface binding from the
 * SurfaceView factory, and the decoder handover. Main thread only.
 */
@OptIn(UnstableApi::class)
internal class FastPixDrmGates(
    private val engine: () -> FlutterEngine?,
    private val surfaces: FastPixDrmSurfaceViewFactory,
) {
    private val registry = FastPixDrmGateRegistry()
    private val main = Handler(Looper.getMainLooper())

    /** The session patch built a gated session manager for [textureId]. */
    fun register(textureId: Long, manager: FastPixGatedDrmSessionManager) {
        registry.register(textureId, manager)
        Log.i(TAG, "player $textureId: gated warm — licence and buffer ahead, decoder at adoption")
    }

    /**
     * What Dart needs to decide whether [textureId]'s warm is ready: whether it
     * is gated at all, whether the licence is in, how much is buffered, whether
     * it is still loading, and any failure.
     */
    fun status(textureId: Long): Map<String, Any?> {
        val manager = registry.manager(textureId) ?: return mapOf(KEY_GATED to false)
        val exo = FastPixEngineAccess.exoPlayer(engine(), textureId)
        // Null when nothing failed. Typed explicitly: the engine's
        // `playerError` is a Java getter, and without the type it reads as
        // never-null.
        val error: Throwable? = manager.error() ?: exo?.playerError
        return mapOf(
            KEY_GATED to true,
            KEY_OPEN to manager.gate.isOpen,
            KEY_KEYS_LOADED to manager.keysLoaded(),
            KEY_BUFFERED_MS to (exo?.totalBufferedDuration ?: 0L),
            KEY_LOADING to (exo?.isLoading ?: false),
            // Null when nothing failed, never the string "null".
            KEY_ERROR to error?.toString(),
        )
    }

    /**
     * Dart adopted [textureId]: open its gate now if its SurfaceView is bound,
     * otherwise when it binds, or after [OPEN_TIMEOUT_MS] at the latest. False
     * when [textureId] is not a gated warm.
     */
    fun requestOpen(textureId: Long): Boolean {
        return when (registry.requestOpen(textureId, surfaces.hasBoundSurface(textureId))) {
            FastPixDrmGateRegistry.OpenDecision.NOT_GATED -> false
            FastPixDrmGateRegistry.OpenDecision.ALREADY_OPEN -> true
            FastPixDrmGateRegistry.OpenDecision.OPEN_NOW -> {
                open(textureId, "SurfaceView already bound")
                true
            }
            FastPixDrmGateRegistry.OpenDecision.WAIT_FOR_SURFACE -> {
                Log.i(TAG, "player $textureId: gate opens when its SurfaceView binds")
                main.postDelayed({
                    if (registry.isPending(textureId)) open(textureId, "no SurfaceView after ${OPEN_TIMEOUT_MS}ms")
                }, OPEN_TIMEOUT_MS)
                true
            }
        }
    }

    /** The SurfaceView factory bound a surface to [textureId]. */
    fun onSurfaceBound(textureId: Long) {
        if (registry.isPending(textureId)) open(textureId, "SurfaceView bound")
    }

    /** [textureId] is asked to play: a parked player gets its video back first. */
    fun onPlay(textureId: Long) {
        unpark(textureId, "play")
    }

    /** [textureId] is given a new source. */
    fun onNewSource(textureId: Long) {
        unpark(textureId, "new source")
        registry.onNewSource(textureId)
    }

    /** [textureId]'s player was disposed. */
    fun forget(textureId: Long) {
        registry.forget(textureId)
    }

    private fun open(textureId: Long, reason: String) {
        parkIdleL1Players(except = textureId)
        registry.open(textureId)
        Log.i(TAG, "player $textureId: gate OPEN ($reason) — the secure decoder starts now")
    }

    /**
     * Releases the secure decoders of L1 players that are alive but not
     * playing — a paused video the viewer left, say — so the decoder about to
     * start does not compete with them for secure memory. A player that is
     * playing is never touched.
     */
    private fun parkIdleL1Players(except: Long) {
        for (other in surfaces.l1Sessions()) {
            if (other == except || registry.isClosed(other) || registry.isParked(other)) continue
            val exo = FastPixEngineAccess.exoPlayer(engine(), other) ?: continue
            if (exo.playWhenReady) {
                Log.w(TAG, "player $other: still playing at L1 while player $except starts")
                continue
            }
            if (setVideoEnabled(exo, other, enabled = false)) {
                registry.park(other)
                Log.i(TAG, "player $other: parked — video off, secure decoder released")
            }
        }
    }

    private fun unpark(textureId: Long, reason: String) {
        if (!registry.unpark(textureId)) return
        val exo = FastPixEngineAccess.exoPlayer(engine(), textureId) ?: return
        if (setVideoEnabled(exo, textureId, enabled = true)) {
            Log.i(TAG, "player $textureId: unparked ($reason) — video on")
        }
    }

    private fun setVideoEnabled(exo: ExoPlayer, textureId: Long, enabled: Boolean): Boolean = try {
        exo.trackSelectionParameters = exo.trackSelectionParameters
            .buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, !enabled)
            .build()
        true
    } catch (error: RuntimeException) {
        // A player the engine already released, for one.
        Log.w(TAG, "player $textureId: could not turn video ${if (enabled) "on" else "off"}", error)
        false
    }

    companion object {
        private const val TAG = "FastPixWidevine"

        /** How long an adopted gate waits for its SurfaceView before opening anyway. */
        const val OPEN_TIMEOUT_MS = 1_500L

        const val KEY_GATED = "gated"
        const val KEY_OPEN = "open"
        const val KEY_KEYS_LOADED = "keysLoaded"
        const val KEY_BUFFERED_MS = "bufferedMs"
        const val KEY_LOADING = "loading"
        const val KEY_ERROR = "error"
    }
}
