import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import '../models/sensor_reading.dart';
import '../services/firestore_service.dart';
import '../theme/app_theme.dart';

class SensorsScreen extends StatefulWidget {
  const SensorsScreen({super.key});

  @override
  State<SensorsScreen> createState() => _SensorsScreenState();
}

class _SensorsScreenState extends State<SensorsScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  String _selectedSensor = 'temperature'; // temperature, ph, tds, turbidity

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sensors, color: AppTheme.accentCyan, size: 24),
            SizedBox(width: 8),
            Text('Water Quality Sensors'),
          ],
        ),
      ),
      body: StreamBuilder<List<SensorReading>>(
        stream: _firestoreService.streamSensorHistory(limit: 50),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline,
                        size: 48, color: AppTheme.errorRed),
                    const SizedBox(height: 12),
                    const Text(
                      'Error loading sensor data',
                      style: TextStyle(color: Colors.white70, fontSize: 16),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${snapshot.error}',
                      style:
                          const TextStyle(color: Colors.white38, fontSize: 12),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            );
          }

          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(
              child: CircularProgressIndicator(color: AppTheme.accentCyan),
            );
          }

          final readings = snapshot.data ?? [];

          if (readings.isEmpty) {
            return _buildEmptyState();
          }

          final latestReading = readings.first;

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Current sensor values summary cards (2x2 grid)
                _buildCurrentValuesSummary(latestReading),
                const SizedBox(height: 24),

                // Sensor selector tabs
                const Text(
                  'Historical Trends',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 12),
                _buildSensorTabs(),
                const SizedBox(height: 16),

                // Chart for selected sensor
                _buildSensorChart(readings),
                const SizedBox(height: 24),

                // Detailed readings table
                _buildReadingsTable(readings),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.sensors_off,
              size: 64, color: Colors.white.withValues(alpha: 0.15)),
          const SizedBox(height: 16),
          const Text(
            'No sensor data yet',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 32),
            child: Text(
              'Connect HC-05 on Arduino 1 to start streaming water quality readings, or load demo data from the Dashboard.',
              style: TextStyle(color: Colors.white38, fontSize: 13),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: () async {
              await _firestoreService.seedSampleData();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: const Text('Demo sensor data loaded!'),
                    backgroundColor: AppTheme.primaryTeal,
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                );
              }
            },
            icon: const Icon(Icons.auto_awesome, size: 16),
            label: const Text('Load Demo Data'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryTeal,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCurrentValuesSummary(SensorReading reading) {
    final sensors = [
      _SensorSummaryData(
        label: 'Temperature',
        value: reading.temperature.toStringAsFixed(1),
        unit: '°C',
        icon: Icons.thermostat_rounded,
        color: const Color(0xFFFF7043),
        isGood: reading.temperature >= 24 && reading.temperature <= 29,
      ),
      _SensorSummaryData(
        label: 'pH Level',
        value: reading.ph.toStringAsFixed(1),
        unit: 'pH',
        icon: Icons.science_rounded,
        color: const Color(0xFF66BB6A),
        isGood: reading.ph >= 6.8 && reading.ph <= 8.0,
      ),
      _SensorSummaryData(
        label: 'TDS',
        value: reading.tds.toStringAsFixed(0),
        unit: 'ppm',
        icon: Icons.opacity_rounded,
        color: const Color(0xFFAB47BC),
        isGood: reading.tds < 500,
      ),
      _SensorSummaryData(
        label: 'Turbidity',
        value: reading.turbidity.toStringAsFixed(1),
        unit: 'NTU',
        icon: Icons.water_rounded,
        color: const Color(0xFF42A5F5),
        isGood: reading.turbidity < 25,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              'Current Readings',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                letterSpacing: 0.3,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _formatTimestamp(reading.timestamp),
              style: const TextStyle(
                fontSize: 12,
                color: Colors.white38,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 2.2,
          ),
          itemCount: sensors.length,
          itemBuilder: (context, index) =>
              _buildSummaryCard(sensors[index]),
        ),
      ],
    );
  }

  Widget _buildSummaryCard(_SensorSummaryData data) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.cardDark,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: data.color.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: data.color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(data.icon, size: 20, color: data.color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  data.label,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Colors.white54,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '${data.value} ${data.unit}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      data.isGood
                          ? Icons.check_circle
                          : Icons.warning_rounded,
                      size: 14,
                      color: data.isGood
                          ? AppTheme.successGreen
                          : AppTheme.warningAmber,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSensorTabs() {
    final sensors = [
      _TabData('temperature', 'Temperature', Icons.thermostat_rounded,
          const Color(0xFFFF7043)),
      _TabData('ph', 'pH Level', Icons.science_rounded,
          const Color(0xFF66BB6A)),
      _TabData('tds', 'TDS', Icons.opacity_rounded, const Color(0xFFAB47BC)),
      _TabData(
          'turbidity', 'Turbidity', Icons.water_rounded, const Color(0xFF42A5F5)),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: sensors
            .map((tab) => Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _buildSensorTab(tab),
                ))
            .toList(),
      ),
    );
  }

  Widget _buildSensorTab(_TabData tab) {
    final isSelected = _selectedSensor == tab.id;
    return GestureDetector(
      onTap: () => setState(() => _selectedSensor = tab.id),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? tab.color.withValues(alpha: 0.2)
              : AppTheme.surfaceDark,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? tab.color.withValues(alpha: 0.6)
                : Colors.white.withValues(alpha: 0.1),
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(tab.icon,
                size: 18, color: isSelected ? tab.color : Colors.white54),
            const SizedBox(width: 6),
            Text(
              tab.label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? tab.color : Colors.white54,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSensorChart(List<SensorReading> readings) {
    if (readings.length < 2) {
      return Container(
        height: 200,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppTheme.cardDark,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: AppTheme.primaryTeal.withValues(alpha: 0.15),
          ),
        ),
        child: const Text(
          'Not enough data for chart\n(need at least 2 readings)',
          style: TextStyle(color: Colors.white38, fontSize: 13),
          textAlign: TextAlign.center,
        ),
      );
    }

    // Reverse to chronological order for chart
    final chartData = readings.reversed.toList();

    // Extract values based on selected sensor
    final spots = chartData.asMap().entries.map((entry) {
      final reading = entry.value;
      double value;
      switch (_selectedSensor) {
        case 'temperature':
          value = reading.temperature;
          break;
        case 'ph':
          value = reading.ph;
          break;
        case 'tds':
          value = reading.tds;
          break;
        case 'turbidity':
          value = reading.turbidity;
          break;
        default:
          value = 0;
      }
      return FlSpot(entry.key.toDouble(), value);
    }).toList();

    final values = spots.map((s) => s.y).toList();
    final minY = values.reduce((a, b) => a < b ? a : b);
    final maxY = values.reduce((a, b) => a > b ? a : b);
    final range = maxY - minY;
    final paddedMin = (minY - range * 0.1).clamp(0.0, double.infinity);
    final paddedMax = maxY + range * 0.1;

    // Sensor-specific configs
    final config = _getSensorConfig(_selectedSensor);

    return Container(
      padding: const EdgeInsets.fromLTRB(4, 20, 16, 12),
      decoration: BoxDecoration(
        color: AppTheme.cardDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: config.color.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16, bottom: 12),
            child: Text(
              '${config.label} History (last ${chartData.length} readings)',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.white70,
              ),
            ),
          ),
          SizedBox(
            height: 220,
            child: LineChart(
              LineChartData(
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: (paddedMax - paddedMin) / 4,
                  getDrawingHorizontalLine: (value) => FlLine(
                    color: Colors.white.withValues(alpha: 0.05),
                    strokeWidth: 1,
                  ),
                ),
                titlesData: FlTitlesData(
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 44,
                      getTitlesWidget: (value, meta) {
                        return Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Text(
                            value.toStringAsFixed(config.decimals),
                            style: const TextStyle(
                              color: Colors.white24,
                              fontSize: 10,
                            ),
                            textAlign: TextAlign.right,
                          ),
                        );
                      },
                    ),
                  ),
                  bottomTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                ),
                borderData: FlBorderData(show: false),
                minY: paddedMin,
                maxY: paddedMax,
                lineBarsData: [
                  LineChartBarData(
                    spots: spots,
                    isCurved: true,
                    curveSmoothness: 0.35,
                    color: config.color,
                    barWidth: 2.5,
                    isStrokeCapRound: true,
                    dotData: FlDotData(
                      show: true,
                      getDotPainter: (spot, percent, barData, index) {
                        return FlDotCirclePainter(
                          radius: 3,
                          color: config.color,
                          strokeWidth: 1.5,
                          strokeColor: AppTheme.cardDark,
                        );
                      },
                    ),
                    belowBarData: BarAreaData(
                      show: true,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          config.color.withValues(alpha: 0.25),
                          config.color.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ],
                lineTouchData: LineTouchData(
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipItems: (touchedSpots) {
                      return touchedSpots.map((spot) {
                        final reading = chartData[spot.spotIndex];
                        return LineTooltipItem(
                          '${spot.y.toStringAsFixed(config.decimals)} ${config.unit}\n',
                          TextStyle(
                            color: config.color,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                          children: [
                            TextSpan(
                              text: DateFormat('MMM d, HH:mm')
                                  .format(reading.timestamp),
                              style: const TextStyle(
                                color: Colors.white38,
                                fontSize: 10,
                                fontWeight: FontWeight.normal,
                              ),
                            ),
                          ],
                        );
                      }).toList();
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReadingsTable(List<SensorReading> readings) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'All Readings',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            letterSpacing: 0.3,
          ),
        ),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: AppTheme.cardDark,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: AppTheme.primaryTeal.withValues(alpha: 0.15),
            ),
          ),
          child: Column(
            children: [
              // Table header
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceDark,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(16),
                  ),
                ),
                child: const Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: Text(
                        'Timestamp',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.white54,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        'Temp',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.white54,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        'pH',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.white54,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        'TDS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.white54,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        'Turb',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.white54,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              ),
              // Table rows
              ...readings.take(20).map((reading) => _buildTableRow(reading)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTableRow(SensorReading reading) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(
          top: BorderSide(color: Colors.white10, width: 0.5),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              DateFormat('MMM d, HH:mm').format(reading.timestamp),
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white70,
              ),
            ),
          ),
          Expanded(
            child: Text(
              reading.temperature.toStringAsFixed(1),
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            child: Text(
              reading.ph.toStringAsFixed(1),
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            child: Text(
              reading.tds.toStringAsFixed(0),
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            child: Text(
              reading.turbidity.toStringAsFixed(1),
              style: const TextStyle(
                fontSize: 11,
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  _SensorChartConfig _getSensorConfig(String sensor) {
    switch (sensor) {
      case 'temperature':
        return const _SensorChartConfig(
          label: 'Temperature',
          unit: '°C',
          color: Color(0xFFFF7043),
          decimals: 1,
        );
      case 'ph':
        return const _SensorChartConfig(
          label: 'pH Level',
          unit: 'pH',
          color: Color(0xFF66BB6A),
          decimals: 1,
        );
      case 'tds':
        return const _SensorChartConfig(
          label: 'TDS',
          unit: 'ppm',
          color: Color(0xFFAB47BC),
          decimals: 0,
        );
      case 'turbidity':
        return const _SensorChartConfig(
          label: 'Turbidity',
          unit: 'NTU',
          color: Color(0xFF42A5F5),
          decimals: 1,
        );
      default:
        return const _SensorChartConfig(
          label: 'Unknown',
          unit: '',
          color: Colors.white54,
          decimals: 1,
        );
    }
  }

  String _formatTimestamp(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inSeconds < 60) return '${diff.inSeconds}s ago';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

class _SensorSummaryData {
  final String label;
  final String value;
  final String unit;
  final IconData icon;
  final Color color;
  final bool isGood;

  const _SensorSummaryData({
    required this.label,
    required this.value,
    required this.unit,
    required this.icon,
    required this.color,
    required this.isGood,
  });
}

class _TabData {
  final String id;
  final String label;
  final IconData icon;
  final Color color;

  const _TabData(this.id, this.label, this.icon, this.color);
}

class _SensorChartConfig {
  final String label;
  final String unit;
  final Color color;
  final int decimals;

  const _SensorChartConfig({
    required this.label,
    required this.unit,
    required this.color,
    required this.decimals,
  });
}
