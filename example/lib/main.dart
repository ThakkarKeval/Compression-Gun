import 'dart:io';
import 'dart:ui' as ui;

import 'package:compression_gun/compression_gun.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final _compressionGun = CompressionGun();

  int _quality = 75;
  int _maxDimension = 800;
  bool _isProcessing = false;
  String? _statusMessage;
  File? _originalFile;
  File? _compressedFile;
  int? _originalBytes;
  int? _compressedBytes;

  Future<File> _createSampleImageFile() async {
    const size = 1600;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    final backgroundPaint = Paint()
      ..shader = ui.Gradient.linear(
        const Offset(0, 0),
        Offset(size.toDouble(), size.toDouble()),
        [Colors.deepPurple, Colors.teal],
      );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
      backgroundPaint,
    );

    final circlePaint = Paint()..color = Colors.amber.withValues(alpha: 0.85);
    canvas.drawCircle(
      Offset(size / 2, size / 2),
      size * 0.3,
      circlePaint,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(size, size);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();

    final file = File(
      '${Directory.systemTemp.path}/compression_gun_sample_${DateTime.now().millisecondsSinceEpoch}.png',
    );
    await file.writeAsBytes(byteData!.buffer.asUint8List());
    return file;
  }

  Future<void> _compressSampleImage() async {
    setState(() {
      _isProcessing = true;
      _statusMessage = null;
    });

    try {
      final original = _originalFile ?? await _createSampleImageFile();
      final originalSize = await original.length();

      final outputPath = await _compressionGun.compressImage(
        CompressionConfig(
          path: original.path,
          quality: _quality,
          maxWidth: _maxDimension,
          maxHeight: _maxDimension,
        ),
      );

      if (!mounted) return;

      if (outputPath == null) {
        setState(() {
          _statusMessage = 'Compression returned null.';
        });
        return;
      }

      final compressed = File(outputPath);
      final compressedSize = await compressed.length();

      setState(() {
        _originalFile = original;
        _compressedFile = compressed;
        _originalBytes = originalSize;
        _compressedBytes = compressedSize;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Compression failed: $error';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
        });
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    return '${(kb / 1024).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final savings = (_originalBytes != null && _compressedBytes != null && _originalBytes! > 0)
        ? ((1 - (_compressedBytes! / _originalBytes!)) * 100).toStringAsFixed(1)
        : null;

    return MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Compression Gun Example'),
          centerTitle: true,
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Quality: $_quality'),
                    Slider(
                      value: _quality.toDouble(),
                      min: 10,
                      max: 100,
                      divisions: 18,
                      label: '$_quality',
                      onChanged: _isProcessing
                          ? null
                          : (value) => setState(() => _quality = value.round()),
                    ),
                    Text('Max Dimension: ${_maxDimension}px'),
                    Slider(
                      value: _maxDimension.toDouble(),
                      min: 200,
                      max: 1600,
                      divisions: 14,
                      label: '${_maxDimension}px',
                      onChanged: _isProcessing
                          ? null
                          : (value) => setState(() => _maxDimension = value.round()),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: _isProcessing ? null : _compressSampleImage,
                      icon: const Icon(Icons.compress),
                      label: Text(
                        _isProcessing
                            ? 'Compressing...'
                            : 'Generate & Compress Sample Image',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_statusMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _statusMessage!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_originalBytes != null && _compressedBytes != null) ...[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Original: ${_formatBytes(_originalBytes!)}'),
                      Text('Compressed: ${_formatBytes(_compressedBytes!)}'),
                      if (savings != null) Text('Saved: $savings%'),
                    ],
                  ),
                ),
              ),
            ],
            if (_compressedFile != null) ...[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.file(
                  _compressedFile!,
                  height: 220,
                  fit: BoxFit.contain,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
