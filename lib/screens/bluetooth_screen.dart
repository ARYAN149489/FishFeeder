import 'package:flutter/material.dart';
import 'package:flutter_classic_bluetooth/flutter_classic_bluetooth.dart';
import '../services/bluetooth_service.dart';
import '../theme/app_theme.dart';

class BluetoothScreen extends StatefulWidget {
  const BluetoothScreen({super.key});

  @override
  State<BluetoothScreen> createState() => _BluetoothScreenState();
}

class _BluetoothScreenState extends State<BluetoothScreen> {
  final AquaBluetoothService _bt = AquaBluetoothService.instance;
  final TextEditingController _rawCmdController = TextEditingController();
  BtReadinessStatus _readiness = BtReadinessStatus.ready;
  double? _pendingSpeedSlider;

  @override
  void initState() {
    super.initState();
    _initScreen();
  }

  @override
  void dispose() {
    _rawCmdController.dispose();
    super.dispose();
  }

  Future<void> _initScreen() async {
    await _bt.init();
    final status = await _bt.ensureReady(includeScan: false);
    if (mounted) {
      setState(() => _readiness = status);
    }
    if (status == BtReadinessStatus.ready) {
      await _bt.loadPairedDevices();
    }
  }

  Future<void> _handleScan() async {
    final status = await _bt.startScan();
    if (mounted) {
      setState(() => _readiness = status);
    }
  }

  Future<void> _handleConnect(BtcDevice device) async {
    final ok = await _bt.connectToDevice(device);
    if (!mounted) return;
    if (!ok && _bt.lastError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_bt.lastError!),
          backgroundColor: AppTheme.errorRed,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bluetooth_connected_rounded,
                color: AppTheme.accentCyan, size: 22),
            SizedBox(width: 8),
            Text('HC-05 Hardware'),
          ],
        ),
        actions: [
          ListenableBuilder(
            listenable: _bt,
            builder: (context, _) {
              if (!_bt.isConnected) return const SizedBox.shrink();
              return IconButton(
                icon: const Icon(Icons.sync_rounded, color: AppTheme.accentCyan),
                tooltip: 'Sync Time & Schedules to Arduino',
                onPressed: () async {
                  final ok = await _bt.syncTimeAndSchedules();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(ok
                          ? 'Clock & schedules synced to Arduino RTC'
                          : 'Sync partially completed'),
                      backgroundColor:
                          ok ? AppTheme.successGreen : AppTheme.warningAmber,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _bt,
        builder: (context, _) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildConnectionCard(),
                if (_readiness != BtReadinessStatus.ready) ...[
                  const SizedBox(height: 12),
                  _buildReadinessCard(),
                ],
                if (_bt.lastError != null) ...[
                  const SizedBox(height: 12),
                  _buildErrorBanner(_bt.lastError!),
                ],
                const SizedBox(height: 16),
                if (_bt.isConnected) ...[
                  _buildHardwareControlsCard(),
                  const SizedBox(height: 16),
                ],
                _buildDeviceDiscoverySection(),
                const SizedBox(height: 16),
                _buildSerialConsoleCard(),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildConnectionCard() {
    final isConnected = _bt.isConnected;
    final isConnecting = _bt.isConnecting;

    final statusColor = isConnected
        ? AppTheme.successGreen
        : (isConnecting ? AppTheme.warningAmber : Colors.white54);

    final statusLabel = isConnected
        ? 'CONNECTED'
        : (isConnecting ? 'CONNECTING...' : 'DISCONNECTED');

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.cardDark,
            Color.lerp(AppTheme.cardDark, statusColor, 0.14)!,
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: statusColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  isConnected
                      ? Icons.bluetooth_connected_rounded
                      : Icons.bluetooth_rounded,
                  color: statusColor,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isConnected
                          ? (_bt.connectedName ?? 'HC-05 Controller')
                          : (_bt.savedName ?? 'No HC-05 Connected'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isConnected
                          ? (_bt.connectedAddress ?? '')
                          : (_bt.savedAddress != null
                              ? 'Last paired: ${_bt.savedAddress}'
                              : 'Pair & select your HC-05 module below'),
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white54,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: statusColor.withValues(alpha: 0.4)),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
            ],
          ),
          if (isConnected) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildInfoChip(
                  Icons.settings_input_component_rounded,
                  'State: ${_bt.hardwareState.displayLabel}',
                  AppTheme.accentCyan,
                ),
                _buildInfoChip(
                  Icons.access_time_rounded,
                  _bt.rtcSynced ? 'RTC Synced' : 'Clock Pending',
                  _bt.rtcSynced
                      ? AppTheme.successGreen
                      : AppTheme.warningAmber,
                ),
                _buildInfoChip(
                  Icons.event_repeat_rounded,
                  '${_bt.arduinoScheduleCount} Schedules on MCU',
                  AppTheme.primaryTeal,
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Switch(
                      value: _bt.autoReconnect,
                      onChanged: _bt.setAutoReconnect,
                    ),
                    const SizedBox(width: 4),
                    const Flexible(
                      child: Text(
                        'Auto-reconnect',
                        style: TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              if (isConnected)
                OutlinedButton.icon(
                  onPressed: _bt.disconnect,
                  icon: const Icon(Icons.link_off_rounded,
                      size: 16, color: AppTheme.errorRed),
                  label: const Text('Disconnect',
                      style: TextStyle(color: AppTheme.errorRed)),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                        color: AppTheme.errorRed.withValues(alpha: 0.5)),
                  ),
                )
              else if (_bt.savedAddress != null)
                ElevatedButton.icon(
                  onPressed: isConnecting
                      ? null
                      : () => _bt.connectToAddress(
                            _bt.savedAddress!,
                            name: _bt.savedName,
                          ),
                  icon: isConnecting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.bluetooth_searching_rounded, size: 16),
                  label: Text(isConnecting ? 'Connecting' : 'Reconnect'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInfoChip(IconData icon, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildReadinessCard() {
    String title = 'Bluetooth Setup Required';
    String description = '';
    String buttonLabel = 'Enable';
    VoidCallback? onTap;

    switch (_readiness) {
      case BtReadinessStatus.unsupported:
        title = 'Android Required for HC-05';
        description =
            'HC-05 uses Classic Bluetooth (SPP), which is supported on Android phones. iOS devices only support BLE/MFi hardware.';
        buttonLabel = 'Re-check';
        onTap = _initScreen;
        break;
      case BtReadinessStatus.permissionDenied:
        title = 'Bluetooth Permission Needed';
        description =
            'Allow Nearby Devices / Bluetooth permissions so AquaFeed can find and connect to your HC-05 module.';
        buttonLabel = 'Grant Permission';
        onTap = _initScreen;
        break;
      case BtReadinessStatus.permissionPermanentlyDenied:
        title = 'Permission Denied in Settings';
        description =
            'Bluetooth permission was permanently denied. Open App Settings and enable Nearby Devices.';
        buttonLabel = 'Open Settings';
        onTap = () => _bt.openSystemBluetoothSettings();
        break;
      case BtReadinessStatus.adapterDisabled:
        title = 'Bluetooth is Off';
        description = 'Turn on Bluetooth to connect to your pond feeder.';
        buttonLabel = 'Turn On';
        onTap = _initScreen;
        break;
      case BtReadinessStatus.locationRequired:
        title = 'Location Toggle Required';
        description =
            'Android 11 and below require system Location turned on to scan for nearby Bluetooth devices.';
        buttonLabel = 'Location Settings';
        onTap = () => _bt.openLocationSettings();
        break;
      case BtReadinessStatus.ready:
        break;
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.warningAmber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.warningAmber.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded,
              color: AppTheme.warningAmber, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  description,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: onTap,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.warningAmber,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
            child: Text(buttonLabel, style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(String error) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.errorRed.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.errorRed.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              error,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16, color: Colors.white54),
            onPressed: _bt.clearError,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }

  Widget _buildHardwareControlsCard() {
    final speedVal = _pendingSpeedSlider ?? _bt.beltSpeed.toDouble();
    final speedPercent = ((speedVal / 255.0) * 100).round();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.tune_rounded, color: AppTheme.accentCyan, size: 20),
                SizedBox(width: 8),
                Text(
                  'Mechanism Test & Calibration',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Conveyor Throwing Speed (ENA/ENB PWM)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Conveyor Throw Power (4 BO Motors)',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                Text(
                  '$speedPercent% (PWM ${speedVal.round()})',
                  style: const TextStyle(
                    color: AppTheme.accentCyan,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
            Slider(
              value: speedVal.clamp(80, 255),
              min: 80,
              max: 255,
              divisions: 35,
              activeColor: AppTheme.accentCyan,
              onChanged: (v) => setState(() => _pendingSpeedSlider = v),
              onChangeEnd: (v) async {
                setState(() => _pendingSpeedSlider = null);
                await _bt.setBeltSpeed(v.round());
              },
            ),
            const SizedBox(height: 8),

            // Gate Servo Test (Pin 8)
            const Text(
              'Hopper Gate Servo (Pin 8)',
              style: TextStyle(
                fontSize: 12,
                color: Colors.white54,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _bt.openGate,
                    icon: const Icon(Icons.lock_open_rounded, size: 16),
                    label: const Text('Open Gate'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _bt.gateOpen
                          ? AppTheme.successGreen
                          : Colors.white70,
                      side: BorderSide(
                        color: _bt.gateOpen
                            ? AppTheme.successGreen
                            : Colors.white24,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _bt.closeGate,
                    icon: const Icon(Icons.lock_outline_rounded, size: 16),
                    label: const Text('Close Gate'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: !_bt.gateOpen
                          ? AppTheme.accentCyan
                          : Colors.white70,
                      side: BorderSide(
                        color: !_bt.gateOpen
                            ? AppTheme.accentCyan
                            : Colors.white24,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Conveyor Belt Test (L298N Pins 2-5, 9, 10)
            const Text(
              'Conveyor Belts (L298N Pins 2–5, 9, 10)',
              style: TextStyle(
                fontSize: 12,
                color: Colors.white54,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _bt.runBeltTest(durationSeconds: 3),
                    icon: const Icon(Icons.conveyor_belt, size: 16),
                    label: const Text('Test Belts (3s)'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _bt.beltsRunning
                          ? AppTheme.warningAmber
                          : Colors.white70,
                      side: BorderSide(
                        color: _bt.beltsRunning
                            ? AppTheme.warningAmber
                            : Colors.white24,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _bt.stopBelt,
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: const Text('Stop Belts'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Emergency Stop
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _bt.emergencyStop,
                icon: const Icon(Icons.emergency_share_rounded, size: 18),
                label: const Text('EMERGENCY STOP ALL MOTORS'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.errorRed,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceDiscoverySection() {
    final paired = _bt.pairedDevices;
    final discovered = _bt.discoveredDevices;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.devices_rounded,
                    color: AppTheme.accentCyan, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'HC-05 Devices',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
                if (_bt.isScanning)
                  TextButton.icon(
                    onPressed: _bt.stopScan,
                    icon: const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppTheme.accentCyan),
                    ),
                    label: const Text('Stop',
                        style: TextStyle(color: AppTheme.accentCyan)),
                  )
                else
                  ElevatedButton.icon(
                    onPressed: _handleScan,
                    icon: const Icon(Icons.search_rounded, size: 16),
                    label: const Text('Scan'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'First-time pairing PIN for HC-05 is usually 1234 or 0000.',
              style: TextStyle(color: Colors.white38, fontSize: 11),
            ),
            const SizedBox(height: 12),
            if (paired.isNotEmpty) ...[
              const Text(
                'PAIRED DEVICES',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.white54,
                  letterSpacing: 0.8,
                ),
              ),
              const SizedBox(height: 6),
              ...paired.map((d) => _buildDeviceTile(d, isPaired: true)),
            ],
            if (discovered.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'NEARBY DISCOVERED',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.white54,
                  letterSpacing: 0.8,
                ),
              ),
              const SizedBox(height: 6),
              ...discovered.map((d) => _buildDeviceTile(d, isPaired: false)),
            ],
            if (paired.isEmpty && discovered.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: Text(
                    'Tap "Scan" to search for your HC-05 module.',
                    style: TextStyle(color: Colors.white38, fontSize: 13),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceTile(BtcDevice device, {required bool isPaired}) {
    final isCurrent = _bt.isConnected && _bt.connectedAddress == device.address;
    final nameUpper = device.displayName.toUpperCase();
    final isHc05 = nameUpper.contains('HC-05') ||
        nameUpper.contains('HC05') ||
        nameUpper.contains('AQUAFEED');

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.surfaceDark,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCurrent
              ? AppTheme.successGreen.withValues(alpha: 0.6)
              : (isHc05
                  ? AppTheme.accentCyan.withValues(alpha: 0.4)
                  : Colors.white10),
        ),
      ),
      child: ListTile(
        dense: true,
        leading: Icon(
          isCurrent
              ? Icons.bluetooth_connected_rounded
              : Icons.bluetooth_rounded,
          color: isCurrent
              ? AppTheme.successGreen
              : (isHc05 ? AppTheme.accentCyan : Colors.white54),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                device.displayName,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ),
            if (isHc05) ...[
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppTheme.accentCyan.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'HC-05',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.accentCyan,
                  ),
                ),
              ),
            ],
          ],
        ),
        subtitle: Text(
          '${device.address}'
          '${device.rssi != null ? '  •  ${device.rssi} dBm' : ''}',
          style: const TextStyle(color: Colors.white38, fontSize: 11),
        ),
        trailing: isCurrent
            ? TextButton(
                onPressed: _bt.disconnect,
                child: const Text('Disconnect',
                    style: TextStyle(color: AppTheme.errorRed, fontSize: 12)),
              )
            : ElevatedButton(
                onPressed: _bt.isConnecting
                    ? null
                    : () => _handleConnect(device),
                style: ElevatedButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  backgroundColor:
                      isPaired ? AppTheme.primaryTeal : AppTheme.cardDark,
                ),
                child: Text(
                  isPaired ? 'Connect' : 'Pair',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
      ),
    );
  }

  Widget _buildSerialConsoleCard() {
    final logs = _bt.logs.reversed.take(40).toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.terminal_rounded,
                    color: AppTheme.accentCyan, size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'HC-05 Serial Monitor',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
                if (logs.isNotEmpty)
                  TextButton(
                    onPressed: _bt.clearLogs,
                    child: const Text('Clear',
                        style: TextStyle(color: Colors.white54, fontSize: 12)),
                  ),
              ],
            ),
            if (_bt.isConnected) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _rawCmdController,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontFamily: 'monospace'),
                      decoration: const InputDecoration(
                        hintText: 'Send command (e.g. PING, STATUS, START_FEED:5)',
                        isDense: true,
                      ),
                      onSubmitted: (val) async {
                        if (val.trim().isEmpty) return;
                        await _bt.sendRaw(val.trim());
                        _rawCmdController.clear();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.send_rounded,
                        color: AppTheme.accentCyan),
                    onPressed: () async {
                      final text = _rawCmdController.text.trim();
                      if (text.isEmpty) return;
                      await _bt.sendRaw(text);
                      _rawCmdController.clear();
                    },
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(minHeight: 90, maxHeight: 200),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white10),
              ),
              child: logs.isEmpty
                  ? const Center(
                      child: Text(
                        'No serial traffic yet.',
                        style: TextStyle(color: Colors.white30, fontSize: 12),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: logs.length,
                      itemBuilder: (context, i) {
                        final entry = logs[i];
                        final color = entry.direction == 'TX'
                            ? AppTheme.accentCyan
                            : (entry.direction == 'RX'
                                ? AppTheme.successGreen
                                : AppTheme.warningAmber);
                        final time =
                            '${entry.timestamp.hour.toString().padLeft(2, '0')}:'
                            '${entry.timestamp.minute.toString().padLeft(2, '0')}:'
                            '${entry.timestamp.second.toString().padLeft(2, '0')}';
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            '[$time] ${entry.direction}: ${entry.message}',
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: color,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
