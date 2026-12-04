# Mochi for iOS

A native SwiftUI port of the web character in
[character-web](https://github.com/assistant-core/character-web). Same plush
bunny and the same voice-first conversation on the public
[Voice API](https://docs.assistantcore.com/en/developers/voice-api)
(`/v1/voice`, `standard + auto`): press once, talk, interrupt at any time. It has
Metal rendering, a Liquid Glass interface, and English and Vietnamese UI.

## Demo

<a href="https://youtube.com/shorts/3l6oxL4hhp8"><img src="docs/demo.jpg" alt="Mochi on iPhone: watch the demo on YouTube" width="270"></a>

The conversation is in Vietnamese. The web version: [demo video](https://youtu.be/EcSFVd88MyY).

## Run

Requires Xcode 26 or newer with the iOS 26 SDK and the Metal Toolchain
(Xcode > Settings > Components, or `xcodebuild -downloadComponent MetalToolchain`).

1. Start the broker: clone
   [character-web](https://github.com/assistant-core/character-web) and run
   `npm run dev` there (see its README). The app never holds the API key; it asks
   the broker for a single-use session.
2. Open `Mochi.xcodeproj`, pick the `Mochi` scheme and a simulator, and run.

The app posts to `MOCHI_SESSION_URL` (default `http://localhost:3040/api/session`).
On a device, point it at the Mac's LAN address and set your signing team:

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Debug builds also have a settings sheet (slider icon) to change the broker URL
and the voice mode (`standard` with emotion events, or `realtime`).

## How it works

```
Mochi.app                                broker (character-web)        Assistant Core
  press  ── POST /api/session ─────────▶  rate limit ────────────────▶ POST /v1/voice/sessions
         ◀── single-use token ──────────  (API key never leaves)
  mic 16 kHz PCM ─── WebSocket /v1/voice ────────────────────────────▶ VAD → ASR → LLM → TTS
  speaker + face ◀── 24 kHz PCM, transcript, response.emotion ──────
```

- **MochiKit** (`MochiKit/`): the platform-neutral core, with no UIKit,
  AVFoundation or Metal, so it tests on macOS.
  - The voice protocol and client (`Voice/`).
  - LPC-formant lip sync (`LipSync/`).
  - The echo gate, the playback ring and the mic framer (`Audio/`).
  - The character's procedural behavior, springs and 20 expressions (`Character/`).
- **Audio** (`Mochi/Audio/`): `AVAudioEngine` with voice processing (hardware echo
  cancellation). The mic is resampled to 16 kHz and sent in 40 ms frames. Replies
  play through a source node that stamps each render, so the lips follow what is
  heard.
- **Conversation** (`Mochi/Conversation/`): the call state machine.
  - **Barge-in:** the echo gate ducks the reply, and the server's
    `speech_started` flushes it.
  - **Typed messages:** they cancel a reply in progress, then resend. The server
    greets as soon as the session opens, so this matters.
  - **Captions:** each sentence is released when its audio is heard.
  - **Emotion:** `response.emotion` sets the expression. A reply's leading emoji
    or a keyword in its captions covers replies without one.
  - **Continuity:** a call started soon after the last one continues the same
    conversation.
- **Render** (`Mochi/Render/`): Metal through `MTKView`, with procedural geometry
  and a shader-painted face, as on the web.
  - **Fur shading:** a port of three.js r186 `MeshPhysicalMaterial` (sheen,
    clearcoat, multi-scatter specular).
  - **Lighting:** a `RoomEnvironment`-style panel environment.
  - **Tone mapping:** Neutral.
  - **Debug simulator builds** compile `Shaders.metal` from source and hot-reload
    it on save.
- **Views** (`Mochi/Views/`): SwiftUI with `glassEffect`, haptics, Dynamic Type,
  VoiceOver actions (poke Mochi) and Reduce Motion. The camera frames Mochi
  between the top bar and the bubble. Rendering pauses in the background.

## Test

```bash
cd MochiKit && swift test
```

```bash
xcodebuild test -project Mochi.xcodeproj -scheme Mochi -destination 'platform=iOS Simulator,name=iPhone 17'
```

## License

[MIT](LICENSE)
