import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

/// Launches Daily Finance directly with formatted UPI transaction text via an
/// explicit Android ACTION_SEND intent, falling back to the system share sheet
/// if Daily Finance is not installed or on non-Android platforms.
class DailyFinanceLauncher {
  DailyFinanceLauncher._();

  static const MethodChannel _channel = MethodChannel('com.example.upi_extractor/daily_finance');

  static Future<void> sendText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    try {
      final launched = await _channel.invokeMethod<bool>(
        'sendToDailyFinance',
        {'text': trimmed},
      );
      if (launched == true) return;
    } catch (_) {
      // Fall back to regular share sheet if plugin/app is unavailable.
    }

    await SharePlus.instance.share(ShareParams(text: trimmed));
  }
}
