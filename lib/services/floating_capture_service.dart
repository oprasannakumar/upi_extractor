import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/upi_transaction.dart';
import 'ai_pipeline_service.dart';
import 'category_mapping_service.dart';
import 'google_sheets_service.dart';
import 'history_service.dart';
import 'mapping_service.dart';

class FloatingCaptureService extends ChangeNotifier {
  static final FloatingCaptureService instance = FloatingCaptureService._internal();
  FloatingCaptureService._internal();

  static const MethodChannel _channel =
      MethodChannel('com.example.upi_extractor/floating_capture');

  bool _initialized = false;
  bool _isRunning = false;
  bool _isProcessingCapture = false;
  UpiTransaction? _lastCapturedTransaction;
  String? _lastCapturedImagePath;

  bool get isRunning => _isRunning;
  bool get isProcessingCapture => _isProcessingCapture;
  UpiTransaction? get lastCapturedTransaction => _lastCapturedTransaction;
  String? get lastCapturedImagePath => _lastCapturedImagePath;

  void Function(String imagePath, UpiTransaction tx)? onExtractionComplete;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onScreenshotCaptured':
          final path = call.arguments as String?;
          if (path != null && path.isNotEmpty) {
            await _handleCapturedScreenshot(path);
          }
          break;
        case 'onServiceStateChanged':
          final running = call.arguments as bool? ?? false;
          if (_isRunning != running) {
            _isRunning = running;
            notifyListeners();
          }
          break;
      }
    });

    await refreshState();
  }

  Future<void> refreshState() async {
    try {
      final running = await _channel.invokeMethod<bool>('isRunning') ?? false;
      if (_isRunning != running) {
        _isRunning = running;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('FloatingCaptureService refreshState: $e');
    }
  }

  Future<bool> hasOverlayPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasOverlayPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> start() async {
    await init();
    try {
      final res = await _channel.invokeMethod<String>('startFloatingService') ?? 'error';
      if (res == 'started') {
        _isRunning = true;
        notifyListeners();
      }
      return res;
    } catch (e) {
      debugPrint('FloatingCaptureService start error: $e');
      return 'error: $e';
    }
  }

  Future<void> stop() async {
    try {
      await _channel.invokeMethod('stopFloatingService');
      _isRunning = false;
      notifyListeners();
    } catch (e) {
      debugPrint('FloatingCaptureService stop error: $e');
    }
  }

  Future<void> _handleCapturedScreenshot(String filePath) async {
    if (_isProcessingCapture) return;
    _isProcessingCapture = true;
    _lastCapturedImagePath = filePath;
    notifyListeners();

    try {
      if (!await File(filePath).exists()) {
        throw Exception('Captured file not found');
      }

      final mappings = await MappingService.loadMappings();
      final catMappings = await CategoryMappingService.loadMappings();

      final tx = await AiPipelineService.extractWithPipeline(
        filePath,
        mappings,
        categoryMappings: catMappings,
      );

      await HistoryService.saveTransaction(tx);

      String syncNote = 'Saved to History';
      final sheets = GoogleSheetsService.instance;
      await sheets.init();
      if (sheets.autoSync && sheets.isConnected) {
        final syncRes = await sheets.syncTransactions([tx]);
        if (syncRes.success) {
          if (syncRes.fetchedExistingCount > 0) {
            await HistoryService.saveTransaction(tx);
            syncNote = 'Already in Sheet (fetched)';
          } else {
            syncNote = 'Synced to Google Sheets';
          }
        } else {
          syncNote = 'Saved to History (Sheet sync failed)';
        }
      }

      _lastCapturedTransaction = tx;
      onExtractionComplete?.call(filePath, tx);

      final amtStr = tx.amount % 1 == 0
          ? tx.amount.toInt().toString()
          : tx.amount.toStringAsFixed(2);
      final title = '₹$amtStr • ${tx.name.isNotEmpty ? tx.name : "UPI Transaction"}';
      final body = '${tx.cleanDirection} • ${tx.account} • ${tx.category} • $syncNote';

      await _channel.invokeMethod('showResultNotification', {
        'title': title,
        'message': body,
      });
    } catch (e) {
      debugPrint('Background extraction failed: $e');
      try {
        await _channel.invokeMethod('showResultNotification', {
          'title': 'UPI Extraction Failed',
          'message': 'Could not extract receipt: $e',
        });
      } catch (_) {}
    } finally {
      _isProcessingCapture = false;
      notifyListeners();
    }
  }
}
