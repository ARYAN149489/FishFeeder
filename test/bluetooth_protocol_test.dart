import 'package:flutter_test/flutter_test.dart';
import 'package:aquafeed/models/feeding_schedule.dart';
import 'package:aquafeed/services/bluetooth_protocol.dart';

void main() {
  group('BluetoothProtocol Command Encoding', () {
    test('Encodes continuous vs timed START_FEED commands', () {
      expect(BluetoothProtocol.encodeStartFeed(), 'START_FEED');
      expect(BluetoothProtocol.encodeStartFeed(durationSeconds: 0), 'START_FEED');
      expect(BluetoothProtocol.encodeStartFeed(durationSeconds: -5), 'START_FEED');
      expect(BluetoothProtocol.encodeStartFeed(durationSeconds: 12), 'START_FEED:12');
    });

    test('Encodes stop, emergency stop, gate, and belt commands', () {
      expect(BluetoothProtocol.encodeStopFeed(), 'STOP_FEED');
      expect(BluetoothProtocol.encodeEmergencyStop(), 'EMERGENCY_STOP');
      expect(BluetoothProtocol.encodeGateOpen(), 'GATE_OPEN');
      expect(BluetoothProtocol.encodeGateClose(), 'GATE_CLOSE');
      expect(BluetoothProtocol.encodeBeltOn(), 'BELT_ON');
      expect(BluetoothProtocol.encodeBeltOff(), 'BELT_OFF');
      expect(BluetoothProtocol.encodeStatusRequest(), 'STATUS');
      expect(BluetoothProtocol.encodePing(), 'PING');
    });

    test('Clamps belt test duration and PWM speed safely', () {
      expect(BluetoothProtocol.encodeBeltTest(0), 'BELT_TEST:1');
      expect(BluetoothProtocol.encodeBeltTest(5), 'BELT_TEST:5');
      expect(BluetoothProtocol.encodeBeltTest(999), 'BELT_TEST:60');

      expect(BluetoothProtocol.encodeSetSpeed(20), 'SET_SPEED:80');
      expect(BluetoothProtocol.encodeSetSpeed(220), 'SET_SPEED:220');
      expect(BluetoothProtocol.encodeSetSpeed(300), 'SET_SPEED:255');
    });

    test('Encodes SYNC_TIME with Sunday=0 .. Saturday=6 weekday index', () {
      // 2026-12-03 is a Thursday (weekday == 4)
      final thursday = DateTime(2026, 12, 3, 14, 5, 9);
      expect(
        BluetoothProtocol.encodeSyncTime(thursday),
        'SYNC_TIME:2026,12,3,14,5,9,4',
      );

      // 2026-12-06 is a Sunday (weekday == 7 -> 0)
      final sunday = DateTime(2026, 12, 6, 8, 30, 0);
      expect(
        BluetoothProtocol.encodeSyncTime(sunday),
        'SYNC_TIME:2026,12,6,8,30,0,0',
      );
    });
  });

  group('BluetoothProtocol Day Bitmask & Schedule Sync', () {
    test('Encodes weekday bitmask accurately', () {
      expect(BluetoothProtocol.encodeDayMask(['Sun']), 1);
      expect(BluetoothProtocol.encodeDayMask(['Mon']), 2);
      expect(
        BluetoothProtocol.encodeDayMask(['Mon', 'Tue', 'Wed', 'Thu', 'Fri']),
        62,
      );
      expect(
        BluetoothProtocol.encodeDayMask(
            ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']),
        127,
      );
      expect(BluetoothProtocol.encodeDayMask([]), 0);
    });

    test('Encodes SYNC_SCHEDULES filtering inactive schedules', () {
      final now = DateTime.now();
      final list = [
        FeedingSchedule(
          time: '07:00',
          days: ['Mon', 'Wed', 'Fri'], // 2 + 8 + 32 = 42
          durationSeconds: 10,
          active: true,
          createdAt: now,
        ),
        FeedingSchedule(
          time: '12:00',
          days: ['Tue'],
          durationSeconds: 8,
          active: false, // inactive, must be omitted
          createdAt: now,
        ),
        FeedingSchedule(
          time: '18:30',
          days: ['Sun', 'Sat'], // 1 + 64 = 65
          durationSeconds: 15,
          active: true,
          createdAt: now,
        ),
      ];

      expect(
        BluetoothProtocol.encodeSyncSchedules(list),
        'SYNC_SCHEDULES:2;07:00,42,10;18:30,65,15',
      );
    });

    test('Encodes empty or all-inactive schedules as SYNC_SCHEDULES:0', () {
      final list = [
        FeedingSchedule(
          time: '07:00',
          days: ['Mon'],
          durationSeconds: 10,
          active: false,
          createdAt: DateTime.now(),
        ),
      ];
      expect(BluetoothProtocol.encodeSyncSchedules(list), 'SYNC_SCHEDULES:0');
      expect(BluetoothProtocol.encodeSyncSchedules([]), 'SYNC_SCHEDULES:0');
    });

    test('Caps SYNC_SCHEDULES at maxArduinoSchedules (10)', () {
      final many = List.generate(
        14,
        (i) => FeedingSchedule(
          time: '${(6 + i).toString().padLeft(2, '0')}:00',
          days: ['Mon'],
          durationSeconds: 5,
          active: true,
          createdAt: DateTime.now(),
        ),
      );

      final encoded = BluetoothProtocol.encodeSyncSchedules(many);
      expect(encoded.startsWith('SYNC_SCHEDULES:10;'), true);
      expect(';'.allMatches(encoded).length, 10);
    });
  });

  group('ArduinoMessage & HardwareFeederState Parsing', () {
    test('Parses valid Arduino JSON lines and rejects noise/malformed data', () {
      final statusMsg = ArduinoMessage.tryParse(
        '{"evt":"STATUS","state":"DISPENSING","gate":true,"belts":true,"speed":220}',
      );
      expect(statusMsg, isNotNull);
      expect(statusMsg!.event, 'STATUS');
      expect(statusMsg.payload['gate'], true);
      expect(statusMsg.payload['speed'], 220);

      final completeMsg = ArduinoMessage.tryParse(
        '{"evt":"FEED_COMPLETE","trigger":"scheduled","duration_sec":15}',
      );
      expect(completeMsg, isNotNull);
      expect(completeMsg!.event, 'FEED_COMPLETE');
      expect(completeMsg.payload['duration_sec'], 15);

      expect(ArduinoMessage.tryParse(''), isNull);
      expect(ArduinoMessage.tryParse('Booting...'), isNull);
      expect(ArduinoMessage.tryParse('{broken json'), isNull);
      expect(ArduinoMessage.tryParse('{"no_evt":1}'), isNull);
    });

    test('Maps wire states to HardwareFeederState accurately', () {
      expect(HardwareFeederState.fromWire('IDLE'), HardwareFeederState.idle);
      expect(HardwareFeederState.fromWire('SPINUP'),
          HardwareFeederState.beltSpinup);
      expect(HardwareFeederState.fromWire('DISPENSING'),
          HardwareFeederState.dispensing);
      expect(HardwareFeederState.fromWire('CLEARING'),
          HardwareFeederState.beltClearing);
      expect(HardwareFeederState.fromWire('BELT_TEST'),
          HardwareFeederState.beltTest);
      expect(
          HardwareFeederState.fromWire('OTHER'), HardwareFeederState.unknown);

      expect(HardwareFeederState.idle.isActiveFeeding, false);
      expect(HardwareFeederState.beltSpinup.isActiveFeeding, true);
      expect(HardwareFeederState.dispensing.isActiveFeeding, true);
      expect(HardwareFeederState.beltClearing.isActiveFeeding, true);
      expect(HardwareFeederState.beltTest.isActiveFeeding, false);
    });
  });
}
