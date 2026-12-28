# fakedash: PXC dash simulator

`fakedash.py` is a **fake dash** (CFMoto MotoPlay / Carbit EasyConnect) speaking the PXC protocol
over real TCP sockets. Use it to test the iPhone app (or the Swift `EasyConnLink`, or the original
Android `EasyConnProber`) **without a motorcycle**, and to **validate everything the phone sends**
against `docs/spec/*.md`.

It was written independently from the specs (`control-plane.md`, `media-video.md`,
`session-network.md`, `input-controls.md`); every rule cites its section. Python 3.8+ standard
library only (`ffmpeg`/`ffplay` optional).

### What it does (like a real dash)

1. Listens for the phone **probe** on **:10930**, validates it byte by byte
   (`0x70000010` + `{"phoneType":"Android","packageName":"com.cfmoto.cfmotointernational"}`, 86 bytes),
   answers `0x70000011 {"status":true}` and closes.
2. **Connects back to the probe's source IP**: two control sockets on :10922 (`CAR_CTRL 0x10000`,
   then `CAR_DATA 0x20000`), then :10921 (media control) and :10920 (media data), with the spec
   sequences (CLIENT_INFO, QUERY_SPEED, CHECK_SN, the CFDL26 notify burst, `0x10600`/`0x10450`
   clock frames, REQ 16/48/64/96/112).
3. Pulls H.264 frames with `114` at ~20 fps (lock-step) and saves / shows / decodes them.
4. Sends `0x70000000` heartbeats every 2 s on each control socket and answers the phone's with
   `0x70000001`.
5. If a gate request is not answered it behaves like a real dash: goes silent and closes everything
   after 9 s (`socketTimeoutPeriodWifi`). A `114` without a frame for 9 s drops the media link.
   (`--lenient` continues to collect more diagnostics.)

### Testing the iPhone app WITHOUT a bike (Mac on the same Wi-Fi)

You need a Mac and the iPhone on **the same Wi-Fi network** (not a guest network / no client
isolation), the iPhone's VPN off, and optionally `brew install ffmpeg` (to watch the video in
`ffplay`).

1. **Create a bike for your home Wi-Fi** in the app: *Garage ▸ enter the Wi-Fi manually* (the manual
   pairing form: network name (SSID), password, optional name such as "Fake dash"). The app stores
   it like any QR-scanned bike.
2. **On the Mac**, from the repository root:

   ```sh
   python3 tools/fakedash/fakedash.py --bonjour --ffplay --scenario cfdl16
   ```

   - The first time, macOS asks whether `python3` may accept incoming connections: **Allow**.
   - `--bonjour` advertises `_EasyConn._tcp` on port 10930 with a real dash's TXT keys (`huid`,
     `huname`, `channel`, `flavor`, `port`, `ip`) via `dns-sd -R` (built into macOS;
     `avahi-publish-service` on Linux). On a multi-homed Mac pin the IP: `--advertise-ip 192.168.1.23`.
3. **On the iPhone**, pick that bike and tap **Connect**. Accept the **Local Network** prompt if iOS
   shows it (if the app asks you to join the Wi-Fi manually, you already are: confirm).
   - The app opens 10922/10921/10920, browses Bonjour, finds the Mac and sends it the probe (it also
     probes the home router on :10930; failing there is expected).
   - The simulator connects back to the iPhone, runs the handshake and starts pulling video: the dash
     UI appears in the `ffplay` window.
4. At the end (`--seconds`, default 10 s, or **Ctrl-C**) the **summary** is printed: violations,
   warnings, FPS, `114` latencies, IDR interval, SPS, heartbeats, decodability.

Other dashes: `--scenario cfdl26` (800×944 portrait with the notify burst), `--scenario mt800`
(1280×576 wide touch), `--scenario touch` (dash touches; the app should react on screen and must
**never** answer a `cmd 32`). For a long run: `--seconds 600`. To keep everything:
`--transcript session.jsonl --out-h264 video.h264 --decode`.

If the iPhone does not find the dash: `dns-sd -B _EasyConn._tcp` in another Mac terminal must list
the service; check that the iPhone and the Mac are on the same subnet.

### Scenarios

| `--scenario` | Dash (`--dash`) | What happens | default `--seconds` |
|---|---|---|---|
| `cfdl16` | `cfdl16` (675 SR-R, asks 800×386 → canvas 800×384, non-touch, sdk 0.9.29.1) | CAR_CTRL, CLIENT_INFO, QUERY_SPEED, CAR_DATA, CHECK_SN (+`0x201c0`/`0x201c1`), `0x10600` + `0x10450`, media 16/48/64/96/112, then `114` at 20 fps | 10 |
| `cfdl26` | `cfdl26` (1000 MT-X, 800×951 → 800×944 portrait, sdk 1.1.4) | same + the CAR_DATA **notify burst**: `0x10780` (first gate), CHECK_SN, `0x103a0` (placeholder password, never a real one), `0x10020`, `0x10040`, `0x10600`, `0x10750`, `0x10430`, `0x10450`, `0x10460`; media opens only after every frame got its `cmd+1` | 10 |
| `mt800` | `mt800` (800MT, 1280×576 wide touch, sdk 1.1.2) | like `cfdl26` | 10 |
| `reconnect` | `cfdl16` | streams `--seconds`, **closes ALL sockets**, waits for a new probe and redoes the sequence (`--cycles`, 2) | 5 per cycle |
| `stall` | `cfdl16` | streams, **stops pulling for 12 s** (`--stall-seconds`) with every socket open, then resumes; reports whether the phone watchdog (> 8 s without a frame, 5 s tick) dropped and re-probed | 4 before and after |
| `touch` | `mt800` | injects `cmd 32` (input-controls §2/§4.5): corner/centre taps, drag with a re-acquired contact, a **ghost second contact** and a two-finger pinch (`--touch-fuzz` adds invalid bodies) | 6 |
| `music` | `cfdl16` | like `cfdl16`, longer: the app run with `-e2eMusic` opens the Music sheet, skips a song, pauses and closes it while streaming | 30 |
| `locked` | `cfdl16` | like `cfdl16`, across a simulated iPhone lock (the app run with `-e2eBackgroundCycle 15:30 -e2eBackgroundEncoder vtsw` switches encoders): records every distinct SPS/PPS, requires at least two [LOCKED_NO_SWITCH] and every switch at an IDR [SWITCH_NOT_AT_IDR]; with `--decode`, a strict decode | 60 |

Every scenario accepts `--dash cfdl16|cfdl26|mt800`.

### What is validated (rule ID in brackets)

- **Probe** [PROBE_FORMAT, PROBE_PAYLOAD]: header, magic, length 86, reserved 0, exact JSON.
- **Control frames** [FRAME_MAGIC, FRAME_LENGTH, FRAME_RESERVED]: `magic = cmd ^ totalLen` on every
  phone frame.
- **Every request answered** with `cmd+1` within `--reply-timeout` (3 s) [REPLY_TIMEOUT,
  REPLY_LATE]; empty acks where the spec says so [REPLY_PAYLOAD]; nothing unsolicited
  [UNSOLICITED_CTRL, UNSOLICITED_MEDIA], e.g. a pushed `0x10601`.
- **CLIENT_INFO `0x10011`** (§8) [CLIENT_INFO_KEYS, CLIENT_INFO_VALUE, CLIENT_INFO_SYNC_TIME]: exact
  key **order**, `pxcVersion 1.0.2`, `phoneOs "Android"`, `package`, `versionCode 126`, `token 0`,
  `bluetoothName`, `supportH264IFrame true`, `supportFunction 0|128`, `supportSyncCorrectTime false`,
  `appVersionFingerPrint`, `supportScreenTouch` only `true` or absent. [CLIENT_INFO_PUBKEY] `pubkey` =
  base64 RSA-1024 SPKI (216 chars) with the fixed 22-byte prefix, e = 65537.
  [CLIENT_INFO_SIGNATURE] `encryptedHUID` is **verified**: own modular exponentiation in Python,
  `s^e mod n` must equal `00 01 FF…FF 00 ‖ HUID` (PKCS#1 v1.5 type 1). Warnings:
  [CLIENT_INFO_PROFILE] `supportFunction`/`supportScreenTouch` vs Android's default profile (§12.4
  scoring, ported); [CLIENT_INFO_BYTES] bytes differ from Android's `org.json` (e.g. `/` not escaped
  as `\/`).
- **CHECK_SN** [CHECK_SN_RESULT]: empty `0x103e1`, then `0x201c0`
  `{"isOk":true,"errCode":0,"errMsg":"","id":"<sn>","client_set":"easy_conn"}` in that key order.
- **Clock** [CLOCK_REPLY]: `0x10601` = the request copied and zero-padded to 45 bytes (echo); phone
  time `yyyy-MM-dd HH:mm:ss.SSS000000` only for blank / 1969–1971 stamps. Real field variants are
  sent: 39-byte short stamp, `T` separator, 1970 (`--clock-variants`). Empty `0x10451`.
- **Heartbeats** [HEARTBEAT_MISSING, HEARTBEAT_GAP, HEARTBEAT_FIRST]: the phone must beat every 2 s on
  **every** :10922 socket (first ~2 s after the select); a gap > 6.5 s is a violation (the US 800NK
  drops after ~7 s; `--no-dash-heartbeat --silence-teardown 7` emulates it).
- **Media** [MEDIA_RLY17/49/65/97/113, MEDIA_TOKEN]: RLY 17 = encoder (echo, 2 if 0), `w & 0xFFF0`,
  `h & 0xFFF0`, ext byte; 49 = `03 00 00 00 01 00 00 00`; 97 = `{"state":0}`; 113 after 112; **token 0**
  always; [TOUCH_REPLY] **nothing** in reply to `cmd 32`.
- **Frames** (every `114` reply): exactly one `[size i32 LE][Annex-B AU]` [FRAME_EXTRA_BYTES],
  size > 0 [FRAME_SIZE]; starts with a start code (detects unconverted VideoToolbox AVCC) and holds a
  slice [FRAME_ANNEXB]; **the first one after 112 is an IDR** [FRAME_FIRST_NOT_IDR]; **every IDR
  carries SPS+PPS** in front [FRAME_IDR_NO_PARAMS]; no byte-identical P-frame back to back
  [FRAME_REPEATED_P]; no B slices / reordering [FRAME_B_SLICE]; the SPS size equals the negotiated
  canvas [FRAME_SIZE_MISMATCH]; warnings for profile/level ≠ Baseline 3.1 [SPS_PROFILE] and latency
  > 1.5 s [PULL_SLOW]; [PULL_TIMEOUT] when a `114` stays unanswered for 9 s.
- **Session**: connect-back refused (listeners not up before the probe) [CONNECT_BACK]; probe during a
  live session [PROBE_DURING_SESSION]; `phoneUUID`/`pubkey` changing across reconnects
  [IDENTITY_CHANGED]; premature watchdog [WATCHDOG_EARLY]; no re-probe [NO_REPROBE]; with `--decode`,
  clean `ffmpeg` decode and resolution [DECODE].
- **SPS/PPS variants** (every scenario): each distinct SPS + PPS pair is recorded in the session's
  `sps_variants` (`hex`, `pps_hex`, `first_frame`, `frames`, `profile`, `level`, `constraints`,
  `poc_type`, `refs`, `log2_max_frame_num`, `vui`, `reorder`, size) and logged (`SPS #n at frame k:
  …`); the SPS rules apply to each. `locked` only: fewer than two variants over the run
  [LOCKED_NO_SWITCH] (the simulated lock never put a second encoder on the wire; two encoders that
  write the same SPS/PPS byte for byte look the same: the app log tells which), a variant change that
  is not at an IDR [SWITCH_NOT_AT_IDR], and `--decode` decodes with `-xerror -err_detect
  +crccheck+bitstream+buffer+explode` (`decodable`; the normal pass stays as `lenient_decodable`).
  `--trace-headers F` saves the SPS/PPS that `ffmpeg -bsf:v trace_headers` read each time they change
  (the first one and every encoder switch), with the first slice header of that frame and its number.

### Useful options

`--transcript F.jsonl` (every frame, both directions), `--summary-json F.json`, `--out-h264 F`,
`--decode`, `--trace-headers F`, `--ffplay`, `--strict` (exit 1 on violations), `--lenient`, `--reject-probes N` (exercises
the probe retries), `--fps`, `--reply-timeout`, `--no-dash-heartbeat`, `--silence-teardown 7`,
`--burst-mode sequential`, `--start-h264`, `--bind`, `--probe-port`, `--phone-ports`,
`--connect-back-ip`, `-v` / `-q`. Exit codes: 0 done, 1 violations with `--strict`, 2 setup error
(port busy), 3 no probe received.

Transcript (`--transcript`): one JSON object per line. Frames:
`{"t", "cycle", "conn": "probe|ctrl1|ctrl2|mctrl|mdata", "dir": "phone->dash|dash->phone",
"kind": "cmdbase|reqbase|raw", "cmd": "0x…" (null for raw frames), "name", "len",
"payload_hex" (raw frames: first 64 bytes unless --transcript-full-frames), "payload_text",
"note"}` plus `token` for ReqBase and `frame`/`keyframe`/`nal_types`/`latency_ms` for raw frames.
Events (`"kind": "event"` / `"finding"`) mark connects, closes and findings; the last line is
`{"kind": "summary", "summary": {…}}` (same object as `--summary-json`: counts per command, sessions,
frames, fps, findings).

### Against local implementations (Swift / Kotlin) on this machine

The PXC ports are shared: **every process binding 10920/10921/10922/10930 must run under the lock**
(the simulator and the phone together):

```sh
flock /tmp/pxc-ports.lock sh -c '
  python3 tools/fakedash/fakedash.py --bind 127.0.0.1 --scenario cfdl26 --seconds 8 \
      --transcript /path/t.jsonl --summary-json /path/s.json --max-runtime 120 & DASH=$!
  sleep 0.5; <start the phone here (probe to 127.0.0.1:10930)>; wait $DASH'
```

Beware of Android code run on a desktop JVM: desktop `org.json` (JSON-java) is a `HashMap` (loses
key order) and does not escape `/`; Android ships AOSP `org.json`, which keeps insertion order and
writes `\/`. Those differences are **harness artifacts**, not app behaviour; the CLIENT_INFO_KEYS /
CLIENT_INFO_BYTES / CHECK_SN_RESULT messages say so.

### Self-test

```sh
python3 -m unittest -v tools/fakedash/test_fakedash.py          # ~85 s, includes end to end
FAKEDASH_SKIP_E2E=1 python3 tools/fakedash/test_fakedash.py     # unit tests only (~1 s)
```

Unit tests use the spec vectors (frames §2.3, CLIENT_INFO reply §8.4, fixed RSA key §9.5 and
recovered message §9.3, scoring table §12.6, clock §13.2, RLY 17/49/65/97/113, touch §2.4, Annex-B).
End-to-end tests run `fakedash.py` against `phone_smoke.py` (a **minimal** phone only meant to test
the simulator: listeners, probe, spec replies, frames from `clips/*.h264`, heartbeats, watchdog,
reconnect loop) on free high ports (no lock needed), and inject bugs (`phone_smoke.py --bug …`) to
prove each validator fires. `phone_smoke.py --sps-switch-at N` switches to a second SPS (other
constraint flags, the same picture) from the first IDR at or after frame N, like an encoder switch;
with `--bug sps-on-p` the switch comes on a P-frame (scenario `locked`).

Test clips (`clips/`, < 300 KB each) were generated with:

```sh
ffmpeg -f lavfi -i testsrc=size=800x384:rate=20 -t 3 -c:v libx264 -profile:v baseline -level 3.1 \
       -bf 0 -g 20 -pix_fmt yuv420p -f h264 clip_800x384.h264      # and 800x944, 1280x576
```

### Decisions where the spec does not pin the dash behaviour

- Dash heartbeat period (undocumented): 2 s. Media heartbeat `64`: every 3 s.
- `0x10600` every 2 s on CAR_DATA; the classic CFDL16 documents no clock frames, so the `cfdl16`
  model advertises `supportSyncCorrectTime:true` to exercise them. Periodic `0x10750` every 6 s (CFDL26).
- Media order: 16 → 48 → 64 → 96 → 112 (the spec does not pin 48/64/96), each waiting for its reply;
  :10920 opens ~70 ms after 113.
- CFDL26 burst: `0x10780` and CHECK_SN wait for their replies; the rest goes back to back
  (`--burst-mode`).
- REQ 16 body: 32 bytes + a 172-char `encryptedHUID` (204 bytes like the CFDL26), fps 30, encoder 2,
  `supportExtendProtocol` = 1 (so the echo is meaningful); the `96` JSON content is unknown:
  `{"version":1,"fakedash":true}` is sent. Media tokens 1, 2, 3… (`--media-token`).
- Replies: 3 s budget; a `114` waits up to 9 s (`socketTimeoutPeriodWifi`) before the link is cut.
- A probe received while a session is alive is accepted but ignored (warning).
- The dash CLIENT_INFO JSONs are reconstructions from documented values (§7, §12.6), not captures.
