import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'compression_gun_platform_interface.dart';
import 'src/messages.g.dart';

/// An implementation of [CompressionGunPlatform] that uses Pigeon, for
/// non-web platforms.
class PigeonCompressionGun extends CompressionGunPlatform {
  /// Creates a new plugin implementation instance.
  PigeonCompressionGun({
    @visibleForTesting CompressionGunPluginApi? api,
    @visibleForTesting BinaryMessenger? binaryMessenger,
  }) : _hostApi = api ?? CompressionGunPluginApi(binaryMessenger: binaryMessenger),
       _binaryMessenger = binaryMessenger;

  final CompressionGunPluginApi _hostApi;
  final BinaryMessenger? _binaryMessenger;
  final Map<String, void Function(double progress)> _progressCallbacks = {};
  bool _flutterApiRegistered = false;
  int _nextTaskSequence = 0;

  @override
  Future<String?> compressImage(CompressionConfig config) {
    return _hostApi.compressImage(config);
  }

  @override
  Future<VideoCompressionResult> compressVideo(
    VideoCompressionConfig config, {
    void Function(double progress)? onProgress,
  }) async {
    String? effectiveTaskId = config.taskId;
    if (onProgress != null) {
      _ensureFlutterApiRegistered();
      effectiveTaskId ??= 'video_task_${_nextTaskSequence++}';
      _progressCallbacks[effectiveTaskId] = onProgress;
    }

    final effectiveConfig = effectiveTaskId == config.taskId
        ? config
        : VideoCompressionConfig(
            path: config.path,
            outputPath: config.outputPath,
            engine: config.engine,
            taskId: effectiveTaskId,
          );

    try {
      return await _hostApi.compressVideo(effectiveConfig);
    } finally {
      if (effectiveTaskId != null && onProgress != null) {
        _progressCallbacks.remove(effectiveTaskId);
      }
    }
  }

  @override
  Future<void> cancelVideoCompression(String taskId) {
    return _hostApi.cancelVideoCompression(taskId);
  }

  void _ensureFlutterApiRegistered() {
    if (_flutterApiRegistered) {
      return;
    }
    _flutterApiRegistered = true;
    CompressionGunFlutterApi.setUp(
      _VideoProgressHandler(_progressCallbacks),
      binaryMessenger: _binaryMessenger,
    );
  }
}

class _VideoProgressHandler extends CompressionGunFlutterApi {
  _VideoProgressHandler(this._callbacks);

  final Map<String, void Function(double progress)> _callbacks;

  @override
  void onVideoProgress(String taskId, double progress) {
    _callbacks[taskId]?.call(progress);
  }
}
