import 'package:flutter/material.dart';
import '../models/sensor_reading.dart';
import '../services/bluetooth_service.dart';
import '../services/firestore_service.dart';
import '../theme/app_theme.dart';
import 'bluetooth_screen.dart';
import 'sensors_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, this.onOpenHardware});

  final VoidCallback? onOpenHardware;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final FirestoreService _firestoreService = FirestoreService();
  final AquaBluetoothService _bt = AquaBluetoothService.instance;
  bool _isSendingCommand = false;
  bool _isProcessingData = false;
  int _selectedManualDuration = 0; // 0 = continuous until stopped

  void _openHardwareScreen() {
    if (widget.onOpenHardware != null) {
      widget.onOpenHardware!();
    } else {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const BluetoothScreen()),
      );
    }
  }

  Future<void> _sendCommand(String type, {int? durationSeconds}) async {
    setState(() => _isSendingCommand = true);
    try {
      final isStart = type == 'start_feeding';
      final bool sentDirect = isStart
          ? await _bt.startFeeding(durationSeconds: durationSeconds)
          : await _bt.stopFeeding();

      if (mounted) {
        final durationLabel = (durationSeconds != null && durationSeconds > 0)
            ? ' for ${durationSeconds}s'
            : '';
        final actionLabel = isStart ? 'Start Feeding$durationLabel' : 'Stop Feeding';
        final message = sentDirect
            ? '$actionLabel sent directly to HC-05!'
            : 'HC-05 not connected — command queued in Firestore.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(
                  sentDirect
                      ? (isStart
                          ? Icons.check_circle_outline
                          : Icons.pause_circle_outline)
                      : Icons.bluetooth_disabled_rounded,
                  color: Colors.white,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(message)),
              ],
            ),
            backgroundColor: sentDirect
                ? (isStart ? AppTheme.successGreen : AppTheme.warningAmber)
                : Colors.blueGrey.shade700,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Command failed: $e'),
            backgroundColor: AppTheme.errorRed,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSendingCommand = false);
    }
  }

  Future<void> _seedDummyData() async {
    setState(() => _isProcessingData = true);
    try {
      await _firestoreService.seedSampleData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Row(
            children: [
              Icon(Icons.auto_awesome, color: Colors.white, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text('Dummy sensor, schedule & history data seeded!'),
              ),
            ],
          ),
          backgroundColor: AppTheme.primaryTeal,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to seed data: $e'),
          backgroundColor: AppTheme.errorRed,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _isProcessingData = false);
    }
  }

  Future<void> _requestSensorData() async {
    // Check if any node is connected
    final hasConnection = _bt.isAnyNodeConnected;
    
    if (!hasConnection) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Row(
              children: [
                Icon(Icons.bluetooth_disabled, color: Colors.white, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text('No Arduino connected. Connect HC-05 first from Hardware tab.'),
                ),
              ],
            ),
            backgroundColor: AppTheme.warningAmber,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        );
      }
      return;
    }

    setState(() => _isProcessingData = true);
    
    try {
      // Send 'S' command to Arduino to request sensor data
      // Arduino will respond with JSON: {"evt":"SENSOR_DATA","temp":X,"ph":X,"tds":X,"turb":X}
      await _bt.sendRawCommand('S');
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Row(
              children: [
                Icon(Icons.sensors, color: Colors.white, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Sensor data requested! Check readings in a moment...'),
                ),
              ],
            ),
            backgroundColor: AppTheme.successGreen,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      
      // Wait a bit for Arduino to respond before resetting UI
      await Future.delayed(const Duration(milliseconds: 1500));
      
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to request sensor data: $e'),
            backgroundColor: AppTheme.errorRed,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessingData = false);
    }
  }

  Future<void> _clearAllData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.cardDark,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppTheme.warningAmber),
            SizedBox(width: 8),
            Text('Clear All Data?'),
          ],
        ),
        content: const Text(
          'This will delete all test records from sensor readings, schedules, history, and commands in Firestore.\n\nYou can re-seed dummy data anytime.',
          style: TextStyle(color: Colors.white70, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear Database'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _isProcessingData = true);
    try {
      await _firestoreService.clearAllData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Row(
            children: [
              Icon(Icons.delete_sweep, color: Colors.white, size: 20),
              SizedBox(width: 10),
              Text('All test data removed from database!'),
            ],
          ),
          backgroundColor: AppTheme.errorRed,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to clear data: $e'),
          backgroundColor: AppTheme.errorRed,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _isProcessingData = false);
    }
  }

  void _showDatabaseManagerSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.accentCyan.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.storage_rounded,
                        color: AppTheme.accentCyan, size: 22),
                  ),
                  const SizedBox(width: 12),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Database & Demo Data',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        'Firestore: devices/device_001',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white38,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 24),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryTeal.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.auto_awesome,
                      color: AppTheme.accentCyan, size: 22),
                ),
                title: const Text(
                  'Populate Dummy Data',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Adds sample sensor readings, 3 schedules, and 20 history events',
                  style: TextStyle(color: Colors.white38, fontSize: 12),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _seedDummyData();
                },
              ),
              const Divider(color: Colors.white12, height: 24),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.errorRed.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.delete_outline,
                      color: AppTheme.errorRed, size: 22),
                ),
                title: const Text(
                  'Clear All Data',
                  style: TextStyle(
                      color: AppTheme.errorRed, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Wipes all sensor readings, schedules, history & commands',
                  style: TextStyle(color: Colors.white38, fontSize: 12),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _clearAllData();
                },
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppTheme.accentCyan.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.water_drop,
                  color: AppTheme.accentCyan, size: 20),
            ),
            const SizedBox(width: 10),
            const Text(
              'AquaFeed',
              style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.5),
            ),
          ],
        ),
        actions: [
          ListenableBuilder(
            listenable: _bt,
            builder: (context, _) {
              final connected = _bt.isConnected;
              final connecting = _bt.isConnecting;
              final color = connected
                  ? AppTheme.successGreen
                  : (connecting ? AppTheme.warningAmber : Colors.white54);
              return GestureDetector(
                onTap: _openHardwareScreen,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: color.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        connected
                            ? Icons.bluetooth_connected_rounded
                            : Icons.bluetooth_rounded,
                        size: 14,
                        color: color,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        connected
                            ? '${_bt.connectedCount} HC-05'
                            : (connecting ? 'LINK...' : 'CONNECT'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: color,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          IconButton(
            icon: _isProcessingData
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.accentCyan,
                    ),
                  )
                : const Icon(Icons.tune_rounded, size: 22),
            tooltip: 'Database & Demo Controls',
            onPressed: _isProcessingData ? null : _showDatabaseManagerSheet,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: StreamBuilder<SensorReading?>(
        stream: _firestoreService.streamLatestSensorReading(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline,
                        size: 48, color: AppTheme.errorRed),
                    const SizedBox(height: 12),
                    const Text(
                      'Error connecting to Firestore',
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

          final reading = snapshot.data;

          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Status badge row
                _buildStatusBadges(reading),
                const SizedBox(height: 16),

                // Primary Dispenser & Conveyor Throwing Control
                _buildFeedingControls(),
                const SizedBox(height: 24),

                // Water Quality Sensors Section Header
                _buildSensorSectionHeader(reading),
                const SizedBox(height: 10),

                // If no reading in database, show demo callout
                if (reading == null) _buildEmptyStateBanner(),

                // Sensor reading cards — 4 real sensors in a 2×2 grid
                _buildSensorGrid(reading),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSensorSectionHeader(SensorReading? reading) {
    return Row(
      children: [
        const Text(
          'Pond Water Quality',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            letterSpacing: 0.3,
          ),
        ),
        const Spacer(),
        // "Read Sensors Now" button to request immediate sensor data
        GestureDetector(
          onTap: _isProcessingData ? null : _requestSensorData,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: _isProcessingData
                  ? Colors.white.withValues(alpha: 0.05)
                  : AppTheme.successGreen.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _isProcessingData
                    ? Colors.white.withValues(alpha: 0.1)
                    : AppTheme.successGreen.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _isProcessingData
                    ? const SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white54,
                        ),
                      )
                    : const Icon(Icons.sensors,
                        size: 12, color: AppTheme.successGreen),
                const SizedBox(width: 4),
                Text(
                  _isProcessingData ? 'Reading...' : 'Read Now',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _isProcessingData
                        ? Colors.white54
                        : AppTheme.successGreen,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        // "View History" button navigates to dedicated sensor screen
        GestureDetector(
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const SensorsScreen()),
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: AppTheme.accentCyan.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: AppTheme.accentCyan.withValues(alpha: 0.3)),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'History & Charts',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.accentCyan,
                  ),
                ),
                SizedBox(width: 4),
                Icon(Icons.arrow_forward_ios_rounded,
                    size: 10, color: AppTheme.accentCyan),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyStateBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.primaryTeal.withValues(alpha: 0.25),
            AppTheme.cardDark,
          ],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppTheme.accentCyan.withValues(alpha: 0.35),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppTheme.accentCyan.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.sensors,
                    color: AppTheme.accentCyan, size: 18),
              ),
              const SizedBox(width: 10),
              const Text(
                'No Live Sensor Data',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Connect HC-05 on Arduino 1 to stream live pH, TDS, turbidity, and temperature readings. Or load sample data to preview the UI.',
            style: TextStyle(color: Colors.white60, fontSize: 12, height: 1.4),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: _isProcessingData ? null : _seedDummyData,
                icon: const Icon(Icons.auto_awesome, size: 16),
                label: const Text('Add Dummy Data',
                    style: TextStyle(fontSize: 13)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryTeal,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _isProcessingData ? null : _clearAllData,
                icon: const Icon(Icons.delete_outline,
                    size: 16, color: Colors.white54),
                label: const Text('Clear DB',
                    style: TextStyle(color: Colors.white70, fontSize: 13)),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Colors.white24),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBadges(SensorReading? reading) {
    return Row(
      children: [
        // Live / Offline indicator
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: reading != null
                ? AppTheme.successGreen.withValues(alpha: 0.15)
                : AppTheme.errorRed.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: reading != null
                  ? AppTheme.successGreen.withValues(alpha: 0.4)
                  : AppTheme.errorRed.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: reading != null
                      ? AppTheme.successGreen
                      : AppTheme.errorRed,
                  boxShadow: reading != null
                      ? [
                          BoxShadow(
                            color:
                                AppTheme.successGreen.withValues(alpha: 0.6),
                            blurRadius: 6,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: 7),
              Text(
                reading != null ? 'LIVE' : 'OFFLINE',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: reading != null
                      ? AppTheme.successGreen
                      : AppTheme.errorRed,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),

        // Sensor source badge
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: AppTheme.primaryTeal.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: AppTheme.primaryTeal.withValues(alpha: 0.3),
            ),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.sensors, size: 13, color: AppTheme.accentCyan),
              SizedBox(width: 5),
              Text(
                'ARDUINO 1',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.accentCyan,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
        ),

        const Spacer(),
        if (reading != null)
          Text(
            _formatTimestamp(reading.timestamp),
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
      ],
    );
  }

  Widget _buildSensorGrid(SensorReading? reading) {
    // Determine pH status
    String? phStatus;
    if (reading != null) {
      if (reading.ph >= 6.8 && reading.ph <= 8.0) {
        phStatus = 'Optimal';
      } else if (reading.ph < 6.0 || reading.ph > 9.0) {
        phStatus = 'Danger';
      } else {
        phStatus = 'Check';
      }
    }

    // Determine turbidity status
    String? turbStatus;
    if (reading != null) {
      if (reading.turbidity < 25) {
        turbStatus = 'Clear';
      } else if (reading.turbidity < 100) {
        turbStatus = 'Murky';
      } else {
        turbStatus = 'Cloudy';
      }
    }

    final items = [
      _SensorCardData(
        icon: Icons.thermostat_rounded,
        label: 'Temperature',
        value: reading != null ? reading.temperature.toStringAsFixed(1) : '--',
        unit: '°C',
        color: const Color(0xFFFF7043),
        status: reading != null
            ? (reading.temperature >= 24 && reading.temperature <= 29
                ? 'Optimal'
                : 'Check')
            : null,
        range: '24–29 °C',
      ),
      _SensorCardData(
        icon: Icons.science_rounded,
        label: 'pH Level',
        value: reading != null ? reading.ph.toStringAsFixed(1) : '--',
        unit: 'pH',
        color: const Color(0xFF66BB6A),
        status: phStatus,
        range: '6.8–8.0',
      ),
      _SensorCardData(
        icon: Icons.water_rounded,
        label: 'Turbidity',
        value:
            reading != null ? reading.turbidity.toStringAsFixed(1) : '--',
        unit: 'NTU',
        color: const Color(0xFF42A5F5),
        status: turbStatus,
        range: '< 25 NTU',
      ),
      _SensorCardData(
        icon: Icons.opacity_rounded,
        label: 'TDS',
        value: reading != null ? reading.tds.toStringAsFixed(0) : '--',
        unit: 'ppm',
        color: const Color(0xFFAB47BC),
        status: reading != null
            ? (reading.tds < 500 ? 'Good' : 'High')
            : null,
        range: '< 500 ppm',
      ),
    ];

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.15,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) => _buildSensorCard(items[index]),
    );
  }

  Widget _buildSensorCard(_SensorCardData data) {
    final statusOk = data.status == 'Optimal' ||
        data.status == 'Clear' ||
        data.status == 'Good';
    final statusBad = data.status == 'Danger' ||
        data.status == 'Cloudy' ||
        data.status == 'High';
    final statusColor = statusOk
        ? AppTheme.successGreen
        : (statusBad ? AppTheme.errorRed : AppTheme.warningAmber);

    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const SensorsScreen()),
      ),
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              AppTheme.cardDark,
              Color.lerp(AppTheme.cardDark, data.color, 0.1)!,
            ],
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: data.color.withValues(alpha: 0.28),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: data.color.withValues(alpha: 0.08),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // Icon + unit badge
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: data.color.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(data.icon, size: 18, color: data.color),
                ),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: data.color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: data.color.withValues(alpha: 0.3),
                      width: 1,
                    ),
                  ),
                  child: Text(
                    data.unit,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: data.color,
                    ),
                  ),
                ),
              ],
            ),

            // Value + label + status
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    data.value,
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1.1,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        data.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.white54,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (data.status != null) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          data.status!,
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            color: statusColor,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  data.range,
                  style: const TextStyle(
                    fontSize: 10,
                    color: Colors.white24,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFeedingControls() {
    return ListenableBuilder(
      listenable: _bt,
      builder: (context, _) {
        final btConnected = _bt.isConnected;
        final hwState = _bt.hardwareState;
        final isActiveFeeding = hwState.isActiveFeeding;
        final beltPowerPercent = ((_bt.beltSpeed / 255.0) * 100).round();

        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppTheme.cardDark,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: isActiveFeeding
                  ? AppTheme.successGreen.withValues(alpha: 0.5)
                  : AppTheme.primaryTeal.withValues(alpha: 0.25),
              width: 1.3,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Text(
                        'Dispenser & Thrower',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          letterSpacing: 0.3,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: (btConnected
                                  ? (isActiveFeeding
                                      ? AppTheme.successGreen
                                      : AppTheme.accentCyan)
                                  : AppTheme.warningAmber)
                              .withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: (btConnected
                                    ? (isActiveFeeding
                                        ? AppTheme.successGreen
                                        : AppTheme.accentCyan)
                                    : AppTheme.warningAmber)
                                .withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          btConnected ? hwState.displayLabel : 'BT OFFLINE',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: btConnected
                                ? (isActiveFeeding
                                    ? AppTheme.successGreen
                                    : AppTheme.accentCyan)
                                : AppTheme.warningAmber,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_isSendingCommand)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppTheme.accentCyan,
                      ),
                    ),
                ],
              ),
              if (!btConnected) ...[
                const SizedBox(height: 10),
                InkWell(
                  onTap: _openHardwareScreen,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppTheme.warningAmber.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppTheme.warningAmber.withValues(alpha: 0.3),
                      ),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.bluetooth_searching_rounded,
                            size: 16, color: AppTheme.warningAmber),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Tap to connect HC-05 for direct gate & conveyor control',
                            style: TextStyle(
                                color: Colors.white70, fontSize: 12),
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded,
                            size: 18, color: AppTheme.warningAmber),
                      ],
                    ),
                  ),
                ),
              ] else ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text(
                      'Conveyor Power: $beltPowerPercent%',
                      style: const TextStyle(
                          color: Colors.white54, fontSize: 12),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'Gate: ${_bt.gateOpen ? "OPEN" : "CLOSED"}',
                      style: TextStyle(
                        color: _bt.gateOpen
                            ? AppTheme.successGreen
                            : Colors.white54,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),

              // Duration selector row
              const Text(
                'Dispense Duration Mode',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: Colors.white54,
                ),
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildDurationChip(0, 'Continuous'),
                    const SizedBox(width: 6),
                    _buildDurationChip(5, '5 sec'),
                    const SizedBox(width: 6),
                    _buildDurationChip(10, '10 sec'),
                    const SizedBox(width: 6),
                    _buildDurationChip(15, '15 sec'),
                    const SizedBox(width: 6),
                    _buildDurationChip(30, '30 sec'),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Start / Stop Buttons
              Row(
                children: [
                  Expanded(
                    child: _buildCommandButton(
                      icon: Icons.play_arrow_rounded,
                      label: _selectedManualDuration > 0
                          ? 'Start (${_selectedManualDuration}s)'
                          : 'Start Feeding',
                      color: AppTheme.successGreen,
                      isActive: isActiveFeeding,
                      onPressed: _isSendingCommand
                          ? null
                          : () => _sendCommand(
                                'start_feeding',
                                durationSeconds: _selectedManualDuration > 0
                                    ? _selectedManualDuration
                                    : null,
                              ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildCommandButton(
                      icon: Icons.stop_rounded,
                      label: 'Stop Feeding',
                      color: AppTheme.errorRed,
                      isActive: !isActiveFeeding,
                      onPressed: _isSendingCommand
                          ? null
                          : () => _sendCommand('stop_feeding'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDurationChip(int seconds, String label) {
    final isSelected = _selectedManualDuration == seconds;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (selected) {
        if (selected) setState(() => _selectedManualDuration = seconds);
      },
      selectedColor: AppTheme.accentCyan.withValues(alpha: 0.25),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
        color: isSelected ? AppTheme.accentCyan : Colors.white60,
      ),
      side: BorderSide(
        color: isSelected ? AppTheme.accentCyan : Colors.white12,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    );
  }

  Widget _buildCommandButton({
    required IconData icon,
    required String label,
    required Color color,
    bool isActive = false,
    required VoidCallback? onPressed,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            color: color.withValues(alpha: isActive ? 0.24 : 0.14),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: color.withValues(alpha: isActive ? 0.8 : 0.35),
              width: isActive ? 2.0 : 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: isActive ? 0.22 : 0.1),
                blurRadius: isActive ? 12 : 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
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

class _SensorCardData {
  final IconData icon;
  final String label;
  final String value;
  final String unit;
  final Color color;
  final String? status;
  final String range;

  const _SensorCardData({
    required this.icon,
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
    this.status,
    required this.range,
  });
}
