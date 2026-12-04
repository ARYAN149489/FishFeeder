import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/sensor_reading.dart';
import '../models/feeding_schedule.dart';
import '../models/feeding_event.dart';

class FirestoreService {
  FirestoreService({FirebaseFirestore? firestore})
      : _dbOverride = firestore;

  final FirebaseFirestore? _dbOverride;
  FirebaseFirestore get _db => _dbOverride ?? FirebaseFirestore.instance;
  static const String deviceId = 'device_001';

  // Base path for the device
  String get _devicePath => 'devices/$deviceId';

  // ──────────────────────────────────────────────
  // Device Metadata
  // ──────────────────────────────────────────────

  /// Update device connection status and paired HC-05 metadata in Firestore
  Future<void> updateDeviceStatus({
    required bool bluetoothConnected,
    String? deviceName,
    String? deviceAddress,
    String? feederState,
    int? beltSpeed,
  }) async {
    final data = <String, dynamic>{
      'bluetooth_connected': bluetoothConnected,
      'last_seen': FieldValue.serverTimestamp(),
    };
    if (deviceName != null) data['bt_device_name'] = deviceName;
    if (deviceAddress != null) data['bt_device_address'] = deviceAddress;
    if (feederState != null) data['feeder_state'] = feederState;
    if (beltSpeed != null) data['belt_speed'] = beltSpeed;

    await _db.doc(_devicePath).set(data, SetOptions(merge: true));
  }

  // ──────────────────────────────────────────────
  // Sensor Readings
  // ──────────────────────────────────────────────

  /// Stream the latest sensor reading (ordered by timestamp desc, limit 1)
  Stream<SensorReading?> streamLatestSensorReading() {
    return _db
        .collection('$_devicePath/sensor_readings')
        .orderBy('timestamp', descending: true)
        .limit(1)
        .snapshots()
        .map((snapshot) {
      if (snapshot.docs.isEmpty) return null;
      return SensorReading.fromFirestore(snapshot.docs.first);
    });
  }

  /// Stream recent sensor history for charts (last 50 readings)
  Stream<List<SensorReading>> streamSensorHistory({int limit = 50}) {
    return _db
        .collection('$_devicePath/sensor_readings')
        .orderBy('timestamp', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => SensorReading.fromFirestore(doc))
            .toList());
  }

  /// Upload a sensor reading received from Arduino over Bluetooth HC-05
  Future<void> saveSensorReading({
    required double temperature,
    required double ph,
    required double turbidity,
    required double tds,
    double? feedWeight,
    int? batteryPercent,
    bool? solarCharging,
  }) async {
    final data = <String, dynamic>{
      'temperature': temperature,
      'ph': ph,
      'turbidity': turbidity,
      'tds': tds,
      'timestamp': FieldValue.serverTimestamp(),
    };
    
    // Add optional Phase 2 fields only if provided
    if (feedWeight != null) data['feed_weight'] = feedWeight;
    if (batteryPercent != null) data['battery_percent'] = batteryPercent;
    if (solarCharging != null) data['solar_charging'] = solarCharging;

    await _db.collection('$_devicePath/sensor_readings').add(data);
  }

  // ──────────────────────────────────────────────
  // Commands
  // ──────────────────────────────────────────────

  /// Record or send a feeding command ("start_feeding" or "stop_feeding")
  /// Returns the created document ID so its status can be updated when Bluetooth ACKs.
  Future<String> sendCommand(
    String type, {
    int? durationSeconds,
    String initialStatus = 'pending',
  }) async {
    final data = <String, dynamic>{
      'type': type,
      'status': initialStatus,
      'created_at': FieldValue.serverTimestamp(),
    };
    if (durationSeconds != null && durationSeconds > 0) {
      data['duration_seconds'] = durationSeconds;
    }
    final ref = await _db.collection('$_devicePath/commands').add(data);
    return ref.id;
  }

  /// Update a command's lifecycle status ("pending" -> "acknowledged" -> "completed")
  Future<void> updateCommandStatus(String commandId, String status) async {
    await _db
        .collection('$_devicePath/commands')
        .doc(commandId)
        .update({'status': status});
  }

  /// Stream the most recent command to observe device state/status
  Stream<DocumentSnapshot?> streamLatestCommand() {
    return _db
        .collection('$_devicePath/commands')
        .orderBy('created_at', descending: true)
        .limit(1)
        .snapshots()
        .map((snapshot) => snapshot.docs.isNotEmpty ? snapshot.docs.first : null);
  }

  // ──────────────────────────────────────────────
  // Schedules
  // ──────────────────────────────────────────────

  /// Stream all feeding schedules
  Stream<List<FeedingSchedule>> streamSchedules() {
    return _db
        .collection('$_devicePath/schedules')
        .orderBy('time')
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => FeedingSchedule.fromFirestore(doc))
            .toList());
  }

  /// Fetch active schedules once (e.g. for syncing to Arduino over Bluetooth)
  Future<List<FeedingSchedule>> getActiveSchedules() async {
    final snapshot = await _db
        .collection('$_devicePath/schedules')
        .where('active', isEqualTo: true)
        .get();
    return snapshot.docs
        .map((doc) => FeedingSchedule.fromFirestore(doc))
        .toList();
  }

  /// Add a new feeding schedule with duration in seconds
  Future<String> addSchedule({
    required String time,
    required List<String> days,
    required int durationSeconds,
    double? quantityGrams,
  }) async {
    final grams = quantityGrams ?? (durationSeconds * 5.0);
    final ref = await _db.collection('$_devicePath/schedules').add({
      'time': time,
      'days': days,
      'duration_seconds': durationSeconds,
      'quantity_grams': grams,
      'active': true,
      'created_at': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  /// Toggle schedule active state
  Future<void> updateScheduleActive(String scheduleId, bool active) async {
    await _db
        .collection('$_devicePath/schedules')
        .doc(scheduleId)
        .update({'active': active});
  }

  /// Delete a schedule
  Future<void> deleteSchedule(String scheduleId) async {
    await _db
        .collection('$_devicePath/schedules')
        .doc(scheduleId)
        .delete();
  }

  // ──────────────────────────────────────────────
  // Feeding History
  // ──────────────────────────────────────────────

  /// Log a completed feeding event (called when Arduino finishes dispensing via HC-05)
  Future<void> logFeedingEvent({
    required double quantityGrams,
    int? durationSeconds,
    required String trigger,
    required bool success,
    String? scheduleId,
  }) async {
    await _db.collection('$_devicePath/feeding_history').add({
      'quantity_grams': quantityGrams,
      'duration_seconds': ?durationSeconds,
      'trigger': trigger,
      'success': success,
      'timestamp': FieldValue.serverTimestamp(),
      'schedule_id': ?scheduleId,
    });
  }

  /// Stream feeding history (most recent first)
  Stream<List<FeedingEvent>> streamFeedingHistory({int limit = 50}) {
    return _db
        .collection('$_devicePath/feeding_history')
        .orderBy('timestamp', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => FeedingEvent.fromFirestore(doc))
            .toList());
  }

  // ──────────────────────────────────────────────
  // Sample Data Seeding (for testing)
  // ──────────────────────────────────────────────

  /// Seed sample data into all collections for UI testing
  Future<void> seedSampleData() async {
    debugPrint('FirestoreService: Seeding sample data to $_devicePath...');
    final batch = _db.batch();

    // Sample sensor reading
    final sensorRef =
        _db.collection('$_devicePath/sensor_readings').doc();
    batch.set(sensorRef, {
      'temperature': 26.5,
      'ph': 7.2,
      'turbidity': 12.4,
      'tds': 320.0,
      'feed_weight': 1850.0,
      'battery_percent': 78,
      'solar_charging': true,
      'timestamp': FieldValue.serverTimestamp(),
    });

    // Sample schedules
    final schedules = [
      {
        'time': '07:00',
        'days': ['Mon', 'Tue', 'Wed', 'Thu', 'Fri'],
        'duration_seconds': 10,
        'quantity_grams': 50.0,
        'active': true,
        'created_at': FieldValue.serverTimestamp(),
      },
      {
        'time': '12:30',
        'days': ['Mon', 'Wed', 'Fri'],
        'duration_seconds': 6,
        'quantity_grams': 30.0,
        'active': true,
        'created_at': FieldValue.serverTimestamp(),
      },
      {
        'time': '18:00',
        'days': ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],
        'duration_seconds': 9,
        'quantity_grams': 45.0,
        'active': false,
        'created_at': FieldValue.serverTimestamp(),
      },
    ];
    for (final schedule in schedules) {
      final ref = _db.collection('$_devicePath/schedules').doc();
      batch.set(ref, schedule);
    }

    // Sample feeding history
    final now = DateTime.now();
    final historyEntries = List.generate(20, (i) {
      final ts = now.subtract(Duration(hours: i * 6));
      final duration = 5 + (i % 4) * 3;
      return {
        'duration_seconds': duration,
        'quantity_grams': 25.0 + (i % 5) * 10.0,
        'trigger': i % 3 == 0 ? 'manual' : 'scheduled',
        'success': i != 7, // one failure for demo
        'timestamp': Timestamp.fromDate(ts),
      };
    });
    for (final entry in historyEntries) {
      final ref = _db.collection('$_devicePath/feeding_history').doc();
      batch.set(ref, entry);
    }

    await batch.commit();
    debugPrint('FirestoreService: Sample data committed successfully!');
  }

  /// Clear all data in all device subcollections for testing / fresh reset
  Future<void> clearAllData() async {
    final subcollections = [
      '$_devicePath/sensor_readings',
      '$_devicePath/schedules',
      '$_devicePath/feeding_history',
      '$_devicePath/commands',
    ];

    for (final colPath in subcollections) {
      final snapshot = await _db.collection(colPath).get();
      if (snapshot.docs.isNotEmpty) {
        // Firestore batches can hold up to 500 operations
        final batch = _db.batch();
        for (final doc in snapshot.docs) {
          batch.delete(doc.reference);
        }
        await batch.commit();
      }
    }
  }
}
