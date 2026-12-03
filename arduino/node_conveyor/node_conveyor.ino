/*
 * AquaFeed — Dedicated Conveyor Belt Node (Arduino Uno R4 Minima + HC-05 + L298N)
 * ===============================================================================
 * Flash this ONCE to each Conveyor Arduino (Belt 1 and/or Belt 2).
 *
 * Uses your exact tested L298N pins & default PWM speed (90):
 *   ENA -> Pin 5 (PWM) | IN1 -> Pin 2 | IN2 -> Pin 3
 *   ENB -> Pin 6 (PWM) | IN3 -> Pin 4 | IN4 -> Pin 7
 *   HC-05 -> Serial1 (Pin 0 RX1, Pin 1 TX1 @ 9600 baud)
 *
 * Supports BOTH:
 *   1. AquaFeed Android App protocol (START_FEED, START_FEED:<sec>, STOP_FEED,
 *      BELT_TEST:<sec>, BELT_ON, BELT_OFF, SET_SPEED:<60-255>, SYNC_TIME, SYNC_SCHEDULES)
 *   2. Simple single-char commands ('1' = ON, '0' = OFF) for Serial Bluetooth Terminal!
 */

#include <RTC.h>
#include <EEPROM.h>

// ─── PINS (MATCHING YOUR WORKING CONVEYOR CIRCUIT) ────────────
const int ENA = 5;
const int IN1 = 2;
const int IN2 = 3;

const int ENB = 6;
const int IN3 = 4;
const int IN4 = 7;

// Flip to true if a motor spins backward on this conveyor
#define INVERT_MOTOR_A   false
#define INVERT_MOTOR_B   false

#define DEFAULT_SPEED    90
#define MIN_SPEED        60
#define MAX_SAFETY_MS    300000

// ─── EEPROM & SCHEDULES ───────────────────────────────────────
#define MAX_SCHEDULES    10
#define EEPROM_MAGIC     0xC042

struct FeedSchedule {
  uint8_t hour;
  uint8_t minute;
  uint8_t dayMask;
  uint16_t durationSec;
  uint8_t active;
};

struct NodeConfig {
  uint16_t magic;
  uint8_t speed;
  uint8_t scheduleCount;
  FeedSchedule schedules[MAX_SCHEDULES];
};

// ─── STATE ────────────────────────────────────────────────────
uint8_t beltSpeed = DEFAULT_SPEED;
bool beltsRunning = false;
unsigned long runStartMs = 0;
unsigned long runLimitMs = 0;
String activeTrigger = "manual";

bool rtcSynced = false;
FeedSchedule schedules[MAX_SCHEDULES];
uint8_t scheduleCount = 0;
int lastTriggerMinute = -1;

String btBuffer = "";
String usbBuffer = "";
unsigned long lastHeartbeatMs = 0;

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

void setup() {
  Serial.begin(115200);
  Serial1.begin(9600);

  pinMode(ENA, OUTPUT);
  pinMode(IN1, OUTPUT);
  pinMode(IN2, OUTPUT);
  pinMode(ENB, OUTPUT);
  pinMode(IN3, OUTPUT);
  pinMode(IN4, OUTPUT);

  stopBelt();
  RTC.begin();
  loadConfig();

  Serial.println(F("AquaFeed Conveyor Node Ready."));
  emitJson("{\"evt\":\"READY\",\"node\":\"conveyor\"}");
}

void loop() {
  unsigned long now = millis();

  pollStream(Serial1, btBuffer);
  pollStream(Serial, usbBuffer);

  if (beltsRunning) {
    if (runLimitMs > 0 && (now - runStartMs >= runLimitMs)) {
      stopBeltAndReport();
    } else if (now - runStartMs >= MAX_SAFETY_MS) {
      stopBeltAndReport();
    }
  }

  checkRtcSchedules();

  if (now - lastHeartbeatMs >= 5000) {
    lastHeartbeatMs = now;
    sendStatus();
  }
}

void pollStream(Stream &port, String &buf) {
  while (port.available() > 0) {
    char c = (char)port.read();

    // Instant single-char compatibility when buffer is empty
    if (buf.length() == 0 && (c == '1' || c == '0')) {
      if (c == '1') {
        startBeltTimed(0, "manual");
      } else {
        stopBeltAndReport();
      }
      continue;
    }

    if (c == '\r') continue;
    if (c == '\n') {
      buf.trim();
      if (buf.length() > 0) {
        handleCommand(buf);
      }
      buf = "";
    } else if (buf.length() < 320) {
      buf += c;
    }
  }
}

void handleCommand(const String &cmd) {
  if (cmd == "1") { startBeltTimed(0, "manual"); return; }
  if (cmd == "0") { stopBeltAndReport(); return; }

  if (cmd == "PING") { emitJson("{\"evt\":\"PONG\",\"bt\":true}"); return; }
  if (cmd == "STATUS") { sendStatus(); return; }

  if (cmd.startsWith("START_FEED")) {
    unsigned long sec = 0;
    int colon = cmd.indexOf(':');
    if (colon != -1) {
      long p = cmd.substring(colon + 1).toInt();
      if (p > 0) sec = (unsigned long)min(p, 300L);
    }
    startBeltTimed(sec, "manual");
    return;
  }

  if (cmd == "STOP_FEED" || cmd == "EMERGENCY_STOP") {
    stopBeltAndReport();
    if (cmd == "EMERGENCY_STOP") emitAck("EMERGENCY_STOP", 1);
    return;
  }

  if (cmd.startsWith("BELT_TEST")) {
    unsigned long sec = 3;
    int colon = cmd.indexOf(':');
    if (colon != -1) {
      long p = cmd.substring(colon + 1).toInt();
      if (p > 0) sec = (unsigned long)min(p, 60L);
    }
    startBeltTimed(sec, "test");
    emitAck("BELT_TEST", (int)sec);
    return;
  }

  if (cmd == "BELT_ON") {
    startBeltTimed(0, "test");
    emitAck("BELT_ON", 1);
    return;
  }

  if (cmd == "BELT_OFF") {
    stopBeltAndReport();
    emitAck("BELT_OFF", 0);
    return;
  }

  if (cmd.startsWith("SET_SPEED:")) {
    int sp = constrain(cmd.substring(10).toInt(), MIN_SPEED, 255);
    beltSpeed = (uint8_t)sp;
    if (beltsRunning) applyMotors();
    saveConfig();
    emitAck("SET_SPEED", beltSpeed);
    sendStatus();
    return;
  }

  if (cmd.startsWith("SYNC_TIME:")) {
    if (parseRtcTime(cmd.substring(10))) {
      rtcSynced = true;
      emitAck("SYNC_TIME", 1);
      sendStatus();
    }
    return;
  }

  if (cmd.startsWith("SYNC_SCHEDULES:")) {
    if (parseSchedules(cmd.substring(15))) {
      emitAck("SYNC_SCHEDULES", scheduleCount);
      sendStatus();
    }
    return;
  }
}

void startBeltTimed(unsigned long sec, const String &trigger) {
  activeTrigger = trigger;
  runStartMs = millis();
  runLimitMs = sec * 1000UL;
  beltsRunning = true;
  applyMotors();

  char buf[120];
  snprintf(buf, sizeof(buf),
           "{\"evt\":\"FEED_STARTED\",\"trigger\":\"%s\",\"duration_sec\":%lu}",
           activeTrigger.c_str(), sec);
  emitJson(buf);
  sendStatus();
}

void stopBeltAndReport() {
  bool wasRunning = beltsRunning;
  unsigned long elapsedSec = wasRunning ? ((millis() - runStartMs + 500) / 1000UL) : 0;
  stopBelt();
  runLimitMs = 0;

  if (wasRunning && activeTrigger != "test") {
    char buf[120];
    snprintf(buf, sizeof(buf),
             "{\"evt\":\"FEED_COMPLETE\",\"trigger\":\"%s\",\"duration_sec\":%lu}",
             activeTrigger.c_str(), elapsedSec);
    emitJson(buf);
  }
  sendStatus();
}

void applyMotors() {
  digitalWrite(IN1, INVERT_MOTOR_A ? LOW : HIGH);
  digitalWrite(IN2, INVERT_MOTOR_A ? HIGH : LOW);
  digitalWrite(IN3, INVERT_MOTOR_B ? LOW : HIGH);
  digitalWrite(IN4, INVERT_MOTOR_B ? HIGH : LOW);
  analogWrite(ENA, beltSpeed);
  analogWrite(ENB, beltSpeed);
}

void stopBelt() {
  analogWrite(ENA, 0);
  analogWrite(ENB, 0);
  digitalWrite(IN1, LOW);
  digitalWrite(IN2, LOW);
  digitalWrite(IN3, LOW);
  digitalWrite(IN4, LOW);
  beltsRunning = false;
}

int dayOfWeekToInt(DayOfWeek d) {
  for (int i = 0; i < 7; i++) if (d == RTC_DAYS[i]) return i;
  return 0;
}

bool parseRtcTime(const String &csv) {
  int v[7], start = 0;
  for (int i = 0; i < 7; i++) {
    int c = csv.indexOf(',', start);
    if (i < 6 && c == -1) return false;
    v[i] = ((c == -1) ? csv.substring(start) : csv.substring(start, c)).toInt();
    start = c + 1;
  }
  if (v[0] < 2024 || v[1] < 1 || v[1] > 12 || v[2] < 1 || v[2] > 31) return false;
  if (v[3] < 0 || v[3] > 23 || v[4] < 0 || v[4] > 59 || v[5] < 0 || v[5] > 59) return false;
  if (v[6] < 0 || v[6] > 6) return false;
  RTCTime t(v[2], RTC_MONTHS[v[1] - 1], v[0], v[3], v[4], v[5],
            RTC_DAYS[v[6]], SaveLight::SAVING_TIME_INACTIVE);
  RTC.setTime(t);
  return true;
}

bool parseSchedules(const String &payload) {
  int firstSemi = payload.indexOf(';');
  int count = (firstSemi == -1) ? payload.toInt() : payload.substring(0, firstSemi).toInt();
  if (count < 0) return false;
  if (count > MAX_SCHEDULES) count = MAX_SCHEDULES;
  scheduleCount = 0;

  if (count > 0 && firstSemi != -1) {
    int cursor = firstSemi + 1;
    while (cursor < (int)payload.length() && scheduleCount < count) {
      int nextSemi = payload.indexOf(';', cursor);
      String item = (nextSemi == -1) ? payload.substring(cursor) : payload.substring(cursor, nextSemi);
      int c1 = item.indexOf(','), c2 = item.indexOf(',', c1 + 1), colon = item.indexOf(':');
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
  saveConfig();
  return true;
}

void checkRtcSchedules() {
  if (!rtcSynced || scheduleCount == 0 || beltsRunning) return;
  RTCTime nowRtc;
  RTC.getTime(nowRtc);
  int wday = dayOfWeekToInt(nowRtc.getDayOfWeek());
  int hr = nowRtc.getHour(), mn = nowRtc.getMinutes();
  int stamp = (wday * 1440) + (hr * 60) + mn;
  if (stamp == lastTriggerMinute) return;

  for (uint8_t i = 0; i < scheduleCount; i++) {
    if (schedules[i].active && (schedules[i].dayMask & (1 << wday)) &&
        schedules[i].hour == hr && schedules[i].minute == mn) {
      lastTriggerMinute = stamp;
      // Conveyor clears for +2s longer than gate so belt finishes throwing all food
      startBeltTimed(schedules[i].durationSec + 2, "scheduled");
      break;
    }
  }
}

void loadConfig() {
  NodeConfig cfg;
  EEPROM.get(0, cfg);
  if (cfg.magic == EEPROM_MAGIC) {
    beltSpeed = constrain(cfg.speed, MIN_SPEED, 255);
    scheduleCount = min((int)cfg.scheduleCount, MAX_SCHEDULES);
    for (uint8_t i = 0; i < scheduleCount; i++) schedules[i] = cfg.schedules[i];
  }
}

void saveConfig() {
  NodeConfig cfg;
  cfg.magic = EEPROM_MAGIC;
  cfg.speed = beltSpeed;
  cfg.scheduleCount = scheduleCount;
  for (uint8_t i = 0; i < MAX_SCHEDULES; i++) {
    cfg.schedules[i] = (i < scheduleCount) ? schedules[i] : FeedSchedule{0, 0, 0, 0, 0};
  }
  EEPROM.put(0, cfg);
}

void emitJson(const char *json) {
  Serial1.println(json);
  Serial.println(json);
}

void sendStatus() {
  char buf[160];
  snprintf(buf, sizeof(buf),
           "{\"evt\":\"STATUS\",\"state\":\"%s\",\"belts\":%s,\"speed\":%u,\"rtc\":%s,\"scheds\":%u}",
           beltsRunning ? "DISPENSING" : "IDLE",
           beltsRunning ? "true" : "false",
           beltSpeed,
           rtcSynced ? "true" : "false",
           scheduleCount);
  emitJson(buf);
}

void emitAck(const char *cmd, int val) {
  char buf[96];
  snprintf(buf, sizeof(buf), "{\"evt\":\"ACK\",\"cmd\":\"%s\",\"val\":%d}", cmd, val);
  emitJson(buf);
}
