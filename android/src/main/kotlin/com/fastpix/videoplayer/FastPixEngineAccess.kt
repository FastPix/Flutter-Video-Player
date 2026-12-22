package com.fastpix.videoplayer

import android.util.Log
import android.util.LongSparseArray
import android.view.Surface
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.drm.DrmSessionManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import java.lang.reflect.Field

/**
 * The one place this package reaches into better_player_plus's private state.
 *
 * The engine keeps its players in a private registry (`BetterPlayerPlugin
 * .videoPlayers`) and, on each player, its `ExoPlayer`, its Widevine session
 * manager and the Flutter texture's `Surface` in private fields. Features that
 * need them — the prerender first-frame detector, and the Widevine L1 session
 * and SurfaceView patches — reach them through here, so there is one lookup and
 * one failure path to maintain.
 *
 * The engine is pinned to 1.2.1 for this reason (see pubspec.yaml), and
 * `FastPixEngineAccessTest` reflects every field against it. Any failure answers
 * null or false; callers then stand down and leave playback to the engine.
 */
@OptIn(UnstableApi::class)
internal object FastPixEngineAccess {
    private const val TAG = "FastPixEngineAccess"

    const val PLUGIN_CLASS = "uz.shs.better_player_plus.BetterPlayerPlugin"
    const val PLAYER_CLASS = "uz.shs.better_player_plus.BetterPlayer"
    const val PLAYERS_FIELD = "videoPlayers"
    const val EXO_PLAYER_FIELD = "exoPlayer"
    const val DRM_SESSION_MANAGER_FIELD = "drmSessionManager"
    const val SURFACE_FIELD = "surface"

    @Suppress("UNCHECKED_CAST")
    val pluginClass: Class<out FlutterPlugin>? =
        loadClass(PLUGIN_CLASS) as Class<out FlutterPlugin>?

    private val playersField: Field? = field(PLUGIN_CLASS, PLAYERS_FIELD)
    private val exoPlayerField: Field? = field(PLAYER_CLASS, EXO_PLAYER_FIELD)
    private val drmSessionManagerField: Field? = field(PLAYER_CLASS, DRM_SESSION_MANAGER_FIELD)
    private val surfaceField: Field? = field(PLAYER_CLASS, SURFACE_FIELD)

    /** Whether players and their `ExoPlayer` can be reached. */
    fun hasPlayerAccess(): Boolean =
        pluginClass != null && playersField != null && exoPlayerField != null

    /**
     * Whether everything the Widevine L1 patches need can be reached: players,
     * their `ExoPlayer`, their DRM session manager and their texture surface.
     */
    fun isSupported(): Boolean =
        hasPlayerAccess() && drmSessionManagerField != null && surfaceField != null

    /** The engine's plugin instance on [engine], or null. */
    fun plugin(engine: FlutterEngine?): FlutterPlugin? {
        val type = pluginClass ?: return null
        return engine?.plugins?.get(type)
    }

    /** The engine's player object for [textureId], or null. */
    fun player(engine: FlutterEngine?, textureId: Long): Any? = guarded("player $textureId") {
        val plugin = plugin(engine) ?: return@guarded null
        val registry = playersField?.get(plugin) as? LongSparseArray<*> ?: return@guarded null
        registry.get(textureId)
    }

    /** [player]'s `ExoPlayer`, or null. */
    fun exoPlayerOf(player: Any): ExoPlayer? = guarded("exoPlayer") {
        exoPlayerField?.get(player) as? ExoPlayer
    }

    /** The `ExoPlayer` behind [textureId], or null. */
    fun exoPlayer(engine: FlutterEngine?, textureId: Long): ExoPlayer? =
        player(engine, textureId)?.let(::exoPlayerOf)

    /**
     * Replaces [player]'s DRM session manager with [manager]. True when written.
     *
     * The engine reads this field when it builds the media source, so a value
     * written before its `setDataSource` runs is the one playback uses.
     */
    fun setDrmSessionManager(player: Any, manager: DrmSessionManager?): Boolean =
        guarded("drmSessionManager") {
            val field = drmSessionManagerField ?: return@guarded false
            field.set(player, manager)
            true
        } ?: false

    /** [player]'s Flutter texture `Surface` — its default video output — or null. */
    fun textureSurfaceOf(player: Any): Surface? = guarded("surface") {
        surfaceField?.get(player) as? Surface
    }

    /** [className]'s private [name] field, made accessible, or null. */
    fun field(className: String, name: String): Field? = try {
        loadClass(className)?.getDeclaredField(name)?.apply { isAccessible = true }
    } catch (error: ReflectiveOperationException) {
        Log.w(TAG, "$className.$name is not on this build", error)
        null
    } catch (error: SecurityException) {
        Log.w(TAG, "$className.$name is not accessible", error)
        null
    }

    private fun loadClass(name: String): Class<*>? = try {
        Class.forName(name)
    } catch (error: ReflectiveOperationException) {
        Log.w(TAG, "$name is not on this build", error)
        null
    } catch (error: LinkageError) {
        Log.w(TAG, "$name could not be loaded", error)
        null
    }

    private inline fun <T> guarded(what: String, block: () -> T?): T? = try {
        block()
    } catch (error: ReflectiveOperationException) {
        Log.w(TAG, "the engine's $what could not be reached", error)
        null
    } catch (error: IllegalArgumentException) {
        Log.w(TAG, "the engine's $what has an unexpected shape", error)
        null
    } catch (error: ClassCastException) {
        Log.w(TAG, "the engine's $what has an unexpected shape", error)
        null
    }
}
