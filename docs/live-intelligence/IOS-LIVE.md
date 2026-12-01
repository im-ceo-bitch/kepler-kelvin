# Kelvin Live — iOS integration beta

This cumulative update starts from the exact supplied `kepler-kelvin-main 2.zip` and incorporates the reviewed Acceptance 11 patch. Live is a separate full-screen feature available in the standard iOS Release target, from the Kelvin home card or chat toolbar. The existing chat, Basic voice, navigation, model router, Instant Learning, Vault, and OpenClaw execution engine remain intact. Forma uses the existing approved geometry; the shared source was moved from KelvinDesign to KelvinForma, not replaced.

## Architecture and limits

- iPhone: native AVAudioEngine microphone, playback, speech interruption, approved Forma, transcripts, explicitly approved camera/photos. Camera samples at most one frame per ~2.2 seconds; not a full video stream. No whole-device iOS screen capture or background microphone. Closing Live or backgrounding the app stops the voice session. Visual permission is separate.
- Mac: temporary foreground TLS relay on a specific RFC1918 Wi-Fi IPv4 interface, with a private ephemeral certificate (SHA-256 pinned on iPhone), strong bearer token and 20-minute lifetime. No changes to trust store, existing Kelvin or Spyder, no daemon and no sudo. One concurrent session. Pairing code is temporary and can be reused within that lifetime; do not send it over messaging services. It carries a credential, not a public invite. Voice/audio may be processed or retained externally; cloud charges may apply.
- N.E.K.O.: the pinned upstream audio protocol and emotion heuristic are reused; the OpenAI branch uses the original OmniRealtimeClient. This first iPhone launcher uses the existing direct Gemini Live adapter to avoid the incompatible Intel Google SDK. It does not run the full N.E.K.O. backend. Emotion is a local text-based hint, not verified acoustic affect. Proactive Chat, full focus and generative interface are not yet integrated.
- Existing iOS workspace memory remains authoritative. No automatic memory upload, no Vault access in Live provider. Users can review/save a transcript locally or explicitly share an eligible approved memory; existing trust checks apply. OpenClaw task submission requires saved dedicated Gateway access, existing authorization and review; its exact returned run ID is tracked. A task can continue independently after Live closes. Status sharing is opt-in. Real end-to-end execution has not been accepted yet.

## Install and test

1. Upload the single `kelvin-update-live-ios.zip` to the root of the existing repository. The existing unpack workflow applies the source files. Use the existing Release TestFlight workflow; no Bundle ID, signing, entitlements, CI or production backend changes. Do not upload the original N.E.K.O. archive or the standalone Mac helper to the GitHub root.
2. On the Intel Mac, stop any previous Live acceptance test only (not Spyder or OpenClaw). Download the standalone `kelvin-live-iphone-connect.py` and retain the original pinned `N.E.K.O-main 2.zip` in Downloads. Start:

   ```sh
   uv run --no-project --python 3.11.18 python ~/Downloads/kelvin-live-iphone-connect.py "$HOME/Downloads/N.E.K.O-main 2.zip"
   ```

   Use the same trusted Wi-Fi on both devices; accept the suggested IPv4 or supply the Mac's actual private Wi-Fi address. Enter `VISION` only to enable optional camera/photos, `LIVE` to authorize provider use, an available Gemini Live model ID and voice (default Charon), and the restricted Gemini key at the hidden prompt. Enter `COPY` to use Universal Clipboard (requires device support), or securely copy the code shown locally. Do not photograph or share the key/code; revoke any previously exposed cloud key. Keep terminal open, Ctrl-C stops the relay. No Mac native audio engine is started by this helper.
3. Open TestFlight Kelvin → Kelvin Live. Paste the KLV1 code in the secure field. Read and grant audio consent, then start. Allow local network and microphone permissions. Test greeting, Russian dialogue, interruption, Forma reactions, and stopping. If enabled, separately test camera/photo sharing. Start with non-sensitive content and a harmless read-only OpenClaw task only after voice acceptance.
4. If connection fails, ensure same trusted LAN (no guest network/client isolation), local network permission, server still running, and code not expired. No public port forwarding or weakened TLS. If native audio fails, report exact stage and error code; do not disable security. A new test run produces a new token/certificate.

## Verification

Linux: 129 Swift engine tests passed (includes private IP/code rejection tests); 38 Live Python tests passed with the pinned upstream archive, including 87 original N.E.K.O. emotion regression cases. Swift source parses for iOS arm64 and macOS x86_64. Existing MacRuntime: 107 of 108 tests pass; `test_companion_http_loopback` fails identically in the untouched source baseline in this environment. No unrelated change was made. Native Apple SDK typechecking/archive, TLS on real iPhone, actual audio, latency, visual and task acceptance are still required. The previous macOS CoreAudio failure remains unconfirmed as fixed; moving I/O to iPhone avoids using that Mac audio engine, not proof that iOS audio works.

Private beta only: verify App Store privacy disclosures for audio, images and external providers before public release. No claim of Block 01 closure or Block 02 implementation.
