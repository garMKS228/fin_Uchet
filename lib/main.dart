import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CoffeeVendingApp());
}

class CoffeeVendingApp extends StatelessWidget {
  const CoffeeVendingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'КофеВенд Учёт (Демо)',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF5D3A28)),
        useMaterial3: true,
      ),
      home: const DemoHomeScreen(),
    );
  }
}

enum TransactionType { income, expense }

class VendingMachine {
  final String id;
  final String name;
  final String location;
  final bool isActive;

  const VendingMachine({
    required this.id,
    required this.name,
    required this.location,
    this.isActive = true,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'location': location,
        'isActive': isActive,
      };

  factory VendingMachine.fromJson(Map<String, dynamic> json) => VendingMachine(
        id: json['id'] as String,
        name: json['name'] as String,
        location: json['location'] as String,
        isActive: (json['isActive'] as bool?) ?? true,
      );
}

class FinancialTransaction {
  final String id;
  final String machineId;
  final TransactionType type;
  final String category;
  final double amount;
  final DateTime date;
  final String? note;

  const FinancialTransaction({
    required this.id,
    required this.machineId,
    required this.type,
    required this.category,
    required this.amount,
    required this.date,
    this.note,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'machineId': machineId,
        'type': type.name,
        'category': category,
        'amount': amount,
        'date': date.toIso8601String(),
        'note': note,
      };

  factory FinancialTransaction.fromJson(Map<String, dynamic> json) =>
      FinancialTransaction(
        id: json['id'] as String,
        machineId: json['machineId'] as String,
        type: (json['type'] as String) == TransactionType.income.name
            ? TransactionType.income
            : TransactionType.expense,
        category: json['category'] as String,
        amount: (json['amount'] as num).toDouble(),
        date: DateTime.parse(json['date'] as String),
        note: json['note'] as String?,
      );
}

class DemoHomeScreen extends StatefulWidget {
  const DemoHomeScreen({super.key});

  @override
  State<DemoHomeScreen> createState() => _DemoHomeScreenState();
}

class _DemoHomeScreenState extends State<DemoHomeScreen> {
  static const _machinesKey = 'vending_machines_v1';
  static const _transactionsKey = 'financial_transactions_v1';

  int _selectedTab = 0;
  String? _selectedMachineFilter;
  bool _isLoading = true;

  List<VendingMachine> _machines = [];
  List<FinancialTransaction> _transactions = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  List<VendingMachine> _defaultMachines() => const [
        VendingMachine(
          id: 'm1',
          name: 'Аппарат #01',
          location: 'БЦ «Горизонт», 1 этаж',
        ),
        VendingMachine(
          id: 'm2',
          name: 'Аппарат #02',
          location: 'Фитнес-клуб «Импульс»',
        ),
        VendingMachine(
          id: 'm3',
          name: 'Аппарат #03',
          location: 'ТЦ «Пассаж», вход у фуд-корта',
        ),
      ];

  List<FinancialTransaction> _defaultTransactions() => [
        FinancialTransaction(
          id: 't1',
          machineId: 'm1',
          type: TransactionType.income,
          category: 'Выручка (безнал + нал)',
          amount: 14500,
          date: DateTime(2026, 12, 5),
          note: 'Инкассация и выгрузка за 5 дней',
        ),
        FinancialTransaction(
          id: 't2',
          machineId: 'm1',
          type: TransactionType.expense,
          category: 'Аренда точки',
          amount: 5000,
          date: DateTime(2026, 12, 1),
        ),
        FinancialTransaction(
          id: 't3',
          machineId: 'm2',
          type: TransactionType.income,
          category: 'Выручка (безнал + нал)',
          amount: 19200,
          date: DateTime(2026, 12, 6),
        ),
        FinancialTransaction(
          id: 't4',
          machineId: 'm2',
          type: TransactionType.expense,
          category: 'Зерно, молоко, стаканчики',
          amount: 6400,
          date: DateTime(2026, 12, 6),
        ),
        FinancialTransaction(
          id: 't5',
          machineId: 'm3',
          type: TransactionType.income,
          category: 'Выручка (безнал + нал)',
          amount: 9800,
          date: DateTime(2026, 12, 4),
        ),
        FinancialTransaction(
          id: 't6',
          machineId: 'm3',
          type: TransactionType.expense,
          category: 'Обслуживание / ремонт',
          amount: 2500,
          date: DateTime(2026, 12, 4),
          note: 'Замена уплотнителя заварного блока',
        ),
      ];

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    final rawMachines = prefs.getString(_machinesKey);
    final rawTransactions = prefs.getString(_transactionsKey);

    if (rawMachines == null || rawTransactions == null) {
      _machines = List<VendingMachine>.from(_defaultMachines());
      _transactions = _defaultTransactions();
      await _saveData();
    } else {
      final decodedMachines = jsonDecode(rawMachines) as List<dynamic>;
      final decodedTransactions = jsonDecode(rawTransactions) as List<dynamic>;
      _machines = decodedMachines
          .map((e) => VendingMachine.fromJson(e as Map<String, dynamic>))
          .toList();
      _transactions = decodedTransactions
          .map((e) => FinancialTransaction.fromJson(e as Map<String, dynamic>))
          .toList();
    }

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    final machinesJson = jsonEncode(_machines.map((m) => m.toJson()).toList());
    final transactionsJson =
        jsonEncode(_transactions.map((t) => t.toJson()).toList());
    await prefs.setString(_machinesKey, machinesJson);
    await prefs.setString(_transactionsKey, transactionsJson);
  }

  Future<void> _resetDemoData() async {
    setState(() {
      _selectedMachineFilter = null;
      _machines = List<VendingMachine>.from(_defaultMachines());
      _transactions = _defaultTransactions();
    });
    await _saveData();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Демо-данные восстановлены')),
    );
  }

  List<FinancialTransaction> get _filteredTransactions {
    final list = _selectedMachineFilter == null
        ? List<FinancialTransaction>.from(_transactions)
        : _transactions
            .where((t) => t.machineId == _selectedMachineFilter)
            .toList();
    list.sort((a, b) => b.date.compareTo(a.date));
    return list;
  }

  double _sumByType(TransactionType type, {String? machineId}) {
    return _transactions
        .where(
          (t) =>
              t.type == type && (machineId == null || t.machineId == machineId),
        )
        .fold(0.0, (acc, item) => acc + item.amount);
  }

  String _machineName(String id) {
    return _machines
        .firstWhere(
          (m) => m.id == id,
          orElse: () => const VendingMachine(
            id: 'unknown',
            name: 'Неизвестный аппарат',
            location: '',
          ),
        )
        .name;
  }

  String _formatMoney(double value) {
    final sign = value < 0 ? '-' : '';
    final absVal = value.abs().round().toString();
    final chars = absVal.split('').reversed.toList();
    final buffer = StringBuffer();
    for (int i = 0; i < chars.length; i++) {
      if (i > 0 && i % 3 == 0) buffer.write(' ');
      buffer.write(chars[i]);
    }
    return '$sign${buffer.toString().split('').reversed.join()} ₽';
  }

  String _formatDate(DateTime date) {
    final d = date.day.toString().padLeft(2, '0');
    final m = date.month.toString().padLeft(2, '0');
    return '$d.$m.${date.year}';
  }

  void _openAddTransactionSheet({
    TransactionType initialType = TransactionType.income,
  }) {
    if (_machines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала добавьте хотя бы один аппарат')),
      );
      return;
    }

    final amountController = TextEditingController();
    final noteController = TextEditingController();
    TransactionType selectedType = initialType;
    String selectedMachineId = _selectedMachineFilter ?? _machines.first.id;

    const incomeCategories = [
      'Выручка (безнал + нал)',
      'Наличные',
      'Безнал / СБП',
    ];
    const expenseCategories = [
      'Зерно, молоко, стаканчики',
      'Аренда точки',
      'Обслуживание / ремонт',
      'Прочие расходы',
    ];

    String selectedCategory = selectedType == TransactionType.income
        ? incomeCategories.first
        : expenseCategories.first;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final categories = selectedType == TransactionType.income
                ? incomeCategories
                : expenseCategories;
            if (!categories.contains(selectedCategory)) {
              selectedCategory = categories.first;
            }

            return Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 8,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Новая операция',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<TransactionType>(
                    segments: const [
                      ButtonSegment(
                        value: TransactionType.income,
                        label: Text('Доход'),
                        icon: Icon(Icons.add_circle_outline),
                      ),
                      ButtonSegment(
                        value: TransactionType.expense,
                        label: Text('Расход'),
                        icon: Icon(Icons.remove_circle_outline),
                      ),
                    ],
                    selected: {selectedType},
                    onSelectionChanged: (set) {
                      setModalState(() => selectedType = set.first);
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: selectedMachineId,
                    decoration: const InputDecoration(
                      labelText: 'Аппарат / точка',
                      border: OutlineInputBorder(),
                    ),
                    items: _machines
                        .map(
                          (m) => DropdownMenuItem(
                            value: m.id,
                            child: Text('${m.name} — ${m.location}'),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setModalState(() => selectedMachineId = val);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: selectedCategory,
                    decoration: const InputDecoration(
                      labelText: 'Статья',
                      border: OutlineInputBorder(),
                    ),
                    items: categories
                        .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                        .toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setModalState(() => selectedCategory = val);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Сумма, ₽',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: noteController,
                    decoration: const InputDecoration(
                      labelText: 'Комментарий (необязательно)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () async {
                      final raw =
                          amountController.text.replaceAll(',', '.').trim();
                      final amount = double.tryParse(raw);
                      if (amount == null || amount <= 0) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Введите корректную сумму больше 0'),
                          ),
                        );
                        return;
                      }
                      setState(() {
                        _transactions.add(
                          FinancialTransaction(
                            id: DateTime.now()
                                .microsecondsSinceEpoch
                                .toString(),
                            machineId: selectedMachineId,
                            type: selectedType,
                            category: selectedCategory,
                            amount: amount,
                            date: DateTime.now(),
                            note: noteController.text.trim().isEmpty
                                ? null
                                : noteController.text.trim(),
                          ),
                        );
                      });
                      await _saveData();
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                    child: const Text('Сохранить'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _openAddMachineDialog() {
    final nameController = TextEditingController();
    final locationController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Добавить аппарат'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(
                labelText: 'Название (например, Аппарат #04)',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: locationController,
              decoration: const InputDecoration(
                labelText: 'Адрес / точка установки',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () async {
              final name = nameController.text.trim();
              final location = locationController.text.trim();
              if (name.isEmpty || location.isEmpty) return;
              setState(() {
                _machines.add(
                  VendingMachine(
                    id: 'm_${DateTime.now().millisecondsSinceEpoch}',
                    name: name,
                    location: location,
                  ),
                );
              });
              await _saveData();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
  }

  Widget _buildDashboardTab() {
    final totalIncome = _sumByType(TransactionType.income);
    final totalExpense = _sumByType(TransactionType.expense);
    final netProfit = totalIncome - totalExpense;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Чистая прибыль сети',
                  style: TextStyle(fontSize: 14, color: Colors.black54),
                ),
                const SizedBox(height: 4),
                Text(
                  _formatMoney(netProfit),
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                    color: netProfit >= 0
                        ? Colors.green.shade800
                        : Colors.red.shade700,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _MetricTile(
                        label: 'Доходы',
                        value: _formatMoney(totalIncome),
                        color: Colors.green.shade700,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _MetricTile(
                        label: 'Расходы',
                        value: _formatMoney(totalExpense),
                        color: Colors.red.shade700,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'Прибыль по аппаратам',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        ..._machines.map((m) {
          final inc = _sumByType(TransactionType.income, machineId: m.id);
          final exp = _sumByType(TransactionType.expense, machineId: m.id);
          final profit = inc - exp;

          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.coffee)),
              title: Text(
                m.name,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                '${m.location}\nДоход ${_formatMoney(inc)} · Расход ${_formatMoney(exp)}',
              ),
              isThreeLine: true,
              trailing: Text(
                _formatMoney(profit),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                  color: profit >= 0
                      ? Colors.green.shade800
                      : Colors.red.shade700,
                ),
              ),
              onTap: () {
                setState(() {
                  _selectedMachineFilter = m.id;
                  _selectedTab = 1;
                });
              },
            ),
          );
        }),
      ],
    );
  }

  Widget _buildOperationsTab() {
    final items = _filteredTransactions;

    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('Все аппараты'),
                selected: _selectedMachineFilter == null,
                onSelected: (_) =>
                    setState(() => _selectedMachineFilter = null),
              ),
              const SizedBox(width: 8),
              ..._machines.map(
                (m) => Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(m.name),
                    selected: _selectedMachineFilter == m.id,
                    onSelected: (_) =>
                        setState(() => _selectedMachineFilter = m.id),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? const Center(child: Text('Операций пока нет'))
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, idx) {
                    final t = items[idx];
                    final isIncome = t.type == TransactionType.income;
                    return Dismissible(
                      key: ValueKey(t.id),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        color: Colors.red.shade600,
                        child: const Icon(Icons.delete, color: Colors.white),
                      ),
                      onDismissed: (_) async {
                        setState(() {
                          _transactions.removeWhere((item) => item.id == t.id);
                        });
                        await _saveData();
                      },
                      child: Card(
                        child: ListTile(
                          leading: Icon(
                            isIncome
                                ? Icons.arrow_downward
                                : Icons.arrow_upward,
                            color: isIncome
                                ? Colors.green.shade700
                                : Colors.red.shade700,
                          ),
                          title: Text(t.category),
                          subtitle: Text(
                            '${_machineName(t.machineId)} · ${_formatDate(t.date)}'
                            '${t.note != null ? '\n${t.note}' : ''}',
                          ),
                          isThreeLine: t.note != null,
                          trailing: Text(
                            '${isIncome ? '+' : '-'}${_formatMoney(t.amount)}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: isIncome
                                  ? Colors.green.shade700
                                  : Colors.red.shade700,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('КофеВенд — Учёт (Демо)'),
        actions: [
          if (_selectedTab == 0)
            IconButton(
              tooltip: 'Добавить аппарат',
              onPressed: _openAddMachineDialog,
              icon: const Icon(Icons.add_business),
            ),
          IconButton(
            tooltip: 'Сбросить к демо-данным',
            onPressed: _resetDemoData,
            icon: const Icon(Icons.restore),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : (_selectedTab == 0 ? _buildDashboardTab() : _buildOperationsTab()),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openAddTransactionSheet(),
        icon: const Icon(Icons.add),
        label: const Text('Операция'),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedTab,
        onDestinationSelected: (idx) => setState(() => _selectedTab = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.pie_chart_outline),
            selectedIcon: Icon(Icons.pie_chart),
            label: 'Сводка',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: 'Операции',
          ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MetricTile({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(fontSize: 12, color: Colors.black54)),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
                fontSize: 15, fontWeight: FontWeight.bold, color: color),
          ),
        ],
      ),
    );
  }
}