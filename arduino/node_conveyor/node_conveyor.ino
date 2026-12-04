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
 * Phase 2 Sensors (Arduino 1 - Conveyor Belt 1 with Sensors):
 *   pH Sensor -> Pin A0
 *   TDS Sensor -> Pin A1
 *   Turbidity Sensor -> Pin A2
 *   Temperature Sensor (DS18B20) -> Pin D9 (Note: PWM pin shared, motor uses D10 instead)
 *
 * Supports BOTH:
 *   1. AquaFeed Android App protocol (START_FEED, START_FEED:<sec>, STOP_FEED,
 *      BELT_TEST:<sec>, BELT_ON, BELT_OFF, SET_SPEED:<60-255>, SYNC_TIME, SYNC_SCHEDULES)
 *   2. Simple single-char commands ('1' = ON, '0' = OFF) for Serial Bluetooth Terminal!
 */

#include <RTC.h>
#include <EEPROM.h>
#include <OneWire.h>
#include <DallasTemperature.h>

// ─── PINS (MATCHING YOUR WORKING CONVEYOR CIRCUIT) ────────────
const int ENA = 5;
const int IN1 = 2;
const int IN2 = 3;

const int ENB = 6;
const int IN3 = 4;
const int IN4 = 7;

// ─── SENSOR PINS ───────────────────────────────────────────────
#define PH_SENSOR_PIN        A0
#define TDS_SENSOR_PIN       A1
#define TURBIDITY_SENSOR_PIN A2
#define TEMP_SENSOR_PIN      9   // DS18B20 digital temperature sensor

// Enable sensors on Arduino 1 only (set to 0 for Arduino 2/3 without sensors)
#define ENABLE_SENSORS       1

// Sensor reading interval
#define SENSOR_READ_INTERVAL 10000  // Send sensor data every 10 seconds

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
unsigned long lastSensorReadMs = 0;

// ─── SENSOR OBJECTS ───────────────────────────────────────────
#if ENABLE_SENSORS
OneWire oneWire(TEMP_SENSOR_PIN);
DallasTemperature tempSensor(&oneWire);
#endif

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

#if ENABLE_SENSORS
  // Initialize temperature sensor
  tempSensor.begin();
  Serial.println(F("AquaFeed Conveyor Node Ready (WITH SENSORS)."));
  emitJson("{\"evt\":\"READY\",\"node\":\"conveyor_sensors\"}");
#else
  Serial.println(F("AquaFeed Conveyor Node Ready."));
  emitJson("{\"evt\":\"READY\",\"node\":\"conveyor\"}");
#endif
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

#if ENABLE_SENSORS
  // Read and send sensor data periodically
  if (now - lastSensorReadMs >= SENSOR_READ_INTERVAL) {
    lastSensorReadMs = now;
    readAndSendSensorData();
  }
#endif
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

#if ENABLE_SENSORS
// ─── SENSOR READING & CALIBRATION ────────────────────────────

float readTemperature() {
  tempSensor.requestTemperatures();
  float temp = tempSensor.getTempCByIndex(0);
  if (temp == DEVICE_DISCONNECTED_C || temp < -50 || temp > 100) {
    return 25.0; // Fallback to 25°C if sensor error
  }
  return temp;
}

float readPH() {
  // Read analog value from pH sensor (typically outputs 0-14 pH as voltage)
  int rawValue = analogRead(PH_SENSOR_PIN);
  
  // Most pH sensors output 0-5V mapped to pH 0-14
  // Arduino ADC: 0-1023 for 0-5V (Uno R4: 0-3.3V on some pins, check datasheet)
  // Assuming 5V reference for pH module
  float voltage = rawValue * (5.0 / 1023.0);
  
  // Typical pH sensor: 2.5V = pH 7 (neutral)
  // Linear approximation: pH = 7 - ((voltage - 2.5) / 0.18)
  // Adjust calibration values based on your specific pH sensor module
  float ph = 7.0 - ((voltage - 2.5) / 0.18);
  
  // Clamp to valid pH range
  if (ph < 0) ph = 0;
  if (ph > 14) ph = 14;
  
  return ph;
}

float readTDS() {
  // Read analog value from TDS sensor (Total Dissolved Solids in ppm)
  int rawValue = analogRead(TDS_SENSOR_PIN);
  float voltage = rawValue * (5.0 / 1023.0);
  
  // TDS sensor typical formula (adjust based on your sensor datasheet)
  // Most TDS sensors: TDS (ppm) = (133.42 * voltage^3 - 255.86 * voltage^2 + 857.39 * voltage) * 0.5
  // Simplified linear approximation for common sensors:
  float tds = voltage * 500.0; // 0-5V maps roughly to 0-2500 ppm
  
  if (tds < 0) tds = 0;
  if (tds > 5000) tds = 5000; // Cap at reasonable max
  
  return tds;
}

float readTurbidity() {
  // Read analog value from turbidity sensor (measures water clarity in NTU)
  int rawValue = analogRead(TURBIDITY_SENSOR_PIN);
  float voltage = rawValue * (5.0 / 1023.0);
  
  // Turbidity sensors typically output HIGHER voltage for CLEARER water
  // Inverse relationship: Lower voltage = more turbid (cloudy)
  // Typical mapping: 4.5V = 0 NTU (clear), 2.5V = 500 NTU (very cloudy)
  // Formula varies by sensor model - adjust based on calibration
  float turbidity = (5.0 - voltage) * 250.0; // Simple linear approximation
  
  if (turbidity < 0) turbidity = 0;
  if (turbidity > 1000) turbidity = 1000; // Cap at max
  
  return turbidity;
}

void readAndSendSensorData() {
  // Read all sensor values
  float temperature = readTemperature();
  float ph = readPH();
  float tds = readTDS();
  float turbidity = readTurbidity();
  
  // Build JSON packet (compatible with existing SENSOR_DATA format)
  char buf[256];
  snprintf(buf, sizeof(buf),
           "{\"evt\":\"SENSOR_DATA\",\"temp\":%.1f,\"ph\":%.1f,\"tds\":%.0f,\"turb\":%.1f}",
           temperature, ph, tds, turbidity);
  
  emitJson(buf);
  
  // Also log to USB for debugging
  Serial.print(F("[SENSORS] Temp: "));
  Serial.print(temperature, 1);
  Serial.print(F("°C | pH: "));
  Serial.print(ph, 1);
  Serial.print(F(" | TDS: "));
  Serial.print(tds, 0);
  Serial.print(F(" ppm | Turbidity: "));
  Serial.print(turbidity, 1);
  Serial.println(F(" NTU"));
}

#endif
