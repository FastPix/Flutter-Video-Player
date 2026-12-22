# Applied by R8 in every app that depends on fastpix_video_player.
# Only the names listed here are kept; everything else is still shrunk and
# obfuscated as usual.

# --- Widevine L1 patch and prerender first-frame detector -------------------
#
# FastPixEngineAccess reads these private better_player_plus fields by name
# (reflection). When an app minifies, R8 would otherwise rename them, the
# lookups would fail, and L1 and prerender detection would turn off without an
# error. FastPixEngineAccessTest checks that every field FastPixEngineAccess
# reads is listed here.

-keep class uz.shs.better_player_plus.BetterPlayerPlugin {
    private android.util.LongSparseArray videoPlayers;
}

-keep class uz.shs.better_player_plus.BetterPlayer {
    private androidx.media3.exoplayer.ExoPlayer exoPlayer;
    private androidx.media3.exoplayer.drm.DrmSessionManager drmSessionManager;
    private android.view.Surface surface;
}

# --- Workaround: Room database constructor ----------------------------------
#
# better_player_plus uses WorkManager, which brings room-runtime 2.6.1. Room
# creates its database classes (WorkDatabase_Impl) through their no-argument
# constructor by reflection, but Room 2.6.1's own rule keeps only the class,
# so current R8 removes the constructor and the app crashes on launch with
# NoSuchMethodException: WorkDatabase_Impl.<init>. Room 2.7+ ships this rule
# itself; remove it here once better_player_plus resolves Room 2.7 or later.

-keepclassmembers class * extends androidx.room.RoomDatabase {
    <init>();
}
