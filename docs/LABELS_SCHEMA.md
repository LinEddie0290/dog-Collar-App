# Labeling schema — `collar.labels/0.1`

Owner-facing audio labels captured in the app, as **ground truth** for the collar
audio models (A = event/7-class, B = wearer). Consumed by `collar-audio/eval_collar.py`
(`--mode frozen_collar`). **Label ids are frozen: append only, never rename/reuse an id.**

The app never sees the audio itself (audio goes collar → server over LTE). Labels carry
only **timestamps**; the server aligns them to the collar audio (see §Time alignment).

## Files (export)
Per recording session, two files (shared out via the system share sheet):

- `<session_id>.session.json` — one JSON object: session header + time-sync log + reboot log.
- `<session_id>.labels.jsonl` — **one JSON object per line**, one line per surviving label.

(Internally the app persists an append-only `<session_id>.jsonl` of edit events; export is
the *resolved* result. See §Persistence.)

### session.json
```json
{
  "schema": "collar.labels/0.1",
  "app_version": "1.4.0+42",
  "session_id": "20261125-collarA-7f3c",
  "dog_id": "dogA",
  "device_id": "collar-0001",
  "fw_version": "pet-fw 1.2.3",          // from getCapabilities if BLE-connected, else null
  "started_utc_ms": 1764038400000,
  "ended_utc_ms":   1764042000000,
  "collection_mode": false,              // true = collar writing raw audio to its TF card (STUB, see below)
  "tz_offset_min": 540,
  "time_syncs": [ TimeSync, ... ],       // §Time alignment
  "collar_reboots": [ Reboot, ... ]      // §Time alignment
}
```

### labels.jsonl (one per line)
```json
{
  "label_id": "bark",
  "kind": "point",                       // "point" | "interval"
  "phone_utc_ms": 1764038412345,         // PRIMARY time (point: the instant; interval: start)
  "end_phone_utc_ms": null,              // interval only, else null
  "type7": "dog",                        // model 7-class, or null (see mapping table)
  "source": "self",                      // "self" | "other_dog" | "tv" | "none" | "na"
  "distance_m": null,                    // optional, for other_dog (1/2/4), else null
  "collar_ref": {                        // null when BLE link was down at label time (never faked)
    "t_dev_us": 123456789,               // collar monotonic µs of the LAST frame before the label
    "frame_rx_ts_ms": 1764038412300,     // phone UTC ms when that frame was received
    "link_age_ms": 45                    // phone_utc_ms - frame_rx_ts_ms (how stale the collar ref is)
  },
  "note": ""
}
```

## Label set → model 7-class mapping (`type7`)
Model A 7-class = `breathing | coughing | dog | pant | sneezing | snoring | others`.
All dog *vocalizations* collapse to `dog` (the type head does not split bark/growl/…).
`null` = no acoustic class applies (owner/behaviour markers).

| id | zh | category | kind | type7 | source |
|----|----|----------|------|-------|--------|
| `bark` | 吠叫 | dog | point | dog | self |
| `whine` | 呜咽 | dog | point | dog | self |
| `growl` | 低吼 | dog | point | dog | self |
| `howl` | 嚎叫 | dog | point | dog | self |
| `yelp` | 尖叫 | dog | point | dog | self |
| `cough` | 咳嗽 | dog | point | coughing | self |
| `sneeze` | 打喷嚏 | dog | point | sneezing | self |
| `snore` | 打鼾 | dog | **interval** | snoring | self |
| `pant` | 喘气 | dog | **interval** | pant | self |
| `doorbell_knock` | 门铃/敲门 | env | point | others | none |
| `delivery` | 快递外卖 | env | point | others | none |
| `human_speech` | 有人说话 | env | point | others | none |
| `other_dog` | 别的狗叫 | env | point | dog | other_dog |
| `tv_dog` | 电视里的狗叫 | env | point | dog | tv |
| `thunder_fireworks` | 雷声/烟花 | env | point | others | none |
| `appliance` | 吸尘器等家电 | env | point | others | none |
| `owner_leave` | 我出门了 | owner | point | null | na |
| `owner_return` | 我回来了 | owner | point | null | na |
| `scratch_dig` | 抓门/刨地 | behavior | point | null | self |
| `eat_drink` | 吃东西/喝水 | behavior | point | null | self |
| `quiet_negative` | 安静无事 | behavior | **interval** | null | self |
| `calib_clap` | 拍手(标定) | calib | point | null | na |
| `calib_silence` | 静默5s(标定) | calib | **interval** | null | na |

Notes:
- `other_dog` / `tv_dog` are acoustically `dog` (that's what head A hears) but `source`
  marks them as NOT the wearer — they are the key **negatives for model B / NearFieldCheck**.
  eval_collar S3 uses `type7`; S6 uses `source` (+`distance_m`).
- Separation window = an `owner_leave` … `owner_return` pair (two point markers).
- `quiet_negative` = "someone home, dog not vocalizing" negative interval.

## Time alignment (read this before using the timestamps)
The collar clock is **MCU-monotonic µs since boot and resets on every reboot**; during a
separation window the phone is usually away from the collar so the BLE link is down and no
`collar_ref` is available. Therefore:

- **`phone_utc_ms` is the primary, always-present wall clock.** Align to the collar audio by
  the collar's own server-side wall-clock stamping, falling back to the §calibration anchors.
- **`collar_ref`** (when present) lets the server map phone-UTC ↔ collar-monotonic precisely:
  `t_dev_us` is the last frame's collar time, `frame_rx_ts_ms` the phone UTC when it arrived,
  `link_age_ms` how stale that is. **`collar_ref` is null when the link was down — never a
  stale value passed off as fresh.** Treat large `link_age_ms` as low-confidence.
- **`time_syncs`** (session.json): an NTP-style exchange logged verbatim at session start and
  on every BLE reconnect. Each:
  ```json
  {"sent_utc_ms":T1,"host_unix_us":H,"recv_utc_ms":T4,"device_rx_us":T2,"device_tx_us":T3}
  ```
  Server offset estimate: `offset ≈ ((T2 - H) + (T3 - T4*1000))/2` (µs), `rtt ≈ (T4-T1)*1000 - (T3-T2)`.
  NOTE: the request sends the phone UTC (`host_unix_us`) to the collar; whether the firmware
  *adopts* it (wall-clock stamps its uploads) is firmware-side — confirm with the hardware team.
- **`collar_reboots`** (session.json): `{"detected_utc_ms":…,"prev_t_dev_us":…,"new_t_dev_us":…}`
  logged whenever a frame's `t_dev_us` drops below the previous one (collar rebooted → its
  monotonic clock restarted; any pre-reboot `collar_ref` mapping is invalid after this point).
- **calibration anchors**: every session starts with a `calib_clap` (point) + `calib_silence`
  (5 s interval). The clap is loud and sharp in the audio — it is the fallback anchor the server
  uses to align the phone-UTC label track to the collar audio when `collar_ref` is unavailable.

## Persistence (internal, not the export)
`<session_id>.jsonl`, append-only, one row per event, flushed per line (survives app kill):
`{"rec":"session",…}` (header, first), then `{"rec":"label",…}`, `{"rec":"label_edit",…}`
(by `label_uid`), `{"rec":"label_delete","label_uid":…}`, `{"rec":"timesync",…}`,
`{"rec":"collar_reboot",…}`. Load = replay in order; export = the surviving labels.

## Example
`20261125-collarA-7f3c.labels.jsonl`:
```
{"label_id":"calib_clap","kind":"point","phone_utc_ms":1764038400120,"end_phone_utc_ms":null,"type7":null,"source":"na","distance_m":null,"collar_ref":{"t_dev_us":5120000,"frame_rx_ts_ms":1764038400100,"link_age_ms":20},"note":""}
{"label_id":"calib_silence","kind":"interval","phone_utc_ms":1764038400200,"end_phone_utc_ms":1764038405200,"type7":null,"source":"na","distance_m":null,"collar_ref":{"t_dev_us":5200000,"frame_rx_ts_ms":1764038400180,"link_age_ms":20},"note":""}
{"label_id":"bark","kind":"point","phone_utc_ms":1764038412345,"end_phone_utc_ms":null,"type7":"dog","source":"self","distance_m":null,"collar_ref":{"t_dev_us":17200000,"frame_rx_ts_ms":1764038412300,"link_age_ms":45},"note":"delivery at door"}
{"label_id":"other_dog","kind":"point","phone_utc_ms":1764038420000,"end_phone_utc_ms":null,"type7":"dog","source":"other_dog","distance_m":2,"collar_ref":null,"note":"neighbour dog, link was down"}
```
Parse/validate with `tools/parse_labels.py`.
