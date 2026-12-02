import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_classic_bluetooth/flutter_classic_bluetooth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'bluetooth_protocol.dart';
import 'firestore_service.dart';

/// Entry in the in-app HC-05 serial console log.
class BtLogEntry {
  final DateTime timestamp;
  final String direction; // 'TX', 'RX', or 'SYS'
  final String message;

  const BtLogEntry({
    required this.timestamp,
    required this.direction,
    required this.message,
  });
}

/// Result of checking Bluetooth hardware, permissions, and Android location state.
enum BtReadinessStatus {
  ready,
  unsupported,
  permissionDenied,
  permissionPermanentlyDenied,
  adapterDisabled,
  locationRequired,
}

/// Singleton controller managing the Classic Bluetooth (SPP) link to the
/// Arduino Uno R4 Minima + HC-05 module and bridging events to Firebase Firestore.
class AquaBluetoothService extends ChangeNotifier {
  AquaBluetoothService._internal();
  static final AquaBluetoothService instance = AquaBluetoothService._internal();

  static const String _prefDeviceAddress = 'hc05_last_address';
  static const String _prefDeviceName = 'hc05_last_name';
  static const String _prefAutoReconnect = 'hc05_auto_reconnect';
  static const int _maxLogEntries = 150;

  final FlutterClassicBluetooth _bt = FlutterClassicBluetooth();
  final FirestoreService _firestore = FirestoreService();

  // Connection & streams
  BtcConnection? _connection;
  StreamSubscription<String>? _lineSub;
  StreamSubscription<BtcConnectionState>? _connStateSub;
  StreamSubscription<BtcDevice>? _discoverySub;
  StreamSubscription<bool>? _discoveryStateSub;
  StreamSubscription<BtcAdapterState>? _adapterStateSub;
  Timer? _autoReconnectTimer;

  // Connection metadata
  BtcConnectionState _connectionState = BtcConnectionState.disconnected;
  BtcAdapterState _adapterState = BtcAdapterState.unknown;
  String? _connectedAddress;
  String? _connectedName;
  String? _savedAddress;
  String? _savedName;
  bool _autoReconnect = true;
  bool _manualDisconnect = false;
  bool _isConnecting = false;
  bool _isScanning = false;
  String? _lastError;

  // Device lists
  List<BtcDevice> _pairedDevices = [];
  final Map<String, BtcDevice> _discoveredMap = {};

  // Live Arduino hardware state
  HardwareFeederState _hardwareState = HardwareFeederState.idle;
  bool _gateOpen = false;
  bool _beltsRunning = false;
  int _beltSpeed = 220;
  bool _rtcSynced = false;
  int _arduinoScheduleCount = 0;
  DateTime? _lastSyncTime;
  String? _activeCommandId;
  bool _initialized = false;

  // Rolling serial console logs
  final List<BtLogEntry> _logs = [];

  // ── Getters ──────────────────────────────────────────────────

  BtcConnectionState get connectionState => _connectionState;
  BtcAdapterState get adapterState => _adapterState;
  bool get isConnected =>
      _connectionState == BtcConnectionState.connected &&
      _connection != null &&
      _connection!.isConnected;
  bool get isConnecting => _isConnecting;
  bool get isScanning => _isScanning;
  bool get autoReconnect => _autoReconnect;
  String? get connectedAddress => _connectedAddress;
  String? get connectedName => _connectedName;
  String? get savedAddress => _savedAddress;
  String? get savedName => _savedName;
  String? get lastError => _lastError;

  List<BtcDevice> get pairedDevices => List.unmodifiable(_pairedDevices);
  List<BtcDevice> get discoveredDevices {
    final list = _discoveredMap.values.toList();
    list.sort((a, b) {
      final aIsHc = _isLikelyHc05(a) ? 0 : 1;
      final bIsHc = _isLikelyHc05(b) ? 0 : 1;
      if (aIsHc != bIsHc) return aIsHc.compareTo(bIsHc);
      return (b.rssi ?? -1000).compareTo(a.rssi ?? -1000);
    });
    return list;
  }

  HardwareFeederState get hardwareState => _hardwareState;
  bool get gateOpen => _gateOpen;
  bool get beltsRunning => _beltsRunning;
  int get beltSpeed => _beltSpeed;
  bool get rtcSynced => _rtcSynced;
  int get arduinoScheduleCount => _arduinoScheduleCount;
  DateTime? get lastSyncTime => _lastSyncTime;
  List<BtLogEntry> get logs => List.unmodifiable(_logs);

  static bool _isLikelyHc05(BtcDevice device) {
    final name = (device.alias ?? device.name ?? '').toUpperCase();
    return name.contains('HC-05') ||
        name.contains('HC05') ||
        name.contains('HC-06') ||
        name.contains('AQUAFEED');
  }

  // ── Lifecycle & Initialization ───────────────────────────────

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      _savedAddress = prefs.getString(_prefDeviceAddress);
      _savedName = prefs.getString(_prefDeviceName);
      _autoReconnect = prefs.getBool(_prefAutoReconnect) ?? true;
    } catch (e) {
      debugPrint('AquaBluetoothService prefs load failed: $e');
    }

    if (kIsWeb) return;

    try {
      final supported = await _bt.isSupported();
      if (!supported) {
        _adapterState = BtcAdapterState.unsupported;
        notifyListeners();
        return;
      }

      _adapterState = (await _bt.isEnabled())
          ? BtcAdapterState.on
          : BtcAdapterState.off;

      _adapterStateSub = _bt.adapterState.listen((state) {
        _adapterState = state;
        if (state == BtcAdapterState.off && isConnected) {
          _handleUnexpectedDrop('Bluetooth adapter turned off');
        }
        notifyListeners();
      });

      _discoveryStateSub = _bt.discoveryState.listen((scanning) {
        _isScanning = scanning;
        notifyListeners();
      });

      _discoverySub = _bt.discoveryResults.listen((device) {
        final prev = _discoveredMap[device.address];
        _discoveredMap[device.address] =
            prev == null ? device : prev.mergedWith(device);
        notifyListeners();
      });

      // Attempt quiet auto-connect if already permitted, enabled, and saved
      if (_autoReconnect &&
          _savedAddress != null &&
          _adapterState == BtcAdapterState.on) {
        final perm = await _bt.checkPermissions(
          permissions: const {BtcPermission.connect},
        );
        if (perm == BtcPermissionStatus.granted ||
            perm == BtcPermissionStatus.notRequired) {
          unawaited(loadPairedDevices());
          unawaited(connectToAddress(_savedAddress!, name: _savedName));
        }
      }
    } catch (e) {
      debugPrint('AquaBluetoothService init note: $e');
    }

    notifyListeners();
  }

  // ── Permissions & Readiness ──────────────────────────────────

  Future<BtReadinessStatus> ensureReady({bool includeScan = true}) async {
    if (kIsWeb) return BtReadinessStatus.unsupported;

    try {
      if (!await _bt.isSupported()) {
        return BtReadinessStatus.unsupported;
      }

      final caps = await _bt.getPlatformCapabilities();
      if (caps.requiresMfiCertification) {
        return BtReadinessStatus.unsupported;
      }

      final scopes = includeScan
          ? const {BtcPermission.scan, BtcPermission.connect}
          : const {BtcPermission.connect};

      var permStatus = await _bt.checkPermissions(permissions: scopes);
      if (permStatus == BtcPermissionStatus.denied) {
        permStatus = await _bt.requestPermissions(permissions: scopes);
      }

      if (permStatus == BtcPermissionStatus.permanentlyDenied) {
        return BtReadinessStatus.permissionPermanentlyDenied;
      }
      if (permStatus == BtcPermissionStatus.denied) {
        return BtReadinessStatus.permissionDenied;
      }

      if (!await _bt.isEnabled()) {
        final enabled = await _bt.enableBluetooth();
        if (!enabled) {
          return BtReadinessStatus.adapterDisabled;
        }
      }

      if (includeScan &&
          await _bt.isLocationServiceRequired() &&
          !await _bt.isLocationServiceEnabled()) {
        return BtReadinessStatus.locationRequired;
      }

      return BtReadinessStatus.ready;
    } on BtcUnsupportedException {
      return BtReadinessStatus.unsupported;
    } on BtcPermissionException {
      return BtReadinessStatus.permissionDenied;
    } on BtcDisabledException {
      return BtReadinessStatus.adapterDisabled;
    } catch (e) {
      _setError('Bluetooth readiness check failed: $e');
      return BtReadinessStatus.unsupported;
    }
  }

  Future<bool> openSystemBluetoothSettings() => _bt.openAppSettings();
  Future<bool> openLocationSettings() => _bt.openLocationSettings();

  Future<void> setAutoReconnect(bool value) async {
    _autoReconnect = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefAutoReconnect, value);
    } catch (_) {}
    notifyListeners();
  }

  // ── Discovery & Pairing ──────────────────────────────────────

  Future<void> loadPairedDevices() async {
    try {
      final list = await _bt.getPairedDevices();
      list.sort((a, b) {
        final aIsHc = _isLikelyHc05(a) ? 0 : 1;
        final bIsHc = _isLikelyHc05(b) ? 0 : 1;
        if (aIsHc != bIsHc) return aIsHc.compareTo(bIsHc);
        return a.displayName.compareTo(b.displayName);
      });
      _pairedDevices = list;
      notifyListeners();
    } catch (e) {
      _addLog('SYS', 'Could not list paired devices: $e');
    }
  }

  Future<BtReadinessStatus> startScan() async {
    final readiness = await ensureReady(includeScan: true);
    if (readiness != BtReadinessStatus.ready) {
      return readiness;
    }

    await loadPairedDevices();
    _discoveredMap.clear();
    _lastError = null;
    notifyListeners();

    try {
      if (await _bt.isDiscovering()) {
        await _bt.stopDiscovery();
      }
      await _bt.startDiscovery();
      _addLog('SYS', 'Scanning for HC-05 / Bluetooth Classic devices...');
    } on BtcUnsupportedException catch (e) {
      _setError(
        'Bluetooth Classic discovery is not supported on ${e.platform}. '
        'HC-05 requires Android.',
      );
      return BtReadinessStatus.unsupported;
    } catch (e) {
      _setError('Scan failed: $e');
    }
    return BtReadinessStatus.ready;
  }

  Future<void> stopScan() async {
    try {
      if (await _bt.isDiscovering()) {
        await _bt.stopDiscovery();
      }
    } catch (_) {}
  }

  // ── Connection Management ────────────────────────────────────

  Future<bool> connectToDevice(BtcDevice device) async {
    if (device.bondState != BtcBondState.bonded) {
      try {
        final caps = await _bt.getPlatformCapabilities();
        if (caps.canBondDevices) {
          _addLog('SYS', 'Pairing with ${device.displayName}...');
          await _bt.bondDevice(device.address);
          await loadPairedDevices();
        }
      } catch (e) {
        _addLog('SYS', 'Pairing notice: $e');
      }
    }
    return connectToAddress(device.address, name: device.displayName);
  }

  Future<bool> connectToAddress(String address, {String? name}) async {
    if (_isConnecting) return false;

    final readiness = await ensureReady(includeScan: false);
    if (readiness != BtReadinessStatus.ready) {
      _setError(_readinessMessage(readiness));
      return false;
    }

    _manualDisconnect = false;
    _autoReconnectTimer?.cancel();
    _isConnecting = true;
    _lastError = null;
    _connectionState = BtcConnectionState.connecting;
    notifyListeners();

    await stopScan();
    await _teardownConnection(notify: false);

    try {
      final displayLabel = name ?? address;
      _addLog('SYS', 'Connecting to $displayLabel ($address)...');

      BtcConnection conn;
      try {
        conn = await _bt.connect(
          address: address,
          uuid: BtcUuid.spp,
          secure: true,
          timeout: const Duration(seconds: 12),
        );
      } on BtcConnectionException {
        // Many HC-05 clones require insecure RFCOMM sockets on newer Androids
        _addLog('SYS', 'Retrying with insecure RFCOMM socket...');
        conn = await _bt.connect(
          address: address,
          uuid: BtcUuid.spp,
          secure: false,
          timeout: const Duration(seconds: 12),
        );
      }

      _connection = conn;
      _connectedAddress = address;
      _connectedName = name ?? address;
      _savedAddress = address;
      _savedName = _connectedName;
      _connectionState = BtcConnectionState.connected;
      _isConnecting = false;

      _persistSavedDevice(address, _connectedName!);
      _attachConnectionListeners(conn);

      _addLog('SYS', 'Connected to $_connectedName');
      notifyListeners();

      // Update Firestore metadata + sync clock, schedules & fetch status
      unawaited(_onConnectedSync());
      return true;
    } on BtcTimeoutException {
      _setError('Connection timed out. Ensure HC-05 LED is blinking and in range.');
    } on BtcDisabledException {
      _setError('Bluetooth is turned off.');
    } on BtcUnsupportedException catch (e) {
      _setError(
        'HC-05 Classic Bluetooth is not supported on ${e.platform}. Use an Android device.',
      );
    } on BtcException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError('Connection failed: $e');
    }

    _isConnecting = false;
    _connectionState = BtcConnectionState.disconnected;
    notifyListeners();
    return false;
  }

  Future<void> disconnect() async {
    _manualDisconnect = true;
    _autoReconnectTimer?.cancel();
    _addLog('SYS', 'Disconnecting...');
    await _teardownConnection();
    _updateFirestoreConnectionMeta(false);
  }

  void _attachConnectionListeners(BtcConnection conn) {
    _lineSub = conn.input.lines().listen(
      _handleIncomingLine,
      onError: (Object err) {
        _addLog('SYS', 'RX error: $err');
      },
      onDone: () {
        _handleUnexpectedDrop('Connection closed by HC-05');
      },
    );

    _connStateSub = conn.stateStream.listen((state) {
      _connectionState = state;
      if (state == BtcConnectionState.disconnected) {
        _handleUnexpectedDrop('Bluetooth link disconnected');
      } else {
        notifyListeners();
      }
    });
  }

  void _handleUnexpectedDrop(String reason) {
    if (_connectionState == BtcConnectionState.disconnected &&
        _connection == null) {
      return;
    }
    _addLog('SYS', reason);
    unawaited(_teardownConnection());
    _updateFirestoreConnectionMeta(false);

    if (!_manualDisconnect && _autoReconnect && _savedAddress != null) {
      _autoReconnectTimer?.cancel();
      _autoReconnectTimer = Timer(const Duration(seconds: 4), () {
        if (!isConnected && !_isConnecting && !_manualDisconnect) {
          unawaited(connectToAddress(_savedAddress!, name: _savedName));
        }
      });
    }
  }

  Future<void> _teardownConnection({bool notify = true}) async {
    await _lineSub?.cancel();
    _lineSub = null;
    await _connStateSub?.cancel();
    _connStateSub = null;

    final conn = _connection;
    _connection = null;
    if (conn != null) {
      try {
        await conn.close();
      } catch (_) {}
      conn.dispose();
    }

    _connectionState = BtcConnectionState.disconnected;
    _connectedAddress = null;
    _connectedName = null;
    _hardwareState = HardwareFeederState.idle;
    _gateOpen = false;
    _beltsRunning = false;
    if (notify) notifyListeners();
  }

  Future<void> _persistSavedDevice(String address, String name) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefDeviceAddress, address);
      await prefs.setString(_prefDeviceName, name);
    } catch (_) {}
  }

  // ── Initial Sync on Connect ──────────────────────────────────

  Future<void> _onConnectedSync() async {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!isConnected) return;

    await syncTimeAndSchedules();
    await sendRaw(BluetoothProtocol.encodeStatusRequest());
    _updateFirestoreConnectionMeta(true);
  }

  void _updateFirestoreConnectionMeta(bool connected) {
    unawaited(
      _firestore
          .updateDeviceStatus(
            bluetoothConnected: connected,
            deviceName: _connectedName ?? _savedName,
            deviceAddress: _connectedAddress ?? _savedAddress,
            feederState: _hardwareState.name,
            beltSpeed: _beltSpeed,
          )
          .catchError((Object e) {
        debugPrint('Firestore meta sync note: $e');
      }),
    );
  }

  // ── Outgoing Hardware Commands ───────────────────────────────

  Future<bool> sendRaw(String command) async {
    final conn = _connection;
    if (conn == null || !isConnected) {
      _setError('HC-05 is not connected.');
      return false;
    }

    try {
      await conn.output.writeLine(command, newline: '\n');
      _addLog('TX', command);
      return true;
    } catch (e) {
      _setError('Failed to send "$command": $e');
      return false;
    }
  }

  /// Sends Start Feeding command directly to Arduino over HC-05 AND records
  /// the command in Firestore.
  Future<bool> startFeeding({int? durationSeconds}) async {
    final wireCmd = BluetoothProtocol.encodeStartFeed(
      durationSeconds: durationSeconds,
    );
    final sentViaBt = await sendRaw(wireCmd);

    try {
      _activeCommandId = await _firestore.sendCommand(
        'start_feeding',
        durationSeconds: durationSeconds,
        initialStatus: sentViaBt ? 'acknowledged' : 'pending',
      );
    } catch (e) {
      debugPrint('Firestore command log note: $e');
    }

    return sentViaBt;
  }

  /// Sends Stop Feeding command immediately to Arduino (closes gate + clears belts)
  /// and records to Firestore.
  Future<bool> stopFeeding() async {
    final sentViaBt = await sendRaw(BluetoothProtocol.encodeStopFeed());

    try {
      await _firestore.sendCommand(
        'stop_feeding',
        initialStatus: sentViaBt ? 'completed' : 'pending',
      );
      if (_activeCommandId != null) {
        await _firestore.updateCommandStatus(_activeCommandId!, 'completed');
        _activeCommandId = null;
      }
    } catch (e) {
      debugPrint('Firestore stop log note: $e');
    }

    return sentViaBt;
  }

  Future<bool> emergencyStop() => sendRaw(BluetoothProtocol.encodeEmergencyStop());
  Future<bool> openGate() => sendRaw(BluetoothProtocol.encodeGateOpen());
  Future<bool> closeGate() => sendRaw(BluetoothProtocol.encodeGateClose());
  Future<bool> runBeltTest({int durationSeconds = 3}) =>
      sendRaw(BluetoothProtocol.encodeBeltTest(durationSeconds));
  Future<bool> stopBelt() => sendRaw(BluetoothProtocol.encodeBeltOff());

  Future<bool> setBeltSpeed(int speed) async {
    final clamped = speed.clamp(80, 255);
    _beltSpeed = clamped;
    notifyListeners();
    return sendRaw(BluetoothProtocol.encodeSetSpeed(clamped));
  }

  /// Pushes current local phone clock and active Firestore schedules to Arduino.
  Future<bool> syncTimeAndSchedules() async {
    if (!isConnected) return false;

    final timeOk = await sendRaw(BluetoothProtocol.encodeSyncTime(DateTime.now()));

    try {
      final schedules = await _firestore
          .getActiveSchedules()
          .timeout(const Duration(seconds: 4));
      final schedCmd = BluetoothProtocol.encodeSyncSchedules(schedules);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final schedOk = await sendRaw(schedCmd);
      if (schedOk) {
        _lastSyncTime = DateTime.now();
        notifyListeners();
      }
      return timeOk && schedOk;
    } catch (e) {
      _addLog('SYS', 'Schedule fetch/sync skipped (offline?): $e');
      return timeOk;
    }
  }

  // ── Inbound Serial Handling & Firestore Bridge ───────────────

  void _handleIncomingLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;

    _addLog('RX', trimmed);
    final msg = ArduinoMessage.tryParse(trimmed);
    if (msg == null) return;

    final p = msg.payload;
    switch (msg.event) {
      case 'STATUS':
      case 'READY':
        if (p.containsKey('state')) {
          _hardwareState = HardwareFeederState.fromWire(p['state']?.toString());
        }
        if (p.containsKey('gate')) _gateOpen = p['gate'] == true;
        if (p.containsKey('belts')) _beltsRunning = p['belts'] == true;
        if (p.containsKey('speed')) {
          _beltSpeed = (p['speed'] as num?)?.toInt() ?? _beltSpeed;
        }
        if (p.containsKey('rtc')) _rtcSynced = p['rtc'] == true;
        if (p.containsKey('scheds')) {
          _arduinoScheduleCount = (p['scheds'] as num?)?.toInt() ?? 0;
        }
        notifyListeners();
        break;

      case 'FEED_STARTED':
        _hardwareState = HardwareFeederState.beltSpinup;
        notifyListeners();
        break;

      case 'FEED_COMPLETE':
        _hardwareState = HardwareFeederState.idle;
        _gateOpen = false;
        _beltsRunning = false;
        notifyListeners();

        final durationSec = (p['duration_sec'] as num?)?.toInt() ?? 0;
        final trigger = p['trigger']?.toString() ?? 'manual';
        final estimatedGrams = (p['weight_dispensed'] as num?)?.toDouble() ??
            (durationSec > 0 ? durationSec * 5.0 : 5.0);

        unawaited(_recordCompletedFeed(
          durationSeconds: durationSec,
          quantityGrams: estimatedGrams,
          trigger: trigger,
        ));
        break;

      case 'SENSOR_DATA':
        final temp = (p['temp'] as num?)?.toDouble() ?? 0.0;
        final ph = (p['ph'] as num?)?.toDouble() ?? 0.0;
        final tds = (p['tds'] as num?)?.toDouble() ?? 0.0;
        final turb = (p['turb'] as num?)?.toDouble() ?? 0.0;
        final weight = (p['weight'] as num?)?.toDouble() ?? 0.0;
        final batt = (p['batt'] as num?)?.toInt() ?? 0;
        final solar = p['solar'] == true;

        unawaited(
          _firestore.saveSensorReading(
            temperature: temp,
            ph: ph,
            turbidity: turb,
            tds: tds,
            feedWeight: weight,
            batteryPercent: batt,
            solarCharging: solar,
          ).catchError((Object e) {
            debugPrint('Sensor Firestore upload error: $e');
          }),
        );
        break;

      case 'ACK':
        final ackCmd = p['cmd']?.toString();
        if (ackCmd == 'SYNC_TIME') _rtcSynced = true;
        if (ackCmd == 'SYNC_SCHEDULES') {
          _arduinoScheduleCount = (p['count'] as num?)?.toInt() ?? 0;
          _lastSyncTime = DateTime.now();
        }
        if (ackCmd == 'GATE_OPEN') _gateOpen = true;
        if (ackCmd == 'GATE_CLOSE') _gateOpen = false;
        if (ackCmd == 'BELT_ON' || ackCmd == 'BELT_TEST') _beltsRunning = true;
        if (ackCmd == 'BELT_OFF') _beltsRunning = false;
        if (ackCmd == 'SET_SPEED') {
          _beltSpeed = (p['val'] as num?)?.toInt() ?? _beltSpeed;
        }
        notifyListeners();
        break;

      case 'ERR':
        _setError(p['msg']?.toString() ?? 'Arduino reported an error');
        break;
    }
  }

  Future<void> _recordCompletedFeed({
    required int durationSeconds,
    required double quantityGrams,
    required String trigger,
  }) async {
    try {
      await _firestore.logFeedingEvent(
        quantityGrams: quantityGrams,
        durationSeconds: durationSeconds,
        trigger: trigger,
        success: true,
      );
      if (_activeCommandId != null && trigger == 'manual') {
        await _firestore.updateCommandStatus(_activeCommandId!, 'completed');
        _activeCommandId = null;
      }
      _addLog('SYS', 'Logged ${durationSeconds}s ($trigger) feed to Firestore');
    } catch (e) {
      debugPrint('Failed to log completed feed to Firestore: $e');
    }
  }

  // ── Helpers ──────────────────────────────────────────────────

  void clearLogs() {
    _logs.clear();
    notifyListeners();
  }

  void clearError() {
    _lastError = null;
    notifyListeners();
  }

  void _setError(String message) {
    _lastError = message;
    _addLog('SYS', 'ERROR: $message');
    notifyListeners();
  }

  void _addLog(String direction, String message) {
    _logs.add(
      BtLogEntry(
        timestamp: DateTime.now(),
        direction: direction,
        message: message,
      ),
    );
    if (_logs.length > _maxLogEntries) {
      _logs.removeRange(0, _logs.length - _maxLogEntries);
    }
    notifyListeners();
  }

  static String _readinessMessage(BtReadinessStatus status) {
    switch (status) {
      case BtReadinessStatus.ready:
        return 'Ready';
      case BtReadinessStatus.unsupported:
        return 'Bluetooth Classic (HC-05) requires an Android phone.';
      case BtReadinessStatus.permissionDenied:
        return 'Bluetooth permission is required to connect to HC-05.';
      case BtReadinessStatus.permissionPermanentlyDenied:
        return 'Bluetooth permission was permanently denied. Enable it in App Settings.';
      case BtReadinessStatus.adapterDisabled:
        return 'Please turn on Bluetooth.';
      case BtReadinessStatus.locationRequired:
        return 'Turn on Location services to scan for Bluetooth devices on this Android version.';
    }
  }

  @override
  void dispose() {
    _autoReconnectTimer?.cancel();
    _discoverySub?.cancel();
    _discoveryStateSub?.cancel();
    _adapterStateSub?.cancel();
    unawaited(_teardownConnection(notify: false));
    super.dispose();
  }
}
