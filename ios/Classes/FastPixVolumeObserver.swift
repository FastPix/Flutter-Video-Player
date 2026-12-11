import AVFoundation
import Flutter

/// Device media volume changes, sent to Dart on
/// `fastpix_video_player/volume_events` as a double from 0.0 to 1.0.
///
/// Observes `AVAudioSession.outputVolume`, which the hardware buttons, Control
/// Center and the system volume slider all change. The ring / silent switch
/// does not change media volume, so it reports nothing.
///
/// Runs only while Dart listens: the event channel calls `onListen` for the
/// first subscriber and `onCancel` after the last. Never touches the player
/// volume or mute state.
final class FastPixVolumeObserver: NSObject, FlutterStreamHandler {

    private var sink: FlutterEventSink?
    private var observation: NSKeyValueObservation?
    private var lastVolume: Float = -1

    static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterEventChannel(
            name: "fastpix_video_player/volume_events",
            binaryMessenger: registrar.messenger())
        let observer = FastPixVolumeObserver()
        channel.setStreamHandler(observer)
        shared = observer
    }

    /// Held for the life of the app, like the plugin's other channels.
    private static var shared: FastPixVolumeObserver?

    func onListen(
        withArguments _: Any?,
        eventSink events: @escaping FlutterEventSink
    ) -> FlutterError? {
        sink = events
        let session = AVAudioSession.sharedInstance()
        // The level at subscription is the baseline, not a change.
        lastVolume = session.outputVolume
        observation = session.observe(\.outputVolume, options: [.new]) {
            [weak self] session, change in
            let volume = change.newValue ?? session.outputVolume
            DispatchQueue.main.async {
                self?.report(volume)
            }
        }
        return nil
    }

    func onCancel(withArguments _: Any?) -> FlutterError? {
        observation?.invalidate()
        observation = nil
        sink = nil
        lastVolume = -1
        return nil
    }

    private func report(_ volume: Float) {
        guard let sink = sink, volume != lastVolume else { return }
        lastVolume = volume
        sink(Double(min(max(volume, 0), 1)))
    }
}
