import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:convert';
import 'package:provider/provider.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(const DshRemoteApp());
}

class DshRemoteApp extends StatelessWidget {
  const DshRemoteApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => ConnectionModel()..loadPairedDevice(),
      child: MaterialApp(
        title: 'DSH Remote',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF6750A4),
          useMaterial3: true,
        ),
        home: const MainScreen(),
      ),
    );
  }
}

class TaskMessage {
  final String id;
  final String role;
  final String content;
  final DateTime timestamp;
  final String? taskId;

  TaskMessage({
    required this.id,
    required this.role,
    required this.content,
    DateTime? timestamp,
    this.taskId,
  }) : timestamp = timestamp ?? DateTime.now();

  Map<String, dynamic> toJson() => {
    'id': id,
    'role': role,
    'content': content,
    'timestamp': timestamp.toIso8601String(),
    'taskId': taskId,
  };

  factory TaskMessage.fromJson(Map<String, dynamic> json) => TaskMessage(
    id: json['id'] ?? '',
    role: json['role'] ?? 'system',
    content: json['content'] ?? '',
    timestamp: DateTime.tryParse(json['timestamp'] ?? '') ?? DateTime.now(),
    taskId: json['taskId'],
  );
}

class ConnectionModel extends ChangeNotifier {
  String? pairedDeviceId;
  String? pairedDeviceName;
  String? wsUrl;
  bool isConnected = false;
  bool isConnecting = false;
  String statusText = '未连接';
  String? errorText;

  final List<TaskMessage> messages = [];
  final List<String> taskIds = [];
  String currentTaskId = 'default';
  TextEditingController inputController = TextEditingController();

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _heartbeat;

  Future<void> loadPairedDevice() async {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getString('paired_device_id');
    if (deviceId != null) {
      pairedDeviceId = deviceId;
      pairedDeviceName = prefs.getString('paired_device_name') ?? deviceId;
      wsUrl = prefs.getString('ws_url');
      statusText = '已配对: $pairedDeviceName';
      notifyListeners();
    }
  }

  Future<void> savePairing(String deviceId, String deviceName, String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('paired_device_id', deviceId);
    await prefs.setString('paired_device_name', deviceName);
    await prefs.setString('ws_url', url);
    pairedDeviceId = deviceId;
    pairedDeviceName = deviceName;
    wsUrl = url;
    statusText = '已配对: $deviceName';
    notifyListeners();
  }

  Future<void> clearPairing() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('paired_device_id');
    await prefs.remove('paired_device_name');
    await prefs.remove('ws_url');
    pairedDeviceId = null;
    pairedDeviceName = null;
    wsUrl = null;
    statusText = '未连接';
    notifyListeners();
  }

  Future<void> connect(String wsUrl) async {
    if (isConnecting || isConnected) return;
    isConnecting = true;
    statusText = '连接中...';
    errorText = null;
    notifyListeners();

    try {
      _channel = WebSocketChannel.connect(Uri.parse(wsUrl));
      await _channel!.ready;

      isConnected = true;
      isConnecting = false;
      statusText = '已连接';
      notifyListeners();

      _sub = _channel!.stream.listen(
        _onMessage,
        onError: (e) {
          errorText = '连接错误: $e';
          statusText = '连接错误';
          notifyListeners();
        },
        onDone: () {
          isConnected = false;
          statusText = '连接断开';
          notifyListeners();
        },
      );

      _send({
        'type': 'pair',
        'deviceId': pairedDeviceId ?? 'ios-unknown',
        'deviceName': pairedDeviceName ?? 'iOS Device',
      });

      _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
        _send({'type': 'ping'});
      });
    } catch (e) {
      isConnecting = false;
      errorText = '连接失败: $e';
      statusText = '连接失败';
      notifyListeners();
    }
  }

  void _onMessage(dynamic data) {
    try {
      final json = jsonDecode(data as String) as Map<String, dynamic>;
      final type = json['type'] as String?;

      switch (type) {
        case 'pair_ack':
          final name = json['deviceName'] as String? ?? 'Computer';
          pairedDeviceName = name;
          statusText = '已配对: $name';
          notifyListeners();
          break;

        case 'task':
          final taskId = json['taskId'] as String? ?? currentTaskId;
          if (taskId != currentTaskId) {
            currentTaskId = taskId;
            if (!taskIds.contains(taskId)) {
              taskIds.add(taskId);
            }
            messages.clear();
          }
          final msg = TaskMessage.fromJson(json['message'] as Map<String, dynamic>);
          messages.add(msg);
          notifyListeners();
          break;

        case 'tasks':
          final tasks = json['tasks'] as List? ?? [];
          taskIds.clear();
          taskIds.addAll(tasks.map((t) => t as String));
          if (taskIds.isNotEmpty && !taskIds.contains(currentTaskId)) {
            currentTaskId = taskIds.first;
          }
          notifyListeners();
          break;

        case 'pong':
          break;

        case 'error':
          errorText = json['message'] as String? ?? '未知错误';
          notifyListeners();
          break;
      }
    } catch (e) {}
  }

  void _send(Map<String, dynamic> data) {
    if (_channel != null && isConnected) {
      _channel!.sink.add(jsonEncode(data));
    }
  }

  void sendMessage(String content) {
    if (content.trim().isEmpty || !isConnected) return;

    final userMsg = TaskMessage(
      id: '${DateTime.now().millisecondsSinceEpoch}-u',
      role: 'user',
      content: content,
      taskId: currentTaskId,
    );
    messages.add(userMsg);
    notifyListeners();

    _send({
      'type': 'message',
      'taskId': currentTaskId,
      'message': userMsg.toJson(),
    });

    inputController.clear();
  }

  void selectTask(String taskId) {
    currentTaskId = taskId;
    messages.clear();
    _send({'type': 'select_task', 'taskId': taskId});
    notifyListeners();
  }

  void requestTasks() {
    _send({'type': 'request_tasks'});
  }

  @override
  void dispose() {
    _sub?.cancel();
    _heartbeat?.cancel();
    _channel?.sink.close();
    inputController.dispose();
    super.dispose();
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final MobileScannerController scannerController = MobileScannerController();

  @override
  void dispose() {
    scannerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<ConnectionModel>(
      builder: (context, model, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('DSH Remote'),
            actions: [
              if (model.isConnected)
                IconButton(
                  icon: const Icon(Icons.link_off),
                  tooltip: '断开连接',
                  onPressed: () {
                    model._channel?.sink.close();
                    model.isConnected = false;
                    model.statusText = '已断开';
                    model.notifyListeners();
                  },
                ),
            ],
          ),
          body: Column(
            children: [
              _buildStatusBar(model),
              if (model.pairedDeviceId == null && !model.isConnected)
                _buildScannerSection(model)
              else if (model.taskIds.isNotEmpty)
                _buildTaskSelector(model)
              else
                const SizedBox.shrink(),
              Expanded(child: _buildMessageList(model)),
              _buildInputBar(model),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStatusBar(ConnectionModel model) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: model.isConnected
          ? Colors.green.shade50
          : model.isConnecting
              ? Colors.orange.shade50
              : Colors.grey.shade50,
      child: Row(
        children: [
          Icon(
            model.isConnected ? Icons.cloud_done : Icons.cloud_off,
            size: 16,
            color: model.isConnected ? Colors.green : Colors.grey,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              model.statusText,
              style: TextStyle(
                fontSize: 13,
                color: model.isConnected ? Colors.green.shade700 : Colors.grey,
              ),
            ),
          ),
          if (model.pairedDeviceName != null)
            Text(
              model.pairedDeviceName!,
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
        ],
      ),
    );
  }

  Widget _buildScannerSection(ConnectionModel model) {
    return Expanded(
      child: MobileScanner(
        controller: scannerController,
        onDetect: (BarcodeCapture capture) {
          final barcodes = capture.barcodes;
          for (final barcode in barcodes) {
            final raw = barcode.rawValue;
            if (raw != null && raw.isNotEmpty) {
              _handleScannedCode(raw, model);
            }
          }
        },
      ),
    );
  }

  void _handleScannedCode(String code, ConnectionModel model) {
    String wsUrl = code;
    if (code.startsWith('dsh://')) {
      final uri = Uri.parse(code);
      wsUrl = uri.queryParameters['ws'] ?? code;
    }

    String deviceName = 'Computer';
    try {
      final uri = Uri.parse(wsUrl);
      deviceName = uri.host.isNotEmpty ? uri.host : 'Computer';
    } catch (_) {}

    scannerController.stop();
    model.savePairing(deviceName, deviceName, wsUrl);
    model.connect(wsUrl);
  }

  Widget _buildTaskSelector(ConnectionModel model) {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: model.taskIds.length,
        itemBuilder: (context, index) {
          final taskId = model.taskIds[index];
          final isSelected = taskId == model.currentTaskId;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              label: Text(
                taskId == 'default' ? '默认' : taskId.substring(0, taskId.length > 12 ? 12 : taskId.length)),
                style: TextStyle(
                  fontSize: 12,
                  color: isSelected ? Colors.white : Colors.grey.shade700,
                ),
              ),
              selected: isSelected,
              onSelected: (_) => model.selectTask(taskId),
              backgroundColor: Colors.grey.shade200,
              selectedColor: Colors.purple,
            ),
          );
        },
      ),
    );
  }

  Widget _buildMessageList(ConnectionModel model) {
    if (model.messages.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.chat_bubble_outline, size: 64, color: Colors.grey),
            SizedBox(height: 16),
            Text('等待消息...', style: TextStyle(color: Colors.grey, fontSize: 16)),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: model.messages.length,
      itemBuilder: (context, index) {
        final msg = model.messages[index];
        return _buildMessageBubble(msg);
      },
    );
  }

  Widget _buildMessageBubble(TaskMessage msg) {
    final isUser = msg.role == 'user';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.75,
        ),
        decoration: BoxDecoration(
          color: isUser ? Colors.blue.shade100 : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (msg.role == 'assistant')
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Icon(Icons.smart_toy, size: 14, color: Colors.purple),
                    const SizedBox(width: 4),
                    Text('DSH', style: TextStyle(fontSize: 11, color: Colors.purple.shade700, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            Text(
              msg.content,
              style: TextStyle(fontSize: 14, color: Colors.black87),
            ),
            const SizedBox(height: 4),
            Text(
              '${msg.timestamp.hour.toString().padLeft(2, '0')}:${msg.timestamp.minute.toString().padLeft(2, '0')}',
              style: TextStyle(fontSize: 10, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputBar(ConnectionModel model) {
    return Container(
      padding: EdgeInsets.only(
        left: 12, right: 12, top: 8, bottom: MediaQuery.of(context).padding.bottom + 8,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Colors.grey.shade300)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: model.inputController,
              enabled: model.isConnected,
              decoration: InputDecoration(
                hintText: model.isConnected ? '输入消息...' : '未连接',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              ),
              onSubmitted: (_) => model.sendMessage(model.inputController.text),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: model.isConnected
                ? () => model.sendMessage(model.inputController.text)
                : null,
            icon: const Icon(Icons.send, size: 20),
            style: IconButton.styleFrom(
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}
