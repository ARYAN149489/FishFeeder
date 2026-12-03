import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_classic_bluetooth/flutter_classic_bluetooth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'bluetooth_protocol.dart';
import 'firestore_service.dart';

/// Role assigned to each HC-05 Bluetooth module in a multi-Arduino setup.
enum FeederRole {
  conveyor1,
  conveyor2,
  gateServo;

  String get label {
    switch (this) {
      case FeederRole.conveyor1:
        return 'Conveyor Belt 1';
      case FeederRole.conveyor2:
        return 'Conveyor Belt 2';
      case FeederRole.gateServo:
        return 'Hopper Gate Servo';
    }
  }

  String get shortLabel {
    switch (this) {
      case FeederRole.conveyor1:
        return 'Belt 1';
      case FeederRole.conveyor2:
        return 'Belt 2';
      case FeederRole.gateServo:
        return 'Gate';
    }
  }

  String get prefAddressKey => 'hc05_${name}_address';
  String get prefNameKey => 'hc05_${name}_name';
}

/// Entry in the in-app HC-05 serial console log.
class BtLogEntry {
  final DateTime timestamp;
  final String direction; // 'TX', 'RX', or 'SYS'
  final String roleLabel;
  final String message;

  const BtLogEntry({
    required this.timestamp,
    required this.direction,
    this.roleLabel = 'ALL',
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

/// Live connection & telemetry state for a single HC-05 node.
class BtNodeState {
  final FeederRole role;
  BtcConnection? connection;
  StreamSubscription<String>? lineSub;
  StreamSubscription<BtcConnectionState>? connStateSub;
  Timer? reconnectTimer;

  BtcConnectionState connectionState = BtcConnectionState.disconnected;
  String? connectedAddress;
  String? connectedName;
  String? savedAddress;
  String? savedName;
  bool manualDisconnect = false;
  bool isConnecting = false;

  HardwareFeederState hardwareState = HardwareFeederState.idle;
  bool gateOpen = false;
  bool beltsRunning = false;
  int beltSpeed = 90;
  bool rtcSynced = false;
  int arduinoScheduleCount = 0;

  BtNodeState(this.role);

  bool get isConnected =>
      connectionState == BtcConnectionState.connected &&
      connection != null &&
      connection!.isConnected;
}

/// Singleton controller managing up to 3 simultaneous Classic Bluetooth (SPP)
/// connections (Conveyor 1, Conveyor 2, Gate Servo) and bridging events to Firestore.
class AquaBluetoothService extends ChangeNotifier {
  AquaBluetoothService._internal();
  static final AquaBluetoothService instance = AquaBluetoothService._internal();

  static const String _prefAutoReconnect = 'hc05_auto_reconnect';
  static const int _maxLogEntries = 180;

  final FlutterClassicBluetooth _bt = FlutterClassicBluetooth();
  final FirestoreService _firestore = FirestoreService();

  final Map<FeederRole, BtNodeState> _nodes = {
    for (final role in FeederRole.values) role: BtNodeState(role),
  };

  StreamSubscription<BtcDevice>? _discoverySub;
  StreamSubscription<bool>? _discoveryStateSub;
  StreamSubscription<BtcAdapterState>? _adapterStateSub;
  Timer? _coordinatedFeedTimer;
  Timer? _beltClearTimer;

  BtcAdapterState _adapterState = BtcAdapterState.unknown;
  bool _autoReconnect = true;
  bool _isScanning = false;
  String? _lastError;
  DateTime? _lastSyncTime;
  String? _activeCommandId;
  bool _initialized = false;
  bool _isCoordinatedFeeding = false;
  int _globalBeltSpeed = 90; // Matches working PWM 90 default

  List<BtcDevice> _pairedDevices = [];
  final Map<String, BtcDevice> _discoveredMap = {};
  final List<BtLogEntry> _logs = [];

  // ── Aggregate & Per-Node Getters ─────────────────────────────

  BtNodeState nodeFor(FeederRole role) => _nodes[role]!;
  List<BtNodeState> get allNodes =>
      FeederRole.values.map((r) => _nodes[r]!).toList();

  int get connectedCount => _nodes.values.where((n) => n.isConnected).length;
  bool get isConnected => connectedCount > 0;
  bool get isConnecting => _nodes.values.any((n) => n.isConnecting);
  bool get isScanning => _isScanning;
  bool get autoReconnect => _autoReconnect;
  BtcAdapterState get adapterState => _adapterState;
  String? get lastError => _lastError;
  DateTime? get lastSyncTime => _lastSyncTime;

  String? get connectedName {
    final connected = _nodes.values.where((n) => n.isConnected).toList();
    if (connected.isEmpty) return null;
    if (connected.length == 1) {
      return connected.first.connectedName ?? connected.first.role.label;
    }
    return '${connected.length} HC-05 Modules';
  }

  String? get connectedAddress => _nodes.values
      .where((n) => n.isConnected)
      .map((n) => n.connectedAddress)
      .whereType<String>()
      .join(', ');

  String? get savedAddress => _nodes.values
      .map((n) => n.savedAddress)
      .whereType<String>()
      .firstOrNull;

  String? get savedName => _nodes.values
      .map((n) => n.savedName)
      .whereType<String>()
      .firstOrNull;

  HardwareFeederState get hardwareState {
    if (_isCoordinatedFeeding) return HardwareFeederState.dispensing;
    for (final n in _nodes.values) {
      if (n.isConnected && n.hardwareState.isActiveFeeding) {
        return n.hardwareState;
      }
    }
    return isConnected ? HardwareFeederState.idle : HardwareFeederState.unknown;
  }

  bool get gateOpen =>
      _nodes[FeederRole.gateServo]!.gateOpen ||
      _nodes.values.any((n) => n.isConnected && n.gateOpen);

  bool get beltsRunning =>
      _nodes[FeederRole.conveyor1]!.beltsRunning ||
      _nodes[FeederRole.conveyor2]!.beltsRunning;

  int get beltSpeed => _globalBeltSpeed;
  bool get rtcSynced =>
      _nodes.values.any((n) => n.isConnected && n.rtcSynced);
  int get arduinoScheduleCount => _nodes.values
      .where((n) => n.isConnected)
      .fold<int>(0, (maxVal, n) => n.arduinoScheduleCount > maxVal ? n.arduinoScheduleCount : maxVal);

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

  List<BtLogEntry> get logs => List.unmodifiable(_logs);

  static bool _isLikelyHc05(BtcDevice device) {
    final name = (device.alias ?? device.name ?? '').toUpperCase();
    return name.contains('HC-05') ||
        name.contains('HC05') ||
        name.contains('HC-06') ||
        name.contains('AQUAFEED');
  }

  /// Returns which role (if any) currently owns [address].
  FeederRole? roleAssignedTo(String address) {
    for (final node in _nodes.values) {
      if (node.connectedAddress == address || node.savedAddress == address) {
        return node.role;
      }
    }
    return null;
  }

  // ── Lifecycle & Initialization ───────────────────────────────

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      _autoReconnect = prefs.getBool(_prefAutoReconnect) ?? true;
      for (final role in FeederRole.values) {
        final node = _nodes[role]!;
        node.savedAddress = prefs.getString(role.prefAddressKey);
        node.savedName = prefs.getString(role.prefNameKey);
      }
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
        if (state == BtcAdapterState.off) {
          for (final role in FeederRole.values) {
            if (_nodes[role]!.isConnected) {
              _handleUnexpectedDrop(role, 'Bluetooth adapter turned off');
            }
          }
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

      if (_autoReconnect && _adapterState == BtcAdapterState.on) {
        final perm = await _bt.checkPermissions(
          permissions: const {BtcPermission.connect},
        );
        if (perm == BtcPermissionStatus.granted ||
            perm == BtcPermissionStatus.notRequired) {
          unawaited(loadPairedDevices());
          unawaited(_autoConnectSavedNodes());
        }
      }
    } catch (e) {
      debugPrint('AquaBluetoothService init note: $e');
    }

    notifyListeners();
  }

  Future<void> _autoConnectSavedNodes() async {
    for (final role in FeederRole.values) {
      final node = _nodes[role]!;
      if (node.savedAddress != null && !node.isConnected && !node.isConnecting) {
        await connectToAddress(
          node.savedAddress!,
          role: role,
          name: node.savedName,
        );
        // Stagger RFCOMM socket openings so Android BT stack handles 2-3 links cleanly
        await Future<void>.delayed(const Duration(milliseconds: 650));
      }
    }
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
      _addLog('SYS', 'ALL', 'Could not list paired devices: $e');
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
      _addLog('SYS', 'ALL', 'Scanning for HC-05 / Bluetooth Classic modules...');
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

  // ── Multi-Node Connection Management ─────────────────────────

  Future<bool> connectToDevice(
    BtcDevice device, {
    FeederRole role = FeederRole.conveyor1,
  }) async {
    if (device.bondState != BtcBondState.bonded) {
      try {
        final caps = await _bt.getPlatformCapabilities();
        if (caps.canBondDevices) {
          _addLog('SYS', role.shortLabel, 'Pairing with ${device.displayName}...');
          await _bt.bondDevice(device.address);
          await loadPairedDevices();
        }
      } catch (e) {
        _addLog('SYS', role.shortLabel, 'Pairing notice: $e');
      }
    }
    return connectToAddress(
      device.address,
      role: role,
      name: device.displayName,
    );
  }

  Future<bool> connectToAddress(
    String address, {
    FeederRole role = FeederRole.conveyor1,
    String? name,
  }) async {
    final node = _nodes[role]!;
    if (node.isConnecting) return false;

    final readiness = await ensureReady(includeScan: false);
    if (readiness != BtReadinessStatus.ready) {
      _setError(_readinessMessage(readiness));
      return false;
    }

    // If this MAC address is currently connected under another role, disconnect it first
    for (final other in _nodes.values) {
      if (other.role != role && other.connectedAddress == address) {
        await disconnectRole(other.role);
      }
    }

    node.manualDisconnect = false;
    node.reconnectTimer?.cancel();
    node.isConnecting = true;
    node.connectionState = BtcConnectionState.connecting;
    _lastError = null;
    notifyListeners();

    await stopScan();
    await _teardownNode(role, notify: false);

    try {
      final displayLabel = name ?? address;
      _addLog('SYS', role.shortLabel, 'Connecting to $displayLabel ($address)...');

      BtcConnection conn;
      try {
        conn = await _bt.connect(
          address: address,
          uuid: BtcUuid.spp,
          secure: true,
          timeout: const Duration(seconds: 12),
        );
      } on BtcConnectionException {
        _addLog('SYS', role.shortLabel, 'Retrying with insecure RFCOMM socket...');
        conn = await _bt.connect(
          address: address,
          uuid: BtcUuid.spp,
          secure: false,
          timeout: const Duration(seconds: 12),
        );
      }

      node.connection = conn;
      node.connectedAddress = address;
      node.connectedName = name ?? address;
      node.savedAddress = address;
      node.savedName = node.connectedName;
      node.connectionState = BtcConnectionState.connected;
      node.isConnecting = false;

      _persistSavedNode(role, address, node.connectedName!);
      _attachNodeListeners(role, conn);

      _addLog('SYS', role.shortLabel, 'Connected to ${node.connectedName}');
      notifyListeners();

      unawaited(_onNodeConnectedSync(role));
      return true;
    } on BtcTimeoutException {
      _setError('${role.label}: Connection timed out. Check HC-05 power & range.');
    } on BtcDisabledException {
      _setError('Bluetooth is turned off.');
    } on BtcUnsupportedException catch (e) {
      _setError('HC-05 requires Android (${e.platform} unsupported).');
    } on BtcException catch (e) {
      _setError('${role.label}: ${e.message}');
    } catch (e) {
      _setError('${role.label} connection failed: $e');
    }

    node.isConnecting = false;
    node.connectionState = BtcConnectionState.disconnected;
    notifyListeners();
    return false;
  }

  Future<void> disconnectRole(FeederRole role) async {
    final node = _nodes[role]!;
    node.manualDisconnect = true;
    node.reconnectTimer?.cancel();
    _addLog('SYS', role.shortLabel, 'Disconnecting...');
    await _teardownNode(role);
    _updateFirestoreConnectionMeta();
  }

  Future<void> disconnectAll() async {
    for (final role in FeederRole.values) {
      if (_nodes[role]!.isConnected || _nodes[role]!.isConnecting) {
        await disconnectRole(role);
      }
    }
  }

  Future<void> reconnectSavedAll() async {
    await _autoConnectSavedNodes();
  }

  void _attachNodeListeners(FeederRole role, BtcConnection conn) {
    final node = _nodes[role]!;
    node.lineSub = conn.input.lines().listen(
      (line) => _handleIncomingLine(role, line),
      onError: (Object err) {
        _addLog('SYS', role.shortLabel, 'RX error: $err');
      },
      onDone: () {
        _handleUnexpectedDrop(role, 'Connection closed by HC-05');
      },
    );

    node.connStateSub = conn.stateStream.listen((state) {
      node.connectionState = state;
      if (state == BtcConnectionState.disconnected) {
        _handleUnexpectedDrop(role, 'Bluetooth link disconnected');
      } else {
        notifyListeners();
      }
    });
  }

  void _handleUnexpectedDrop(FeederRole role, String reason) {
    final node = _nodes[role]!;
    if (node.connectionState == BtcConnectionState.disconnected &&
        node.connection == null) {
      return;
    }
    _addLog('SYS', role.shortLabel, reason);
    unawaited(_teardownNode(role));
    _updateFirestoreConnectionMeta();

    if (!node.manualDisconnect && _autoReconnect && node.savedAddress != null) {
      node.reconnectTimer?.cancel();
      node.reconnectTimer = Timer(const Duration(seconds: 5), () {
        if (!node.isConnected && !node.isConnecting && !node.manualDisconnect) {
          unawaited(
            connectToAddress(
              node.savedAddress!,
              role: role,
              name: node.savedName,
            ),
          );
        }
      });
    }
  }

  Future<void> _teardownNode(FeederRole role, {bool notify = true}) async {
    final node = _nodes[role]!;
    await node.lineSub?.cancel();
    node.lineSub = null;
    await node.connStateSub?.cancel();
    node.connStateSub = null;

    final conn = node.connection;
    node.connection = null;
    if (conn != null) {
      try {
        await conn.close();
      } catch (_) {}
      conn.dispose();
    }

    node.connectionState = BtcConnectionState.disconnected;
    node.connectedAddress = null;
    node.connectedName = null;
    node.hardwareState = HardwareFeederState.idle;
    node.gateOpen = false;
    node.beltsRunning = false;
    if (notify) notifyListeners();
  }

  Future<void> _persistSavedNode(
    FeederRole role,
    String address,
    String name,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(role.prefAddressKey, address);
      await prefs.setString(role.prefNameKey, name);
    } catch (_) {}
  }

  // ── Initial Sync on Connect ──────────────────────────────────

  Future<void> _onNodeConnectedSync(FeederRole role) async {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final node = _nodes[role]!;
    if (!node.isConnected) return;

    await syncTimeAndSchedulesToNode(role);
    await sendToNode(role, BluetoothProtocol.encodeStatusRequest());
    _updateFirestoreConnectionMeta();
  }

  void _updateFirestoreConnectionMeta() {
    unawaited(
      _firestore
          .updateDeviceStatus(
            bluetoothConnected: isConnected,
            deviceName: connectedName ?? savedName,
            deviceAddress: connectedAddress ?? savedAddress,
            feederState: hardwareState.name,
            beltSpeed: _globalBeltSpeed,
          )
          .catchError((Object e) {
        debugPrint('Firestore meta sync note: $e');
      }),
    );
  }

  // ── Outgoing Multi-Node Commands ─────────────────────────────

  Future<bool> sendToNode(FeederRole role, String command) async {
    final node = _nodes[role]!;
    final conn = node.connection;
    if (conn == null || !node.isConnected) {
      return false;
    }
    try {
      await conn.output.writeLine(command, newline: '\n');
      _addLog('TX', role.shortLabel, command);
      return true;
    } catch (e) {
      _setError('${role.label} write failed ("$command"): $e');
      return false;
    }
  }

  Future<bool> broadcastCommand(String command) async {
    if (!isConnected) {
      _setError('No HC-05 module connected.');
      return false;
    }
    final results = await Future.wait(
      FeederRole.values
          .where((r) => _nodes[r]!.isConnected)
          .map((r) => sendToNode(r, command)),
    );
    return results.any((ok) => ok);
  }

  /// Coordinated Start Feeding across 1, 2, or 3 HC-05 nodes:
  /// 1. Starts Conveyor 1 & Conveyor 2 first so belts are moving.
  /// 2. Opens Gate Servo 400ms later.
  /// 3. If [durationSeconds] > 0, schedules coordinated stop across all nodes.
  Future<bool> startFeeding({int? durationSeconds}) async {
    _beltClearTimer?.cancel();
    _coordinatedFeedTimer?.cancel();

    final wireCmd = BluetoothProtocol.encodeStartFeed(
      durationSeconds: durationSeconds,
    );

    bool anySent = false;
    if (isConnected) {
      _isCoordinatedFeeding = true;
      notifyListeners();

      // Step 1: Start conveyor nodes first
      final beltFutures = <Future<bool>>[];
      if (_nodes[FeederRole.conveyor1]!.isConnected) {
        beltFutures.add(sendToNode(FeederRole.conveyor1, wireCmd));
      }
      if (_nodes[FeederRole.conveyor2]!.isConnected) {
        beltFutures.add(sendToNode(FeederRole.conveyor2, wireCmd));
      }
      if (beltFutures.isNotEmpty) {
        final beltResults = await Future.wait(beltFutures);
        anySent = beltResults.any((ok) => ok);
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }

      // Step 2: Open Gate Servo node
      if (_nodes[FeederRole.gateServo]!.isConnected) {
        final gateOk = await sendToNode(FeederRole.gateServo, wireCmd);
        anySent = anySent || gateOk;
      }

      // Step 3: App-side safety/coordination timer for multi-node timed runs
      if (durationSeconds != null && durationSeconds > 0 && anySent) {
        _coordinatedFeedTimer = Timer(
          Duration(seconds: durationSeconds),
          () => unawaited(stopFeeding(trigger: 'manual', durationSeconds: durationSeconds)),
        );
      }
    }

    try {
      _activeCommandId = await _firestore.sendCommand(
        'start_feeding',
        durationSeconds: durationSeconds,
        initialStatus: anySent ? 'acknowledged' : 'pending',
      );
    } catch (e) {
      debugPrint('Firestore command log note: $e');
    }

    return anySent;
  }

  /// Coordinated Stop Feeding:
  /// 1. Closes Gate Servo node immediately.
  /// 2. Keeps Conveyor 1 & 2 spinning for 1.2s to clear remaining pellets, then stops them.
  Future<bool> stopFeeding({
    String trigger = 'manual',
    int? durationSeconds,
  }) async {
    _coordinatedFeedTimer?.cancel();
    _beltClearTimer?.cancel();

    bool anySent = false;
    if (isConnected) {
      final stopCmd = BluetoothProtocol.encodeStopFeed();

      // Step 1: Close Gate Servo first
      if (_nodes[FeederRole.gateServo]!.isConnected) {
        anySent = await sendToNode(FeederRole.gateServo, stopCmd);
      }

      // Step 2: Clear conveyor belts after 1.2s delay (or immediately if no gate node)
      final hasGate = _nodes[FeederRole.gateServo]!.isConnected;
      final hasBelts = _nodes[FeederRole.conveyor1]!.isConnected ||
          _nodes[FeederRole.conveyor2]!.isConnected;

      if (hasBelts) {
        if (hasGate) {
          _beltClearTimer = Timer(const Duration(milliseconds: 1200), () async {
            await _stopConveyorNodes(stopCmd);
            _isCoordinatedFeeding = false;
            notifyListeners();
          });
        } else {
          anySent = await _stopConveyorNodes(stopCmd) || anySent;
          _isCoordinatedFeeding = false;
        }
      } else {
        _isCoordinatedFeeding = false;
      }
      notifyListeners();
    }

    try {
      await _firestore.sendCommand(
        'stop_feeding',
        initialStatus: anySent ? 'completed' : 'pending',
      );
      if (_activeCommandId != null) {
        await _firestore.updateCommandStatus(_activeCommandId!, 'completed');
        _activeCommandId = null;
      }
      if (durationSeconds != null && durationSeconds > 0 && anySent) {
        await _firestore.logFeedingEvent(
          quantityGrams: durationSeconds * 5.0,
          durationSeconds: durationSeconds,
          trigger: trigger,
          success: true,
        );
      }
    } catch (e) {
      debugPrint('Firestore stop log note: $e');
    }

    return anySent;
  }

  Future<bool> _stopConveyorNodes(String stopCmd) async {
    final futures = <Future<bool>>[];
    if (_nodes[FeederRole.conveyor1]!.isConnected) {
      futures.add(sendToNode(FeederRole.conveyor1, stopCmd));
    }
    if (_nodes[FeederRole.conveyor2]!.isConnected) {
      futures.add(sendToNode(FeederRole.conveyor2, stopCmd));
    }
    if (futures.isEmpty) return false;
    final res = await Future.wait(futures);
    return res.any((ok) => ok);
  }

  Future<bool> emergencyStop() async {
    _coordinatedFeedTimer?.cancel();
    _beltClearTimer?.cancel();
    _isCoordinatedFeeding = false;
    notifyListeners();
    return broadcastCommand(BluetoothProtocol.encodeEmergencyStop());
  }

  Future<bool> openGate() async {
    if (_nodes[FeederRole.gateServo]!.isConnected) {
      return sendToNode(FeederRole.gateServo, BluetoothProtocol.encodeGateOpen());
    }
    return broadcastCommand(BluetoothProtocol.encodeGateOpen());
  }

  Future<bool> closeGate() async {
    if (_nodes[FeederRole.gateServo]!.isConnected) {
      return sendToNode(FeederRole.gateServo, BluetoothProtocol.encodeGateClose());
    }
    return broadcastCommand(BluetoothProtocol.encodeGateClose());
  }

  Future<bool> runBeltTest({int durationSeconds = 3}) async {
    final cmd = BluetoothProtocol.encodeBeltTest(durationSeconds);
    final futures = <Future<bool>>[];
    if (_nodes[FeederRole.conveyor1]!.isConnected) {
      futures.add(sendToNode(FeederRole.conveyor1, cmd));
    }
    if (_nodes[FeederRole.conveyor2]!.isConnected) {
      futures.add(sendToNode(FeederRole.conveyor2, cmd));
    }
    if (futures.isEmpty) {
      return broadcastCommand(cmd);
    }
    final res = await Future.wait(futures);
    return res.any((ok) => ok);
  }

  Future<bool> stopBelt() async {
    final cmd = BluetoothProtocol.encodeBeltOff();
    return _stopConveyorNodes(cmd);
  }

  Future<bool> setBeltSpeed(int speed) async {
    final clamped = speed.clamp(60, 255);
    _globalBeltSpeed = clamped;
    notifyListeners();
    final cmd = BluetoothProtocol.encodeSetSpeed(clamped);
    final futures = <Future<bool>>[];
    if (_nodes[FeederRole.conveyor1]!.isConnected) {
      futures.add(sendToNode(FeederRole.conveyor1, cmd));
    }
    if (_nodes[FeederRole.conveyor2]!.isConnected) {
      futures.add(sendToNode(FeederRole.conveyor2, cmd));
    }
    if (futures.isEmpty) return broadcastCommand(cmd);
    final res = await Future.wait(futures);
    return res.any((ok) => ok);
  }

  Future<bool> syncTimeAndSchedulesToNode(FeederRole role) async {
    if (!_nodes[role]!.isConnected) return false;
    final timeOk = await sendToNode(
      role,
      BluetoothProtocol.encodeSyncTime(DateTime.now()),
    );
    try {
      final schedules = await _firestore
          .getActiveSchedules()
          .timeout(const Duration(seconds: 4));
      final schedCmd = BluetoothProtocol.encodeSyncSchedules(schedules);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final schedOk = await sendToNode(role, schedCmd);
      if (schedOk) {
        _lastSyncTime = DateTime.now();
        notifyListeners();
      }
      return timeOk && schedOk;
    } catch (e) {
      _addLog('SYS', role.shortLabel, 'Schedule sync note: $e');
      return timeOk;
    }
  }

  Future<bool> syncTimeAndSchedules() async {
    if (!isConnected) return false;
    final results = await Future.wait(
      FeederRole.values
          .where((r) => _nodes[r]!.isConnected)
          .map(syncTimeAndSchedulesToNode),
    );
    return results.any((ok) => ok);
  }

  Future<bool> sendRaw(String command, {FeederRole? targetRole}) async {
    if (targetRole != null) {
      return sendToNode(targetRole, command);
    }
    return broadcastCommand(command);
  }

  // ── Inbound Serial Handling & Firestore Bridge ───────────────

  void _handleIncomingLine(FeederRole role, String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;

    _addLog('RX', role.shortLabel, trimmed);
    final msg = ArduinoMessage.tryParse(trimmed);
    if (msg == null) return;

    final node = _nodes[role]!;
    final p = msg.payload;
    switch (msg.event) {
      case 'STATUS':
      case 'READY':
        if (p.containsKey('state')) {
          node.hardwareState =
              HardwareFeederState.fromWire(p['state']?.toString());
        }
        if (p.containsKey('gate')) node.gateOpen = p['gate'] == true;
        if (p.containsKey('belts')) node.beltsRunning = p['belts'] == true;
        if (p.containsKey('speed')) {
          node.beltSpeed = (p['speed'] as num?)?.toInt() ?? node.beltSpeed;
          _globalBeltSpeed = node.beltSpeed;
        }
        if (p.containsKey('rtc')) node.rtcSynced = p['rtc'] == true;
        if (p.containsKey('scheds')) {
          node.arduinoScheduleCount = (p['scheds'] as num?)?.toInt() ?? 0;
        }
        notifyListeners();
        break;

      case 'FEED_STARTED':
        node.hardwareState = HardwareFeederState.beltSpinup;
        notifyListeners();
        break;

      case 'FEED_COMPLETE':
        node.hardwareState = HardwareFeederState.idle;
        node.gateOpen = false;
        node.beltsRunning = false;
        notifyListeners();

        // Log completion from primary node (gateServo if present, else conveyor1)
        final shouldLog = role == FeederRole.gateServo ||
            !_nodes[FeederRole.gateServo]!.isConnected;
        if (shouldLog) {
          final durationSec = (p['duration_sec'] as num?)?.toInt() ?? 0;
          final trigger = p['trigger']?.toString() ?? 'manual';
          final estimatedGrams = (p['weight_dispensed'] as num?)?.toDouble() ??
              (durationSec > 0 ? durationSec * 5.0 : 5.0);

          unawaited(_recordCompletedFeed(
            durationSeconds: durationSec,
            quantityGrams: estimatedGrams,
            trigger: trigger,
          ));
        }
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
          _firestore
              .saveSensorReading(
                temperature: temp,
                ph: ph,
                turbidity: turb,
                tds: tds,
                feedWeight: weight,
                batteryPercent: batt,
                solarCharging: solar,
              )
              .catchError((Object e) {
            debugPrint('Sensor Firestore upload error: $e');
          }),
        );
        break;

      case 'ACK':
        final ackCmd = p['cmd']?.toString();
        if (ackCmd == 'SYNC_TIME') node.rtcSynced = true;
        if (ackCmd == 'SYNC_SCHEDULES') {
          node.arduinoScheduleCount = (p['count'] as num?)?.toInt() ?? 0;
          _lastSyncTime = DateTime.now();
        }
        if (ackCmd == 'GATE_OPEN') node.gateOpen = true;
        if (ackCmd == 'GATE_CLOSE') node.gateOpen = false;
        if (ackCmd == 'BELT_ON' || ackCmd == 'BELT_TEST') {
          node.beltsRunning = true;
        }
        if (ackCmd == 'BELT_OFF') node.beltsRunning = false;
        if (ackCmd == 'SET_SPEED') {
          node.beltSpeed = (p['val'] as num?)?.toInt() ?? node.beltSpeed;
          _globalBeltSpeed = node.beltSpeed;
        }
        notifyListeners();
        break;

      case 'ERR':
        _setError('${role.label}: ${p['msg'] ?? 'Arduino error'}');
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
      _addLog('SYS', 'DB', 'Logged ${durationSeconds}s ($trigger) feed to Firestore');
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
    _addLog('SYS', 'ERR', message);
    notifyListeners();
  }

  void _addLog(String direction, String roleLabel, String message) {
    _logs.add(
      BtLogEntry(
        timestamp: DateTime.now(),
        direction: direction,
        roleLabel: roleLabel,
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
    _coordinatedFeedTimer?.cancel();
    _beltClearTimer?.cancel();
    _discoverySub?.cancel();
    _discoveryStateSub?.cancel();
    _adapterStateSub?.cancel();
    for (final role in FeederRole.values) {
      _nodes[role]!.reconnectTimer?.cancel();
      unawaited(_teardownNode(role, notify: false));
    }
    super.dispose();
  }
}
