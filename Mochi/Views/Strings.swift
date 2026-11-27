import MochiKit
import SwiftUI

/// What the status pill says. Keys are the English text; translations live
/// in Localizable.xcstrings.
enum StatusText {
    static func state(_ state: CharacterState) -> LocalizedStringResource {
        switch state {
        case .idle: "Waiting for you"
        case .connecting: "Connecting…"
        case .listening: "Go ahead, I'm listening"
        case .hearing: "Listening…"
        case .thinking: "Let me think…"
        case .speaking: "Mochi is talking"
        }
    }

    static func error(_ error: ConversationError) -> LocalizedStringResource {
        switch error {
        case .microphoneDenied: "Mochi needs the microphone to hear you."
        case .audioFailed: "The microphone or speaker stopped working. Please try again."
        case .offline: "You seem to be offline. Check your connection and try again."
        case .sessionFailed: "Couldn't connect. Please try again in a moment."
        case .rateLimited: "That was quick. Wait a moment and try again."
        case .connectionLost: "Connection lost. Press to talk again."
        case .serverError: "Something went wrong with that reply. Please say it again."
        case .sessionLimit: "That chat reached its time limit. Press to start a new one."
        case .noCredits: "Mochi is out of talk time for now. Please try again later."
        }
    }

    static func notice(_ notice: Conversation.Notice) -> LocalizedStringResource {
        switch notice {
        case .serverError: "Something went wrong with that reply. Please say it again."
        case .mutedSpeech: "Are you talking? Your microphone is muted."
        case .noCredits: "Mochi is out of talk time for now. Please try again later."
        }
    }
}
