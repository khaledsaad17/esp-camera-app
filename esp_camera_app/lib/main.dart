import 'dart:io';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:dio/dio.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

// ============================================================
//  ⚙️  إعدادات التطبيق - غيّر هنا لو محتاج
// ============================================================
const int kServerPort = 8080;
const String kAiUploadUrl = 'http://81.10.4.62:8000/predict/upload';
// ============================================================

late List<CameraDescription> _cameras;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // نطلب صلاحية الكاميرا أول ما التطبيق يفتح
  final cameraStatus = await Permission.camera.request();
  if (!cameraStatus.isGranted) {
    runApp(const PermissionDeniedApp());
    return;
  }

  _cameras = await availableCameras();
  runApp(const MyApp());
}

// ─── App Root ────────────────────────────────────────────────
class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ESP Camera Server',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00C896),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const ServerHomePage(),
    );
  }
}

// ─── Main Page ───────────────────────────────────────────────
class ServerHomePage extends StatefulWidget {
  const ServerHomePage({super.key});

  @override
  State<ServerHomePage> createState() => _ServerHomePageState();
}

class _ServerHomePageState extends State<ServerHomePage> {
  HttpServer? _server;
  String _serverStatus = '⏳ جاري تشغيل السيرفر...';
  String _localIp = '...';
  bool _isRunning = false;
  bool _isCapturing = false;
  String? _lastAiResponse;
  final List<String> _logs = [];

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable(); // يمنع الشاشة من الإطفاء
    _getLocalIp();
    _startServer();
  }

  @override
  void dispose() {
    _server?.close();
    WakelockPlus.disable();
    super.dispose();
  }

  // ── الحصول على IP الموبايل في الشبكة ──
  Future<void> _getLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (var iface in interfaces) {
        for (var addr in iface.addresses) {
          if (!addr.isLoopback) {
            setState(() => _localIp = addr.address);
            return;
          }
        }
      }
    } catch (_) {
      setState(() => _localIp = 'تعذّر الحصول على IP');
    }
  }

  // ── تشغيل HTTP Server ──
  Future<void> _startServer() async {
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, kServerPort);
      setState(() {
        _isRunning = true;
        _serverStatus = '✅ السيرفر شغال';
      });
      _addLog('السيرفر بدأ على port $kServerPort');

      await for (HttpRequest request in _server!) {
        _handleRequest(request);
      }
    } catch (e) {
      setState(() {
        _isRunning = false;
        _serverStatus = '❌ فشل السيرفر: $e';
      });
      _addLog('❌ خطأ: $e');
    }
  }

  // ── معالجة الطلبات الواردة ──
  void _handleRequest(HttpRequest request) async {
    final path = request.uri.path;
    final method = request.method;

    _addLog('📥 طلب: $method $path');

    // endpoint التصوير: GET /capture
    if (method == 'GET' && path == '/capture') {
      // نرد على ESP فوراً عشان ما ينتظرش
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write('{"status":"processing","message":"capture started"}')
        ..close();

      // نبدأ التصوير والرفع
      await _captureAndUpload();
    }
    // endpoint الحالة: GET /status
    else if (method == 'GET' && path == '/status') {
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write('{"status":"online","capturing":$_isCapturing}')
        ..close();
    }
    // غير موجود
    else {
      request.response
        ..statusCode = 404
        ..write('Not Found')
        ..close();
    }
  }

  // ── التصوير ورفع الصورة لسيرفر AI ──
  Future<void> _captureAndUpload() async {
    if (_isCapturing) {
      _addLog('⚠️ في عملية تصوير بالفعل، تم تجاهل الطلب');
      return;
    }

    setState(() {
      _isCapturing = true;
      _lastAiResponse = null;
    });

    CameraController? controller;

    try {
      // 1. تهيئة الكاميرا
      _addLog('📷 تهيئة الكاميرا...');
      if (_cameras.isEmpty) throw Exception('لا توجد كاميرا');

      controller = CameraController(
        _cameras.first,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await controller.initialize();

      // 2. التصوير
      _addLog('📸 جاري التصوير...');
      final XFile picture = await controller.takePicture();
      _addLog('✅ تم التصوير: ${picture.path}');

      // 3. إغلاق الكاميرا فوراً بعد التصوير
      await controller.dispose();
      controller = null;

      // 4. رفع الصورة
      await _uploadImage(picture.path);

      // 5. حذف الصورة المحلية بعد الرفع (اختياري)
      try {
        await File(picture.path).delete();
      } catch (_) {}
    } catch (e) {
      _addLog('❌ خطأ في التصوير: $e');
    } finally {
      await controller?.dispose();
      setState(() => _isCapturing = false);
    }
  }

  // ── رفع الصورة لسيرفر AI ──
  Future<void> _uploadImage(String imagePath) async {
    try {
      _addLog('🚀 رفع الصورة إلى AI Server...');

      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 60),
      ));

      final formData = FormData.fromMap({
        // ⚠️ الـ key هو "file" كما طلبت
        'file': await MultipartFile.fromFile(
          imagePath,
          filename: 'capture_${DateTime.now().millisecondsSinceEpoch}.jpg',
        ),
      });

      final response = await dio.post(kAiUploadUrl, data: formData);

      if (response.statusCode == 200) {
        final responseText = response.data.toString();
        _addLog('✅ رد AI Server: $responseText');
        setState(() => _lastAiResponse = responseText);
      } else {
        _addLog('⚠️ AI Server رد بـ: ${response.statusCode}');
      }
    } on DioException catch (e) {
      _addLog('❌ خطأ في الرفع: ${e.message}');
      if (e.response != null) {
        _addLog('   رد السيرفر: ${e.response?.data}');
      }
    } catch (e) {
      _addLog('❌ خطأ غير متوقع: $e');
    }
  }

  void _addLog(String msg) {
    final time = TimeOfDay.now().format(context);
    setState(() {
      _logs.insert(0, '[$time] $msg');
      if (_logs.length > 100) _logs.removeLast();
    });
  }

  // ─── UI ───────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0E1A),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              _buildHeader(),
              const SizedBox(height: 16),

              // Status Cards
              _buildStatusCards(),
              const SizedBox(height: 16),

              // ESP Info Card
              _buildEspInfoCard(),
              const SizedBox(height: 16),

              // Last AI Response
              if (_lastAiResponse != null) ...[
                _buildResponseCard(),
                const SizedBox(height: 16),
              ],

              // Logs
              Expanded(child: _buildLogsCard()),
            ],
          ),
        ),
      ),

      // زر اختبار يدوي
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _isCapturing ? null : _captureAndUpload,
        backgroundColor: _isCapturing
            ? Colors.grey
            : const Color(0xFF00C896),
        icon: _isCapturing
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.camera_alt, color: Colors.black),
        label: Text(
          _isCapturing ? 'جاري التصوير...' : 'اختبار التصوير',
          style: const TextStyle(
            color: Colors.black,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF00C896).withOpacity(0.15),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(Icons.sensors, color: Color(0xFF00C896), size: 28),
        ),
        const SizedBox(width: 12),
        const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ESP Camera Server',
              style: TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              'Mobile HTTP Server for ESP32',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStatusCards() {
    return Row(
      children: [
        Expanded(
          child: _StatusCard(
            icon: _isRunning ? Icons.wifi : Icons.wifi_off,
            iconColor: _isRunning ? const Color(0xFF00C896) : Colors.red,
            title: 'السيرفر',
            value: _isRunning ? 'شغال' : 'متوقف',
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _StatusCard(
            icon: Icons.network_cell,
            iconColor: const Color(0xFF4DA6FF),
            title: 'IP الموبايل',
            value: _localIp,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _StatusCard(
            icon: Icons.camera,
            iconColor: _isCapturing ? Colors.orange : Colors.white38,
            title: 'الكاميرا',
            value: _isCapturing ? 'تصوير...' : 'جاهزة',
          ),
        ),
      ],
    );
  }

  Widget _buildEspInfoCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1F35),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF00C896).withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.info_outline, color: Color(0xFF00C896), size: 18),
              SizedBox(width: 8),
              Text(
                'كود ESP32 - اكتب ده في السيريال',
                style: TextStyle(
                  color: Color(0xFF00C896),
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0D111E),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              'http://$_localIp:$kServerPort/capture',
              style: const TextStyle(
                color: Color(0xFF4DA6FF),
                fontFamily: 'monospace',
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'ابعت GET request على الـ URL ده من ESP32 عشان يشغّل التصوير',
            style: TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildResponseCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2535),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF4DA6FF).withOpacity(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.psychology, color: Color(0xFF4DA6FF), size: 18),
              SizedBox(width: 8),
              Text(
                'آخر رد من AI Server',
                style: TextStyle(
                  color: Color(0xFF4DA6FF),
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _lastAiResponse ?? '',
            style: const TextStyle(color: Colors.white, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildLogsCard() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1A1F35),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                const Icon(Icons.terminal, color: Colors.white38, size: 16),
                const SizedBox(width: 8),
                const Text(
                  'السجل',
                  style: TextStyle(color: Colors.white38, fontSize: 13),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: () => setState(() => _logs.clear()),
                  child: const Text(
                    'مسح',
                    style: TextStyle(color: Colors.red, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Color(0xFF252B42)),
          Expanded(
            child: _logs.isEmpty
                ? const Center(
                    child: Text(
                      'في انتظار الطلبات...',
                      style: TextStyle(color: Colors.white24),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(8),
                    itemCount: _logs.length,
                    itemBuilder: (_, i) => Text(
                      _logs[i],
                      style: TextStyle(
                        color: _logs[i].contains('❌')
                            ? Colors.red[300]
                            : _logs[i].contains('✅')
                                ? const Color(0xFF00C896)
                                : _logs[i].contains('⚠️')
                                    ? Colors.orange[300]
                                    : Colors.white60,
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

// ─── Status Card Widget ───────────────────────────────────────
class _StatusCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String value;

  const _StatusCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1F35),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: iconColor, size: 20),
          const SizedBox(height: 8),
          Text(
            title,
            style: const TextStyle(color: Colors.white38, fontSize: 10),
          ),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

// ─── Permission Denied Screen ─────────────────────────────────
class PermissionDeniedApp extends StatelessWidget {
  const PermissionDeniedApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        backgroundColor: const Color(0xFF0A0E1A),
        body: const Center(
          child: Text(
            '❌ تم رفض صلاحية الكاميرا\nأعد فتح التطبيق وامنح الصلاحية',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
        ),
      ),
    );
  }
}
