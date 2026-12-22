package com.fastpix.videoplayer

import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManager
import androidx.media3.exoplayer.drm.DummyExoMediaDrm
import androidx.media3.exoplayer.drm.ExoMediaDrm
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.HttpMediaDrmCallback
import androidx.media3.exoplayer.drm.UnsupportedDrmException
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Lifts better_player_plus 1.2.1's forced Widevine L3 on L1 devices.
 *
 * ## How
 *
 * Every call from the engine's Dart side reaches its native side over
 * `better_player_channel`. This takes that channel over and hands every call
 * to the engine's own handler — the engine's `BetterPlayerPlugin`, whose
 * `onMethodCall` is public — so the engine behaves exactly as before. The one
 * exception is a Widevine `setDataSource` on an L1 device: there it first
 * writes a Widevine session manager without the forced L3 into the player, and
 * forwards the call rewritten so the engine uses it. [FastPixWidevineArgs]
 * explains the rewrite.
 *
 * It plays the role `-[AVAssetResourceLoader setDelegate:queue:]` interception
 * plays for FairPlay on iOS (ios/Classes/FastPixFairPlayPatch.m).
 *
 * ## When
 *
 * Installed only on request — [install], from Dart's `ensureWidevinePatch`,
 * which Dart sends only for a Widevine source on an L1 device — and refused
 * natively unless the device measured L1 with every engine field reachable. An
 * L3 device never has its channel taken over at all. Re-installing is
 * idempotent, and Dart does it before each Widevine source, so a channel the
 * engine re-registered is taken back before it matters.
 *
 * ## Failure
 *
 * Any failure forwards the original call unchanged, and playback is the
 * engine's own: Widevine at L3, as in 1.2.0. Nothing here can turn working
 * playback into broken playback.
 *
 * ## Gated warm players
 *
 * A warm player marked by Dart (see [FastPixWidevineArgs.GATED_WARM_MARKER])
 * gets the same session manager wrapped in a [FastPixGatedDrmSessionManager],
 * registered with [gates]: it fetches its licence and buffers, but creates no
 * secure decoder until it is adopted. This also tells [gates] when a player is
 * asked to play, is given a new source or is disposed, for the decoder
 * handover.
 */
@OptIn(UnstableApi::class)
internal class FastPixWidevinePatch(
    private val messenger: BinaryMessenger,
    private val engine: () -> FlutterEngine?,
    private val surfaces: FastPixDrmSurfaceViewFactory,
    private val gates: FastPixDrmGates,
) {
    private var channel: MethodChannel? = null
    private var engineHandler: MethodChannel.MethodCallHandler? = null

    /**
     * Takes `better_player_channel` over, or takes it back if the engine
     * re-registered. True when installed.
     */
    fun install(): Boolean {
        if (FastPixWidevineSupport.cachedOrNull()?.l1Active != true) {
            Log.i(TAG, "not installed: this device does not play Widevine through the L1 patches")
            return false
        }
        val handler = FastPixEngineAccess.plugin(engine()) as? MethodChannel.MethodCallHandler
        if (handler == null) {
            Log.w(TAG, "not installed: the engine plugin is not attached to this Flutter engine")
            return false
        }
        engineHandler = handler
        val target = channel ?: MethodChannel(messenger, ENGINE_CHANNEL).also { channel = it }
        target.setMethodCallHandler(::onMethodCall)
        return true
    }

    /** Hands the channel back to the engine's own handler. */
    fun uninstall() {
        channel?.setMethodCallHandler(engineHandler)
        channel = null
        engineHandler = null
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val handler = engineHandler
        if (handler == null) {
            result.notImplemented()
            return
        }
        val l1Active = FastPixWidevineSupport.cachedOrNull()?.l1Active == true
        val decision = try {
            FastPixWidevineArgs.decide(call.method, call.arguments, l1Active)
        } catch (error: RuntimeException) {
            Log.w(TAG, "could not read ${call.method}; passing it through", error)
            FastPixWidevineArgs.Decision.PassThrough
        }
        when (decision) {
            FastPixWidevineArgs.Decision.PassThrough -> {
                val textureId = textureIdOf(call)
                if (textureId != null) {
                    when (call.method) {
                        // A source that is not an L1 session draws on the texture
                        // again unless a SurfaceView is showing this player.
                        FastPixWidevineArgs.SET_DATA_SOURCE -> {
                            gates.onNewSource(textureId)
                            surfaces.onNonL1Source(textureId)
                        }
                        // A parked player gets its video back before it plays.
                        PLAY -> gates.onPlay(textureId)
                    }
                }
                handler.onMethodCall(call, result)
                if (call.method == DISPOSE && textureId != null) {
                    surfaces.forget(textureId)
                    gates.forget(textureId)
                }
            }
            is FastPixWidevineArgs.Decision.Rewrite ->
                forwardWithUnforcedSession(handler, call, decision, result)
        }
    }

    private fun textureIdOf(call: MethodCall): Long? =
        ((call.arguments as? Map<*, *>)?.get(FastPixWidevineArgs.TEXTURE_ID) as? Number)?.toLong()

    /**
     * Writes an unforced Widevine session manager into the player, then forwards
     * the rewritten call. Forwards the original call instead if anything fails.
     */
    private fun forwardWithUnforcedSession(
        handler: MethodChannel.MethodCallHandler,
        original: MethodCall,
        rewrite: FastPixWidevineArgs.Decision.Rewrite,
        result: MethodChannel.Result,
    ) {
        gates.onNewSource(rewrite.textureId)
        var gated: FastPixGatedDrmSessionManager? = null
        val injected = try {
            val player = FastPixEngineAccess.player(engine(), rewrite.textureId)
            var manager = sessionManager(rewrite.licenseUrl, rewrite.drmHeaders)
            if (rewrite.gated) {
                manager = FastPixGatedDrmSessionManager(manager, FastPixDrmGate()).also { gated = it }
            }
            player != null && FastPixEngineAccess.setDrmSessionManager(player, manager)
        } catch (error: RuntimeException) {
            Log.w(TAG, "player ${rewrite.textureId}: session manager not built", error)
            false
        }
        if (!injected) {
            Log.w(
                TAG,
                "player ${rewrite.textureId}: L1 patch stood down; the engine plays this " +
                    "source at its forced L3",
            )
            surfaces.onNonL1Source(rewrite.textureId)
            // Never the gate marker: the engine must see the real URI.
            val fallback = rewrite.fallbackArguments
            handler.onMethodCall(
                if (fallback == null) original else MethodCall(original.method, fallback),
                result,
            )
            return
        }
        gated?.let { gates.register(rewrite.textureId, it) }
        Log.i(TAG, "player ${rewrite.textureId}: Widevine session without forced L3")
        // So the secure decoder is configured on the SurfaceView, not created on
        // the texture and moved.
        surfaces.prepareForL1Session(rewrite.textureId)
        handler.onMethodCall(MethodCall(original.method, rewrite.arguments), result)
    }

    /**
     * The engine's own Widevine session manager, minus the forced L3.
     *
     * Mirrors better_player_plus 1.2.1's `BetterPlayer.setDataSource` — the same
     * HTTP data source, licence headers and single-session mode — so the only
     * difference is the security level, which `MediaDrm` then opens at the
     * device's highest. Licence exchanges are logged under `FastPixLicense`.
     */
    private fun sessionManager(
        licenseUrl: String,
        drmHeaders: Map<String, String>,
    ): DrmSessionManager {
        val http = HttpMediaDrmCallback(licenseUrl, DefaultHttpDataSource.Factory())
        for ((key, value) in drmHeaders) http.setKeyRequestProperty(key, value)
        return DefaultDrmSessionManager.Builder()
            .setUuidAndExoMediaDrmProvider(C.WIDEVINE_UUID, ExoMediaDrm.Provider { uuid ->
                try {
                    FrameworkMediaDrm.newInstance(uuid).also(::logSecurityLevel)
                } catch (_: UnsupportedDrmException) {
                    DummyExoMediaDrm()
                }
            })
            .setMultiSession(false)
            .build(FastPixLicenseLoggingCallback(http, licenseUrl))
    }

    /**
     * Logs the session's security and HDCP levels. A licence policy may require
     * an HDCP level the current display path cannot provide, which shows as
     * video that decodes but never appears.
     */
    private fun logSecurityLevel(drm: FrameworkMediaDrm) {
        fun property(name: String): String = try {
            drm.getPropertyString(name)
        } catch (_: RuntimeException) {
            // Not every CDM exposes every property; logging only.
            "?"
        }
        Log.i(
            TAG,
            "Widevine session securityLevel=${property("securityLevel")} " +
                "hdcpLevel=${property("hdcpLevel")} maxHdcpLevel=${property("maxHdcpLevel")}",
        )
    }

    private companion object {
        const val TAG = "FastPixWidevine"
        const val ENGINE_CHANNEL = "better_player_channel"
        const val DISPOSE = "dispose"
        const val PLAY = "play"
    }
}
