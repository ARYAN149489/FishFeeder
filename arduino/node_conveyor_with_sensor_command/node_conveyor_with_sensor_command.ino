#include <OneWire.h>
#include <DallasTemperature.h>

// ARDUINO 2: TWO BO MOTORS + FOUR WATER SENSORS
// Bluetooth: 1 = Start motors, 0 = Stop motors, S = Send sensor JSON data

// Install OneWire and DallasTemperature libraries.

// L298N Motor Driver Pins
#define ENA 5
#define IN1 2
#define IN2 3
#define IN3 4
#define IN4 7
#define ENB 6

// Sensor Pins
#define PH_PIN A0
#define TDS_PIN A1
#define TURBIDITY_PIN A2
#define TEMP_PIN 9

// Temperature Sensor Setup
OneWire oneWire(TEMP_PIN);
DallasTemperature sensors(&oneWire);

// Configuration
const float VREF = 5.0;
const float ADC_MAX = 1023.0;
const int motorSpeed = 255;

// Approximate calibration values.
// Calibrate using standard solutions before relying on readings.
float phOffset = 0.0;
float phNeutralVoltage = 2.5;
float phSlope = -5.70;
float tdsCalibration = 1.0;

float temperature = 25.0;
float phValue = 0.0;
float tdsValue = 0.0;
float turbidity = 0.0;

unsigned long previousMillis = 0;
const unsigned long interval = 2000;

void setup() {
  // Serial Monitor
  Serial.begin(9600);

  // HC-05 Bluetooth on Arduino UNO R4
  Serial1.begin(9600);

  analogReadResolution(10);
  analogWriteResolution(8);

  // Motor Driver Setup
  pinMode(ENA, OUTPUT);
  pinMode(IN1, OUTPUT);
  pinMode(IN2, OUTPUT);
  pinMode(IN3, OUTPUT);
  pinMode(IN4, OUTPUT);
  pinMode(ENB, OUTPUT);

  // Sensor Setup
  pinMode(PH_PIN, INPUT);
  pinMode(TDS_PIN, INPUT);
  pinMode(TURBIDITY_PIN, INPUT);

  sensors.begin();
  sensors.setResolution(12);
  sensors.setWaitForConversion(false);
  sensors.requestTemperatures();

  stopMotors();

  Serial.println("Water Monitoring System Ready");
  Serial1.println("Water Monitoring System Ready");
}

void loop() {
  // Bluetooth Commands
  while (Serial1.available()) {
    handleCommand(Serial1.read());
  }

  // Serial Monitor Commands
  while (Serial.available()) {
    handleCommand(Serial.read());
  }

  // Read sensors every 2 seconds
  unsigned long currentMillis = millis();
  if (currentMillis - previousMillis >= interval) {
    previousMillis = currentMillis;
    readTemperature();
    readPH();
    readTDS();
    readTurbidity();
    displayReadings(Serial);
    displayReadings(Serial1);
  }
}

// COMMAND CONTROL
void handleCommand(char command) {
  if (command == '1') {
    startMotors();
    Serial.println("Motors ON");
    Serial1.println("Motors ON");
  }
  else if (command == '0') {
    stopMotors();
    Serial.println("Motors OFF");
    Serial1.println("Motors OFF");
  }
  else if (command == 'S' || command == 's') {
    // NEW: Send sensor data in JSON format for Flutter app
    readTemperature();
    readPH();
    readTDS();
    readTurbidity();
    sendSensorJSON(Serial1);  // Send to Bluetooth
    sendSensorJSON(Serial);   // Also to Serial Monitor for debugging
  }
}

// START BOTH MOTORS
void startMotors() {
  digitalWrite(IN1, HIGH);
  digitalWrite(IN2, LOW);
  digitalWrite(IN3, HIGH);
  digitalWrite(IN4, LOW);
  analogWrite(ENA, motorSpeed);
  analogWrite(ENB, motorSpeed);
}

// STOP BOTH MOTORS
void stopMotors() {
  analogWrite(ENA, 0);
  analogWrite(ENB, 0);
  digitalWrite(IN1, LOW);
  digitalWrite(IN2, LOW);
  digitalWrite(IN3, LOW);
  digitalWrite(IN4, LOW);
}

// AVERAGE ANALOG VOLTAGE
float readVoltage(int pin) {
  unsigned long total = 0;
  analogRead(pin);
  for (int i = 0; i < 30; i++) {
    total += analogRead(pin);
    delay(2);
  }
  float average = total / 30.0;
  return average * VREF / ADC_MAX;
}

// DS18B20 TEMPERATURE SENSOR
void readTemperature() {
  temperature = sensors.getTempCByIndex(0);
  sensors.requestTemperatures();
}

// PH SENSOR
void readPH() {
  float voltage = readVoltage(PH_PIN);
  // Approximate equation for common analog pH modules.
  // Adjust slope and neutral voltage after calibration.
  phValue = 7.0
          + phSlope * (voltage - phNeutralVoltage)
          + phOffset;
}

// TDS SENSOR
void readTDS() {
  float voltage = readVoltage(TDS_PIN);
  // Use 25 C if temperature sensor is disconnected.
  float compensationTemp = temperature;
  if (temperature == DEVICE_DISCONNECTED_C ||
      temperature < 0 || temperature > 100) {
    compensationTemp = 25.0;
  }

  float compensationCoefficient =
      1.0 + 0.02 * (compensationTemp - 25.0);
  float compensatedVoltage =
      voltage / compensationCoefficient;

  // Common analog TDS module equation.
  tdsValue = (
      133.42 * pow(compensatedVoltage, 3)
      - 255.86 * pow(compensatedVoltage, 2)
      + 857.39 * compensatedVoltage
      ) * 0.5 * tdsCalibration;

  if (tdsValue < 0) {
    tdsValue = 0;
  }
}

// TURBIDITY SENSOR
void readTurbidity() {
  float voltage = readVoltage(TURBIDITY_PIN);
  // Approximate curve for common analog turbidity modules.
  // Actual NTU requires sensor-specific calibration.
  if (voltage < 2.5) {
    turbidity = 3000.0;
  }
  else {
    turbidity = -1120.4 * voltage * voltage
                + 5742.3 * voltage
                - 4352.9;
  }
  turbidity = constrain(turbidity, 0.0, 3000.0);
}

// DISPLAY ALL SENSOR READINGS (Human-Readable Format)
void displayReadings(Stream &output) {
  output.println("----------------------------");
  output.print("Temperature: ");
  if (temperature == DEVICE_DISCONNECTED_C) {
    output.println("Sensor Error");
  }
  else {
    output.print(temperature, 2);
    output.println(" C");
  }

  output.print("pH (Estimated): ");
  output.println(phValue, 2);

  output.print("TDS (Estimated): ");
  output.print(tdsValue, 2);
  output.println(" ppm");

  output.print("Turbidity (Estimated): ");
  output.print(turbidity, 2);
  output.println(" NTU");

  output.println("----------------------------");
}

// NEW: Send sensor data in JSON format for Flutter app
void sendSensorJSON(Stream &output) {
  output.print("{\"evt\":\"SENSOR_DATA\",\"temp\":");
  output.print(temperature, 2);
  output.print(",\"ph\":");
  output.print(phValue, 2);
  output.print(",\"tds\":");
  output.print(tdsValue, 2);
  output.print(",\"turb\":");
  output.print(turbidity, 2);
  output.println("}");
}
