# AquaFeed — Arduino Uno R4 Minima + HC-05 Hardware & Wiring Guide

> **Complete wiring and setup guide for Arduino Uno R4 Minima, HC-05 Bluetooth Module, Hopper Gate Servo, and L298N Dual Conveyor Motor Driver**

---

## 1. Current Hardware & Pin Assignment

### A. HC-05 Bluetooth Module (Hardware `Serial1` @ 9600 baud)
| HC-05 Pin | Arduino Uno R4 Minima Pin | Notes |
|---|---|---|
| **VCC** | `5V` | Check module backplate (most HC-05 breakouts accept 3.6V–6V on VCC) |
| **GND** | `GND` | Common ground |
| **TXD** | **Pin 0 (RX1)** | Direct connection (3.3V output is safely read as HIGH by Uno R4) |
| **RXD** | **Pin 1 (TX1)** | Recommended: 1kΩ + 2kΩ voltage divider (5V TX → 3.3V RX) |
| **STATE** | **Pin 7** | Reports `HIGH` when Android phone is connected, `LOW` otherwise |
| **EN / KEY** | **Pin 12** | Driven `LOW` by firmware for normal data communication |

> **Important Uploading Tip:** Because `Serial1` is separate from USB `Serial` on the Uno R4 Minima, you can debug over USB while HC-05 runs. However, if you ever notice USB upload issues, temporarily unplug Pin 0 (`RX1`) during upload, then plug it back in.

---

### B. Hopper Gate Servo Motor
| Servo Wire | Arduino Uno R4 Minima Pin | Notes |
|---|---|---|
| **Signal (Orange/Yellow)** | **Pin 8** | Controlled by `Servo` library (`0°` closed, `90°` open) |
| **VCC (Red)** | External 5V supply (or 5V rail with 470µF capacitor) | Recommended separate 5V supply with shared GND |
| **GND (Brown/Black)** | `GND` | Must share common ground with Arduino |

---

### C. L298N Motor Driver (4 BO Motors → 2 Conveyor Belts)
| L298N Pin | Arduino Uno R4 Minima Pin | Purpose |
|---|---|---|
| **IN1** | **Pin 2** | Conveyor Belt A direction (`HIGH/LOW` clockwise) |
| **IN2** | **Pin 3** | Conveyor Belt A direction |
| **IN3** | **Pin 4** | Conveyor Belt B direction (`LOW/HIGH` anticlockwise) |
| **IN4** | **Pin 5** | Conveyor Belt B direction |
| **ENA** | **Pin 9 (PWM)** | Conveyor Belt A throwing speed (`0–255`) |
| **ENB** | **Pin 6 (PWM)** | Conveyor Belt B throwing speed (`0–255`) |
| **12V / VS** | Battery `+` (e.g. 7.4V–12V Li-ion/LiPo/Lead-Acid) | **Never** power 4 BO motors from Arduino's 5V pin |
| **GND** | Battery `-` AND Arduino `GND` | **Common ground is mandatory** |

> **Important Jumpers on L298N:** Remove the black plastic jumpers covering `ENA` and `ENB` on the L298N board so Arduino Pins 9 and 10 can control motor speed via PWM!
>
> **If a belt spins backward:** Either swap the two motor wires on that L298N terminal, OR change `#define BELT_A_INVERT true` / `BELT_B_INVERT true` in [`aquafeed_main.ino`](file:///Users/aryankansal/Desktop/caps/arduino/aquafeed_main/aquafeed_main.ino).

---

### D. Reserved Pins for Phase 2 Water Sensors
Because Pins `2, 3, 4, 5, 9, 10` are assigned to the L298N motor driver and Pin `8` to the servo, the following free pins remain available for Phase 2 sensor integration:
* **Analog:** `A0`, `A1` (pH), `A2` (TDS), `A3` (Turbidity), `A4`, `A5`
* **Digital:** `Pin 6`, `Pin 11`, `Pin 13`

---

## 2. How the Dispensing Sequence Works

1. **Start Feeding (`START_FEED` or `START_FEED:<sec>`):**
   - Conveyor belts spin up for **500 ms** *before* the gate opens so food never piles up onto stationary belts.
   - Servo gate opens (`90°`) and pellets drop onto moving belts and are thrown into the pond.
2. **Stop Feeding (`STOP_FEED` or timed expiry):**
   - Servo gate closes (`0°`) **first**.
   - Conveyor belts keep spinning for **1.5 seconds** to throw all remaining food off the belts before stopping the motors.
   - Arduino emits `FEED_COMPLETE` JSON over HC-05 → Android app logs the event to Firebase Firestore.
3. **Offline Scheduled Feeding (Uno R4 Built-in RTC + EEPROM):**
   - When the Android phone connects over HC-05, it syncs the current date/time (`SYNC_TIME`) and active schedules (`SYNC_SCHEDULES`) to the Arduino.
   - Schedules are saved in Arduino EEPROM and run automatically on the Uno R4's internal RTC even when your phone walks away (as long as Arduino remains powered).

---

## 3. Flashing Instructions (Arduino IDE)

1. Open **Arduino IDE** (`2.x`).
2. Install board support: **Tools → Board → Boards Manager** → search `Arduino UNO R4 Boards` → **Install**.
3. Open [`arduino/aquafeed_main/aquafeed_main.ino`](file:///Users/aryankansal/Desktop/caps/arduino/aquafeed_main/aquafeed_main.ino).
4. **No external libraries required!** (`Servo.h`, `RTC.h`, `EEPROM.h` are built into the Uno R4 board package.)
5. Select **Tools → Board → Arduino UNO R4 Minima** and select your COM/USB port.
6. Click **Upload**.

---

## 4. Android App & HC-05 First-Time Pairing

> **Platform Note:** HC-05 uses **Classic Bluetooth (SPP)**, which is supported on **Android**. (Apple iOS does not support non-MFi Classic Bluetooth SPP.)

1. Install and open **AquaFeed** on your Android phone.
2. Go to the **HC-05** tab (bottom-right) and tap **Scan**.
3. Select **HC-05** → enter pairing PIN **`1234`** (or **`0000`**).
4. Once connected:
   - The app automatically syncs the clock and active schedules to the Arduino.
   - Use **Gate Test** (`Open`/`Close`) and **Test Belts (3s)** + **Throw Power Slider** to verify direction and throw distance before loading fish food!
