---
title: Developer guide
---

<img src="images/logo.svg" width="96" alt="Tether logo">

# Developer guide

The whole Tether repository on one page: what it is, how the parts work together, what every folder and
configuration file is for, and how to build, run, test, debug and release it. It is the map of the project; each
section links to the page that covers its subject in depth.

Written against version 1.3.8 (`VERSION`, released 2026-12-09). Where this page and the code disagree, the code is
right.

- [1. What Tether is](#1-what-tether-is)
- [2. How it works](#2-how-it-works)
- [3. Repository layout](#3-repository-layout)
- [4. Configuration reference](#4-configuration-reference)
- [5. What you need installed](#5-what-you-need-installed)
- [6. Build and run](#6-build-and-run)
- [7. Test](#7-test)
- [8. Debug](#8-debug)
- [9. Build on Tether](#9-build-on-tether)
- [10. CI, docs site and releases](#10-ci-docs-site-and-releases)
- [11. Rules and conventions](#11-rules-and-conventions)
- [12. Where to change what](#12-where-to-change-what)
- [13. Everyday commands](#13-everyday-commands)
- [14. Documentation index](#14-documentation-index)

## 1. What Tether is

Tether brings the calls, text messages, contacts and call history of an Android phone to another device you hold:
an iPhone, an iPad, or a second Android phone. The Android phone keeps the SIM cards and stays in a bag; the device
in your hand rings, dials, texts and browses contacts on its own native screens. The two talk directly over
Bluetooth LE, every session is end to end encrypted with keys exchanged by a one-time QR code, and nothing goes
through a server or an account.

| Piece | Where | Runs on | Role |
| --- | --- | --- | --- |
| **Tether**, the phone app | `android/app` | the Android phone with the SIMs, Android 8.0 or later | Default phone app, Bluetooth LE *peripheral*, source of truth for texts, contacts, call history, read state and blocks |
| **Tether Client** | `android/client` | a second Android phone, Android 10 or later | Bluetooth LE *central*: the iPhone app's job on Android |
| **iPhone / iPad app**, shown as "Cellular" | `ios/Tether` | iOS 16 or later | SwiftUI app: CallKit calls, Opus call audio, Recents, Contacts, Keypad, Messages, Link |
| **Shell helper** | `android/helper` | inside the Tether APK; runs as the shell user (uid 2000) | Call-audio capture and injection, the network switches, call-audio diagnostics |
| **tether-core**, the Kotlin SDK | `android/core` | any JVM 17, Android included | Framing, handshake, sealed records, message types, G.711 and Opus |
| **TetherCore**, the Swift SDK | `ios/TetherCore` | iOS 16, macOS 13, tvOS, watchOS, visionOS, Linux | The same, plus the CoreBluetooth link, libopus, the playout buffer and text helpers |
| **Protocol** | `protocol/` | — | The wire format (`PROTOCOL.md`), test vectors, one fixture per message |

Three constraints of the platforms explain most of the design:

1. Android shows and controls calls only to the **default phone app**. Tether therefore asks to become the SIM
   phone's default phone app (the phone maker's dialer still places calls made on the phone itself).
2. Capturing a call's audio and switching mobile data, hotspot, tethering or airplane mode need permissions only
   Android's **shell user** holds. Tether pairs with the phone's own Wireless debugging once and starts the shell
   helper; nothing leaves the phone.
3. iOS lets **no app** control the iPhone's own calls or read and write its texts. The SIM phone must be Android; on
   the iPhone, calls go through CallKit and texts live in Tether's own Messages tab.

Out of scope: MMS, RCS, group messages, video calls and visual voicemail. The phones must stay within Bluetooth
range (a few metres).

| Fact | Value |
| --- | --- |
| Repository | `https://github.com/amirwmr/tether` (MIT, see `LICENSE`; third-party licences in `NOTICE`) |
| Version | `VERSION` at the root: `1.3.8` |
| Languages | Kotlin and Swift; a little C (vendored libopus); zsh, sh and Python 3 for the tools |
| User-facing languages | English, Persian (right to left) and Turkish (best effort) |
| Application ids | `app.tether.android` (Tether), `app.tether.client` (Tether Client); iOS bundle id is yours to choose |
| Design | Dark first, one teal accent `#2FD3BE`, native controls, system fonts |

## 2. How it works

The page that goes deeper: [ARCHITECTURE.md](ARCHITECTURE.md). The wire format: [protocol/PROTOCOL.md](../protocol/PROTOCOL.md).

```
        iPhone / iPad                               Android phone with the SIMs
 ┌────────────────────────────────┐             ┌─────────────────────────────────────────────┐
 │ SwiftUI app          ios/Tether│             │ Tether app                      android/app │
 │  Recents · Contacts · Keypad   │  Bluetooth  │  LinkService (foreground service)            │
 │  Messages · Link               │  LE         │  BlePeripheral · Connection · Hub    (link/) │
 │  CallKit · AVAudioEngine/Opus  │  L2CAP or   │  SMS / contacts / call log repos     (data/) │
 │                                │  GATT       │  Telecom InCallService · Share VPN proxy     │
 │ TetherCore      (ios/TetherCore│◄───────────►│                                              │
 │  TetherLink (CoreBluetooth)    │ P-256 hand- │                 127.0.0.1, mutual HMAC      │
 │  handshake · records · types   │ shake,      │                       ▼                      │
 │                                │ AES-256-GCM │ Shell helper (app_process, uid 2000)         │
 └────────────────────────────────┘             │  call audio · network switches   (helper/)   │
                                                └─────────────────────────────────────────────┘
 Tether Client (android/client): a second Android phone speaking the same protocol as a BLE central,
 with Telecom calls and Opus audio on that side.
```

### A session, step by step

1. **Advertising.** On the SIM phone, `LinkService` (a foreground service of type `connectedDevice`) keeps
   `BlePeripheral` and the `Hub` alive. `BlePeripheral` advertises the Tether service UUID, serves the GATT
   characteristics and an L2CAP listener. While a session is up it holds an LE link to a paired iPhone so the
   session stays on LE; between sessions it pulses one so a waiting iPhone app can connect.
2. **Connecting.** The client (`TetherLink` on iOS, `BleCentral` in the Android client) scans for the service UUID
   and keeps a pending connect to the paired phone. It reads the PSM characteristic: a `uint16` means "open an
   L2CAP channel"; an empty value (Android 8 and 9, or a listener being reopened) means "use GATT at once". If the
   channel cannot open, the same byte stream runs over two GATT characteristics.
3. **Handshake.** HELLO, HELLO_ACK and two FIN records (protocol §3). Pair mode proves the QR code's token and
   stores both long-term keys; resume mode recognises the stored key. Both sides end with a `SecureSession`
   (`Handshake.swift`, `Crypto.kt`).
4. **Sync.** The client sends `sync` with its last message id, last call id and contact version (zeros for a full
   sync), the codecs it speaks, its name and kind, and its extension `caps`. The phone pages `sms.batch`,
   `calls.batch` and `contacts.batch`, then sends `sync.ids` (the ids that still exist, so rows deleted on the
   phone disappear on the client), `lists` (blocked numbers, muted threads), `sms.unread`, `status` and `call.list`.
5. **Live updates.** The phone pushes `sms.new`, `call.state` and `status`; a client request that carries an `id`
   is answered with the same number in `re`.
6. **Keeping it up.** The phone pings once a minute, the iPhone and the client every 25 s while they run. The phone
   sends a 1-byte **wake** notification before urgent traffic (a call, a text), which reliably wakes a suspended iOS
   app, and after 15 minutes of silence; it drops the session only if nothing arrives 45 s later. Each side
   reconnects by its own rules (`LinkPolicy.swift` on both platforms).
7. **End.** `unpair` makes the phone forget the client, or Bluetooth drops and everything starts again at step 2.

### Calls

- Telecom hands every call to the app's InCallService (`telecom/Calls.kt`). The hub sends each as a `Call` in a
  `call.state` message to every connected client, and again after every handshake as `call.list`.
- On the iPhone, `CallController` reports to CallKit, so the system's own call screen rings, also on the lock screen,
  and headsets and cars work. In the Android client, `CallTracker` (the same rules, ported) drives self-managed
  Telecom connections, or the Phone app's calling accounts when "Use the Phone app for calls" is on.
- Answer, end, hold, mute, keypad tones and dialling go back as `call.answer`, `call.end`, `call.hold`,
  `call.mute`, `call.dtmf`, `call.dial`, each with the call's `cid`.
- **Call audio has one owner**: the client that answered or dialled the call, or took it with `call.take`. The
  other clients see it as `elsewhere` and offer "Move here". A call answered on the phone itself stays there.
- Rules that need no phone and are unit-tested on every client: `HangUpGuard` and `AnswerGuard` (ask again when the
  phone does not follow a command), `RingbackGate` (local ringback from the moment the far end rings), and the busy
  and failure tones of `call.state` `tone`.

### Call audio

```
 far end ──► SIM phone's call ──► helper captures (DOWN frames, 20 ms PCM) ──► Tether app ──► Opus or G.711 ──► link
 client speaker ◄── PlayoutBuffer ◄── Opus decode with concealment ◄── sealed records, channel 0x01 ◄──────────┘
 client mic ──► Opus ──► link ──► Tether app ──► helper injects into the call's uplink (UP frames) ──► far end
```

- **Downlink** (far end to client): the helper captures the call's voice through Android's call-audio interception
  API, with older routes as fallbacks, and hands 20 ms PCM frames to the app over the local socket. The app encodes
  them (Opus, 16 kHz, 20 ms, 32 kbps, or G.711 µ-law) and sends them as sealed records on the audio channel.
- **Uplink** (client to far end): the client encodes its microphone; the app passes the frames to the helper, which
  injects them into the call's uplink (`intercept`, the in-call music route `telephony_tx`, or an audio-policy route,
  each checked for where the phone really sends it). The client sends nothing until the call is `active`, and stops
  on `audio.uplink {on: false}` when no inject method opened.
- **The phone's own earpiece and microphone** are taken out of a bridged call where the phone allows it (Android's
  redirect audio modes, the maker's own mic key), checked during every call and remembered per phone model, so the
  bag does not echo and the far end hears the client and not the room.
- **By Android version**: `status.helper.audio` is `full` on Android 13 and later, `fallback` on 11 and 12 (best
  effort), `unavailable` on 8 to 10 (calls are controlled from the client, their audio stays on the phone) and
  `blocked` when a phone's software gave no call audio in a real call. Clients show it: [features by Android version](devices/android-versions.md).
- The client side plays from an adaptive playout buffer (30–120 ms) that conceals lost frames; the iPhone and the
  Android client share the design and their trace tests must give the same numbers.

### The shell helper

- **Why it exists**: the permissions above belong to the shell user (uid 2000), not to an app.
- **How it is started**: the app pairs with the phone's own Wireless debugging from a notification (Developer
  options, a six-digit code), or uses the older TCP debugging (`adb tcpip 5555`, then `127.0.0.1:5555`) on Android 8
  to 10. Over that adb connection it runs, in a new session, the helper that is packed in its own APK:
  `CLASSPATH=$(pm path app.tether.android | cut -d: -f2) app_process / app.tether.helper.HelperMain serve <port> <token>`.
- **How it is protected**: the helper listens on `127.0.0.1` (SELinux does not let the shell domain connect to an
  app's Unix socket) and the two prove to each other that they know a token that is new for every launch and never
  crosses the socket (mutual HMAC challenge-response, protocol §6; `HelperAuth.kt`, `HelperBridge.kt`).
- **How long it lives**: inside adbd's process group, so it ends whenever adb stops. Wireless debugging turns off
  without Wi-Fi: with **USB debugging** also on the helper keeps running off Wi-Fi; starting it always needs Wi-Fi
  (or TCP debugging). On Samsung phones pulling out the USB cable restarts adb, and the helper with it.
- **What it does**: call audio (`START`, `STOP`, `DOWN`, `UP`, `INFO`), the network switches (`NET`: mobile data,
  data SIM, hotspot, Bluetooth tethering, airplane mode, network mode), the call-audio self-test, the diagnostics
  snapshot for problem reports (`DIAG`), the optional Magisk module for Qualcomm phones without an uplink route
  (`MODULE`), and the modem's precise call state, which gives `alerting` on an outgoing call.

### Who owns what

The Android phone is the source of truth for texts, contacts, call history, read state, blocks and favourites. A
client asks (`sms.delete`, `calls.delete`, `lists.set`, `contact.update`, …), the phone applies it and answers every
connected client, so the others follow live. The iPhone keeps a snapshot for instant start and offline viewing
(`Stores.swift`), plus an outbox for texts written while out of reach. Blocking writes Android's own block list.

### In the background

- **Android**: a foreground service with a `connectedDevice` type keeps advertising and the link alive; setup asks
  for unrestricted battery use.
- **iOS**: the `bluetooth-central` and `audio` background modes, CoreBluetooth state restoration, a pending
  connect, and the wake notification before urgent traffic. There is no `voip` mode on purpose: it belongs to calls
  woken by PushKit (which Tether does not use), and an app that declares it without PushKit can be ended by iOS in
  the background instead of waiting suspended for Bluetooth. A user should leave the app in the background: iOS does
  not restart an app that was swiped away for Bluetooth.
- **iPhone, Dynamic Island**: a Live Activity (ActivityKit, drawn by the widget extension `ios/TetherWidgets`) shows
  the Android phone's signal and battery in the Dynamic Island and on the Lock Screen. The app starts it from the
  foreground, updates it from the foreground or a background wake-up, and replaces it before iOS drops it after
  eight hours ([`IslandPolicy`](#12-where-to-change-what)).

### The protocol in brief

All integers are big-endian unless stated. The complete definition, with every field: [protocol/PROTOCOL.md](../protocol/PROTOCOL.md).

| Item | Value |
| --- | --- |
| Service UUID | `5ABF5C3C-2BF1-4B1C-9E8E-5D153F835BD5`, advertised without a name |
| PSM characteristic | `6C0D1EB1-67F4-4181-9752-9CC90D6EFF88`, read: the L2CAP PSM as little-endian `uint16`, or empty (use GATT) |
| RX characteristic | `214E1CD9-F397-4A0F-BB6C-ED1D8C7A38A5`, write without response, client to phone (GATT transport) |
| TX characteristic | `7BA52139-0888-4234-A49D-0271E0F2A647`, notify, phone to client (GATT transport) |
| Wake characteristic | `9A3F1C52-7E0B-4D8A-B1E6-2C5D4F7A8E31`, notify, 1 byte before urgent traffic |
| Bluetooth security | None used or trusted: no encrypted characteristic, no Bluetooth pairing; security is Tether's own |
| Pairing code | `tether1:<base64url(S_P)>.<base64url(token)>.<base64url(name)>`, or the same fields as the link `tether://pair?c=…`; valid 5 minutes, one use |
| Record | `len: uint16` ‖ `kind: uint8` ‖ body; kinds `0x01` HELLO, `0x02` HELLO_ACK, `0x03` REJECT, `0x10` SEALED |
| Keys | NIST P-256; three ECDH shares (ephemeral to ephemeral, and one with each long-term key) through HKDF-SHA256 into two AES-256-GCM keys, one per direction |
| Sealed record | `ctr: uint64` ‖ ciphertext ‖ 16-byte tag; counters must follow exactly (the phone tolerates damaged packets on L2CAP, §4) |
| Channels | `0x00` control (UTF-8 JSON), `0x01` audio (`codec` 1 = Opus or 2 = G.711 µ-law, `seq: uint16`, 20 ms per frame), `0xFF` handshake finish |
| Control message | `{"t": "<type>", "id": <int>?, "re": <int>?, "b": {...}?}`; unknown types and fields are ignored |
| Helper frames | `type: uint8` ‖ `len: uint32` ‖ payload on `127.0.0.1:<port>` (§6) |
| Extensions | Types starting `x.`, announced in `caps` (§7); at most 16 KiB, 2 KiB during a call, 20 messages per second |

## 3. Repository layout

```
tether/
├── README.md · CHANGELOG.md · CONTRIBUTING.md · SECURITY.md · SUPPORT.md · CODE_OF_CONDUCT.md
├── LICENSE (MIT) · NOTICE (third-party components) · VERSION
├── Package.swift              the Swift SDK manifest: builds the sources in ios/TetherCore
├── jitpack.yml                builds only the JVM library for JitPack
├── .gitattributes · .gitignore
├── android/                   the Gradle project (JDK 17): five modules
├── ios/                       the iPhone app, its widget extension (Dynamic Island), its tests, and the TetherCore package
├── protocol/                  PROTOCOL.md, vectors.json, features.json, fixtures/
├── tools/                     build, test, debug and release scripts
├── examples/                  kotlin-jvm/, swift/Loopback/, swift/MacCentral/
├── docs/                      this documentation; also the source of the GitHub Pages site
└── .github/                   workflows, issue templates, labels, dependabot, CODEOWNERS
```

### android/

| Path | What |
| --- | --- |
| `settings.gradle.kts` | Includes `:app`, `:helper`, `:core`, `:core-android`, `:client`; with `-Ptether.libraryOnly=true` only `:core`. Repositories, with optional mirrors |
| `build.gradle.kts` | Plugin versions: Android Gradle Plugin 8.13.2, Kotlin 2.2.21, Dokka 2.3.0; applies JaCoCo to the four tested modules |
| `gradle.properties` | AndroidX, non-transitive R classes, 3 GB JVM |
| `gradle/jacoco.gradle.kts` | Coverage reports (`jacocoDebugReport`) for `:core`, `:app`, `:helper`, `:client` |
| `gradle/robolectric.gradle.kts` | Robolectric 4.18 for the screen tests on the JVM; its Android framework jar (SDK 35) comes through Gradle so a test run never downloads |
| `gradlew`, `gradlew.bat`, `gradle/wrapper/` | Gradle 8.14.8 |
| `local.properties.example` | Template of the git-ignored `local.properties` |

**`:core`, tether-core** (`app.tether.core`, `app.tether.audio`): pure Kotlin/JVM, JVM 17, published as
`com.github.amirwmr.tether:tether-core`. Depends on Concentus (pure-Java Opus) and `org.json`.

| File | What |
| --- | --- |
| `core/Records.kt` | Framing: `Record`, `RecordReader`, `Kind`, `Reject` |
| `core/Crypto.kt` | `PairingCode`, `P256`, `CentralHandshake`, `PeripheralHandshake`, `SecureSession` (with the lenient L2CAP open) |
| `core/Messages.kt` | `Message` (the `{t, id, re, b}` envelope) and `T`, every message type name |
| `core/Report.kt` | `ReportScrubber`, `ProblemReport`: the problem report in the apps' shared format, with phone numbers, names and keys removed |
| `core/ext/Extensions.kt`, `EchoExtension.kt` | The extension registry and the built-in `x.tether.echo` |
| `audio/Codecs.kt` | `VoiceCodec`, `OpusCodec`, `PcmuCodec`, `G711`, `Resample` |
| `Module.md` | The Dokka module page |

**`:core-android`**: `audio/MediaCodecOpus.kt`, Opus through the platform's MediaCodec, kept for comparison tests;
neither app depends on it.

**`:app`, Tether** (`app.tether.android`, namespace `app.tether`, minSdk 26, targetSdk 36). Depends on `:core`,
`:helper`, ZXing (the pairing QR code), libadb-android (Wireless debugging pairing and its adb connection), Conscrypt
and Bouncy Castle (TLS and certificates for that pairing).

| Package | Files | What |
| --- | --- | --- |
| `TetherApp.kt` | | The `Application`: starts the link service whenever the process starts |
| `link/` | `LinkService.kt`, `BlePeripheral.kt`, `Transport.kt`, `Connection.kt`, `Hub.kt`, `Keys.kt`, `LinkPolicy.kt`, `LinkDamage.kt`, `LinkLog.kt`, `AudioOwner.kt`, `ClientCodecs.kt`, `GattCompat.kt`, `ShareProxy.kt`, `ProxyRequests.kt`, `SavedVolume.kt`, `UplinkNotice.kt`, `TestGuards.kt`, `DebugReceiver.kt` | The Bluetooth LE peripheral, the foreground service that keeps it alive, and `Hub`, which routes everything between the link, the phone's data, Telecom and the audio bridge (the largest file of the project). `ShareProxy` is the Share VPN proxy; `DebugReceiver` is the adb-only hook behind `tools/dbg.sh`; `TestGuards` keeps test traffic away from real calls and real clients; `AudioOwner.kt` remembers which client owns a call's audio, `ClientCodecs.kt` the codecs each client decodes, `UplinkNotice.kt` sends `audio.uplink`, `SavedVolume.kt` keeps the phone's call volume to put it back after a bridged call, and `GattCompat.kt` wraps GATT notifications across Android versions |
| `data/` | `SmsRepo.kt`, `SmsParts.kt`, `ContactsRepo.kt`, `DeviceRepo.kt`, `Lists.kt`, `PhoneLabels.kt`, `ScheduledSms.kt`, `Ussd.kt` | SMS and multipart texts, contacts, the call log, battery and network state (`DeviceRepo.kt`), the block and mute lists, a number's kind and custom label (`PhoneLabels.kt`), scheduled texts, USSD codes |
| `telecom/` | `Calls.kt`, `CallScreen.kt`, `CallNotice.kt`, `CallProgress.kt`, `CallTone.kt`, `Blocking.kt`, `MissedCalls.kt`, `FindPhone.kt`, `TestConnectionService.kt` | The InCallService (`Calls.kt`), call screening of blocked callers (`Blocking.kt`), the phone's own call screen and call notification, the `alerting` and `tone` fields of `call.state` (`CallProgress.kt`, `CallTone.kt`), missed calls, "Find phone", and the self-managed test line that only adb can use |
| `audio/` | `HelperBridge.kt`, `AudioRestart.kt`, `AudioTiming.kt`, `CallAudioReport.kt`, `CallForwardMemory.kt`, `DiagStore.kt`, `UplinkPreference.kt` | The app's side of the helper socket and the bookkeeping around a call's audio |
| `adb/` | `Adb.kt`, `AdbPairing.kt`, `ConnectOrder.kt`, `HelperLife.kt` | In-app adb: Wireless debugging pairing, the TCP fallback, starting and watching the helper |
| `ext/` | `PhoneExtensions.kt` | Registers the phone's protocol extensions |
| `report/` | `PhoneReport.kt`, `ReportProvider.kt`, `ReportUi.kt` | The problem report of Help › Send a problem report |
| `update/` | `Release.kt`, `Net.kt`, `Verify.kt`, `Updater.kt`, `InstallReceiver.kt`, `UpdateUi.kt` | In-app update from GitHub Releases, checked against `SHA256SUMS` and the installed app's signing key |
| `ui/` | `MainActivity.kt`, `DialerActivity.kt`, `CallActivity.kt`, `PairActivity.kt`, `SettingsActivity.kt`, `HelpActivity.kt`, `Screen.kt`, `Language.kt`, `NoCallAudio.kt` | The phone's screens, plain views built in code |
| `src/main/AndroidManifest.xml` | | Permissions, the six activities, the services (link, InCall, screening, test line, pairing), the receivers and the report provider |
| `src/main/res/` | `values/`, `values-fa/`, `values-tr/` (`strings.xml`), `values/colors.xml`, `values-night/`, `drawable/ic_ui_*.xml` | Strings in three languages, the palette, the theme, Material Symbols icons |
| `src/test/` | 76 Kotlin files, `src/test/resources/robolectric.properties` | Unit tests; the fakes in `hub/` (`HubFixture.kt`, `FakeHelper.kt`); the screen tests in `screens/` |

**`:client`, Tether Client** (`app.tether.client`, minSdk 29 for L2CAP channels). Depends on `:core` and ZXing.

| Package | Files | What |
| --- | --- | --- |
| `ClientApp.kt`, `Notifier.kt`, `Clipboard.kt` | | Wires the link, the synced state, calls, audio and notifications together; the notifications (link service, incoming calls, texts with reply, missed calls); copying text and one-time codes |
| `link/` | `BleCentral.kt`, `CentralSession.kt`, `L2capPipe.kt`, `LinkPolicy.kt`, `LinkService.kt`, `Identity.kt` | Scan, connect, L2CAP or GATT pipe, the session, the reconnect rules (`ClientLinkPolicy`), the long-term key |
| `model/` | `ClientState.kt`, `ClientCore.kt`, `Types.kt`, `ChatSort.kt`, `RecentsLayout.kt`, `ThreadLayout.kt`, `Schedule.kt`, `Starred.kt`, `CallSim.kt`, `TextSim.kt`, `Ussd.kt`, `BatteryAlert.kt`, `NumberShape.kt`, `VerificationCode.kt` | The synced state (a port of the iPhone's `AppModel`) and the message router `ClientCore`; chat categories, layouts, scheduled texts, SIM choice, one-time codes |
| `calls/` | `CallTracker.kt`, `Telecom.kt`, `CallAudio.kt`, `Playout.kt`, `Uplink.kt`, `RingbackGate.kt`, `CallTones.kt`, `AnswerCue.kt`, `MicForeground.kt` | The call rules, the Telecom connection services, call audio with the ported playout buffer, the microphone sent only while a call is connected (`Uplink.kt`) |
| `ui/` | `MainActivity.kt`, `ThreadActivity.kt`, `CallActivity.kt`, `DialActivity.kt`, `PairActivity.kt`, `UssdActivity.kt`, `ScheduledActivity.kt`, `StarredActivity.kt`, `ChipsActivity.kt`, `FolderActivity.kt`, `Buttons.kt`, `Ui.kt`, … | The five tabs and the screens under them |
| `ext/ClientExtensions.kt` | | Registers the client's extensions |
| `report/`, `update/` | | The same problem report and update code as the phone app |
| `src/test/` (44 files), `src/androidTest/` | | Unit tests with a simulated Android phone (`Harness.kt`) and screen tests (`screens/`); one instrumentation test of the regex engine on a device |

**`:helper`**, the shell helper (`app.tether.helper`, an Android library without a Context). Built into the Tether
APK and run through `app_process`. `src/stubs/` holds compile-only stubs of system classes the public SDK leaves
out (`PreciseCallState`); they are never packaged.

| File | What |
| --- | --- |
| `HelperMain.kt` | Entry point and command loop (`serve`, `probe`, `selftest`, `record`, `tone`, `silence`, `mode`, `module`) |
| `HelperAuth.kt` | The mutual challenge-response login (protocol §6) |
| `CallAudio.kt`, `CallPath.kt`, `UplinkRoutes.kt`, `UplinkBuffer.kt`, `UplinkCheck.kt`, `EchoGate.kt` | Capturing the call, when to open a call's audio paths (`CallPath.kt`), injecting the uplink through every route in turn, the uplink playback buffer, the in-call check that the client's voice gets through, cutting the client's own echo |
| `MicPath.kt`, `LocalMutes.kt`, `CodecMic.kt`, `CallForward.kt` | Taking the phone's own microphone and earpiece out of the call: the redirect audio modes (`MicPath.kt`), the maker's mic key and the local mute (`LocalMutes.kt`), the audio codec on a rooted Qualcomm phone (`CodecMic.kt`), Samsung's call-forwarding mode (`CallForward.kt`) |
| `IncallMusicModule.kt`, `MagiskModule.kt`, `Root.kt` | The Magisk module that adds a missing uplink route on some Qualcomm phones: built on the phone from its own vendor files (`IncallMusicModule.kt`), installed and removed through it (`MagiskModule.kt`); commands as root through `su` (`Root.kt`) |
| `Net.kt` | The network switches |
| `PreciseCalls.kt` | The modem's precise call state per SIM (`alerting`) |
| `Diag.kt` | The call-audio diagnostics snapshot for problem reports |
| `ShellEnv.kt` | A minimal Android environment for a process started with `app_process` as the shell user: a system context with the identity the audio server accepts, and the helper's log |

### ios/

| Path | What |
| --- | --- |
| `project.yml` | The XcodeGen spec. Generate the project with `cd ios && xcodegen generate`. Targets `Tether`, `TetherWidgets` (the widget extension, embedded), `TetherTests`, `TetherUITests`; schemes `Tether` and `TetherUI`; packages TetherCore (local path) and swift-perception. Holds `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, written by `tools/release.sh` |
| `Tether.xcodeproj/` | The generated project, committed; `tools/release.sh` updates its version numbers without XcodeGen. Regenerate it after changing `project.yml` |
| `Config/Tether.xcconfig` | Shared build settings; includes the git-ignored `Local.xcconfig` and maps it to `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` |
| `Config/Local.xcconfig.example` | Template of your team id, bundle id and display name |

**`Tether/`, the app** (SwiftUI, Swift language version 5, deployment target iOS 16.0, iPhone and iPad):

| Folder | Files | What |
| --- | --- | --- |
| `App/` | `TetherApp.swift`, `Signing.swift`, `CallIntents.swift`, `Notifications.swift`, `Microphone.swift`, `ProblemReportBuilder.swift`, `DemoData.swift`, `IslandPolicy.swift`, `IslandStatus.swift` | The app entry and `Router` (navigation from a notification or a `tether://dial` link), the signature's days left, the "Call with Tether" App Intent for Shortcuts and Siri, notifications, the microphone permission and silence check, the problem report builder, and the demo data the Simulator and the UI tests run on |
| `Model/` | `AppModel.swift`, `Stores.swift`, `CallSim.swift`, `TextSim.swift`, `ContactsMirror.swift`, `ContactImport.swift`, `Reactions.swift`, `Compat.swift` | `AppModel`, the app's state and the glue between the link, CallKit, audio and the UI; the Keychain identity store, the snapshot store and the link journal; the SIM choice for calls and texts; the Android phone's contacts copied into the iPhone's Contacts, and the iPhone's contacts imported to the phone; SMS reactions; stand-ins for iOS 17 API on iOS 16 |
| `Calls/` | `CallController.swift` | Maps the phone's calls onto CallKit and drives the in-app call screen |
| `Audio/` | `CallAudio.swift` | Two-way call audio: microphone through voice processing to Opus and the link; the link through Opus, the playout buffer and the speaker; the local ringback |
| `Views/` | `RootView.swift`, `PhoneViews.swift`, `ContactsViews.swift`, `MessagesViews.swift`, `LinkViews.swift`, `InCallView.swift`, `RichText.swift`, `UssdSheet.swift`, `ContactImportView.swift`, `TextSimViews.swift`, `CallSimViews.swift` | The five tabs and their screens, the call screen, links and one-time codes in texts, the carrier-code sheet |
| `Widgets/` | `PhoneStatus.swift` | What the Dynamic Island and the Lock Screen show of the Android phone (`PhoneStatus`, and its `ActivityAttributes`); compiled into the app and into the widget extension |
| `Resources/` | `Info.plist`, `Tether.entitlements`, `Assets.xcassets`, `en.lproj/`, `fa.lproj/`, `tr.lproj/` | URL scheme `tether`, background modes, Live Activities, usage strings; the paid-account entitlements; the icon, the CallKit icon and the accent colour; strings in three languages (English is the development language: the key is the English text) |

**`TetherWidgets/`, the widget extension** (deployment target iOS 16.2, embedded in the app as `PlugIns/TetherWidgets.appex`;
bundle id `<bundle id>.widgets`; no entitlement, so it also signs with a free Apple account): `TetherWidgetsBundle.swift`,
`PhoneStatusLiveActivity.swift`, `Info.plist` and `Assets.xcassets/` (the accent colour, copied for this target). It
draws the app's one Live Activity, the Android phone's status in the Dynamic Island (compact: an antenna per SIM and
the battery percentage; touch and hold: every SIM's bars, name and network) and as a card on the Lock Screen. The app
starts, updates and ends it (`App/IslandStatus.swift`); the data it shows is `Tether/Widgets/PhoneStatus.swift`, which
belongs to both targets, and so do the app's `*.lproj` string tables (the same words in the same languages).

**`TetherCore/`, the Swift package**: `Package.swift` (a local package for the app: platforms iOS 16 and macOS 14,
executables `tether-vectors` and `tether-central`), `test.sh`, and:

| Source | What |
| --- | --- |
| `Handshake.swift`, `SecureSession.swift`, `Records.swift` | Protocol §2 to §4: `CentralHandshake`, `PeripheralHandshake`, `KeySchedule`, `SecureSession`, `Record`, `RecordReader` |
| `Messages.swift` | `Control` (the envelope), `MessageHeader`, `MsgType`, one `Codable` body per message |
| `TetherLink.swift` | The CoreBluetooth central: discovery, L2CAP with the GATT fallback, handshake, keep-alive and endless reconnect; `IdentityStore`, `TetherUUID` |
| `LibOpus.swift`, `Playout.swift`, `CallTones.swift`, `Ringback.swift`, `AnswerCue.swift` | libopus encoder and decoder, the playout buffer, the end tones, when the local ringback plays, the answer buzz |
| `AudioRoute.swift`, `LinkPolicy.swift` | The call's audio-route menu and engine restart rules; the reconnect back-off |
| `MessageText.swift`, `NumberShape.swift` | Rich reading of an SMS body: links, e-mail, numbers, postal addresses and one-time codes become tappable; digit runs that are not phone numbers (dates, versions, IP addresses) |
| `PhoneFormat.swift`, `DialLink.swift` | Grouping numbers by country; `tel:` and `tether:` links, and a number in shared text |
| `Extensions.swift`, `EchoExtension.swift` | The extension registry and `x.tether.echo` |
| `Util.swift`, `ProblemReport.swift`, `Lock.swift` | `PairingCode`, `PhoneNumber`, `OTPExtractor`, `G711` and shared helpers; the problem report builder; `UnfairLock` for Linux |
| `TetherCore.docc/` | The DocC catalog: the API reference and four articles |
| `Sources/COpus/` | libopus 1.5.2, vendored and built floating point without assembly; Tether's own files in it are `config/config.h` and `include/copus_shim.h` |

The **root `Package.swift`** builds the same `ios/TetherCore/Sources` as the published SDK (Swift 5.9, with
swift-crypto on platforms without CryptoKit).

**Tests**: `TetherTests/` (22 files: the app's unit tests, with `Fixtures/snapshot-v1.json`, saved data written by a
released app that must keep loading, and the Dynamic Island's rules in `IslandStatusTests.swift`) and `TetherUITests/`
(8 files: the real screens in the Simulator).
`TetherCore/Tests/TetherCoreTests/` (36 files) holds the package's tests and its copy of `vectors.json`.

### protocol/

| File | What |
| --- | --- |
| `PROTOCOL.md` | The link protocol, version 1: §1 Bluetooth LE, §2 records, §3 handshake, §4 sealed records and channels, §5 every control message (with §5.1 several clients, §5.2 delete, block, mute, §5.3 network switches), §6 the helper socket, §7 extensions |
| `vectors.json` | Crypto and framing test vectors (`handshakes`, `pairing_code`, `g711`, `otp`) that Kotlin and Swift reproduce byte for byte |
| `fixtures/*.json` | 59 golden bodies, one file per message type, with `full`, `old` and `unknown` variants; see `fixtures/README.md` |
| `features.json` | The feature map: 57 messages, 16 Android activities and 18 features, each with the tests that cover it (`tools/check-features.py`) |

### tools/

| Script | Shell | What |
| --- | --- | --- |
| `test-all.sh` | zsh | Every automatic check, in order: whitespace, script syntax, privacy scan, self-tests of the tools, feature map, coverage checker, docs links, guardrails, Android tests with lint and release builds, coverage floors, the Swift package, the iOS build and its unit and UI tests. `--quick`, `--no-ios`, `--no-ui` |
| `reinstall-ios.sh` | zsh | Builds, signs and installs the iPhone app on a connected device; renews a 7-day profile; tries the paid-team entitlements first and falls back without them |
| `release.sh` | zsh | Cuts a release: `tools/release.sh <version> [--dry-run]`; also `--code <version>` and `--notes <version>` |
| `device-test.sh` | zsh | On-device checks on the self-managed test line; `--iphone` rings the linked iPhone once, `--ui` taps the phone's own screens |
| `dbg.sh` | sh | Sends a debug command to the app's adb-only hook and prints the answer (see [Debug](#8-debug)) |
| `lib.sh` | sh | Shared: loads `tools/local.env`, picks the Android phone, connects to it over Wi-Fi when it is off the cable |
| `check-private.sh` | zsh | Refuses a change or commit message that would publish something private |
| `check-features.py` | Python | Every protocol message, Android screen and listed feature has real passing tests |
| `check-coverage.py` | Python | Line coverage stays above the floors in `coverage-floors.json`, which may only go up |
| `coverage-floors.json` | — | The floors: Android `core` 75, `helper` 10, `app` 51, `client` 66; Swift `TetherCore` 70 per cent |
| `check-guardrails.py` | Python | The theme and identity rules (no raw colours, nothing off the palette, no forced light mode); on a pull request, what a change may not touch |
| `check-docs-links.py` | Python | Relative links and anchors in `README.md` and `docs/` resolve |
| `check-translations.py` | Python | Translated strings keep the English placeholders |
| `altstore-source.py` | Python | Makes and validates `altstore.json`, the AltStore / SideStore source, from the IPA's own Info.plist |
| `android-ui.py` | Python | Reads the `uiautomator` and `dumpsys` output that `device-test.sh --ui` relies on |
| `start-helper.sh` | sh | Starts the helper from the Mac over USB adb, as a fallback for the in-app pairing |
| `mac-central.sh` | sh | Pairs this Mac with the phone over real Bluetooth using the `tether-central` test tool |
| `spike.sh` | sh | Builds the helper as a standalone dex and runs it on the phone (`probe`, `selftest`, `record`, `tone`) |
| `make-ios-icon.swift`, `make-callkit-icon.swift` | Swift | Render the app icon and the CallKit template icon |
| `local.env.example` | — | Template of the git-ignored `tools/local.env` |

### examples/

| Example | Runs on | What it shows |
| --- | --- | --- |
| `swift/Loopback` | macOS, Linux | A whole encrypted session in memory: pairing code, handshake, sync, status, a text with a one-time code, Opus through the playout buffer, resume, a rejected stranger, a tampered record. Start here |
| `swift/MacCentral` | macOS | A real Bluetooth client: pair with the code the phone shows, print its status and the latest texts |
| `kotlin-jvm` | any JVM | The same session as Loopback, with the public API of `tether-core` |

### docs/ and .github/

`docs/` holds the guides listed in [the documentation index](#14-documentation-index), the Persian guides in
`docs/fa/`, device notes in `docs/devices/`, and the screenshots in `docs/images/`. `_config.yml` publishes it as a
Jekyll site. `.github/` holds `workflows/` (`ci.yml`, `release.yml`, `docs.yml`), `ISSUE_TEMPLATE/`,
`PULL_REQUEST_TEMPLATE.md`, `labels.yml`, `release.yml`, `dependabot.yml`, `FUNDING.yml` and `CODEOWNERS`.

## 4. Configuration reference

### Local files, never committed

| File | Copy from | What goes in it |
| --- | --- | --- |
| `ios/Config/Local.xcconfig` | `ios/Config/Local.xcconfig.example` | `TETHER_TEAM_ID` (10 characters; a free account is "Your Name (Personal Team)"), `TETHER_BUNDLE_ID` (unique to you, for example `com.yourname.tether`), `TETHER_DISPLAY_NAME` (default `Cellular`) |
| `android/local.properties` | `android/local.properties.example` (Android Studio writes it) | `sdk.dir`; optional `tether.googleMavenMirror`; optional `tether.signing.storeFile`, `tether.signing.storePassword`, `tether.signing.keyAlias`, `tether.signing.keyPassword` |
| `tools/local.env` | `tools/local.env.example` | `TETHER_ANDROID_SERIAL`, `TETHER_IOS_DEVICE`: only when several phones are connected |
| `tools/private-patterns.txt` | — | One literal per line that the privacy scan must refuse (your numbers, names); matches are reported by file and line, never by value |

### Environment variables and Gradle properties

| Name | Set when |
| --- | --- |
| `JAVA_HOME` | It does not point at a JDK 17 (Homebrew: `$(brew --prefix openjdk@17)/libexec/openjdk.jdk/Contents/Home`) |
| `DEVELOPER_DIR` | `xcode-select -p` points at the Command Line Tools: use `/Applications/Xcode.app/Contents/Developer` |
| `ANDROID_SERIAL`, `TETHER_ANDROID_SERIAL` | Several Android devices are connected. A phone named by its USB serial but off the cable is used over Wi-Fi when adb reaches it there |
| `TETHER_IOS_DEVICE` | Several iPhones or iPads are connected (a UDID from `xcrun devicectl list devices`) |
| `TETHER_GOOGLE_MAVEN_MIRROR` | `dl.google.com` is not reachable from your network (same as `tether.googleMavenMirror`) |
| `TETHER_MAVEN_CENTRAL_MIRROR` | Maven Central rate-limits you; CI uses Google's mirror of it |
| `TETHER_LIBRARY_ONLY`, `-Ptether.libraryOnly=true` | Only the JVM library `:core` is configured: no Android SDK needed (JitPack, desktop) |
| `TETHER_KEYSTORE_BASE64`, `TETHER_KEYSTORE_PASSWORD`, `TETHER_KEY_ALIAS`, `TETHER_KEY_PASSWORD` | GitHub Actions secrets: the Android release key |

### Build settings and versions

| Setting | Where | Value |
| --- | --- | --- |
| Android | every module's `build.gradle.kts` | `compileSdk` 36, `targetSdk` 36; `minSdk` 26 for `:app` and `:helper`, 29 for `:client` and `:core-android`; Java and Kotlin toolchain 17; no minification |
| Android version | `android/app` and `android/client` `build.gradle.kts`, from `VERSION` | `versionName` = `VERSION`; `versionCode` = major·1000000 + minor·10000 + patch·100 + 99 (a pre-release `-rc.N` takes N instead of 99) |
| Android signing | `signingConfigs.own` in both apps | The key from `tether.signing.*`; without it the release build is signed with your machine's debug key |
| iOS version | `ios/project.yml` and the generated project | `MARKETING_VERSION` 1.3.8, `CURRENT_PROJECT_VERSION` 1030899 (the versionCode) |
| iOS identity | `ios/Config/Tether.xcconfig` | `TETHER_TEAM_ID`, `TETHER_BUNDLE_ID`, `TETHER_DISPLAY_NAME`; `CODE_SIGN_STYLE` Automatic |
| iOS entitlements | `project.yml` target settings | `TETHER_ENTITLEMENTS`, `TETHER_COMM_NOTIFICATIONS`: empty and `NO` by default; `reinstall-ios.sh` first tries `Tether/Resources/Tether.entitlements` (Communication Notifications, Default Calling App), which need a paid developer account |
| iOS packages | `project.yml`, `Package.resolved` | TetherCore (local), swift-perception 2.0.12, swift-issue-reporting 2.1.2, swift-syntax 604.0.0 |
| Android libraries | `build.gradle.kts` of each module | Concentus 1.0.2, `org.json` 20260814, ZXing core 3.5.4, libadb-android 3.1.1, Conscrypt 2.10.0, Bouncy Castle 1.87, JUnit 4.13.2, Robolectric 4.18, androidx test runner 1.6.2 |
| Swift SDK | root `Package.swift` | swift-tools-version 5.9; platforms iOS 16, macOS 13, tvOS 16, watchOS 9, visionOS 1; swift-crypto 3 to 5 on non-Apple platforms |
| Kotlin SDK | `android/core/build.gradle.kts` | Group `com.github.amirwmr.tether`, artifact `tether-core`, version from `VERSION`; with sources and Dokka javadoc jars |

## 5. What you need installed

| Tool | Version | Needed for | Get it |
| --- | --- | --- | --- |
| Xcode | 16 or later | The iPhone app, the Swift SDK on a Mac, the Simulator | Mac App Store; open it once to install the iOS platform |
| XcodeGen | 2.40 or later | Generating `ios/Tether.xcodeproj` | `brew install xcodegen` |
| JDK | 17 | Everything Gradle | `brew install openjdk@17`, or Android Studio's bundled JDK |
| Android SDK | platform 36, build-tools, platform-tools | The Android apps, adb | Android Studio, or `sdkmanager "platforms;android-36" "build-tools;36.0.0" "platform-tools"` |
| Python | 3.10 or later | The `tools/check-*.py` and the other Python tools (standard library only, but `check-coverage.py` uses 3.10 syntax) | macOS itself brings only 3.9: install a current release from python.org, or Homebrew |
| zsh | any | `test-all.sh`, `reinstall-ios.sh`, `release.sh`, `check-private.sh`, `device-test.sh` | macOS brings it; Linux: install the `zsh` package |
| An iOS Simulator runtime | any | The iPhone unit and UI tests | Xcode › Settings › Components |
| Docker | optional | The Swift tests on Linux | `docker run --rm -v "$PWD":/src -w /src swift:6.0 swift test --scratch-path /tmp/build` |

The phones need: USB debugging on the Android phone for `adb install`; a Wi-Fi network once, for the Wireless
debugging pairing; nothing else. You do not need the phones for most changes: the tests run against fakes and
fixtures.

## 6. Build and run

Details: [BUILD.md](BUILD.md). First run on the phones: [SETUP.md](SETUP.md).

### Clone and configure

```bash
git clone https://github.com/amirwmr/tether.git && cd tether
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig   # then set your team id and a unique bundle id
```

Android Studio writes `android/local.properties` with `sdk.dir`; by hand, copy `android/local.properties.example`.

### The Android phone app (Tether)

```bash
cd android
./gradlew :app:testDebugUnitTest :app:assembleRelease
adb install -r app/build/outputs/apk/release/app-release.apk
adb shell cmd package compile -m speed -f app.tether.android      # optional: compile ahead of time, smoother audio
```

The shell helper is inside the same APK: nothing else to install. Enable USB debugging on the phone first (Settings ›
About phone › tap Build number seven times, then Developer options › USB debugging).

On the phone, open **Tether** and follow its setup: permissions, make it the default phone app, unrestricted battery
use, then pair Wireless debugging (needed for call audio and the network switches). Tap **Pair iPhone** to show the
QR code.

Keep using the same signing key: Android refuses to update an app signed with a different one. A build made from
source without a release key is signed with your debug key, so moving between your own builds and the release APKs
needs an uninstall first, which deletes the pairing.

### The Android client (Tether Client)

```bash
cd android
./gradlew :client:testDebugUnitTest :client:assembleRelease
adb -s <the client phone> install -r client/build/outputs/apk/release/client-release.apk
```

### The iPhone app

```bash
cd ios && xcodegen generate
```

Then either open `ios/Tether.xcodeproj` in Xcode, pick your device and press Run, or use the script that also renews
the signature:

```bash
tools/reinstall-ios.sh            # build, sign and install on the connected iPhone / iPad
tools/reinstall-ios.sh --force    # also request a fresh signing profile now
```

The first time, the device must trust the Mac, the developer certificate must be allowed (Settings › General › VPN &
Device Management), and iOS 16 or later needs Developer Mode (Settings › Privacy & Security). With a free Apple ID
the signature lasts 7 days: run the script again before then; data and pairing are kept.

To check that it compiles without signing:

```bash
cd ios && xcodegen generate
xcodebuild -project Tether.xcodeproj -scheme Tether -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO -skipMacroValidation build
```

### The iPhone app in the Simulator, with demo data

The Simulator has no Bluetooth, so the app runs with made-up conversations, contacts and calls (`App/DemoData.swift`):

```bash
cd ios && xcodebuild -project Tether.xcodeproj -scheme Tether \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build-sim CODE_SIGNING_ALLOWED=NO -skipMacroValidation build
xcrun simctl install booted build-sim/Build/Products/Debug-iphonesimulator/Tether.app
xcrun simctl launch booted <your bundle id> -TetherDemo -TetherDemoMessages
```

Other screens open with `-TetherDemoThread`, `-TetherDemoContacts`, `-TetherDemoRecents`, `-TetherDemoCall`,
`-TetherDemoDialing`, `-TetherDemoNotify`, `-TetherDemoVPN`, `-TetherDemoPair` and `-TetherDemoLink` (the Link tab); `-TetherDemoLinked` makes the screens
act as if the Android phone were linked, `-TetherDemoSearching` opens the Link tab while it searches, and
`-TetherDemoIsland` starts a real Live Activity with the demo figures (send the app to the background to see it in the
Dynamic Island of an iPhone 14 Pro or later Simulator). In Xcode:
scheme `Tether` › Run › Arguments Passed On Launch.

### Pair the phones

1. Both phones near each other, Bluetooth on.
2. On the iPhone: **Link › Pair with Android phone**. On the Android phone: **Pair iPhone**; the QR code is valid for
   5 minutes.
3. Scan it in the app, or with the iPhone's Camera app and tap **Open in Cellular**. Without a camera, **Enter Code
   Manually**.
4. The first sync of messages, contacts and calls follows. A second Android phone pairs the same way from Tether
   Client.

Then **Link › Test your first call** on the client walks through a real call. The install guide without building,
including sideloading the release IPA with SideStore, AltStore, Sideloadly or TrollStore: [INSTALL.md](INSTALL.md).

### Without any phone

| You want | Run |
| --- | --- |
| To see the iPhone screens | the Simulator with demo data, above |
| To see the Android screens | the screen tests: `cd android && ./gradlew :app:testDebugUnitTest --tests 'app.tether.screens.*'` (and `:client:…`) |
| A whole session, in memory | `cd examples/swift/Loopback && swift run`, or `cd examples/kotlin-jvm && ./gradlew run` |
| A client on the Mac over real Bluetooth | `tools/mac-central.sh`, or `examples/swift/MacCentral` |
| Calls on the real phone, without a real call | `tools/dbg.sh loopback_call` on the self-managed test line |

## 7. Test

What each suite protects, and the rules for new code: [TESTING.md](TESTING.md).

```bash
tools/test-all.sh            # everything CI runs, plus the privacy scan (a few minutes)
tools/test-all.sh --quick    # Android unit tests and the Swift package (about a minute)
tools/test-all.sh --no-ios   # without Xcode (Linux)
tools/test-all.sh --no-ui    # without the iPhone UI tests
```

| Suite | Where | Run alone |
| --- | --- | --- |
| Protocol contract: every message body read by both implementations, old and unknown variants accepted | `protocol/fixtures/`, `android/core/src/test`, `TetherCore/Tests/.../ContractTests.swift` | `./gradlew :core:testDebugUnitTest`, `swift test --filter Contract` |
| TetherCore: handshake and record layer including tampering and replay, shared vectors, playout invariants, text parsing, reconnect back-off | `ios/TetherCore/Tests` | `cd ios/TetherCore && ./test.sh`, or `swift test` at the root |
| iPhone app: saved data from released apps keeps loading, every incoming message updates the model, links never dial without a tap, the Dynamic Island's Live Activity starts, updates and ends by its rules | `ios/TetherTests` | `xcodebuild test -project Tether.xcodeproj -scheme Tether -destination 'id=<simulator>' -skipMacroValidation` |
| iPhone screens: every tab and flow in the Simulator | `ios/TetherUITests` | `xcodebuild test … -scheme TetherUI -destination 'id=<simulator>' -skipMacroValidation` |
| Phone app: debug hooks stay dry, no Bluetooth link security, link policy, GATT chunking, Share VPN parsing; every screen on the JVM with Robolectric | `android/app/src/test` | `cd android && ./gradlew :app:testDebugUnitTest` |
| Helper: the mutual login, network commands, frames | `android/helper/src/test` | `./gradlew :helper:testDebugUnitTest` |
| Android client: its whole stack against a simulated Android phone, the ported rules | `android/client/src/test` | `./gradlew :client:testDebugUnitTest` |
| Privacy: nothing private in the change | `tools/check-private.sh` | `tools/check-private.sh [--all]` |
| Feature map and coverage floors | `protocol/features.json`, `tools/coverage-floors.json` | `python3 tools/check-features.py`, `python3 tools/check-coverage.py --android --swift` |

Both implementations check themselves against `protocol/vectors.json` byte for byte. On a device:

```bash
cd android && ./gradlew :client:connectedDebugAndroidTest   # an emulator or device: Android's regex engine
tools/device-test.sh                                        # test-line calls, a dry sync, the phone tools
tools/device-test.sh --iphone                               # also rings the linked iPhone once
tools/device-test.sh --ui                                   # also taps the phone's own call screen and dial pad
```

Everything on a phone uses only the self-managed test line and the numbers `+10000000001…9`: never a real call or
text.

## 8. Debug

Start with the logs, and send a **problem report** from each app for anything you cannot explain (Help and
diagnostics › Send a problem report on the Android phone, Link › Send a problem report on the iPhone and in Tether
Client). Numbers, names, addresses and keys are removed before the file is written.

| Where | How |
| --- | --- |
| iPhone | **Link › Link log** (every connect, drop and setup step); in a Debug build, Link › Developer |
| Android phone | **Call audio › Link log**, or `tools/dbg.sh linklog [n]`; logcat with `adb logcat -s Tether` |
| Android client | its link journal, lines starting `ext:` for extensions |
| The phone's state and test line | `tools/dbg.sh <command>`, below |
| The helper alone | `tools/spike.sh probe`, `tools/spike.sh selftest` during a live call; `tools/start-helper.sh` to start it over USB |
| A paired Mac | `tools/mac-central.sh` |

`tools/dbg.sh` sends a command to a receiver that only adb can reach (it needs the `DUMP` permission). The usual ones:

| Command | What it does |
| --- | --- |
| `state` | The link service's state, as JSON; the command `tools/dbg.sh` runs when given none |
| `linklog [n]`, `report`, `report_lines [from] [n]` | The link log; build the problem report and read it |
| `loopback_call [answer\|decline\|remote\|outgoing\|selftest\|during-sync]`, `loopback_handover` | A complete call on the test line with an in-process client (ring, answer, Opus both ways, hang up) and its latencies; handing a call over |
| `fake_incoming [ring-iphone]`, `fake_outgoing …`, `fake_end [tone]` | A test call; `ring-iphone` lets it reach a linked iPhone on purpose |
| `only none`, `only off` | Keep test traffic away from a linked iPhone; restore |
| `test_sms`, `test_call`, `test_contact`, `contact_test`, `star`, `block`, `mute`, `sms_read` | Test texts, calls, contacts and favourites on throw-away rows, and the delete, block, mute and read paths, restricted to `+1000000000x` |
| `net`, `net_datasub`, `airplane`, `share` | The network switches and Share VPN |
| `ussd_test`, `ussd_route`, `scheduled`, `phone_find`, `ringer` | A carrier code checked but never sent; the USSD and scheduled-text state (counts only); ring the phone; the ringer |
| `l2cap on\|off`, `drop`, `wake` | Force the GATT transport for a while; close live sessions; send the wake notification now |
| `inject …`, `inject_ms …`, `mic …`, `mic_mute …` | Choose the uplink route and the phone's microphone setting for the next calls |
| `ext`, `ext_echo [data]` | The extension registry; an `x.tether.echo` round trip to every linked client |
| `pair_code`, `adb_pair <code>`, `adb_shell "<cmd>"`, `probe`, `helper_start`, `helper_quit`, `helper_cmd` | A fresh pairing code; Wireless debugging pairing; a shell command; the helper's audio probe; starting, stopping and inspecting the helper |

With no command, `tools/dbg.sh` runs `state`; every command is described at the top of the script. A test client can
never place a real call, send a real text or touch a real call.

## 9. Build on Tether

Guides: [SDK-swift.md](SDK-swift.md), [SDK-kotlin.md](SDK-kotlin.md), [EXTENDING.md](EXTENDING.md).

### The Swift SDK

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/amirwmr/tether", from: "1.3.8"),   // any release tag
],
targets: [
    .target(name: "MyClient", dependencies: [.product(name: "TetherCore", package: "tether")]),
]
```

```swift
import TetherCore

let clientKey = TetherPrivateKey()                         // keep clientKey.rawRepresentation
guard let code = PairingCode.parse(scannedText) else { return }
let handshake = CentralHandshake(staticKey: clientKey, peerStatic: code.peripheralKey, token: code.token)
send(handshake.hello().encoded())
// HELLO_ACK in → session + FIN out → the phone's FIN in:
let (session, fin) = try handshake.receive(helloAck)
try CentralHandshake.verifyFinish(session, keys: handshake.keys!, record: phoneFin)
let record = try session.seal(channel: Proto.channelControl,
                              try Control.encode(MsgType.sync, SyncBody(sms: 0, calls: 0, contacts: "")))
```

On Apple platforms `TetherLink` does all of it over Bluetooth and reconnects by itself: give it an `IdentityStore`,
set a `TetherLinkDelegate`, call `pair(with:)` once, then `send(_:_:expectReply:)`.

### The Kotlin SDK

```kotlin
// settings.gradle.kts
dependencyResolutionManagement { repositories { mavenCentral(); maven("https://jitpack.io") } }
// build.gradle.kts
dependencies { implementation("com.github.amirwmr.tether:tether-core:<tag>") }           // JVM
dependencies { implementation("com.github.amirwmr.tether:tether-core:<tag>") { exclude(group = "org.json") } }   // Android
```

Against a local build: `cd android && ./gradlew -Ptether.libraryOnly=true :core:publishToMavenLocal`, then add
`mavenLocal()`. API reference: `./gradlew -Ptether.libraryOnly=true :core:dokkaGenerate`, then open
`android/core/build/dokka/html/index.html`.

### Your own messages

An **extension** adds message types under `x.<reverse-DNS name>` without touching the core apps or the protocol: both
sides announce their extensions in `caps`, messages travel in the same encrypted session, and a peer without yours
keeps working. Register it in `android/app/.../ext/PhoneExtensions.kt`, `AppModel.registerExtensions`
(`ios/Tether/Model/AppModel.swift`) and `android/client/.../ext/ClientExtensions.kt`. Read `EchoExtension` next to
[EXTENDING.md](EXTENDING.md), which builds an example step by step.

### What a client must do

The rules every client follows are in [SDK-swift.md › Writing a client](SDK-swift.md#writing-a-client-what-the-phone-expects):
read both pairing-code forms, an empty PSM means GATT, send the microphone only once the call is `active`, stop it on
`audio.uplink {on: false}`, read `status.helper.audio` and say when a call's audio stays on the phone, answer wake
notifications at once, and ignore what you do not know.

## 10. CI, docs site and releases

### CI

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs on every push to `main` and every pull request, the
same checks as `tools/test-all.sh` without the privacy scan's local values:

| Job | Runner | What |
| --- | --- | --- |
| Android | Ubuntu, JDK 17 | Unit tests of the four modules, JaCoCo reports, lint, release builds, coverage floors; on `main`, debug-signed APKs as a 30-day artifact |
| Kotlin library | Ubuntu, JDK 17 | `:core` tests, Dokka and a local publication without the Android SDK; the `kotlin-jvm` example against that artifact |
| Apple | macOS | The Swift SDK tests and coverage floor, builds for iOS, tvOS, watchOS and visionOS, the DocC reference, the Swift examples, the iPhone app in Release with both the runner's default Xcode and its newest, and the app's unit and UI tests |
| Swift on Linux | `swift:6.0` container | The root package: build and tests, the Loopback example |
| Hygiene | Ubuntu | Whitespace, script syntax, the tools' self-tests, docs links, feature map, privacy patterns, guardrails |

`main` is protected: all five jobs must pass, the branch must be up to date with `main`, and a maintainer must
approve. Dependabot updates Gradle, Swift and Actions dependencies weekly. Every push to `main` also publishes the
documentation site, `https://amirwmr.github.io/tether/`: the Markdown in `docs/` through Jekyll, the DocC reference
under `/swift` and the Dokka reference under `/kotlin` (`docs.yml`).

### Releases

Details, the release key and how to verify a download: [RELEASING.md](RELEASING.md).

1. Add a line under `## Unreleased` in `CHANGELOG.md` for every user-visible change, as you go.
2. On a clean `main`:

   ```bash
   tools/release.sh 1.3.9 --dry-run   # shows what would change
   tools/release.sh 1.3.9             # quick tests, VERSION + iOS version, CHANGELOG section, commit, tag v1.3.9
   git push origin main
   git push origin v1.3.9             # starts the Release workflow
   ```

3. [`release.yml`](../.github/workflows/release.yml) checks that the tag equals `VERSION`, that the iOS version and
   the CHANGELOG section match, runs the Android unit tests, builds the Swift package and the iPhone app in Release
   with the newest Xcode, and attaches to the GitHub Release:

| File | What |
| --- | --- |
| `Tether-A54-<version>.apk` | The app for the Android phone with the SIMs ("A54" is the phone it was first made for; it runs on any supported Android phone) |
| `Tether-Client-<version>.apk` | The Android client |
| `Tether-<version>-unsigned.ipa` | The iPhone app, not signed: a sideloading tool re-signs it with the user's own Apple ID |
| `altstore.json` | The AltStore / SideStore source, at the stable address `…/releases/latest/download/altstore.json` |
| `SHA256SUMS` | Checksums, checked by the apps' own updater |

One version number drives everything: `VERSION` gives the Android `versionName` and `versionCode`, the iOS
`MARKETING_VERSION` and build number, the Swift package's tag `v<version>` and the JitPack version. A suffix
(`1.3.9-rc.1`) makes a pre-release. The Android apps update themselves from GitHub Releases when the user asks
(Help › Check for updates in the phone app, Link › This phone in the client); there is no store listing.

## 11. Rules and conventions

The full lists: [CONTRIBUTING.md](../CONTRIBUTING.md).

- **Never break installed apps.** The wire format only gains optional fields and new message types; pairing, saved
  data and settings survive an update; minimum Android and iOS versions only go down.
- **Done means everything is updated.** A change carries with it the `CHANGELOG.md` line, the README and the guides
  (the Persian guide too), the strings of every app that shows the text, the protocol page, the fixtures, the other
  client app (or a CHANGELOG line saying why not), and a test that fails without it.
- **Design**: dark first, the one teal accent, status colours from the palette only (ok green, warn orange, bad
  red), native controls, system fonts and SF Symbols, no new colours, gradients or fonts. `tools/check-guardrails.py`
  fails a build that breaks this; a line that needs a fixed colour says why with `// theme: ok <reason>`.
- **Identity stays**: Tether, the iPhone app Cellular, Tether Client; the application ids, bundle ids, icons and logo
  are not renamed in a pull request.
- **Languages**: every user-facing string in English and Persian; Turkish is best effort and may fall back to
  English, but a Turkish string must keep the English placeholders (`python3 tools/check-translations.py`).
- **Privacy**: no phone numbers, device ids, team ids, keys, tokens or logs from real phones in the repository. Local
  values go in the git-ignored files; `tools/check-private.sh` checks every change. Test data uses only the numbers
  `+1000000000x` and made-up names.
- **Test hooks stay dry**: they may only touch the self-managed test line and the test numbers.
- **No Bluetooth link security**: it once broke the link for phones also paired for tethering; `LinkSecurityTest`
  fails if an encrypted permission or the secure L2CAP listener comes back.
- **Never weaken a test to make it pass.** If pinned behaviour should change, change the test in the same commit and
  say why.
- **Logic that needs a phone, Bluetooth or CallKit** goes into a pure function or type that is unit-tested, as
  `TestGuards`, `ReconnectPolicy`, `EngineDecision`, `AudioRoutes` and `HelperAuth` are.
- **Pull requests**: one topic each; CI and release workflows change only in a pull request of their own that says
  why, and a workflow never runs a pull request's code with secrets. On a pull request, the palette, icons, names,
  ids, signing and workflows may not change.
- **Accounts stay personal**: no Apple ID, team id, profile, certificate, keystore or password is ever committed or
  put into a workflow.
- **Commits**: one topic per commit, a single subject line saying what changed and why, no trailers.
- **Code style**: as the surrounding code; comments explain why, not what. New TetherCore code must build on Linux
  (platform code behind `#if canImport(...)`, `UnfairLock`, ICU regex escapes).

## 12. Where to change what

| You want to | Touch |
| --- | --- |
| Add or change a control message | A row in `protocol/PROTOCOL.md` §5; a constant in `T` (`android/core/.../core/Messages.kt`) and its handler in `Hub.onMessage`; the `MsgType` and body in `TetherCore/Messages.swift`; `AppModel.received` on the iPhone; `ClientState.received` and `ClientCore.message` in the Android client; a fixture in `protocol/fixtures/`; an entry in `protocol/features.json`; tests on every side |
| Change crypto or framing | As above, and `protocol/vectors.json`: `swift run tether-vectors` in `ios/TetherCore`, then copy the file to `protocol/` and to the TetherCore tests |
| Add a feature on the link without a core change | An extension: `EXTENDING.md` |
| Add an Android screen | The Activity in the module's `AndroidManifest.xml`, strings in `res/values` and `values-fa` (`values-tr` optional), and a screen test in `src/test/.../screens/` (`EveryScreenOpensTest` gives every declared Activity a crash check in three languages) |
| Add an iPhone screen or flow | A view in `ios/Tether/Views`, accessibility identifiers on what a test must find, demo data in `App/DemoData.swift` behind a launch argument, and a UI test in `ios/TetherUITests` |
| Change UI text | `ios/Tether/Resources/{en,fa,tr}.lproj/Localizable.strings`; `android/app/src/main/res/values{,-fa,-tr}/strings.xml`; the same for `android/client` |
| Change call audio or the playout buffer | Both clients: `ios/TetherCore` and `android/client`; their trace tests must give the same numbers |
| Change the Dynamic Island / Lock Screen Live Activity | The rules in `App/IslandPolicy.swift` and `App/IslandStatus.swift` (both tested in `IslandStatusTests.swift`), what it shows in `Tether/Widgets/PhoneStatus.swift` (both targets), how it looks in `ios/TetherWidgets/`, its words in the app's string tables (the extension uses the same), and a demo argument in `App/DemoData.swift` |
| Change what the iPhone saves | Keep `ios/TetherTests/Fixtures/snapshot-v1.json` loading; a new format gets a new fixture next to it, never an edit of the old one |
| Change supported Android or iOS versions | The README badge and requirements, the tables in README, `FAQ.md`, `fa/faq.md`, `devices/android-versions.md`, `INSTALL.md` |
| Add a dependency | The module's `build.gradle.kts` or `project.yml`; `NOTICE` when it ships in an app; Dependabot's `ignore` list in `.github/dependabot.yml` when its major version needs a migration |
| Change a doc heading | Every link to it (`python3 tools/check-docs-links.py`) |
| Make a release | `tools/release.sh`, after the CHANGELOG is complete |

A good order to read the code: `protocol/PROTOCOL.md` §1 to §5, then `Hub.kt` (the phone), `AppModel.swift` (the
iPhone) and `ClientCore.kt` (the Android client): everything that crosses the link passes through these three.

## 13. Everyday commands

```sh
# Build and install
cd android && ./gradlew :app:assembleRelease && adb install -r app/build/outputs/apk/release/app-release.apk
cd android && ./gradlew :client:assembleRelease && adb -s <serial> install -r client/build/outputs/apk/release/client-release.apk
(cd ios && xcodegen generate) && tools/reinstall-ios.sh

# Test
tools/test-all.sh --quick
cd android && ./gradlew :app:testDebugUnitTest --tests 'app.tether.screens.*'
(cd ios/TetherCore && ./test.sh)
cd ios && xcodebuild test -project Tether.xcodeproj -scheme TetherUI -destination 'id=<simulator>' -skipMacroValidation

# SDKs and examples
swift test                                                           # the Swift SDK, at the root
cd android && ./gradlew -Ptether.libraryOnly=true :core:publishToMavenLocal
cd examples/swift/Loopback && swift run
swift package generate-documentation --target TetherCore             # DocC, at the root

# On the phone
tools/dbg.sh state
tools/dbg.sh loopback_call
tools/dbg.sh linklog 200
tools/device-test.sh

# Release
tools/release.sh --code 1.3.9                                        # the versionCode of a version
tools/release.sh 1.3.9 --dry-run
```

## 14. Documentation index

| Page | What it covers |
| --- | --- |
| [README.md](../README.md) | What works, download, compatibility per phone, security in brief, limits |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the parts fit together, data flow, transports, background behaviour |
| [protocol/PROTOCOL.md](../protocol/PROTOCOL.md) | The wire format: Bluetooth, records, handshake, every message, the helper socket, extensions |
| [INSTALL.md](INSTALL.md) · [FAQ.md](FAQ.md) · [Persian](fa/README.md) | Download and install without building, sideloading, first call; common questions |
| [BUILD.md](BUILD.md) | Building and installing both apps; Apple accounts, team and bundle id |
| [SETUP.md](SETUP.md) | First run on both phones, permissions, Wireless debugging, pairing, the Link switches |
| [USAGE.md](USAGE.md) | Calls, numbers from other apps, messages, contacts, internet sharing, Share VPN, notifications |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Not linking, no call audio, the helper, which logs to collect |
| [ANDROID-CLIENT.md](ANDROID-CLIENT.md) | The Android client: what it does, building, first run, tests |
| [TESTING.md](TESTING.md) | Every test suite and what it protects, on-device checks, rules for new code |
| [RELEASING.md](RELEASING.md) | Versions, the release key, what the workflow publishes, verifying a download |
| [SDK-swift.md](SDK-swift.md) · [SDK-kotlin.md](SDK-kotlin.md) | Using the libraries in your own app |
| [EXTENDING.md](EXTENDING.md) | Protocol extensions, with a worked example |
| [devices/android-versions.md](devices/android-versions.md) · [devices/galaxy-a54.md](devices/galaxy-a54.md) | What works per Android version; notes on the reference phone |
| [ROADMAP.md](ROADMAP.md) | What comes next |
| [CONTRIBUTING.md](../CONTRIBUTING.md) · [SECURITY.md](../SECURITY.md) · [CHANGELOG.md](../CHANGELOG.md) | How to contribute; the threat model and reporting a vulnerability; every change by version |

API references: [Swift (DocC)](swift/documentation/tethercore/) · [Kotlin (Dokka)](kotlin/), on the documentation site.
