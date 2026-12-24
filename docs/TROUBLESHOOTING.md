# Troubleshooting

Start with the logs: on the iPhone, **Link › Link log** (share button at the top); on the Android phone, **Call audio ›
Link log** (Share or Copy; in 1.2.1 and older only `tools/dbg.sh linklog` with USB debugging). To report a problem,
send a [problem report](#what-to-include-in-a-report) from each app instead: it holds the logs and much more. They show every connect, drop (with Bluetooth's reason code) and setup step.

## The iPhone does not link

<img src="images/pairing-search-en.png" width="250" alt="iPhone Link tab while it looks for the Android phone (demo data)">

| Symptom | What to do |
| --- | --- |
| Link tab keeps saying *Searching for Android phone…* | Open Tether on the Android phone and check that Bluetooth is enabled on both devices. The Android phone's Tether notification should say *Advertising, waiting for iPhone*. On Xiaomi and POCO, check Nearby devices permission, Autostart and unrestricted battery use if the notification is missing or the phone is not advertising. If searching still does not find the phone, send problem reports from both devices (#77) |
| "The Android phone does not recognise this iPhone" | The pairing was removed on the Android phone: pair again (SETUP.md step 2) |
| "Pairing code expired" | The QR code is valid for 5 minutes and once only, and is lost if Tether restarts: tap Pair iPhone again for a new one |
| Links, then drops every few seconds | Check the link logs for the reason. Battery savers: give Tether unrestricted battery use on Android |
| Drops about 40 s after a call, or in the middle of the next call ("audio stops when the screen locks") | Update the Android app. Older versions asked for a slower Bluetooth connection right after a call; some iPhone and Android pairs never answered that request, and Android dropped the link 40 s later (`status=34` in the Android app log). A call now also waits up to 10 s for the iPhone to come back instead of jumping to the phone's earpiece |
| Nothing after an update of the Android app | Open Tether on the Android phone once (some phones do not restart its service after an update) |

### Repeated L2CAP disconnects on Tether Client

If the Link log reports repeated L2CAP stream loss while Bluetooth stays up, Tether Client tries one GATT session on
the same Bluetooth connection. The next ordinary setup prefers L2CAP again. If the issue repeats, send problem
reports from both Android phones so the SIM phone's framing error can be compared with the client's Link log
([issue #50](https://github.com/amirwmr/tether/issues/50)).

### Bluetooth tethering

Bluetooth tethering pairs the two phones over classic Bluetooth. iOS then runs Tether's GATT connection over that
classic link whenever it is the only one, where Tether's fast L2CAP channel cannot open, and moves it to Bluetooth LE
as soon as an LE link appears, which ends the session running at that moment. To keep one stable session, the Android
app holds an LE link to the iPhone while a session is up (link log: *LE link held*), so iOS keeps it on LE and
L2CAP and nothing moves underneath it. If a session does start over the classic link, the first LE link ends it
once and the iPhone sets up again over LE within seconds.

Tether never uses Bluetooth's own encryption or pairing, so the pairing made for tethering cannot break it. Older
versions failed in this setup with *"PSM read failed: the encryption key size is insufficient"*, or connected and
dropped over and over: update both apps.

If it still drops while tethering, send both link logs (each session ends with a line saying its transport, how long
it lasted and why it ended) and use the **Wi-Fi hotspot** instead of Bluetooth tethering meanwhile: it does not
touch Bluetooth at all and is faster.

### After closing the app

- **Opened again**: the app links within a few seconds (about 1-3 s in tests): it starts a fresh connect every time
  it comes to the foreground.
- **Swiped away in the app switcher** (force quit): iOS does not start the app again for Bluetooth until you open
  it yourself, so calls and texts do not reach the iPhone meanwhile (calls still ring on the Android phone, and
  show on the iPhone as missed once it links). No app can change this. When iOS lets it, the app posts a
  "Calls paused" notification as it closes. Leave Tether in the background instead of swiping it away; it uses
  almost no battery while it waits.
- **Stopped by iOS** in the background (low memory): iOS starts it again when the Android phone brings a Bluetooth
  link up, which it tries every 5 s for a minute after the link was lost, then every 30 s. Usually seconds, but
  not guaranteed: open the app if calls stop arriving.
- **In the background**: the session stays up; nothing to do. The Dynamic Island keeps showing the Android phone's
  signal and battery, which is also the quickest check that the app is alive in the background: dimmed with the time
  of the last update means iOS has not run it for half an hour.
- **Calls and texts only arrive while the app is open**: the app was swiped away, or iOS ended it in the background
  and the Android phone has not brought the link up since. Open the app once (it links within seconds), then leave it
  in the background; make sure no battery saver on the Android phone stops Tether there. The Dynamic Island's figures
  and **Link › Link log** (lines such as "restored peripheral" and "session up") show when iOS last ran the app in the
  background. Builds up to 1.3.8 declared the `voip` background mode, which is meant for PushKit and could make iOS
  end the app in the background; later builds do not.

## No call audio

On Android 8 to 10 the phone cannot bridge call audio at all, and on Android 11 and 12 it works only if the phone's audio
system allows capturing the call: see [features by Android version](devices/android-versions.md). The Call audio
card in the Android app says which case you are in, and so does Link › Call audio on the iPhone.

1. In Tether on the Android phone, the **Audio helper** must say *Running*. If not, see the next section.
2. During a call, tap **Run call-audio self-test**: it lists each capture and inject path and whether it works.
3. The Android version must be 13 or later, and the build must let the shell user intercept call audio. Not every
   manufacturer allows it. If no path works, calls still work from the iPhone but their audio stays on the
   Android phone. Please report your model and the self-test result. When the self-test shows every `capture:` row
   with "only zeros" and the inject rows routed to the phone itself (its model name instead of the call), as on a
   Galaxy A73 5G with Android 16, the phone's software does not give Tether the call: from 1.2.2 Tether notices this
   in the first seconds of a call, gives the call back to the phone (earpiece and microphone on) and says
   "blocked" in Link › Call audio, until a system update or a self-test during a call hears the call.
   The same happens in builds after 1.2.6 when the phone refuses every capture of the call outright (`call audio
   path: capture NONE` with `startRecording failed` for voice_downlink, voice_call and telephony_rx, as on a Realme X
   with Android 11, #26): about 3 s into the active call Tether gives it back to the phone, its earpiece, volume and
   microphone as before, instead of a call nobody hears. A new Tether version, choosing the phone's mic setting again
   or a self-test that hears the call tries again.
   A call you answer or dial on the Android phone itself always stays on it.
   **Samsung phones with a Qualcomm chip (Galaxy A71, A73, Fold and others) on Tether 1.2.3 or older:** if calls on
   the phone itself also lost their sound, Tether's Samsung call keys or redirect mode had left the phone's voice
   channel stuck (`voice_start_usecase: cannot open device … Device or resource busy` in the phone's own log). Update
   to 1.2.4, which uses neither there, and restart the phone once.
4. You hear the other side on the Android phone too: Tether silences the phone's own earpiece during a bridged call
   with each vendor's controls: Samsung (tested), Qualcomm and MediaTek (from their audio sources, untested), the
   voice-call volume on other phones; on Samsung phones with a Qualcomm chip since 1.3.7 the audio system's call-output
   mute (`device_mute`, tested on a Galaxy A73) plus the lowest call volume. The phone's own microphone is
   taken out of the call automatically where the phone allows it safely (see the next section). The Link tab shows it
   under **Call audio › Android phone silent**.
5. The Link log says what the phone did not deliver: `the downlink capture … reads only zeros` or `delivered nothing`
   (the iPhone hears nothing: the phone does not give the call's audio to Tether), `the uplink injection … is not being
   taken by the phone` (the other side hears nothing of the iPhone), `routed …: NOT the call's uplink` in the
   `call audio path:` line (the iPhone's voice plays on the Android phone instead of going into the call), and
   `opened … s after the start` when the call took long to get its audio.

### Headset or car

- The call does not go to the headset or car: it must be connected as a hands-free (calls) device in the iPhone's
  Bluetooth settings; music-only (A2DP) speakers have no microphone and are not offered for calls.
- The Link log shows each route change as `audio route bluetooth / car / receiver / speaker` with its reason. If
  the route changes but the far end goes quiet for more than a second, please report the lines around it.

## The other side cannot hear me

You hear the other side, but they hear nothing (or only the Android phone's surroundings) of what you say on the
iPhone. The iPhone's voice is injected into the call's uplink by the Android phone. Things that can stop it:

- **The injection did not open, or does not go into the call.** Some phones refuse it, or refuse it until the call is
  connected (Tether waits for that), or play it on the phone's own speaker (the `call audio path:` line then says
  `NOT the call's uplink`, and a later line `is not being taken by the phone` when the phone takes nothing from it).
  Once the call has its audio, Tether tries every way in: the interception API (`intercept`), the in-call music route
  (`telephony_tx`, also as a low-latency track) and, when neither opens, an audio-policy route (`policy_mix`), each
  checked for where Android sends it; a route the phone does not report is used only when no other one reaches the
  call. A `telephony_tx` track that Android first reports on another output gets up to 120 ms (within the same
  half-second wait) to move to the call; a track still elsewhere then is refused. The `call audio path:` line lists what was tried and why the one in use was kept; the iPhone's copy of the call figures
  ends with `inject <method> (…)` or `inject NONE (…)`. A track the phone stops taking during the call is replaced by
  the next method (`injection switched during the call`). To try a specific route first, choose it under
  **Settings › Uplink method** on the Android phone and make a new call; when it does not open or does not reach the
  call, the other methods are still tried after it. **Automatic** (the default) works as before: the method the last
  self-test chose goes first (shown as `Automatic (… first)`). A self-test does not change a manual choice. With
  **Samsung call forwarding** on and remembered as working on this phone, that mode still goes first.
- **A Samsung phone without any of those ways in** (issue #34). Turn on **Settings › Samsung call forwarding (last
  resort)** on the Android phone (off by default, Samsung phones only). Then, when none of them opens, Tether
  switches on Samsung's own call-forwarding mode, where the phone answers for it: the phone's microphone and earpiece
  leave the call, the iPhone's voice goes in, and the other side's voice comes back through the microphone input. The
  link log says `call forwarding on (first switch)` and, at the end, `call forwarding off (call-end), far end … dBFS,
  both ways`; the iPhone's Link tab shows the inject method `callfwd`. If neither switch answers, the self-test lists
  an unsuccessful `inject:callfwd` row with that reason. The Android phone's link log includes the same reason when no
  usual injection method opens. Tether switches the mode off at the end of every
  call, when a headset connects, when your voice stops going in for 5 seconds (the call then goes on as before, with
  the phone's own microphone), and whenever the audio helper starts. Once it failed on a phone it is not tried again
  until you switch the setting off and on. If calls made on the Android phone itself ever
  have no sound after a bridged call, connect it to Wi-Fi for a moment so the helper starts (it switches the mode off),
  or restart the phone; the main screen says so when Tether cannot check it.
- **The phone takes the injected voice but does not send it.** `is taken at about 14768 Hz instead of 16000 Hz` in the
  link log: the phone plays the iPhone's voice somewhere off the call's clock (seen on a Poco X3 Pro, issue #14).
  Nothing in Tether can prove where it goes from there: please send the Android phone's problem report (below).
- **A way of keeping the phone's own microphone out of the call that the phone mishandles.** By default (**This phone's
  microphone in calls: Kept out of the call**, Android app › Settings, or the picker in the iPhone's Link
  tab) Tether tries, one after the other, what this phone model has not shown to fail: Android's redirect audio modes
  (Android 13+; the phone's own microphone and earpiece leave the call), then the phone maker's own microphone switch
  (Samsung, MediaTek), and otherwise leaves the microphone on. It never uses Android's general microphone mute on its
  own: on several phones that also mutes your voice. Each step is checked during the call: when the downlink goes
  silent, or your speech stops reaching the uplink, Tether undoes it and remembers that for the phone model (switching
  to another setting and back keeps that; choosing **Kept out of the call** again while it is chosen, or the self-test,
  tries the redirect modes anew). Some
  phones cannot show their uplink to this check: a redirect mode is then not used at all (not even for the rest of that
  call, and no other untested mode is tried after it), and the maker's switch is
  kept only where it is known to keep your voice (Samsung's, verified on real calls); otherwise the microphone stays
  on rather than risk a silent call.
- **A route into the call that the phone's audio configuration does not wire up.** On some Qualcomm phones (seen
  on a Redmi Note 8 with a custom Android 16) the interception API's uplink plays into a mixer path that does not
  exist, so the other side hears only the Android phone's own microphone (you are heard only when it lies close).
  Tether detects this from the vendor's mixer configuration and sends your voice through the in-call music route
  instead; the `call audio path:` line then says `via telephony_tx (… not via intercept: this phone's audio
  configuration has no afe-proxy-playback path …)`. The self-test cannot see this case: put the Android phone in
  another room and check that the other side still hears you.
  Where the phone's audio policy does not route in-call music to the call either (seen on a Xiaomi Mi 8 with a custom
  Android 13; never assumed on a Samsung), no route reaches the call: Tether opens none, the link log says
  `inject NONE (this phone's audio configuration wires no route into the call's uplink …)`, the phone's own
  microphone stays on so the other side still hears you through it, and the iPhone stops sending its microphone.
  (The Mi 8's HAL plays every stream to Telephony Tx, an in-call music one included, as the missing
  `afe-proxy-playback` path; its own log says `unable to find path 'afe-proxy-playback afe-proxy'`.) Only the phone's
  configuration can change that. On such a phone rooted with Magisk, the Android app offers **Install fix** under
  Settings › Call audio fix (root); it is not offered where a route works, nor on a Samsung, and `su` is first asked
  when you tap it (allow root for Shell in Magisk's prompt: Tether's helper runs as Shell, so anything using the
  phone's ADB can then act as root). It builds a module from the phone's own files and installs it: the AFE proxy
  playback gets the missing `afe-proxy-playback` mixer path, with the controls of the phone's own
  `incall_music_uplink`, and plays on the in-call music front end's PCM device (`audio_platform_info.xml`), so the
  injected voice goes into the call as in-call music. Where the phone has in-call music for the first SIM only (as a
  OnePlus Nord N100: on SIM 2 its log says `unable to find path 'incall_music_uplink2 afe-proxy'`), the module adds the
  second SIM's path too. Restart the phone, call again and check the link log says `uplink injection open via
  intercept` (verified on the Mi 8: the far end hears the iPhone). It overlays two vendor audio files, at your own
  risk; nothing on the vendor partition is written, and **Remove fix** in the same place (or Magisk itself) and a
  restart bring the originals back. Other root tools are not offered it.
- **The Android phone's microphone mute** (with **Muted**, and since 1.3.7 with **Auto** on Samsung phones with a
  Qualcomm chip). On several phones (MediaTek for certain, Qualcomm
  audio systems) muting the phone's microphone also mutes the injected voice. Where the phone maker has its own
  microphone switch Tether uses that; on Qualcomm phones without one (Xiaomi, Redmi, Poco, OnePlus, Samsung with a
  Qualcomm chip and others) Android's microphone mute is used only while your voice goes in through the in-call music
  route (`telephony_tx`): there the audio system mutes just the microphone. With the other routes it would silence
  your voice too, so the microphone stays on and the Android app says so under **Muted**. Tether checks during each
  call, turns the mute off when your voice does not get through and remembers it.
  On such a Qualcomm phone rooted with Magisk (Shell allowed under Superuser) Tether instead switches the microphones
  off in the audio chip itself: it holds the codec's microphone inputs (the mic source muxes of the phone's call mic
  path, e.g. `DMIC MUX7`) at `ZERO` for the call, before the audio system mixes your voice in, and gives them back when
  the call ends. It does so with the default setting and with **Muted**; the link log says `phone mic MUTED via the
  codec's mic inputs (root)` (verified on a Xiaomi Mi 8: the far end heard the iPhone and nothing of the room).
- **The iPhone app lost its CallKit registration** (before 1.2.5): calls dialed on the iPhone
  end at once and incoming calls ring but stay silent both ways until Tether is force-quit. iOS had restarted its
  call service under the running app. Versions from 1.2.5 on set CallKit up again by themselves (`CallKit: … provider
  set up again` in the iPhone's link log); with an older one, swipe Tether away in the app switcher and open it again.
- **The iPhone sends silence**: Tether may not use the iPhone's microphone (Settings › Privacy & Security ›
  Microphone), or the call is muted on the iPhone. Tether asks for the microphone once it is paired; if that was
  refused, the call screen says so in yellow, the Link tab in red (**Your voice in the call** then reads "Does not
  reach"), and a call answered from the lock screen brings a notification. A microphone that delivers only silence
  for several seconds of a connected call is reported the same way, and the Link log has a `microphone:` line.

With **On** the Android phone's own microphone stays in the call: the other side may hear your voice twice (the
phone in the room hears you too), the bag's noise, and their own voice from the iPhone's speaker. **Off during
calls** avoids that where the phone allows it.

### You hear your own voice on the iPhone or the client

On some phones the call capture also records what Tether puts into the call (seen on a Galaxy A05s, Snapdragon 680,
with `capture intercept` and injection via `telephony_tx`), so your voice comes straight back to you about a tenth of
a second later, even with the Android phone's microphone muted and the phone far away. Since 1.3.6 the Android phone
notices when what it captures follows your voice at a fixed delay and turns those moments down by 20 dB; the other
side talking over it still comes through. The call figures (`Android phone call audio:` on the iPhone, `call audio:`
in the Android phone's Link log) then end with `echo of the client's voice in the capture (delay … ms, … dB, r …): cut
… s`. It needs a second or two of you talking to find the echo, so the first words of a call may still come back. If
you still hear yourself, send both problem reports right after such a call.

### The other side hears an echo of itself

The Android phone's own earpiece still plays the call and its microphone, still in the call, picks it up. Samsung
phones with a Qualcomm chip (Galaxy A73, A52s, One UI 8) ignore the voice-call mute, and Tether no longer uses
Samsung's call keys there (they once left the phone's calls silent until a restart, 1.2.4). Tether keeps the phone's
call volume at its lowest step for the whole bridged call (the `call audio path:` line shows `voice-call volume 1 of
1–8`; before 1.2.8 the voice-call mute these phones ignore also hid the volume from that hold, so the earpiece
stayed at your own level). Since 1.3.7 these phones' earpiece is silent during the call (the `call audio path:` line
says `earpiece: Rx device mute on`) and the default setting mutes their microphone through Android (with the in-call
music route, `telephony_tx`, which these phones use, that keeps your voice in the call, and Tether checks it during the
call). With older versions choose **Muted** in the Android app (Settings › This phone's microphone in calls). On other
Qualcomm phones rooted with Magisk (Shell allowed, after you tapped a root action under Settings › Call audio fix
(root)) Tether switches the earpiece off in the audio chip: it holds the codec's earpiece input (the Rx mux of the
phone's `handset` path, e.g. `RX INT0_1 MIX1 INP0`) at `ZERO` for the call; the call's audio reaching the iPhone is
taken before it (the `call audio path:` line shows `codec earpiece=off`; verified on a Xiaomi Mi 8). Keeping the
Android phone in a bag or face down also helps.

What to do:

1. Make sure the setting is **Kept out of the call** (the default) and call again. If the other side still hears
   nothing, try **Left on**: if that helps, please report it (step 4).
2. During a call, on the iPhone: **Link › Call audio › Run call-audio self-test** (or **Run the self-test** in the Android
   app's Help and diagnostics). It pauses the call audio for a few seconds and plays tones the other side may hear. Its rows:
   - `call-audio`: how your call ran until then: the inject and capture methods (`NONE` when the injection did not
     open) and what the phone's microphone did (out of the call in which mode, muted, or on).
   - `inject:<method>`: a tone through each inject method, listened for in the call's uplink.
   - `mic:call_redirect` (and `mic:call_screening` where the phone declares it): the phone's microphone level, the
     tone and the downlink without and with that mode, and a verdict: `ok` (the microphone left the call, or the tone
     still gets through), `no-effect` (the microphone stays in the call), `breaks-uplink` / `breaks-downlink` (a
     direction went silent), `refused`, `unverified` (this phone shows neither). Tether remembers it for the model.
   - `inject:<method>, phone mic muted`: the working method once more with the microphone muted.
3. Open **Link › Link log** on the iPhone (or **Help and diagnostics › Link log** on the Android phone). Each call writes a line
   starting `call audio path:` (whether the uplink injection opened, with which method, what the microphone does),
   `call audio: call_redirect on` / `reverted` lines when the mode changed (with the reason; with the default setting
   the summary then says `then muted by the vendor key` or `then open`), `uplink check …` lines,
   `remembered for this phone …` when a result was stored, and a `call audio:` summary at the end with the uplink
   figures (`uplink speech N frames`: 0 means the iPhone sent only silence).
4. Report it (GitHub issue) with the **problem reports of both phones** made right after one failed call (see
   [What to include in a report](#what-to-include-in-a-report)). The iPhone's report alone does not say why the
   injection failed. From the Android phone's report these parts matter: **Calls and audio** (`Last start INFO`, with
   `inject`, `injectWhy`, `routed` and `errors`, and `Last self-test`), **Call audio diagnostics** (the snapshots taken
   at the end of the call: `call players now` with the helper's track and its device, and `audio HAL and policy log
   lines about call paths`), and the Link log's `call audio path:`, `call audio: …`, `path:` and `uplink check` lines.
   Leave out phone numbers.

## The audio helper does not start

- Wireless debugging needs a Wi-Fi connection when the helper starts. Connect the Android phone to Wi-Fi, then tap
  **Start**. Without Wi-Fi the Android app's main screen (and the iPhone's Link tab) says the helper cannot start because the
  phone is not on Wi-Fi; on a phone that has no Wi-Fi at all, use TCP debugging (SETUP.md).
- With TCP debugging (SETUP.md): the TCP mode is lost on every phone restart; connect USB and run `adb tcpip 5555`
  again, accept the key prompt, then tap **Start**. If you used another port, Tether only tries the one it was
  enabled with (default 5555).
- If the phone forgot the Wireless debugging pairing (some updates do), pair again (SETUP.md, Wireless debugging).
- From a computer, `tools/start-helper.sh` starts the helper over USB `adb` as a fallback.

## Call audio stops when the Android phone leaves Wi-Fi

The Audio helper turns to "Stopped" when Wi-Fi goes off, and calls have no audio until Wi-Fi is back (#26, #29):
Android turns Wireless debugging off without Wi-Fi and, with USB debugging also off, stops adb and the helper with it.
Turn on **USB debugging** in Developer options (no cable needed), or tap **Turn on USB debugging** in the Call audio
card: the helper then keeps running without Wi-Fi. It still needs Wi-Fi (or TCP debugging) to start, for example
after a restart. Some banking apps refuse to run while USB debugging is on. Details: SETUP.md, "Call audio without
Wi-Fi".

**Samsung: unplugging the USB cable stops the helper too**, even with USB debugging on: Samsung restarts adb when the
cable is pulled out, and the helper goes with it (Galaxy A54, Android 17). Plugging the cable back in does not bring it
back; only Wi-Fi does. Without Wi-Fi the next calls have no audio at all. In builds after 1.2.6 the Android app warns while
the cable is in and the phone is off Wi-Fi, the link log says "USB cable unplugged" and "audio helper stopped", and a
call that starts without the helper shows a notification on the Android phone, **No call audio: turn on Wi-Fi on this
phone for a moment** (the iPhone and the Android client say the same on their call screen). Turn on Wi-Fi for a few
seconds: the helper starts at once and then keeps running without Wi-Fi until the next unplug. Tether never turns
Wi-Fi or USB debugging on by itself.

## Mobile data shows off although it is on

Fixed after 1.2.5 (#14): the switch read Android's global setting, which dual-SIM phones on some ROMs (seen on a Poco
X3 Pro with a custom ROM) never update; Tether now asks the phone service for the data SIM, then that SIM's own
setting. On an older version, the switch itself still works: the state is only shown wrong.

## The iPhone app stopped opening

Apps signed with a free Apple account stop after 7 days. Run `tools/reinstall-ios.sh` again; your data and pairing
are kept. The Link tab shows how many days are left.

## Messages or calls are missing

Pull down to refresh in Messages, Recents or Contacts to sync again with the Android phone. If the Android phone
temporarily cannot read messages, call history or contacts, the client keeps its existing copy. Deletions on the
Android phone are reflected after the next successful sync.

## What to include in a report

Send a **problem report** from each app and attach the files to the issue. Make it right after the problem happened
(for call or audio problems, right after the call):

- **Android phone:** Tether › **Help** › **Send a problem report** › Share (a `.txt` file) or Copy.
- **iPhone:** **Link › Send a problem report**.
- **Tether Client:** **Link › Send a problem report**.

One file holds what is needed to find a problem with setup, pairing, link drops, calls, call audio, texts, contacts or
tethering: the app version, the phone and its Android version (and One UI on Samsung), each setup step, the link and
its transport, Bluetooth and tethering state, the SIMs' network and signal, the call-audio settings, what the phone
remembered and the last self-test, the link log and the app's log. On the Android phone it also has **call-audio
diagnostics** from the helper: the audio mode, the interception API, every active recording with whether Android
silences it (`isClientSilenced`), the call's audio routes and selected lines of `dumpsys audio` and
`dumpsys media.audio_policy`, the voice-call volume, and the audio system's own log lines about the call's paths (mixer
paths, use cases, voice PCM devices, vendor keys and mutes). The helper takes the same snapshot by itself when a call's audio path looks dead (only
zeros, nothing delivered, the uplink not taken) and at the end of every bridged call; the last three are in the report.
This tells "Android silences the recording" apart from "the phone delivers no call audio at all" (#13).

**Privacy.** Phone numbers, contact, SIM, carrier and device names, message text, e-mail addresses, full Bluetooth
addresses (only the last two bytes stay), IP addresses, IMEI- and serial-like numbers and keys are removed before
the file is written. Look through it before posting anyway.

Older versions without the report: the phone models, Android and iOS versions, whether Bluetooth tethering was on,
both link logs (the iPhone's **Link › Link log**, the Android phone's **Help and diagnostics › Link log**) and, for audio
problems, the self-test result.
