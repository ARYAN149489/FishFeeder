/*
 * AquaFeed — Dedicated Hopper Gate Servo Node (Arduino Uno R4 Minima + HC-05)
 * ===========================================================================
 * Flash this ONCE to the Servo Gate Arduino.
 *
 * Pin Assignments:
 *   Servo Signal -> Pin 8 (Closed: 90 deg, Open: 30 deg — adjust below if needed)
 *   HC-05        -> Serial1 (Pin 0 RX1, Pin 1 TX1 @ 9600 baud)
 *
 * Supports BOTH:
 *   1. AquaFeed Android App protocol (START_FEED, START_FEED:<sec>, STOP_FEED,
 *      EMERGENCY_STOP, GATE_OPEN, GATE_CLOSE, SYNC_TIME, SYNC_SCHEDULES)
 *   2. Single-char commands ('6' = open 30 deg, '7' = 60 deg, '0' = close 90 deg)
 */

#include <Servo.h>
#include <RTC.h>
#include <EEPROM.h>

#define SERVO_PIN          8
#define SERVO_CLOSED_ANGLE 90
#define SERVO_OPEN_ANGLE   30
#define MAX_SAFETY_MS      300000

#define MAX_SCHEDULES      10
#define EEPROM_MAGIC       0x5E42

struct FeedSchedule {
  uint8_t hour;
  uint8_t minute;
  uint8_t dayMask;
  uint16_t durationSec;
  uint8_t active;
};

struct ServoConfig {
  uint16_t magic;
  uint8_t scheduleCount;
  FeedSchedule schedules[MAX_SCHEDULES];
};

Servo gateServo;
bool gateOpen = false;
unsigned long openStartMs = 0;
unsigned long openLimitMs = 0;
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

  gateServo.attach(SERVO_PIN);
  closeGate();

  RTC.begin();
  loadConfig();

  Serial.println(F("AquaFeed Servo Gate Node Ready."));
  emitJson("{\"evt\":\"READY\",\"node\":\"servo\"}");
}

void loop() {
  unsigned long now = millis();

  pollStream(Serial1, btBuffer);
  pollStream(Serial, usbBuffer);

  if (gateOpen) {
    if (openLimitMs > 0 && (now - openStartMs >= openLimitMs)) {
      closeGateAndReport();
    } else if (now - openStartMs >= MAX_SAFETY_MS) {
      closeGateAndReport();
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

    if (buf.length() == 0 && (c == '6' || c == '7' || c == '0')) {
      if (c == '6') openGateTimed(0, "manual");
      else if (c == '7') { gateServo.write(60); gateOpen = true; sendStatus(); }
      else closeGateAndReport();
      continue;
    }

    if (c == '\r') continue;
    if (c == '\n') {
      buf.trim();
      if (buf.length() > 0) handleCommand(buf);
      buf = "";
    } else if (buf.length() < 320) {
      buf += c;
    }
  }
}

void handleCommand(const String &cmd) {
  if (cmd == "PING") { emitJson("{\"evt\":\"PONG\",\"bt\":true}"); return; }
  if (cmd == "STATUS") { sendStatus(); return; }

  if (cmd.startsWith("START_FEED")) {
    unsigned long sec = 0;
    int colon = cmd.indexOf(':');
    if (colon != -1) {
      long p = cmd.substring(colon + 1).toInt();
      if (p > 0) sec = (unsigned long)min(p, 300L);
    }
    openGateTimed(sec, "manual");
    return;
  }

  if (cmd == "STOP_FEED" || cmd == "EMERGENCY_STOP") {
    closeGateAndReport();
    if (cmd == "EMERGENCY_STOP") emitAck("EMERGENCY_STOP", 1);
    return;
  }

  if (cmd == "GATE_OPEN") {
    openGate();
    emitAck("GATE_OPEN", 1);
    sendStatus();
    return;
  }

  if (cmd == "GATE_CLOSE") {
    closeGate();
    emitAck("GATE_CLOSE", 1);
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

void openGateTimed(unsigned long sec, const String &trigger) {
  activeTrigger = trigger;
  openStartMs = millis();
  openLimitMs = sec * 1000UL;
  openGate();

  char buf[120];
  snprintf(buf, sizeof(buf),
           "{\"evt\":\"FEED_STARTED\",\"trigger\":\"%s\",\"duration_sec\":%lu}",
           activeTrigger.c_str(), sec);
  emitJson(buf);
  sendStatus();
}

void closeGateAndReport() {
  bool wasOpen = gateOpen;
  unsigned long elapsedSec = wasOpen ? ((millis() - openStartMs + 500) / 1000UL) : 0;
  closeGate();
  openLimitMs = 0;

  if (wasOpen) {
    char buf[120];
    snprintf(buf, sizeof(buf),
             "{\"evt\":\"FEED_COMPLETE\",\"trigger\":\"%s\",\"duration_sec\":%lu}",
             activeTrigger.c_str(), elapsedSec);
    emitJson(buf);
  }
  sendStatus();
}

void openGate() {
  gateServo.write(SERVO_OPEN_ANGLE);
  gateOpen = true;
}

void closeGate() {
  gateServo.write(SERVO_CLOSED_ANGLE);
  gateOpen = false;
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
  if (!rtcSynced || scheduleCount == 0 || gateOpen) return;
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
      openGateTimed(schedules[i].durationSec, "scheduled");
      break;
    }
  }
}

void loadConfig() {
  ServoConfig cfg;
  EEPROM.get(0, cfg);
  if (cfg.magic == EEPROM_MAGIC) {
    scheduleCount = min((int)cfg.scheduleCount, MAX_SCHEDULES);
    for (uint8_t i = 0; i < scheduleCount; i++) schedules[i] = cfg.schedules[i];
  }
}

void saveConfig() {
  ServoConfig cfg;
  cfg.magic = EEPROM_MAGIC;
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
  char buf[150];
  snprintf(buf, sizeof(buf),
           "{\"evt\":\"STATUS\",\"state\":\"%s\",\"gate\":%s,\"rtc\":%s,\"scheds\":%u}",
           gateOpen ? "DISPENSING" : "IDLE",
           gateOpen ? "true" : "false",
           rtcSynced ? "true" : "false",
           scheduleCount);
  emitJson(buf);
}

void emitAck(const char *cmd, int val) {
  char buf[96];
  snprintf(buf, sizeof(buf), "{\"evt\":\"ACK\",\"cmd\":\"%s\",\"val\":%d}", cmd, val);
  emitJson(buf);
}
