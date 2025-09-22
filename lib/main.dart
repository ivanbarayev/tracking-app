import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:workmanager/workmanager.dart';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

// Background message handler
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  print('Handling a background message: ${message.messageId}');
}

// Background task handler
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      await LocationService.sendLocationInBackground();
      return Future.value(true);
    } catch (e) {
      print('Background task error: $e');
      return Future.value(false);
    }
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  
  // Initialize Firebase Messaging
  FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
  
  // Initialize Workmanager for background tasks
  await Workmanager().initialize(callbackDispatcher, isInDebugMode: false);
  
  runApp(const TrackingApp());
}

class TrackingApp extends StatelessWidget {
  const TrackingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tracking App',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _uqIdController = TextEditingController();
  final TextEditingController _fcTokenController = TextEditingController();
  
  Timer? _locationTimer;
  bool _isLocationServiceActive = false;
  String _statusMessage = 'Location service stopped';

  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    // Generate unique ID on app start
    final uqId = const Uuid().v4().substring(0, 8);
    _uqIdController.text = uqId;
    
    // Initialize Firebase and get FCM token
    await _initializeFCM();
    
    // Request permissions
    await _requestPermissions();
    
    // Load saved data
    await _loadSavedData();
  }

  Future<void> _initializeFCM() async {
    try {
      FirebaseMessaging messaging = FirebaseMessaging.instance;
      
      // Request permission for notifications
      NotificationSettings settings = await messaging.requestPermission(
        alert: true,
        announcement: false,
        badge: true,
        carPlay: false,
        criticalAlert: false,
        provisional: false,
        sound: true,
      );

      if (settings.authorizationStatus == AuthorizationStatus.authorized) {
        print('User granted permission');
      }

      // Get FCM token
      String? token = await messaging.getToken();
      if (token != null) {
        _fcTokenController.text = token;
        print('FCM Token: $token');
      }

      // Listen for token refresh
      messaging.onTokenRefresh.listen((newToken) {
        _fcTokenController.text = newToken;
        print('FCM Token refreshed: $newToken');
      });

      // Handle foreground messages
      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        print('Got a message whilst in the foreground!');
        print('Message data: ${message.data}');
      });

    } catch (e) {
      print('Error initializing FCM: $e');
    }
  }

  Future<void> _requestPermissions() async {
    // Request location permissions
    PermissionStatus locationStatus = await Permission.location.request();
    if (locationStatus.isGranted) {
      // Request background location permission
      await Permission.locationAlways.request();
    }
    
    // Request notification permissions
    await Permission.notification.request();
  }

  Future<void> _loadSavedData() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _titleController.text = prefs.getString('title') ?? '';
    });
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('title', _titleController.text);
    await prefs.setString('uq_id', _uqIdController.text);
    await prefs.setString('fc_token', _fcTokenController.text);
  }

  Future<void> _registerDevice() async {
    if (_titleController.text.isEmpty || _uqIdController.text.isEmpty || _fcTokenController.text.isEmpty) {
      _showMessage('Please fill all fields');
      return;
    }

    try {
      final response = await http.post(
        Uri.parse('https://tracker.teamlify.uk/v1/device'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'title': _titleController.text,
          'uq_id': _uqIdController.text,
          'fcm_token': _fcTokenController.text,
        }),
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        await _saveData();
        _showMessage('Device registered successfully');
      } else {
        _showMessage('Failed to register device: ${response.statusCode}');
      }
    } catch (e) {
      _showMessage('Error registering device: $e');
    }
  }

  void _startLocationService() {
    if (_isLocationServiceActive) return;

    setState(() {
      _isLocationServiceActive = true;
      _statusMessage = 'Location service active';
    });

    // Start immediate location tracking
    _locationTimer = Timer.periodic(const Duration(seconds: 5), (timer) async {
      await LocationService.sendCurrentLocation(
        _uqIdController.text,
        _fcTokenController.text,
      );
    });

    // Register background task for when app is closed
    Workmanager().registerPeriodicTask(
      "location_task",
      "locationTracking",
      frequency: const Duration(minutes: 15), // Minimum allowed frequency
      inputData: {
        'uq_id': _uqIdController.text,
        'fc_token': _fcTokenController.text,
      },
    );
  }

  void _stopLocationService() {
    if (!_isLocationServiceActive) return;

    setState(() {
      _isLocationServiceActive = false;
      _statusMessage = 'Location service stopped';
    });

    _locationTimer?.cancel();
    Workmanager().cancelByUniqueName("location_task");
  }

  void _copyToClipboard(String text) {
    Clipboard.setData(ClipboardData(text: text));
    _showMessage('Copied to clipboard');
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  void dispose() {
    _locationTimer?.cancel();
    _titleController.dispose();
    _uqIdController.dispose();
    _fcTokenController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('Tracking App'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Device Information',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _titleController,
                      decoration: const InputDecoration(
                        labelText: 'Title',
                        border: OutlineInputBorder(),
                        hintText: 'Enter device title',
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _uqIdController,
                      decoration: const InputDecoration(
                        labelText: 'Unique ID',
                        border: OutlineInputBorder(),
                        hintText: 'Generated automatically',
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _fcTokenController,
                      decoration: InputDecoration(
                        labelText: 'FCM Token',
                        border: const OutlineInputBorder(),
                        hintText: 'Firebase token',
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.copy),
                          onPressed: () => _copyToClipboard(_fcTokenController.text),
                        ),
                      ),
                      readOnly: true,
                      maxLines: 3,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Location Tracking',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      _statusMessage,
                      style: TextStyle(
                        color: _isLocationServiceActive ? Colors.green : Colors.red,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _isLocationServiceActive ? null : _startLocationService,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green,
                              foregroundColor: Colors.white,
                            ),
                            child: const Text('Start Tracking'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _isLocationServiceActive ? _stopLocationService : null,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.red,
                              foregroundColor: Colors.white,
                            ),
                            child: const Text('Stop Tracking'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _registerDevice,
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
              child: const Text('Register Device'),
            ),
          ],
        ),
      ),
    );
  }
}

class LocationService {
  static Future<void> sendCurrentLocation(String uqId, String fcToken) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        print('Location services are disabled.');
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          print('Location permissions are denied');
          return;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        print('Location permissions are permanently denied');
        return;
      }

      Position position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );

      final now = DateTime.now();
      final timestamp = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

      final response = await http.post(
        Uri.parse('https://tracker.teamlify.uk/v1/location'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'uq_id': uqId,
          'lat': position.latitude.toString(),
          'lon': position.longitude.toString(),
          'fcm_token': fcToken,
          'stamp': timestamp,
        }),
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        print('Location sent successfully: ${position.latitude}, ${position.longitude}');
      } else {
        print('Failed to send location: ${response.statusCode}');
      }
    } catch (e) {
      print('Error sending location: $e');
    }
  }

  static Future<void> sendLocationInBackground() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final uqId = prefs.getString('uq_id') ?? '';
      final fcToken = prefs.getString('fc_token') ?? '';
      
      if (uqId.isNotEmpty && fcToken.isNotEmpty) {
        await sendCurrentLocation(uqId, fcToken);
      }
    } catch (e) {
      print('Background location error: $e');
    }
  }
}