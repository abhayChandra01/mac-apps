// A stand-in for Spotify on the test machine (same bundle id and broadcasts): publishes now-playing data with artwork and obeys media commands. Logs what it receives.
import AppKit
import MediaPlayer
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let songs = [("Midnight Drive", "The Neon Hours"), ("Paper Lanterns", "Ada & the Tides"), ("Slow Orbit", "Kite Season")]
var i = 0, playing = true, base = 47.0, since = Date()
func log(_ s: String) { print(s); fflush(stdout) }
func art() -> NSImage {
    NSImage(size: NSSize(width: 600, height: 600), flipped: false) { r in
        let h = [0.93, 0.08, 0.55][i]
        NSGradient(colors: [NSColor(hue: h, saturation: 0.75, brightness: 1, alpha: 1), NSColor(hue: (h + 0.75).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.45, alpha: 1)])!.draw(in: r, angle: 60)
        NSColor(white: 1, alpha: 0.85).setFill(); NSBezierPath(ovalIn: NSRect(x: 330, y: 330, width: 150, height: 150)).fill(); return true
    }
}
func push() {
    let e = base + (playing ? Date().timeIntervalSince(since) : 0), img = art()
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: songs[i].0, MPMediaItemPropertyArtist: songs[i].1, MPMediaItemPropertyAlbumTitle: "Night Songs",
        MPMediaItemPropertyPlaybackDuration: 214.0, MPNowPlayingInfoPropertyElapsedPlaybackTime: e, MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        MPMediaItemPropertyArtwork: MPMediaItemArtwork(boundsSize: img.size) { _ in img }]
    MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
    DistributedNotificationCenter.default().postNotificationName(.init("com.spotify.client.PlaybackStateChanged"), object: nil, userInfo: nil, deliverImmediately: true)
}
let c = MPRemoteCommandCenter.shared()
func flip(_ p: Bool) { base += playing ? Date().timeIntervalSince(since) : 0; since = Date(); playing = p; push() }
c.togglePlayPauseCommand.addTarget { _ in log("toggle"); flip(!playing); return .success }
c.playCommand.addTarget { _ in log("play"); flip(true); return .success }
c.pauseCommand.addTarget { _ in log("pause"); flip(false); return .success }
c.nextTrackCommand.addTarget { _ in log("next"); i = (i + 1) % 3; base = 0; since = Date(); push(); return .success }
c.previousTrackCommand.addTarget { _ in log("previous"); i = (i + 2) % 3; base = 0; since = Date(); push(); return .success }
c.changePlaybackPositionCommand.addTarget { e in base = (e as! MPChangePlaybackPositionCommandEvent).positionTime; since = Date(); log("seek \(Int(base))"); push(); return .success }
push(); log("ready")
DispatchQueue.main.asyncAfter(deadline: .now() + 1) { push() }
signal(SIGUSR1, SIG_IGN)               // SIGUSR1: skip a track, as if done in the player itself
let usr = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
usr.setEventHandler { i = (i + 1) % 3; base = 0; since = Date(); push(); log("skipped") }
usr.resume()
app.run()
