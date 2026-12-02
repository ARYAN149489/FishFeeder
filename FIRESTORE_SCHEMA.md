# AquaFeed — Firestore Schema & Bluetooth Bridge Reference

> **Architecture:** Arduino Uno R4 Minima ⇄ HC-05 Bluetooth (SPP) ⇄ Android App ⇄ Firebase Firestore (`devices/device_001/`)

---

## Device Document (`devices/device_001`)

Updated automatically by the Android app whenever HC-05 connects or disconnects.

| Field | Type | Description | Example |
|---|---|---|---|
| `bluetooth_connected` | `boolean` | Whether Android app is currently linked to HC-05 | `true` |
| `bt_device_name` | `string` | Friendly name of paired HC-05 module | `"HC-05"` |
| `bt_device_address` | `string` | Classic Bluetooth MAC address | `"98:D3:31:F5:12:34"` |
| `feeder_state` | `string` | Current MCU state (`idle`, `beltSpinup`, `dispensing`, `beltClearing`) | `"idle"` |
| `belt_speed` | `number` (int) | Configured L298N PWM speed (`80–255`) | `220` |
| `last_seen` | `Timestamp` | Last sync timestamp | (auto) |

---

## 1. `commands` — Dispatched Over HC-05 + Logged to Firestore

**Path:** `devices/device_001/commands/{auto-id}`

When the user taps **Start Feeding** or **Stop Feeding**, the app transmits directly over HC-05 and records the command lifecycle in Firestore.

| Field | Type | Description | Values |
|---|---|---|---|
| `type` | `string` | Command type | `"start_feeding"` or `"stop_feeding"` |
| `status` | `string` | Command lifecycle state | `"pending"` → `"acknowledged"` → `"completed"` |
| `duration_seconds` | `number` (int, optional) | Timed feed duration in seconds (omitted = continuous until stop) | `10` |
| `created_at` | `Timestamp` | When the command was issued | (auto) |

---

## 2. `schedules` — Managed in App, Synced to Arduino RTC + EEPROM

**Path:** `devices/device_001/schedules/{auto-id}`

| Field | Type | Description | Example |
|---|---|---|---|
| `time` | `string` | 24-hour time in `"HH:mm"` format | `"08:30"` |
| `days` | `array<string>` | Repeat days (`Mon`..`Sun`) | `["Mon", "Wed", "Fri"]` |
| `duration_seconds` | `number` (int) | How long food is dispensed in seconds | `10` |
| `quantity_grams` | `number` (double) | Estimated feed amount in grams | `50.0` |
| `active` | `boolean` | Whether schedule is enabled | `true` |
| `created_at` | `Timestamp` | When the schedule was created | (auto) |

---

## 3. `feeding_history` — Written by App Bridge on Arduino `FEED_COMPLETE`

**Path:** `devices/device_001/feeding_history/{auto-id}`

| Field | Type | Description | Example |
|---|---|---|---|
| `duration_seconds` | `number` (int, optional) | Actual seconds dispensed | `10` |
| `quantity_grams` | `number` (double) | Estimated/measured feed dispensed in grams | `50.0` |
| `trigger` | `string` | Initiator | `"manual"` or `"scheduled"` |
| `success` | `boolean` | Whether dispensing completed | `true` |
| `timestamp` | `Timestamp` | Server timestamp | (auto) |
| `schedule_id` | `string` (optional) | Schedule document ID if triggered by schedule | `"abc123"` |

---

## 4. `sensor_readings` — Phase 2 Water Quality Telemetry

**Path:** `devices/device_001/sensor_readings/{auto-id}`

| Field | Type | Description | Example |
|---|---|---|---|
| `temperature` | `number` (double) | Water temperature in °C | `26.5` |
| `ph` | `number` (double) | pH level (0–14) | `7.2` |
| `turbidity` | `number` (double) | Turbidity in NTU | `12.4` |
| `tds` | `number` (double) | Total Dissolved Solids in ppm | `320.0` |
| `feed_weight` | `number` (double) | Remaining hopper weight in grams | `1850.0` |
| `battery_percent` | `number` (int) | Battery level `0–100` | `78` |
| `solar_charging` | `boolean` | Solar charging active | `true` |
| `timestamp` | `Timestamp` | Server timestamp | (auto) |

---

## HC-05 Wire Protocol (`9600` baud, `\n` delimited)

### App → Arduino
- `START_FEED` / `START_FEED:<sec>`
- `STOP_FEED` / `EMERGENCY_STOP`
- `GATE_OPEN` / `GATE_CLOSE`
- `BELT_TEST:<sec>` / `BELT_ON` / `BELT_OFF`
- `SET_SPEED:<80-255>`
- `SYNC_TIME:<YYYY>,<MM>,<DD>,<HH>,<mm>,<ss>,<wday>`
- `SYNC_SCHEDULES:<count>;<HH:mm>,<dayMask>,<durSec>;...`
- `STATUS` / `PING`

### Arduino → App (JSON Lines)
- `{"evt":"STATUS","state":"IDLE","gate":false,"belts":false,"speed":220,"bt":true,"rtc":true,"scheds":2}`
- `{"evt":"FEED_STARTED","trigger":"manual","duration_sec":10}`
- `{"evt":"FEED_COMPLETE","trigger":"manual","duration_sec":10}`
- `{"evt":"ACK","cmd":"SYNC_SCHEDULES","val":2}`
- `{"evt":"ERR","msg":"..."}`
