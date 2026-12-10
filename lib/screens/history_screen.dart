import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/batch_record.dart';
import '../models/upi_transaction.dart';
import '../services/category_mapping_service.dart';
import '../services/daily_finance_launcher.dart';
import '../services/google_sheets_service.dart';
import '../services/history_service.dart';
import '../widgets/google_sheets_sheet.dart';
import '../widgets/user_profile_avatar.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<BatchRecord> _batches = [];
  List<UpiTransaction> _singleHistory = [];
  bool _isLoading = true;
  String _activeTab = 'batches'; // 'batches' or 'single'
  DateTime? _filterDate;
  bool _isFetchingSheets = false;
  bool _isSelectionMode = false;
  final Set<int> _selectedSingleIndices = {};
  final Set<String> _selectedBatchItemKeys = {};

  void _exitSelectionMode() {
    setState(() {
      _isSelectionMode = false;
      _selectedSingleIndices.clear();
      _selectedBatchItemKeys.clear();
    });
  }

  String _batchItemKey(BatchRecord batch, int itemIdx) => '${batch.id}::$itemIdx';

  List<UpiTransaction> get _selectedTransactions {
    if (_activeTab == 'single') {
      final singles = _filteredSingles;
      final sorted = _selectedSingleIndices.where((i) => i >= 0 && i < singles.length).toList()..sort();
      return [for (final i in sorted) singles[i]];
    }
    final selected = <UpiTransaction>[];
    for (final batch in _filteredBatches) {
      for (int idx = 0; idx < batch.items.length; idx++) {
        if (_selectedBatchItemKeys.contains(_batchItemKey(batch, idx))) {
          selected.add(batch.items[idx]);
        }
      }
    }
    return selected;
  }

  String _formatSelectedTransactions(List<UpiTransaction> items) {
    if (items.length == 1) {
      return items.first.toFormattedString();
    }
    final buffer = StringBuffer();
    for (int i = 0; i < items.length; i++) {
      buffer.writeln(items[i].toFormattedString(transactionIndex: i + 1));
      if (i < items.length - 1) {
        buffer.writeln();
      }
    }
    return buffer.toString().trim();
  }

  void _shareSelected() {
    final items = _selectedTransactions;
    if (items.isEmpty) return;
    SharePlus.instance.share(
      ShareParams(text: _formatSelectedTransactions(items)),
    );
  }

  void _sendSelectedToDailyFinance() {
    final items = _selectedTransactions;
    if (items.isEmpty) return;
    DailyFinanceLauncher.sendText(_formatSelectedTransactions(items));
  }

  void _copySelected() {
    final items = _selectedTransactions;
    if (items.isEmpty) return;
    Clipboard.setData(ClipboardData(text: _formatSelectedTransactions(items)));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copied ${items.length} selected ${items.length == 1 ? 'log' : 'logs'}!'),
        backgroundColor: Colors.green.shade700,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _toggleSelectAll() {
    setState(() {
      if (_activeTab == 'single') {
        final singles = _filteredSingles;
        if (_selectedSingleIndices.length == singles.length) {
          _selectedSingleIndices.clear();
        } else {
          _selectedSingleIndices
            ..clear()
            ..addAll(List.generate(singles.length, (i) => i));
        }
      } else {
        final batches = _filteredBatches;
        final allKeys = <String>[
          for (final batch in batches)
            for (int idx = 0; idx < batch.items.length; idx++) _batchItemKey(batch, idx),
        ];
        if (_selectedBatchItemKeys.length == allKeys.length && allKeys.isNotEmpty) {
          _selectedBatchItemKeys.clear();
        } else {
          _selectedBatchItemKeys
            ..clear()
            ..addAll(allKeys);
        }
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    setState(() => _isLoading = true);
    final batches = await HistoryService.loadBatches();
    final singles = await HistoryService.loadHistory();
    setState(() {
      _batches = batches;
      _singleHistory = singles;
      _isLoading = false;
      _isSelectionMode = false;
      _selectedSingleIndices.clear();
      _selectedBatchItemKeys.clear();
      // Default to singles if no batches exist
      if (_batches.isEmpty && _singleHistory.isNotEmpty) {
        _activeTab = 'single';
      }
    });
  }

  List<BatchRecord> get _filteredBatches {
    if (_filterDate == null) return _batches;
    final targetStr = UpiTransaction.formatDate(_filterDate!);
    return _batches.where((b) {
      return b.items.any((item) => UpiTransaction.normalizeDate(item.date) == targetStr);
    }).toList();
  }

  List<UpiTransaction> get _filteredSingles {
    if (_filterDate == null) return _singleHistory;
    final targetStr = UpiTransaction.formatDate(_filterDate!);
    return _singleHistory.where((item) => UpiTransaction.normalizeDate(item.date) == targetStr).toList();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _filterDate ?? now,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null) {
      setState(() {
        _filterDate = picked;
        _selectedSingleIndices.clear();
        _selectedBatchItemKeys.clear();
      });
    }
  }

  Future<void> _fetchFromSheetsForDate() async {
    final targetDate = _filterDate ?? DateTime.now();
    final dateStr = UpiTransaction.formatDate(targetDate);

    final sheetsService = GoogleSheetsService.instance;
    await sheetsService.init();

    if (!sheetsService.isConnected) {
      if (mounted) {
        GoogleSheetsSheet.show(context);
      }
      return;
    }

    setState(() => _isFetchingSheets = true);

    try {
      final results = await sheetsService.fetchTransactionsByDate(dateStr);
      if (mounted) {
        setState(() => _isFetchingSheets = false);
        if (results.isNotEmpty) {
          final batch = BatchRecord(
            id: 'SHEET-${DateFormat('yyyyMMdd').format(targetDate)}-${DateTime.now().millisecondsSinceEpoch}',
            timestamp: targetDate,
            items: List.from(results),
          );
          await HistoryService.saveBatch(batch);
          setState(() {
            _filterDate = targetDate;
          });
          await _loadAll();
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Fetched ${results.length} transactions for $dateStr from "account ledger"!'),
              backgroundColor: Colors.green.shade800,
              behavior: SnackBarBehavior.floating,
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('No transactions found in "account ledger" for $dateStr'),
              backgroundColor: Colors.orange.shade800,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isFetchingSheets = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error fetching from Google Sheets: $e'),
            backgroundColor: Colors.red.shade700,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  void _copyBatch(BatchRecord batch) {
    Clipboard.setData(ClipboardData(text: batch.toFormattedBatchText()));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copied all ${batch.count} transactions in batch format!'),
        backgroundColor: Colors.green.shade700,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _shareBatch(BatchRecord batch) {
    SharePlus.instance.share(
      ShareParams(text: batch.toFormattedBatchText()),
    );
  }

  void _sendBatchToDailyFinance(BatchRecord batch) {
    DailyFinanceLauncher.sendText(batch.toFormattedBatchText());
  }

  void _copySingle(UpiTransaction tx) {
    Clipboard.setData(ClipboardData(text: tx.toFormattedString()));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Copied transaction details!'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _shareSingle(UpiTransaction tx) {
    SharePlus.instance.share(
      ShareParams(text: tx.toFormattedString()),
    );
  }

  void _sendSingleToDailyFinance(UpiTransaction tx) {
    DailyFinanceLauncher.sendText(tx.toFormattedString());
  }

  Future<void> _deleteBatch(int index) async {
    await HistoryService.deleteBatch(index);
    await _loadAll();
  }

  Future<void> _deleteSingle(int index) async {
    await HistoryService.deleteTransaction(index);
    await _loadAll();
  }

  Future<void> _clearAll() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear History?'),
        content: Text(
          _activeTab == 'batches'
              ? 'This will delete all saved batch runs.'
              : 'This will delete all individual transaction history.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      if (_activeTab == 'batches') {
        await HistoryService.clearBatches();
      } else {
        await HistoryService.clearHistory();
      }
      await _loadAll();
    }
  }

  Future<void> _syncToSheets(List<UpiTransaction> txs) async {
    final sheetsService = GoogleSheetsService.instance;
    await sheetsService.init();

    if (!sheetsService.isConnected) {
      if (mounted) {
        GoogleSheetsSheet.show(context, pendingTransactions: txs);
      }
      return;
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Text('Syncing ${txs.length} transaction(s) to Google Sheets...'),
            ],
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }

    final res = await sheetsService.syncTransactions(txs);
    if (!mounted) return;

    if (res.success) {
      if (res.fetchedExistingCount > 0) {
        await _loadAll();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.message),
          backgroundColor: Colors.green.shade800,
          behavior: SnackBarBehavior.floating,
          action: res.spreadsheetUrl != null
              ? SnackBarAction(
                  label: 'VIEW',
                  textColor: Colors.white,
                  onPressed: () async {
                    final uri = Uri.parse(res.spreadsheetUrl!);
                    if (await canLaunchUrl(uri)) {
                      await launchUrl(uri, mode: LaunchMode.externalApplication);
                    }
                  },
                )
              : null,
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.message),
          backgroundColor: Colors.red.shade700,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 115,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: Colors.grey.shade600,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value.trim().isEmpty ? 'null' : value,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showTransactionDetailSheet(UpiTransaction tx) {
    final isOut = tx.cleanDirection == 'OUT';
    final amountStr = tx.amount % 1 == 0 ? tx.amount.toInt().toString() : tx.amount.toStringAsFixed(2);
    final chargesStr = tx.charges % 1 == 0 ? tx.charges.toInt().toString() : tx.charges.toStringAsFixed(2);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          expand: false,
          builder: (sheetCtx, scrollController) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade400,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 20,
                        backgroundColor: isOut ? Colors.red.shade100 : Colors.green.shade100,
                        child: Icon(
                          isOut ? Icons.arrow_outward : Icons.arrow_downward,
                          color: isOut ? Colors.red.shade800 : Colors.green.shade800,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tx.name.isNotEmpty ? tx.name : 'Unknown Payee',
                              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              '${tx.date} • ${tx.app}',
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '₹$amountStr',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: isOut ? Colors.red.shade700 : Colors.green.shade700,
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  Expanded(
                    child: ListView(
                      controller: scrollController,
                      children: [
                        _buildDetailRow('📅 Date', tx.date),
                        _buildDetailRow('📱 App', tx.app),
                        _buildDetailRow('👤 Name', tx.name),
                        _buildDetailRow('🆔 Transaction ID', tx.id),
                        _buildDetailRow('📝 Message', tx.msg),
                        _buildDetailRow('💰 Amount', '₹$amountStr'),
                        _buildDetailRow('💸 Charges', '₹$chargesStr'),
                        _buildDetailRow('📊 Direction', tx.cleanDirection),
                        _buildDetailRow('⇄ Mode / Type', tx.type),
                        _buildDetailRow('🏢 Account', tx.account),
                        _buildDetailRow('🏷️ Category', tx.category),
                        _buildDetailRow('🔗 Reference', tx.ref),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      icon: const Icon(Icons.send_to_mobile, size: 18),
                      label: const Text('Send to Daily Finance'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _sendSingleToDailyFinance(tx);
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.copy, size: 17),
                          label: const Text('Copy'),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _copySingle(tx);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.share, size: 17),
                          label: const Text('Share'),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _shareSingle(tx);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.table_chart, size: 17, color: Colors.green),
                          label: const Text('Sync'),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _syncToSheets([tx]);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          icon: const Icon(Icons.edit_outlined, size: 17),
                          label: const Text('Edit'),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _showEditTransactionSheet(tx);
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildEditField(
    String label,
    TextEditingController ctrl, {
    TextInputType keyboardType = TextInputType.text,
    void Function(String)? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: ctrl,
        keyboardType: keyboardType,
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Future<void> _showEditTransactionSheet(UpiTransaction tx) async {
    final originalId = tx.id;
    final originalRef = tx.ref;
    final catMappings = await CategoryMappingService.loadMappings();
    if (!mounted) return;

    final dateCtrl = TextEditingController(text: tx.date);
    final appCtrl = TextEditingController(text: tx.app);
    final nameCtrl = TextEditingController(text: tx.name);
    final idCtrl = TextEditingController(text: tx.id);
    final msgCtrl = TextEditingController(text: tx.msg);
    final amountCtrl = TextEditingController(
      text: tx.amount % 1 == 0 ? tx.amount.toInt().toString() : tx.amount.toString(),
    );
    final chargesCtrl = TextEditingController(
      text: tx.charges % 1 == 0 ? tx.charges.toInt().toString() : tx.charges.toString(),
    );
    final directionCtrl = TextEditingController(text: tx.cleanDirection);
    final typeCtrl = TextEditingController(text: tx.type);
    final accountCtrl = TextEditingController(text: tx.account);
    final categoryCtrl = TextEditingController(text: tx.category);
    final refCtrl = TextEditingController(text: tx.ref);

    bool isSavingSheet = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            void applyControllerValues() {
              tx.date = UpiTransaction.normalizeDate(dateCtrl.text.trim());
              tx.app = appCtrl.text.trim();
              tx.name = nameCtrl.text.trim();
              tx.id = idCtrl.text.trim();
              tx.msg = msgCtrl.text.trim();
              tx.amount = double.tryParse(amountCtrl.text.trim()) ?? tx.amount;
              tx.charges = double.tryParse(chargesCtrl.text.trim()) ?? tx.charges;
              final rawDir = directionCtrl.text.trim().toUpperCase();
              tx.direction = rawDir.contains('IN') ? 'IN' : 'OUT';
              tx.type = typeCtrl.text.trim();
              tx.account = accountCtrl.text.trim();
              tx.category = categoryCtrl.text.trim();
              tx.ref = refCtrl.text.trim().isNotEmpty
                  ? refCtrl.text.trim()
                  : UpiTransaction.generateRef(tx.date, tx.id);
            }

            return Padding(
              padding: EdgeInsets.only(
                top: 20,
                left: 20,
                right: 20,
                bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Edit Transaction',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: isSavingSheet ? null : () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const Divider(),
                    _buildEditField('📅 Date (dd/MMM/yyyy)', dateCtrl),
                    _buildEditField('📱 App', appCtrl),
                    _buildEditField('👤 Name', nameCtrl),
                    _buildEditField('🆔 Transaction ID', idCtrl),
                    _buildEditField(
                      '📝 Msg',
                      msgCtrl,
                      onChanged: (newMsg) {
                        final matched = CategoryMappingService.categorize(
                          newMsg,
                          name: nameCtrl.text,
                          mappings: catMappings,
                        );
                        if (matched != 'Transfer to Others') {
                          categoryCtrl.text = matched;
                        }
                      },
                    ),
                    _buildEditField(
                      '💰 Amount',
                      amountCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                    _buildEditField(
                      '💸 Charges',
                      chargesCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    ),
                    _buildEditField('📊 Direction (OUT / IN)', directionCtrl),
                    _buildEditField('⇄ Mode / Type', typeCtrl),
                    _buildEditField('🏢 Account', accountCtrl),
                    _buildEditField('🏷️ Category', categoryCtrl),
                    _buildEditField('🔗 Ref', refCtrl),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            icon: const Icon(Icons.save_outlined, size: 18),
                            label: const Text('Save Locally'),
                            onPressed: isSavingSheet
                                ? null
                                : () async {
                                    applyControllerValues();
                                    await HistoryService.updateTransaction(
                                      tx,
                                      originalId: originalId,
                                      originalRef: originalRef,
                                    );
                                    if (ctx.mounted) Navigator.pop(ctx);
                                    await _loadAll();
                                    if (mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text('Saved changes to local history!'),
                                          behavior: SnackBarBehavior.floating,
                                        ),
                                      );
                                    }
                                  },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            icon: isSavingSheet
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.cloud_done_outlined, size: 18),
                            label: Text(isSavingSheet ? 'Saving...' : 'Save & Update Sheet'),
                            onPressed: isSavingSheet
                                ? null
                                : () async {
                                    applyControllerValues();
                                    await HistoryService.updateTransaction(
                                      tx,
                                      originalId: originalId,
                                      originalRef: originalRef,
                                    );

                                    final sheetsService = GoogleSheetsService.instance;
                                    await sheetsService.init();
                                    if (!sheetsService.isConnected) {
                                      if (ctx.mounted) Navigator.pop(ctx);
                                      await _loadAll();
                                      if (mounted) {
                                        GoogleSheetsSheet.show(
                                          context,
                                          pendingTransactions: [tx],
                                        );
                                      }
                                      return;
                                    }

                                    setSheetState(() => isSavingSheet = true);
                                    final res = await sheetsService.updateTransactionInSheet(
                                      tx,
                                      originalId: originalId,
                                      originalRef: originalRef,
                                    );
                                    if (ctx.mounted) Navigator.pop(ctx);
                                    await _loadAll();

                                    if (!mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(res.message),
                                        backgroundColor:
                                            res.success ? Colors.green.shade800 : Colors.red.shade700,
                                        behavior: SnackBarBehavior.floating,
                                        action: res.success && res.spreadsheetUrl != null
                                            ? SnackBarAction(
                                                label: 'VIEW',
                                                textColor: Colors.white,
                                                onPressed: () async {
                                                  final uri = Uri.parse(res.spreadsheetUrl!);
                                                  if (await canLaunchUrl(uri)) {
                                                    await launchUrl(
                                                      uri,
                                                      mode: LaunchMode.externalApplication,
                                                    );
                                                  }
                                                },
                                              )
                                            : null,
                                      ),
                                    );
                                  },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedItems = _selectedTransactions;
    final hasAnyItems = _activeTab == 'batches'
        ? _filteredBatches.any((b) => b.items.isNotEmpty)
        : _filteredSingles.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        leading: _isSelectionMode
            ? IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'Cancel Selection',
                onPressed: _exitSelectionMode,
              )
            : null,
        title: Text(
          _isSelectionMode
              ? '${selectedItems.length} Selected'
              : 'Extraction History',
        ),
        actions: _isSelectionMode
            ? [
                IconButton(
                  icon: const Icon(Icons.select_all),
                  tooltip: 'Select / Deselect All',
                  onPressed: _toggleSelectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.copy),
                  tooltip: 'Copy Selected',
                  onPressed: selectedItems.isEmpty ? null : _copySelected,
                ),
                IconButton(
                  icon: const Icon(Icons.share),
                  tooltip: 'Share Selected',
                  onPressed: selectedItems.isEmpty ? null : _shareSelected,
                ),
                IconButton(
                  icon: const Icon(Icons.send_to_mobile),
                  tooltip: 'Send Selected to Daily Finance',
                  onPressed: selectedItems.isEmpty ? null : _sendSelectedToDailyFinance,
                ),
              ]
            : [
                if (hasAnyItems)
                  IconButton(
                    icon: const Icon(Icons.checklist),
                    tooltip: 'Select Logs to Share',
                    onPressed: () => setState(() => _isSelectionMode = true),
                  ),
                IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Refresh',
                  onPressed: _loadAll,
                ),
                IconButton(
                  icon: const Icon(Icons.delete_sweep_outlined),
                  tooltip: 'Clear History',
                  onPressed: _clearAll,
                ),
                const UserProfileAvatar(),
              ],
      ),
      bottomNavigationBar: _isSelectionMode && selectedItems.isNotEmpty
          ? SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border(
                    top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.copy, size: 18),
                        label: Text('Copy (${selectedItems.length})'),
                        onPressed: _copySelected,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.share, size: 18),
                        label: Text('Share (${selectedItems.length})'),
                        onPressed: _shareSelected,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        icon: const Icon(Icons.send_to_mobile, size: 18),
                        label: const Text('Daily Fin'),
                        onPressed: _sendSelectedToDailyFinance,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : null,
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // Segmented Tab Selector
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: SegmentedButton<String>(
                    segments: [
                      ButtonSegment<String>(
                        value: 'batches',
                        label: Text('Batches (${_batches.length})'),
                        icon: const Icon(Icons.collections_bookmark_outlined),
                      ),
                      ButtonSegment<String>(
                        value: 'single',
                        label: Text('All (${_singleHistory.length})'),
                        icon: const Icon(Icons.receipt_long_outlined),
                      ),
                    ],
                    selected: {_activeTab},
                    onSelectionChanged: (set) {
                      setState(() {
                        _activeTab = set.first;
                        _isSelectionMode = false;
                        _selectedSingleIndices.clear();
                        _selectedBatchItemKeys.clear();
                      });
                    },
                  ),
                ),

                // Date Picker & Google Sheets Fetch Bar
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                  ),
                  child: Row(
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: _pickDate,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.calendar_today,
                                size: 16,
                                color: _filterDate != null ? Colors.green : Colors.grey.shade600,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _filterDate != null
                                    ? UpiTransaction.formatDate(_filterDate!)
                                    : 'Select Date',
                                style: TextStyle(
                                  fontWeight: _filterDate != null ? FontWeight.bold : FontWeight.w600,
                                  fontSize: 13,
                                  color: _filterDate != null ? Colors.green.shade800 : null,
                                ),
                              ),
                              const Icon(Icons.arrow_drop_down, size: 18),
                            ],
                          ),
                        ),
                      ),
                      if (_filterDate != null)
                        IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          tooltip: 'Clear Date Filter',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() {
                            _filterDate = null;
                            _selectedSingleIndices.clear();
                            _selectedBatchItemKeys.clear();
                          }),
                        ),
                      const Spacer(),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        ),
                        onPressed: _isFetchingSheets ? null : _fetchFromSheetsForDate,
                        icon: _isFetchingSheets
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.cloud_download_outlined, size: 16),
                        label: Text(_isFetchingSheets ? 'Fetching...' : 'Fetch Sheet'),
                      ),
                    ],
                  ),
                ),

                // Content
                Expanded(
                  child: _activeTab == 'batches' ? _buildBatchesView() : _buildSingleView(),
                ),
              ],
            ),
    );
  }

  Widget _buildBatchesView() {
    final batches = _filteredBatches;
    if (batches.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.collections_bookmark_outlined, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 12),
            Text(
              _filterDate != null
                  ? 'No batches found for ${UpiTransaction.formatDate(_filterDate!)}'
                  : 'No batch extractions saved yet',
              style: const TextStyle(fontSize: 16, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            Text(
              _filterDate != null
                  ? 'Tap "Fetch Sheet" to pull records from Google Sheets for this date'
                  : 'When you process multiple screenshots in Batch Mode,\nthey will automatically appear here.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 80),
      itemCount: batches.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (ctx, i) {
        final batch = batches[i];
        final amountStr = batch.totalAmount % 1 == 0
            ? batch.totalAmount.toInt().toString()
            : batch.totalAmount.toStringAsFixed(2);
        final chargesStr = batch.totalCharges % 1 == 0
            ? batch.totalCharges.toInt().toString()
            : batch.totalCharges.toStringAsFixed(2);

        final batchAllSelected = batch.items.isNotEmpty &&
            List.generate(batch.items.length, (idx) => _batchItemKey(batch, idx))
                .every(_selectedBatchItemKeys.contains);
        final batchSomeSelected = List.generate(
          batch.items.length,
          (idx) => _batchItemKey(batch, idx),
        ).any(_selectedBatchItemKeys.contains);

        return Card(
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: batchSomeSelected
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.outlineVariant,
              width: batchSomeSelected ? 1.5 : 1,
            ),
          ),
          child: ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            leading: _isSelectionMode
                ? Checkbox(
                    value: batchAllSelected
                        ? true
                        : (batchSomeSelected ? null : false),
                    tristate: true,
                    onChanged: (_) {
                      setState(() {
                        final keys = List.generate(
                          batch.items.length,
                          (idx) => _batchItemKey(batch, idx),
                        );
                        if (batchAllSelected) {
                          _selectedBatchItemKeys.removeAll(keys);
                        } else {
                          _selectedBatchItemKeys.addAll(keys);
                        }
                      });
                    },
                  )
                : CircleAvatar(
                    backgroundColor: Colors.green.shade50,
                    child: const Icon(Icons.inventory_2_outlined, color: Colors.green),
                  ),
            title: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Batch #${_batches.length - i} • ${batch.count} Items',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '₹$amountStr',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: Colors.green,
                  ),
                ),
              ],
            ),
            subtitle: Text(
              '${batch.formattedDate}${batch.totalCharges > 0 ? " • Charges: ₹$chargesStr" : ""}',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Divider(),
                    // Action Buttons for Batch
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                            ),
                            icon: const Icon(Icons.copy_all, size: 16),
                            label: const Text('Copy All', overflow: TextOverflow.ellipsis),
                            onPressed: () => _copyBatch(batch),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          icon: const Icon(Icons.share, size: 18),
                          tooltip: 'Share Batch',
                          onPressed: () => _shareBatch(batch),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          icon: const Icon(Icons.send_to_mobile, size: 18),
                          tooltip: 'Send Batch to Daily Finance',
                          onPressed: () => _sendBatchToDailyFinance(batch),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          icon: const Icon(Icons.table_chart, size: 18, color: Colors.green),
                          tooltip: 'Sync Batch to Google Sheets',
                          onPressed: () => _syncToSheets(batch.items),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                          tooltip: 'Delete Batch',
                          onPressed: () => _deleteBatch(i),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // Itemized list preview
                    Container(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: batch.items.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (itemCtx, itemIdx) {
                          final item = batch.items[itemIdx];
                          final itemKey = _batchItemKey(batch, itemIdx);
                          final isSelected = _selectedBatchItemKeys.contains(itemKey);
                          final itemAmt = item.amount % 1 == 0
                              ? item.amount.toInt().toString()
                              : item.amount.toStringAsFixed(2);

                          return ListTile(
                            dense: true,
                            selected: isSelected,
                            contentPadding: EdgeInsets.zero,
                            leading: _isSelectionMode
                                ? Checkbox(
                                    value: isSelected,
                                    visualDensity: VisualDensity.compact,
                                    onChanged: (_) {
                                      setState(() {
                                        if (isSelected) {
                                          _selectedBatchItemKeys.remove(itemKey);
                                        } else {
                                          _selectedBatchItemKeys.add(itemKey);
                                        }
                                      });
                                    },
                                  )
                                : null,
                            onLongPress: () {
                              setState(() {
                                _isSelectionMode = true;
                                if (isSelected) {
                                  _selectedBatchItemKeys.remove(itemKey);
                                } else {
                                  _selectedBatchItemKeys.add(itemKey);
                                }
                              });
                            },
                            onTap: () {
                              if (_isSelectionMode) {
                                setState(() {
                                  if (isSelected) {
                                    _selectedBatchItemKeys.remove(itemKey);
                                  } else {
                                    _selectedBatchItemKeys.add(itemKey);
                                  }
                                });
                              } else {
                                _showTransactionDetailSheet(item);
                              }
                            },
                            title: Text(
                              '${itemIdx + 1}. ${item.name}',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${item.date} • ${item.account} • ${item.category}\nRef: ${item.ref}',
                              style: const TextStyle(fontSize: 11),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      '₹$itemAmt',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                        color: Colors.red,
                                      ),
                                    ),
                                    if (item.charges > 0)
                                      Text(
                                        '+₹${item.charges % 1 == 0 ? item.charges.toInt() : item.charges} fee',
                                        style: const TextStyle(fontSize: 10, color: Colors.orange),
                                      ),
                                  ],
                                ),
                                const SizedBox(width: 4),
                                IconButton(
                                  icon: const Icon(Icons.edit_outlined, size: 18),
                                  tooltip: 'Edit & Save',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _showEditTransactionSheet(item),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSingleView() {
    final singles = _filteredSingles;
    if (singles.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.history_toggle_off, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 12),
            Text(
              _filterDate != null
                  ? 'No transactions found for ${UpiTransaction.formatDate(_filterDate!)}'
                  : 'No single extractions in history',
              style: const TextStyle(fontSize: 16, color: Colors.grey),
            ),
            if (_filterDate != null) ...[
              const SizedBox(height: 8),
              const Text(
                'Tap "Fetch Sheet" to pull records from Google Sheets for this date',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
            ],
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 80),
      itemCount: singles.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (ctx, i) {
        final item = singles[i];
        final isOut = item.direction.contains('OUT');
        final isSelected = _selectedSingleIndices.contains(i);
        final itemAmt = item.amount % 1 == 0
            ? item.amount.toInt().toString()
            : item.amount.toStringAsFixed(2);

        return Card(
          elevation: isSelected ? 2 : 0.8,
          color: isSelected
              ? Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35)
              : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: isSelected
                ? BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.5)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onLongPress: () {
              setState(() {
                _isSelectionMode = true;
                if (isSelected) {
                  _selectedSingleIndices.remove(i);
                } else {
                  _selectedSingleIndices.add(i);
                }
              });
            },
            onTap: () {
              if (_isSelectionMode) {
                setState(() {
                  if (isSelected) {
                    _selectedSingleIndices.remove(i);
                  } else {
                    _selectedSingleIndices.add(i);
                  }
                });
              } else {
                _showTransactionDetailSheet(item);
              }
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          if (_isSelectionMode)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Icon(
                                isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
                                color: isSelected
                                    ? Theme.of(context).colorScheme.primary
                                    : Colors.grey,
                              ),
                            ),
                          CircleAvatar(
                            radius: 16,
                            backgroundColor: isOut ? Colors.red.shade100 : Colors.green.shade100,
                            child: Icon(
                              isOut ? Icons.arrow_outward : Icons.arrow_downward,
                              size: 16,
                              color: isOut ? Colors.red.shade800 : Colors.green.shade800,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.name.isNotEmpty ? item.name : 'Unknown Payee',
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                ),
                                Text(
                                  '${item.date} • ${item.app}',
                                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '₹$itemAmt',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                        color: isOut ? Colors.red.shade700 : Colors.green.shade700,
                      ),
                    ),
                  ],
                ),
                const Divider(height: 18),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Chip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      avatar: const Icon(Icons.account_balance, size: 14),
                      label: Text(
                        item.account,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Chip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      avatar: const Icon(Icons.category, size: 14),
                      label: Text(
                        item.category,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      ),
                      icon: const Icon(Icons.send_to_mobile, size: 16),
                      label: const Text('Daily Finance', style: TextStyle(fontSize: 12)),
                      onPressed: () => _sendSingleToDailyFinance(item),
                    ),
                    const Spacer(),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      tooltip: 'Edit & Save',
                      onPressed: () => _showEditTransactionSheet(item),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.table_chart, size: 18, color: Colors.green),
                      tooltip: 'Sync to Sheets',
                      onPressed: () => _syncToSheets([item]),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.copy, size: 18),
                      tooltip: 'Copy details',
                      onPressed: () => _copySingle(item),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.share, size: 18),
                      tooltip: 'Share details',
                      onPressed: () => _shareSingle(item),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.delete_outline, size: 18, color: Colors.red.shade400),
                      tooltip: 'Delete',
                      onPressed: () => _deleteSingle(i),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
}
