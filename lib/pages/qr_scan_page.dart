import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/schedule_share_service.dart';
import '../theme/app_typography.dart';

/// 手机摄像头扫码页：识别到二维码后立即返回其原始内容（Navigator.pop）。
/// 左下角的图库按钮可改从相册选择含二维码的图片解码。
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  final DynamicQrCollector _collector = DynamicQrCollector();
  bool _handled = false;

  /// 正在从相册选图/解码：期间暂停扫码与重复触发。
  bool _picking = false;

  void _onDetect(BarcodeCapture capture) {
    if (_handled || _picking) return;
    for (final b in capture.barcodes) {
      final raw = b.rawValue;
      if (raw == null || raw.isEmpty) continue;
      _acceptRaw(raw);
      if (_handled) return;
    }
  }

  /// 接收一次扫码内容：普通二维码立即返回；动态二维码逐帧收集，
  /// 集齐全部帧后拼合返回。
  void _acceptRaw(String raw) {
    if (_handled) return;
    final frame = ScheduleShareService.parseDynamicFrame(raw);
    if (frame == null) {
      _handled = true;
      Navigator.pop(context, raw);
      return;
    }
    final beforeBatch = _collector.batchId;
    final beforeTotal = _collector.total;
    final beforeReceived = _collector.received;
    final assembled = _collector.add(raw);
    if (assembled != null) {
      _handled = true;
      Navigator.pop(context, assembled);
      return;
    }
    if (beforeBatch != _collector.batchId ||
        beforeTotal != _collector.total ||
        beforeReceived != _collector.received) {
      setState(() {});
    }
  }

  /// 从相册选择一张含二维码的图片解码；识别失败则留在本页提示。
  Future<void> _pickFromGallery() async {
    if (_handled || _picking) return;
    setState(() => _picking = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择包含二维码的图片',
        // 用 image 类型走系统相册选择器（显示全部图片、无需存储权限）。
        type: FileType.image,
        withData: true,
      );
      if (!mounted || result == null) return;
      final bytes = result.files.single.bytes;
      if (bytes == null) return;
      final content = await ScheduleShareService.qrContentFromImageBytes(bytes);
      if (!mounted) return;
      if (content == null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('图片中未识别到完整的二维码')));
        return;
      }
      _handled = true;
      Navigator.pop(context, content);
    } finally {
      if (mounted && _picking) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('扫描二维码'),
        actions: [
          ValueListenableBuilder(
            valueListenable: _controller,
            builder: (context, value, child) {
              final on = value.torchState == TorchState.on;
              return IconButton(
                tooltip: on ? '关闭手电筒' : '打开手电筒',
                icon: Icon(
                  on ? Icons.flash_on : Icons.flash_off,
                  color: on ? scheme.primary : null,
                ),
                onPressed: () => _controller.toggleTorch(),
              );
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
          ),
          // 扫描框提示
          Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.9), width: 2),
                ),
              ),
            ),
          ),
          if (_collector.total > 1)
            Positioned(
              left: 32,
              right: 32,
              bottom: 84,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(
                    value: _collector.received / _collector.total,
                    minHeight: 4,
                    backgroundColor: Colors.white24,
                    color: Colors.white,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '动态二维码：已接收 ${_collector.received}/${_collector.total}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: AppTypography.body,
                    ),
                  ),
                ],
              ),
            ),
          Positioned(
            bottom: 24,
            left: 0,
            right: 0,
            child: Text(
              _collector.total > 1 ? '请保持取景框对准，稍候完成' : '将二维码对准取景框',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: AppTypography.body,
              ),
            ),
          ),
          // 左下角：从相册选图解码。
          Positioned(
            left: 16,
            bottom: 16,
            child: FloatingActionButton.small(
              heroTag: 'qr_gallery',
              tooltip: '从相册选择图片或 GIF',
              onPressed: (_handled || _picking) ? null : _pickFromGallery,
              child: _picking
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.photo_library_outlined),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
