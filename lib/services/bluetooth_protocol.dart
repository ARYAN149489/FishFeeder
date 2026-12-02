import 'dart:convert';
import '../models/feeding_schedule.dart';

/// Lifecycle state reported by the Arduino Uno R4 dispenser controller.
enum HardwareFeederState {
  idle,
  beltSpinup,
  dispensing,
  beltClearing,
  beltTest,
  unknown;

  static HardwareFeederState fromWire(String? raw) {
    switch (raw?.toUpperCase()) {
      case 'IDLE':
        return HardwareFeederState.idle;
      case 'SPINUP':
        return HardwareFeederState.beltSpinup;
      case 'DISPENSING':
        return HardwareFeederState.dispensing;
      case 'CLEARING':
        return HardwareFeederState.beltClearing;
      case 'BELT_TEST':
        return HardwareFeederState.beltTest;
      default:
        return HardwareFeederState.unknown;
    }
  }

  String get displayLabel {
    switch (this) {
      case HardwareFeederState.idle:
        return 'READY';
      case HardwareFeederState.beltSpinup:
        return 'SPINNING UP BELTS';
      case HardwareFeederState.dispensing:
        return 'DISPENSING';
      case HardwareFeederState.beltClearing:
        return 'CLEARING BELTS';
      case HardwareFeederState.beltTest:
        return 'BELT TEST';
      case HardwareFeederState.unknown:
        return 'CONNECTED';
    }
  }

  bool get isActiveFeeding =>
      this == HardwareFeederState.beltSpinup ||
      this == HardwareFeederState.dispensing ||
      this == HardwareFeederState.beltClearing;
}

/// Parsed inbound message from Arduino over HC-05 serial.
class ArduinoMessage {
  final String event;
  final Map<String, dynamic> payload;

  const ArduinoMessage({required this.event, required this.payload});

  /// Parses a single trimmed line from the HC-05 serial stream.
  /// Returns null if the line is empty or not valid JSON.
  static ArduinoMessage? tryParse(String rawLine) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('{')) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) return null;
      final evt = decoded['evt']?.toString() ?? decoded['cmd']?.toString();
      if (evt == null || evt.isEmpty) return null;
      return ArduinoMessage(event: evt, payload: decoded);
    } catch (_) {
      return null;
    }
  }
}

/// Pure wire-protocol encoder/decoder shared between the Flutter app and
/// Arduino Uno R4 firmware (`aquafeed_main.ino`).
class BluetoothProtocol {
  static const List<String> dayAbbreviations = [
    'Sun',
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
  ];

  static const int maxArduinoSchedules = 10;

  /// Encodes a Start Feeding command.
  /// If [durationSeconds] is null or <= 0, starts continuous feeding.
  static String encodeStartFeed({int? durationSeconds}) {
    if (durationSeconds != null && durationSeconds > 0) {
      return 'START_FEED:$durationSeconds';
    }
    return 'START_FEED';
  }

  static String encodeStopFeed() => 'STOP_FEED';
  static String encodeEmergencyStop() => 'EMERGENCY_STOP';
  static String encodeGateOpen() => 'GATE_OPEN';
  static String encodeGateClose() => 'GATE_CLOSE';
  static String encodeBeltOn() => 'BELT_ON';
  static String encodeBeltOff() => 'BELT_OFF';
  static String encodeBeltTest(int durationSeconds) =>
      'BELT_TEST:${durationSeconds.clamp(1, 60)}';
  static String encodeSetSpeed(int pwmSpeed) =>
      'SET_SPEED:${pwmSpeed.clamp(80, 255)}';
  static String encodeStatusRequest() => 'STATUS';
  static String encodePing() => 'PING';

  /// Encodes local date/time into `SYNC_TIME:YYYY,MM,DD,HH,mm,ss,wday`
  /// where `wday` matches DateTime weekday converted to 0=Sun..6=Sat.
  static String encodeSyncTime(DateTime localTime) {
    final wday = localTime.weekday % 7; // DateTime.sunday == 7 -> 0
    return 'SYNC_TIME:'
        '${localTime.year},'
        '${localTime.month},'
        '${localTime.day},'
        '${localTime.hour},'
        '${localTime.minute},'
        '${localTime.second},'
        '$wday';
  }

  /// Converts a list of day abbreviations (e.g. `['Mon', 'Fri']`) into a 7-bit
  /// weekday bitmask (`Sun=1, Mon=2, Tue=4, Wed=8, Thu=16, Fri=32, Sat=64`).
  static int encodeDayMask(List<String> days) {
    var mask = 0;
    for (final day in days) {
      final index = dayAbbreviations.indexOf(day);
      if (index >= 0) {
        mask |= (1 << index);
      }
    }
    return mask;
  }

  /// Encodes active schedules into compact wire format:
  /// `SYNC_SCHEDULES:<count>;<HH:mm>,<dayMask>,<durationSeconds>;...`
  static String encodeSyncSchedules(List<FeedingSchedule> schedules) {
    final active = schedules
        .where((s) => s.active && s.durationSeconds > 0)
        .take(maxArduinoSchedules)
        .toList();

    if (active.isEmpty) {
      return 'SYNC_SCHEDULES:0';
    }

    final buffer = StringBuffer('SYNC_SCHEDULES:${active.length}');
    for (final s in active) {
      final mask = encodeDayMask(s.days);
      final duration = s.durationSeconds.clamp(1, 300);
      buffer.write(';${s.time},$mask,$duration');
    }
    return buffer.toString();
  }
}
