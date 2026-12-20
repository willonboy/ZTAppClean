//
//  ZTAppCleanApp.swift
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

import AVFoundation
import SwiftUI

/// Keeps the collector process alive in the background by looping a silent
/// audio buffer with the `audio` background mode enabled.
@MainActor
final class BackgroundAudioKeeper: ObservableObject {
    private var player: AVAudioPlayer?

    func start() {
        guard player == nil else {
            ensurePlaying()
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let newPlayer = try AVAudioPlayer(data: Self.makeSilentWAV())
            newPlayer.numberOfLoops = -1
            newPlayer.volume = 1.0
            newPlayer.prepareToPlay()
            player = newPlayer
            newPlayer.play()
        } catch {
            NSLog("[ZTAppClean] background audio start failed: %@", error.localizedDescription)
        }
    }

    func ensurePlaying() {
        guard player != nil else {
            start()
            return
        }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            NSLog("[ZTAppClean] background audio reactivate failed: %@", error.localizedDescription)
        }
        if player?.isPlaying != true {
            player?.play()
        }
    }

    private static func makeSilentWAV(seconds: Double = 1, sampleRate: UInt32 = 22_050) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let sampleCount = UInt32(Double(sampleRate) * seconds)
        let dataSize = sampleCount * UInt32(channels) * UInt32(bitsPerSample / 8)

        var data = Data()
        func appendASCII(_ value: String) {
            data.append(contentsOf: value.utf8)
        }
        func appendLE32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE32(36 + dataSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE32(16)
        appendLE16(1)
        appendLE16(channels)
        appendLE32(sampleRate)
        appendLE32(sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8))
        appendLE16(channels * bitsPerSample / 8)
        appendLE16(bitsPerSample)
        appendASCII("data")
        appendLE32(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}

@main
struct ZTAppCleanApp: App {
    @StateObject private var backgroundAudio = BackgroundAudioKeeper()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    backgroundAudio.start()
                }
                .onChange(of: scenePhase) { _, _ in
                    backgroundAudio.ensurePlaying()
                }
        }
    }
}
