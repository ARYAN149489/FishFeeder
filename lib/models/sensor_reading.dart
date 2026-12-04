import 'package:cloud_firestore/cloud_firestore.dart';

class SensorReading {
  final String? id;
  final double temperature;
  final double ph;
  final double turbidity;
  final double tds;
  final double? feedWeight; // Optional Phase 2 sensor
  final int? batteryPercent; // Optional Phase 2 sensor
  final bool? solarCharging; // Optional Phase 2 sensor
  final DateTime timestamp;

  const SensorReading({
    this.id,
    required this.temperature,
    required this.ph,
    required this.turbidity,
    required this.tds,
    this.feedWeight,
    this.batteryPercent,
    this.solarCharging,
    required this.timestamp,
  });

  factory SensorReading.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return SensorReading(
      id: doc.id,
      temperature: (data['temperature'] ?? 0).toDouble(),
      ph: (data['ph'] ?? 0).toDouble(),
      turbidity: (data['turbidity'] ?? 0).toDouble(),
      tds: (data['tds'] ?? 0).toDouble(),
      feedWeight: data['feed_weight'] != null ? (data['feed_weight'] as num).toDouble() : null,
      batteryPercent: data['battery_percent'] != null ? (data['battery_percent'] as num).toInt() : null,
      solarCharging: data['solar_charging'],
      timestamp: _parseTimestamp(data['timestamp']),
    );
  }

  Map<String, dynamic> toMap() {
    final map = <String, dynamic>{
      'temperature': temperature,
      'ph': ph,
      'turbidity': turbidity,
      'tds': tds,
      'timestamp': FieldValue.serverTimestamp(),
    };
    
    if (feedWeight != null) map['feed_weight'] = feedWeight;
    if (batteryPercent != null) map['battery_percent'] = batteryPercent;
    if (solarCharging != null) map['solar_charging'] = solarCharging;
    
    return map;
  }

  /// Parse timestamp from either Firestore Timestamp or ISO string (REST API)
  static DateTime _parseTimestamp(dynamic value) {
    if (value == null) return DateTime.now();
    if (value is Timestamp) return value.toDate();
    if (value is String) {
      return DateTime.tryParse(value) ?? DateTime.now();
    }
    return DateTime.now();
  }
}
