/*
 * AquaFeed — Arduino Uno R4 Minima Firmware (HC-05 Bluetooth + Dual Conveyor Thrower)
 * ====================================================================================
 * Designed specifically for Arduino Uno R4 Minima using ONLY built-in Uno R4 libraries
 * (Servo.h, RTC.h, EEPROM.h) — no external library downloads required!
 *
 * Pin Assignments:
 *   HC-05 Bluetooth Module (Hardware Serial1 @ 9600 baud):
 *     Pin 0 (RX1) <- HC-05 TX
 *     Pin 1 (TX1) -> HC-05 RX (use 1k + 2k voltage divider for 3.3V RX safety)
 *     Pin 7       <- HC-05 STATE (HIGH = phone connected, LOW = disconnected)
 *     Pin 12      -> HC-05 EN/KEY (kept LOW for normal data mode)
 *
 *   Hopper Gate Servo:
 *     Pin 8       -> Servo Signal (Orange/Yellow wire)
 *
 *   L298N Motor Driver (4 BO Motors driving 2 Conveyor Belts):
 *     Pin 2       -> IN1 (Motor A / Conveyor 1 direction - Clockwise)
 *     Pin 3       -> IN2 (Motor A / Conveyor 1 direction)
 *     Pin 4       -> IN3 (Motor B / Conveyor 2 direction - Anticlockwise)
 *     Pin 5       -> IN4 (Motor B / Conveyor 2 direction)
 *     Pin 9 (PWM) -> ENA (Motor A speed)
 *     Pin 6 (PWM) -> ENB (Motor B speed)
 *
 *   Free Pins Reserved for Phase 2 Water Sensors:
 *     A1 (pH), A2 (TDS), A3 (Turbidity), Pin 10 / 11 / 13 / A0 / A4 / A5
 *     (Note: Temp & HX711 pins were reassigned to motor driver; re-wire to free pins in Phase 2)
 */

#include <Servo.h>
#include <RTC.h>
#include <EEPROM.h>

// ─── PIN DEFINITIONS ──────────────────────────────────────────
#define USE_HC05_STATE_PIN 0   // Set to 1 only if HC-05 STATE pin is wired to Pin 7
#define HC05_STATE_PIN     7
#define HC05_EN_PIN        12
#define SERVO_PIN          8

#define MOTOR_IN1_PIN      2
#define MOTOR_IN2_PIN      3
#define MOTOR_IN3_PIN      4
#define MOTOR_IN4_PIN      5
#define MOTOR_ENA_PIN      9
#define MOTOR_ENB_PIN      6

// ─── MECHANISM TUNING CONSTANTS ───────────────────────────────
#define SERVO_CLOSED_ANGLE     90     // Gate closed / startup position (degrees)
#define SERVO_OPEN_ANGLE       30     // Gate open position (degrees)

// Conveyor 1 runs Clockwise (IN1=H, IN2=L); Conveyor 2 runs Anticlockwise (IN3=L, IN4=H)
#define BELT_A_INVERT          false
#define BELT_B_INVERT          true

#define DEFAULT_BELT_SPEED     200    // PWM 0..255 (matches hardware team tuning)
#define MIN_BELT_SPEED         80     // Below ~80 BO motors usually stall
#define BELT_SPINUP_MS         500    // Spin belts 0.5s BEFORE gate opens
#define BELT_CLEAR_MS          1500   // Keep belts spinning 1.5s AFTER gate closes
#define MAX_SAFETY_FEED_MS     300000 // 5-minute continuous feed failsafe (ms)

// Set to 1 in Phase 2 when water sensors are wired to free pins
#define ENABLE_WATER_SENSORS   0

// ─── SCHEDULE & EEPROM STORAGE ────────────────────────────────
#define MAX_SCHEDULES          10
#define EEPROM_MAGIC           0xAF42
#define EEPROM_ADDR            0

struct FeedSchedule {
  uint8_t hour;
  uint8_t minute;
  uint8_t dayMask;     // Bit 0=Sun .. Bit 6=Sat
  uint16_t durationSec;
  uint8_t active;
};

struct PersistentConfig {
  uint16_t magic;
  uint8_t beltSpeed;
  uint8_t scheduleCount;
  FeedSchedule schedules[MAX_SCHEDULES];
};

// ─── STATE MACHINE ────────────────────────────────────────────
enum FeederState {
  STATE_IDLE,
  STATE_SPINUP,
  STATE_DISPENSING,
  STATE_CLEARING,
  STATE_BELT_TEST
};

FeederState currentState = STATE_IDLE;
Servo gateServo;

bool gateIsOpen = false;
bool beltsAreRunning = false;
uint8_t beltSpeed = DEFAULT_BELT_SPEED;

unsigned long stateStartMs = 0;
unsigned long feedBeginMs = 0;
unsigned long feedDurationLimitMs = 0; // 0 = continuous
unsigned long beltTestLimitMs = 0;
String activeTrigger = "manual";

// RTC & Schedule tracking
bool rtcSynced = false;
FeedSchedule schedules[MAX_SCHEDULES];
uint8_t scheduleCount = 0;
int lastScheduleTriggerMinute = -1; // (day * 1440 + hour * 60 + min)

// Bluetooth connection & serial buffers
bool lastBtState = false;
unsigned long lastStatusHeartbeatMs = 0;
String btRxBuffer = "";
String usbRxBuffer = "";

// Renesas RTC lookup tables
const Month RTC_MONTHS[12] = {
  Month::JANUARY, Month::FEBRUARY, Month::MARCH, Month::APRIL,
  Month::MAY, Month::JUNE, Month::JULY, Month::AUGUST,
  Month::SEPTEMBER, Month::OCTOBER, Month::NOVEMBER, Month::DECEMBER
};

const DayOfWeek RTC_DAYS[7] = {
  DayOfWeek::SUNDAY, DayOfWeek::MONDAY, DayOfWeek::TUESDAY,
  DayOfWeek::WEDNESDAY, DayOfWeek::THURSDAY, DayOfWeek::FRIDAY,
  DayOfWeek::SATURDAY
};

// ─── SETUP ────────────────────────────────────────────────────
void setup() {
  // USB Serial for PC debugging (never block with while(!Serial))
  Serial.begin(115200);

  // HC-05 Hardware UART on Pins 0 (RX) & 1 (TX)
  Serial1.begin(9600);

  // HC-05 Control Pins
  pinMode(HC05_EN_PIN, OUTPUT);
  digitalWrite(HC05_EN_PIN, LOW); // LOW = normal transparent UART mode
#if USE_HC05_STATE_PIN
  pinMode(HC05_STATE_PIN, INPUT);
#endif

  // Motor Driver Pins
  pinMode(MOTOR_IN1_PIN, OUTPUT);
  pinMode(MOTOR_IN2_PIN, OUTPUT);
  pinMode(MOTOR_IN3_PIN, OUTPUT);
  pinMode(MOTOR_IN4_PIN, OUTPUT);
  pinMode(MOTOR_ENA_PIN, OUTPUT);
  pinMode(MOTOR_ENB_PIN, OUTPUT);
  stopConveyorBelts();

  // Gate Servo
  gateServo.attach(SERVO_PIN);
  closeGate();

  // Internal RTC
  RTC.begin();

  // Restore saved belt speed and schedules from EEPROM
  loadConfigFromEEPROM();

#if USE_HC05_STATE_PIN
  lastBtState = (digitalRead(HC05_STATE_PIN) == HIGH);
#else
  lastBtState = true;
#endif

  Serial.println(F("AquaFeed Uno R4 Minima Ready (HC-05 Serial1)."));
  sendReadyPacket();
}

// ─── MAIN LOOP ────────────────────────────────────────────────
void loop() {
  unsigned long now = millis();

  // 1. Non-blocking serial read from HC-05 (Serial1) and USB Debug (Serial)
  pollSerialStream(Serial1, btRxBuffer);
  pollSerialStream(Serial, usbRxBuffer);

  // 2. Monitor HC-05 STATE pin (only when USE_HC05_STATE_PIN == 1)
#if USE_HC05_STATE_PIN
  bool btConnected = (digitalRead(HC05_STATE_PIN) == HIGH);
  if (btConnected != lastBtState) {
    lastBtState = btConnected;
    if (btConnected) {
      Serial.println(F("[BT] HC-05 Connected"));
      sendStatusPacket();
    } else {
      Serial.println(F("[BT] HC-05 Disconnected"));
    }
  }
#else
  bool btConnected = true;
#endif

  // 3. Update non-blocking dispenser state machine
  updateFeederStateMachine(now);

  // 4. Check built-in RTC schedules (works even offline!)
  checkRtcSchedules();

  // 5. Periodic status heartbeat while connected
  if (btConnected && (now - lastStatusHeartbeatMs >= 5000)) {
    lastStatusHeartbeatMs = now;
    sendStatusPacket();
  }
}

// ─── NON-BLOCKING SERIAL PARSER ───────────────────────────────
void pollSerialStream(Stream &port, String &buffer) {
  while (port.available() > 0) {
    char c = (char)port.read();
    if (c == '\r') continue;
    if (c == '\n') {
      buffer.trim();
      if (buffer.length() > 0) {
        handleCommand(buffer);
      }
      buffer = "";
    } else if (buffer.length() < 320) {
      buffer += c;
    }
  }
}

// ─── COMMAND DISPATCHER ───────────────────────────────────────
void handleCommand(const String &rawCmd) {
  Serial.print(F("[CMD] "));
  Serial.println(rawCmd);

  if (rawCmd == "PING") {
    emitJson("{\"evt\":\"PONG\",\"bt\":true}");
    return;
  }

  if (rawCmd == "STATUS") {
    sendStatusPacket();
    return;
  }

  if (rawCmd.startsWith("START_FEED")) {
    unsigned long durationSec = 0;
    int colon = rawCmd.indexOf(':');
    if (colon != -1) {
      long parsed = rawCmd.substring(colon + 1).toInt();
      if (parsed > 0) durationSec = (unsigned long)min(parsed, 300L);
    }
    startFeedingSequence(durationSec, "manual");
    return;
  }

  if (rawCmd == "STOP_FEED") {
    stopFeedingSequence();
    return;
  }

  if (rawCmd == "EMERGENCY_STOP") {
    emergencyStopAll();
    emitAck("EMERGENCY_STOP", 1);
    return;
  }

  if (rawCmd == "GATE_OPEN") {
    if (currentState != STATE_IDLE) {
      emitError("Cannot manually toggle gate while dispenser is active");
      return;
    }
    openGate();
    emitAck("GATE_OPEN", 1);
    sendStatusPacket();
    return;
  }

  if (rawCmd == "GATE_CLOSE") {
    closeGate();
    emitAck("GATE_CLOSE", 1);
    sendStatusPacket();
    return;
  }

  if (rawCmd.startsWith("BELT_TEST")) {
    if (currentState != STATE_IDLE) {
      emitError("Stop active feeding before testing belts");
      return;
    }
    unsigned long sec = 3;
    int colon = rawCmd.indexOf(':');
    if (colon != -1) {
      long parsed = rawCmd.substring(colon + 1).toInt();
      if (parsed > 0) sec = (unsigned long)min(parsed, 60L);
    }
    startBeltTest(sec * 1000UL);
    emitAck("BELT_TEST", (int)sec);
    return;
  }

  if (rawCmd == "BELT_ON") {
    if (currentState != STATE_IDLE) {
      emitError("Stop active feeding before testing belts");
      return;
    }
    startBeltTest(0);
    emitAck("BELT_ON", 1);
    return;
  }

  if (rawCmd == "BELT_OFF") {
    if (currentState == STATE_BELT_TEST) {
      stopConveyorBelts();
      currentState = STATE_IDLE;
    }
    emitAck("BELT_OFF", 0);
    sendStatusPacket();
    return;
  }

  if (rawCmd.startsWith("SET_SPEED:")) {
    int speed = rawCmd.substring(10).toInt();
    if (speed < MIN_BELT_SPEED) speed = MIN_BELT_SPEED;
    if (speed > 255) speed = 255;
    beltSpeed = (uint8_t)speed;
    if (beltsAreRunning) {
      startConveyorBelts(beltSpeed);
    }
    saveConfigToEEPROM();
    emitAck("SET_SPEED", beltSpeed);
    sendStatusPacket();
    return;
  }

  if (rawCmd.startsWith("SYNC_TIME:")) {
    if (parseAndSetRtcTime(rawCmd.substring(10))) {
      rtcSynced = true;
      emitAck("SYNC_TIME", 1);
      sendStatusPacket();
    } else {
      emitError("Invalid SYNC_TIME format");
    }
    return;
  }

  if (rawCmd.startsWith("SYNC_SCHEDULES:")) {
    if (parseAndSaveSchedules(rawCmd.substring(15))) {
      emitAck("SYNC_SCHEDULES", scheduleCount);
      sendStatusPacket();
    } else {
      emitError("Invalid SYNC_SCHEDULES format");
    }
    return;
  }

  emitError("Unknown command");
}

// ─── FEEDING STATE MACHINE (NON-BLOCKING) ─────────────────────
void startFeedingSequence(unsigned long durationSec, const String &trigger) {
  if (currentState == STATE_SPINUP || currentState == STATE_DISPENSING) {
    // Update timer if already feeding
    feedDurationLimitMs = durationSec * 1000UL;
    return;
  }

  // Stop any ongoing belt test cleanly
  closeGate();
  activeTrigger = trigger;
  feedDurationLimitMs = durationSec * 1000UL;
  stateStartMs = millis();
  currentState = STATE_SPINUP;

  // Step 1: Spin conveyor belts UP first so food doesn't jam on stationary belts
  startConveyorBelts(beltSpeed);

  char buf[128];
  snprintf(
    buf,
    sizeof(buf),
    "{\"evt\":\"FEED_STARTED\",\"trigger\":\"%s\",\"duration_sec\":%lu}",
    activeTrigger.c_str(),
    durationSec
  );
  emitJson(buf);
  sendStatusPacket();
}

void stopFeedingSequence() {
  if (currentState == STATE_SPINUP || currentState == STATE_DISPENSING) {
    // Step 1 of shutdown: Close gate immediately, keep belts running to clear food
    closeGate();
    currentState = STATE_CLEARING;
    stateStartMs = millis();
    sendStatusPacket();
  } else if (currentState == STATE_BELT_TEST) {
    stopConveyorBelts();
    currentState = STATE_IDLE;
    sendStatusPacket();
  }
}

void emergencyStopAll() {
  closeGate();
  stopConveyorBelts();
  currentState = STATE_IDLE;
  feedDurationLimitMs = 0;
  sendStatusPacket();
}

void startBeltTest(unsigned long durationMs) {
  closeGate();
  beltTestLimitMs = durationMs;
  stateStartMs = millis();
  currentState = STATE_BELT_TEST;
  startConveyorBelts(beltSpeed);
  sendStatusPacket();
}

void updateFeederStateMachine(unsigned long now) {
  switch (currentState) {
    case STATE_IDLE:
      break;

    case STATE_SPINUP:
      if (now - stateStartMs >= BELT_SPINUP_MS) {
        openGate();
        feedBeginMs = now;
        stateStartMs = now;
        currentState = STATE_DISPENSING;
        sendStatusPacket();
      }
      break;

    case STATE_DISPENSING:
      if (feedDurationLimitMs > 0 && (now - feedBeginMs >= feedDurationLimitMs)) {
        Serial.println(F("[FEED] Timed duration elapsed -> closing gate"));
        stopFeedingSequence();
      } else if (now - feedBeginMs >= MAX_SAFETY_FEED_MS) {
        Serial.println(F("[FEED] Safety timeout reached -> stopping"));
        stopFeedingSequence();
      }
      break;

    case STATE_CLEARING:
      if (now - stateStartMs >= BELT_CLEAR_MS) {
        stopConveyorBelts();
        currentState = STATE_IDLE;

        unsigned long actualSec = (feedBeginMs > 0)
            ? ((now - feedBeginMs - BELT_CLEAR_MS + 500) / 1000UL)
            : 0;
        if (actualSec == 0 && feedDurationLimitMs > 0) {
          actualSec = feedDurationLimitMs / 1000UL;
        }
        feedBeginMs = 0;
        feedDurationLimitMs = 0;

        char buf[140];
        snprintf(
          buf,
          sizeof(buf),
          "{\"evt\":\"FEED_COMPLETE\",\"trigger\":\"%s\",\"duration_sec\":%lu}",
          activeTrigger.c_str(),
          actualSec
        );
        emitJson(buf);
        sendStatusPacket();
      }
      break;

    case STATE_BELT_TEST:
      if (beltTestLimitMs > 0 && (now - stateStartMs >= beltTestLimitMs)) {
        stopConveyorBelts();
        currentState = STATE_IDLE;
        beltTestLimitMs = 0;
        sendStatusPacket();
      }
      break;
  }
}

// ─── ACTUATOR PRIMITIVES ──────────────────────────────────────
void openGate() {
  gateServo.write(SERVO_OPEN_ANGLE);
  gateIsOpen = true;
}

void closeGate() {
  gateServo.write(SERVO_CLOSED_ANGLE);
  gateIsOpen = false;
}

void startConveyorBelts(uint8_t pwmSpeed) {
  // Belt A (Motors 1 & 2)
  digitalWrite(MOTOR_IN1_PIN, BELT_A_INVERT ? LOW : HIGH);
  digitalWrite(MOTOR_IN2_PIN, BELT_A_INVERT ? HIGH : LOW);
  analogWrite(MOTOR_ENA_PIN, pwmSpeed);

  // Belt B (Motors 3 & 4)
  digitalWrite(MOTOR_IN3_PIN, BELT_B_INVERT ? LOW : HIGH);
  digitalWrite(MOTOR_IN4_PIN, BELT_B_INVERT ? HIGH : LOW);
  analogWrite(MOTOR_ENB_PIN, pwmSpeed);

  beltsAreRunning = true;
}

void stopConveyorBelts() {
  analogWrite(MOTOR_ENA_PIN, 0);
  analogWrite(MOTOR_ENB_PIN, 0);
  digitalWrite(MOTOR_IN1_PIN, LOW);
  digitalWrite(MOTOR_IN2_PIN, LOW);
  digitalWrite(MOTOR_IN3_PIN, LOW);
  digitalWrite(MOTOR_IN4_PIN, LOW);
  beltsAreRunning = false;
}

// ─── RTC & SCHEDULE ENGINE ────────────────────────────────────
int dayOfWeekToInt(DayOfWeek d) {
  for (int i = 0; i < 7; i++) {
    if (d == RTC_DAYS[i]) return i; // 0=Sun .. 6=Sat
  }
  return 0;
}

bool parseAndSetRtcTime(const String &csv) {
  // Expected: YYYY,MM,DD,HH,mm,ss,wday (wday: 0=Sun..6=Sat)
  int vals[7];
  int start = 0;
  for (int i = 0; i < 7; i++) {
    int comma = csv.indexOf(',', start);
    if (i < 6 && comma == -1) return false;
    String token = (comma == -1) ? csv.substring(start) : csv.substring(start, comma);
    vals[i] = token.toInt();
    start = comma + 1;
  }

  int year = vals[0];
  int month = vals[1];
  int day = vals[2];
  int hour = vals[3];
  int minute = vals[4];
  int second = vals[5];
  int wday = vals[6];

  if (year < 2024 || month < 1 || month > 12 || day < 1 || day > 31) return false;
  if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59) return false;
  if (wday < 0 || wday > 6) return false;

  RTCTime t(
    day,
    RTC_MONTHS[month - 1],
    year,
    hour,
    minute,
    second,
    RTC_DAYS[wday],
    SaveLight::SAVING_TIME_INACTIVE
  );
  RTC.setTime(t);
  return true;
}

bool parseAndSaveSchedules(const String &payload) {
  // Format: <count>;<HH:mm>,<dayMask>,<durSec>;...
  int firstSemi = payload.indexOf(';');
  int count = (firstSemi == -1)
      ? payload.toInt()
      : payload.substring(0, firstSemi).toInt();

  if (count < 0) return false;
  if (count > MAX_SCHEDULES) count = MAX_SCHEDULES;

  scheduleCount = 0;
  if (count > 0 && firstSemi != -1) {
    int cursor = firstSemi + 1;
    while (cursor < (int)payload.length() && scheduleCount < count) {
      int nextSemi = payload.indexOf(';', cursor);
      String item = (nextSemi == -1)
          ? payload.substring(cursor)
          : payload.substring(cursor, nextSemi);

      int c1 = item.indexOf(',');
      int c2 = item.indexOf(',', c1 + 1);
      int colon = item.indexOf(':');
      if (colon > 0 && c1 > colon && c2 > c1) {
        FeedSchedule s;
        s.hour = (uint8_t)item.substring(0, colon).toInt();
        s.minute = (uint8_t)item.substring(colon + 1, c1).toInt();
        s.dayMask = (uint8_t)item.substring(c1 + 1, c2).toInt();
        s.durationSec = (uint16_t)constrain(item.substring(c2 + 1).toInt(), 1, 300);
        s.active = 1;
        schedules[scheduleCount++] = s;
      }

      if (nextSemi == -1) break;
      cursor = nextSemi + 1;
    }
  }

  saveConfigToEEPROM();
  return true;
}

void checkRtcSchedules() {
  if (!rtcSynced || scheduleCount == 0 || currentState != STATE_IDLE) return;

  RTCTime nowRtc;
  RTC.getTime(nowRtc);

  int wday = dayOfWeekToInt(nowRtc.getDayOfWeek());
  int hr = nowRtc.getHour();
  int mn = nowRtc.getMinutes();

  int currentMinuteStamp = (wday * 1440) + (hr * 60) + mn;
  if (currentMinuteStamp == lastScheduleTriggerMinute) {
    return; // Already checked/triggered this minute
  }

  for (uint8_t i = 0; i < scheduleCount; i++) {
    if (!schedules[i].active) continue;
    bool dayMatches = (schedules[i].dayMask & (1 << wday)) != 0;
    if (dayMatches && schedules[i].hour == hr && schedules[i].minute == mn) {
      lastScheduleTriggerMinute = currentMinuteStamp;
      Serial.println(F("[RTC] Schedule matched! Starting feeding..."));
      startFeedingSequence(schedules[i].durationSec, "scheduled");
      break;
    }
  }
}

// ─── EEPROM PERSISTENCE ───────────────────────────────────────
void loadConfigFromEEPROM() {
  PersistentConfig cfg;
  EEPROM.get(EEPROM_ADDR, cfg);
  if (cfg.magic == EEPROM_MAGIC) {
    beltSpeed = constrain(cfg.beltSpeed, MIN_BELT_SPEED, 255);
    scheduleCount = min((int)cfg.scheduleCount, MAX_SCHEDULES);
    for (uint8_t i = 0; i < scheduleCount; i++) {
      schedules[i] = cfg.schedules[i];
    }
    Serial.print(F("[EEPROM] Restored "));
    Serial.print(scheduleCount);
    Serial.println(F(" schedule(s)."));
  } else {
    beltSpeed = DEFAULT_BELT_SPEED;
    scheduleCount = 0;
  }
}

void saveConfigToEEPROM() {
  PersistentConfig cfg;
  cfg.magic = EEPROM_MAGIC;
  cfg.beltSpeed = beltSpeed;
  cfg.scheduleCount = scheduleCount;
  for (uint8_t i = 0; i < MAX_SCHEDULES; i++) {
    cfg.schedules[i] = (i < scheduleCount) ? schedules[i] : FeedSchedule{0, 0, 0, 0, 0};
  }
  EEPROM.put(EEPROM_ADDR, cfg);
}

// ─── TELEMETRY & JSON HELPERS ─────────────────────────────────
const char* stateToString(FeederState s) {
  switch (s) {
    case STATE_IDLE:       return "IDLE";
    case STATE_SPINUP:     return "SPINUP";
    case STATE_DISPENSING: return "DISPENSING";
    case STATE_CLEARING:   return "CLEARING";
    case STATE_BELT_TEST:  return "BELT_TEST";
    default:               return "UNKNOWN";
  }
}

void emitJson(const char* json) {
  Serial1.println(json);
  Serial.print(F("[TX] "));
  Serial.println(json);
}

void sendReadyPacket() {
  emitJson("{\"evt\":\"READY\",\"fw\":\"2.0-hc05\"}");
}

void sendStatusPacket() {
#if USE_HC05_STATE_PIN
  bool bt = (digitalRead(HC05_STATE_PIN) == HIGH);
#else
  bool bt = true;
#endif
  char buf[192];
  snprintf(
    buf,
    sizeof(buf),
    "{\"evt\":\"STATUS\",\"state\":\"%s\",\"gate\":%s,\"belts\":%s,\"speed\":%u,\"bt\":%s,\"rtc\":%s,\"scheds\":%u}",
    stateToString(currentState),
    gateIsOpen ? "true" : "false",
    beltsAreRunning ? "true" : "false",
    beltSpeed,
    bt ? "true" : "false",
    rtcSynced ? "true" : "false",
    scheduleCount
  );
  emitJson(buf);
}

void emitAck(const char* cmdName, int val) {
  char buf[112];
  snprintf(
    buf,
    sizeof(buf),
    "{\"evt\":\"ACK\",\"cmd\":\"%s\",\"val\":%d}",
    cmdName,
    val
  );
  emitJson(buf);
}

void emitError(const char* msg) {
  char buf[140];
  snprintf(buf, sizeof(buf), "{\"evt\":\"ERR\",\"msg\":\"%s\"}", msg);
  emitJson(buf);
}
