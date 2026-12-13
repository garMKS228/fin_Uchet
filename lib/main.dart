import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  runApp(const ProviderScope(child: VendingFinanceApp()));
}

class VendingFinanceApp extends StatelessWidget {
  const VendingFinanceApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ВендингФинанс',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4E342E)),
        useMaterial3: true,
      ),
      home: const PinGateScreen(),
    );
  }
}

// --- МОДЕЛИ ---

enum OperationType { income, expense }

enum OperationSource { bank, manual }

enum ReportPeriodPreset { currentMonth, previousMonth, custom }

class Machine {
  final int id;
  final String name;
  final String address;
  final String? terminalId;
  final bool isActive;

  const Machine({
    required this.id,
    required this.name,
    required this.address,
    this.terminalId,
    this.isActive = true,
  });

  Machine copyWith({
    int? id,
    String? name,
    String? address,
    String? terminalId,
    bool clearTerminalId = false,
    bool? isActive,
  }) {
    return Machine(
      id: id ?? this.id,
      name: name ?? this.name,
      address: address ?? this.address,
      terminalId: clearTerminalId ? null : (terminalId ?? this.terminalId),
      isActive: isActive ?? this.isActive,
    );
  }

  factory Machine.fromMap(Map<String, dynamic> map) => Machine(
        id: map['id'] as int,
        name: map['name'] as String,
        address: map['address'] as String,
        terminalId: map['terminal_id'] as String?,
        isActive: (map['is_active'] as int? ?? 1) == 1,
      );
}

class ExpenseCategory {
  final int id;
  final String name;

  const ExpenseCategory({required this.id, required this.name});

  factory ExpenseCategory.fromMap(Map<String, dynamic> map) => ExpenseCategory(
        id: map['id'] as int,
        name: map['name'] as String,
      );
}

class OperationRecord {
  final int id;
  final OperationType type;
  final int amountKopeks;
  final DateTime operationDate;
  final int? machineId;
  final int? categoryId;
  final String? note;
  final OperationSource source;
  final String? externalId;

  const OperationRecord({
    required this.id,
    required this.type,
    required this.amountKopeks,
    required this.operationDate,
    this.machineId,
    this.categoryId,
    this.note,
    required this.source,
    this.externalId,
  });

  factory OperationRecord.fromMap(Map<String, dynamic> map) => OperationRecord(
        id: map['id'] as int,
        type: map['type'] == 'income'
            ? OperationType.income
            : OperationType.expense,
        amountKopeks: (map['amount'] as num).toInt(),
        operationDate: DateTime.parse(map['operation_date'] as String),
        machineId: map['machine_id'] as int?,
        categoryId: map['category_id'] as int?,
        note: map['note'] as String?,
        source: map['source'] == 'bank'
            ? OperationSource.bank
            : OperationSource.manual,
        externalId: map['external_id'] as String?,
      );
}

// --- MOCK-СЕРВЕР / ИМИТАЦИЯ FINTECH OPEN API ---

class MockBankTransactionDto {
  final String externalId;
  final String terminalId;
  final int amountKopeks;
  final DateTime occurredAt;
  final String description;

  const MockBankTransactionDto({
    required this.externalId,
    required this.terminalId,
    required this.amountKopeks,
    required this.occurredAt,
    required this.description,
  });
}

class MockBankAcquiringService {
  int _batchCounter = 0;

  Future<List<MockBankTransactionDto>> fetchAcquiringTransactions({
    required List<String> activeTerminalIds,
  }) async {
    await Future.delayed(const Duration(milliseconds: 500));
    _batchCounter++;

    final now = DateTime.now();
    final items = <MockBankTransactionDto>[];

    for (final tid in activeTerminalIds) {
      items.add(
        MockBankTransactionDto(
          externalId: 'tx_${tid}_001',
          terminalId: tid,
          amountKopeks: 145000,
          occurredAt: now.subtract(const Duration(hours: 6)),
          description: 'Эквайринг СБП/карта • $tid',
        ),
      );
      items.add(
        MockBankTransactionDto(
          externalId: 'tx_${tid}_002',
          terminalId: tid,
          amountKopeks: 89000,
          occurredAt: now.subtract(const Duration(hours: 2)),
          description: 'Эквайринг карта • $tid',
        ),
      );

      if (_batchCounter > 1) {
        items.add(
          MockBankTransactionDto(
            externalId: 'tx_${tid}_batch_$_batchCounter',
            terminalId: tid,
            amountKopeks: 120000,
            occurredAt: now,
            description: 'Эквайринг • пакет #$_batchCounter • $tid',
          ),
        );
      }
    }

    return items;
  }
}

// --- ЛОКАЛЬНАЯ БД (SQLITE) И РЕЗЕРВНОЕ КОПИРОВАНИЕ ---

class LocalDatabase {
  static Database? _db;

  static const defaultCategories = [
    'Аренда',
    'Электроэнергия',
    'Обслуживание',
    'Закупка товара',
    'Налоги',
    'Фискальная техника',
  ];

  Future<String> getDbFilePath() async {
    final dbDir = await getDatabasesPath();
    return p.join(dbDir, 'vending_finance_mvp.db');
  }

  Future<String> getBackupFilePath() async {
    final docsDir = await getApplicationDocumentsDirectory();
    return p.join(docsDir.path, 'vending_finance_backup.db');
  }

  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    final fullPath = await getDbFilePath();
    _db = await openDatabase(
      fullPath,
      version: 2,
      onCreate: _createDb,
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS app_settings (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
          ''');
        }
      },
    );
    return _db!;
  }

  Future<void> _createDb(Database db, int version) async {
    await db.execute('''
      CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE machines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        address TEXT NOT NULL,
        terminal_id TEXT UNIQUE,
        is_active INTEGER NOT NULL DEFAULT 1
      )
    ''');

    await db.execute('''
      CREATE TABLE categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE
      )
    ''');

    await db.execute('''
      CREATE TABLE operations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL CHECK (type IN ('income', 'expense')),
        amount INTEGER NOT NULL,
        operation_date TEXT NOT NULL,
        machine_id INTEGER,
        category_id INTEGER,
        note TEXT,
        source TEXT NOT NULL CHECK (source IN ('bank', 'manual')),
        external_id TEXT UNIQUE,
        FOREIGN KEY (machine_id) REFERENCES machines (id),
        FOREIGN KEY (category_id) REFERENCES categories (id)
      )
    ''');

    await db.execute(
        'CREATE INDEX idx_operations_date ON operations (operation_date)');
    await db.execute(
        'CREATE INDEX idx_operations_machine ON operations (machine_id)');
    await db.execute(
        'CREATE INDEX idx_operations_type ON operations (type)');

    for (final cat in defaultCategories) {
      await db.insert(
        'categories',
        {'name': cat},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }

    final m1 = await db.insert('machines', {
      'name': 'Кофейня #1',
      'address': 'БЦ «Север», 1 этаж',
      'terminal_id': 'TID-1001',
      'is_active': 1,
    });
    final m2 = await db.insert('machines', {
      'name': 'Кофейня #2',
      'address': 'Фитнес «Ритм», холл',
      'terminal_id': 'TID-1002',
      'is_active': 1,
    });

    final catRows = await db.query('categories');
    final rentId =
        catRows.firstWhere((r) => r['name'] == 'Аренда')['id'] as int;
    final goodsId = catRows
        .firstWhere((r) => r['name'] == 'Закупка товара')['id'] as int;

    await db.insert('operations', {
      'type': 'expense',
      'amount': 450000,
      'operation_date': DateTime.now()
          .subtract(const Duration(days: 3))
          .toIso8601String(),
      'machine_id': m1,
      'category_id': rentId,
      'note': 'Аренда за первую неделю',
      'source': 'manual',
      'external_id': null,
    });

    await db.insert('operations', {
      'type': 'expense',
      'amount': 320000,
      'operation_date': DateTime.now()
          .subtract(const Duration(days: 1))
          .toIso8601String(),
      'machine_id': m2,
      'category_id': goodsId,
      'note': 'Зерно и стаканчики',
      'source': 'manual',
      'external_id': null,
    });
  }

  Future<void> _deleteDbFiles(String dbPath) async {
    try {
      await databaseFactory.deleteDatabase(dbPath);
    } catch (_) {}

    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final f = File('$dbPath$suffix');
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }

  Future<String> createBackup() async {
    final db = await database;
    final srcPath = await getDbFilePath();
    final dstPath = await getBackupFilePath();

    try {
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE);');
    } catch (_) {}

    final src = File(srcPath);
    if (!await src.exists()) {
      throw Exception('Файл базы данных не найден: $srcPath');
    }

    await File(dstPath).parent.create(recursive: true);
    await src.copy(dstPath);
    return dstPath;
  }

  Future<bool> restoreBackup() async {
    final backupPath = await getBackupFilePath();
    final backupFile = File(backupPath);
    if (!await backupFile.exists()) return false;

    if (_db != null) {
      if (_db!.isOpen) {
        await _db!.close();
      }
      _db = null;
    }

    final targetPath = await getDbFilePath();
    await _deleteDbFiles(targetPath);
    await File(targetPath).parent.create(recursive: true);
    await backupFile.copy(targetPath);

    await database;
    return true;
  }
}
// --- СОСТОЯНИЕ ПРИЛОЖЕНИЯ (RIVERPOD) ---

class AppState {
  final bool isInitialized;
  final List<Machine> machines;
  final List<ExpenseCategory> categories;
  final List<OperationRecord> operations;
  final bool isBankConnected;
  final bool isSyncing;
  final DateTime? lastSyncAt;
  final DateTime? lastBackupAt;
  final String? syncError;
  final String? pinCode;

  const AppState({
    this.isInitialized = false,
    this.machines = const [],
    this.categories = const [],
    this.operations = const [],
    this.isBankConnected = true,
    this.isSyncing = false,
    this.lastSyncAt,
    this.lastBackupAt,
    this.syncError,
    this.pinCode,
  });

  AppState copyWith({
    bool? isInitialized,
    List<Machine>? machines,
    List<ExpenseCategory>? categories,
    List<OperationRecord>? operations,
    bool? isBankConnected,
    bool? isSyncing,
    DateTime? lastSyncAt,
    DateTime? lastBackupAt,
    String? syncError,
    bool clearSyncError = false,
    String? pinCode,
    bool clearPinCode = false,
  }) {
    return AppState(
      isInitialized: isInitialized ?? this.isInitialized,
      machines: machines ?? this.machines,
      categories: categories ?? this.categories,
      operations: operations ?? this.operations,
      isBankConnected: isBankConnected ?? this.isBankConnected,
      isSyncing: isSyncing ?? this.isSyncing,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastBackupAt: lastBackupAt ?? this.lastBackupAt,
      syncError: clearSyncError ? null : (syncError ?? this.syncError),
      pinCode: clearPinCode ? null : (pinCode ?? this.pinCode),
    );
  }
}

class AppNotifier extends StateNotifier<AppState> {
  final LocalDatabase _dbHelper;
  final MockBankAcquiringService _bankService;

  AppNotifier(this._dbHelper, this._bankService) : super(const AppState()) {
    loadAll();
  }

  Future<void> loadAll() async {
    final db = await _dbHelper.database;
    final mRows = await db.query('machines', orderBy: 'id ASC');
    final cRows = await db.query('categories', orderBy: 'id ASC');
    final oRows =
        await db.query('operations', orderBy: 'operation_date DESC, id DESC');
    final sRows = await db.query('app_settings');

    String? storedPin;
    bool bankConn = true;
    for (final row in sRows) {
      if (row['key'] == 'pin_code') storedPin = row['value'] as String;
      if (row['key'] == 'bank_connected') {
        bankConn = (row['value'] as String) == '1';
      }
    }

    state = state.copyWith(
      isInitialized: true,
      machines: mRows.map(Machine.fromMap).toList(),
      categories: cRows.map(ExpenseCategory.fromMap).toList(),
      operations: oRows.map(OperationRecord.fromMap).toList(),
      pinCode: storedPin,
      clearPinCode: storedPin == null,
      isBankConnected: bankConn,
    );
  }

  Future<void> savePin(String pin) async {
    final db = await _dbHelper.database;
    await db.insert(
      'app_settings',
      {'key': 'pin_code', 'value': pin},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    state = state.copyWith(pinCode: pin);
  }

  Future<void> resetPin() async {
    final db = await _dbHelper.database;
    await db.delete('app_settings', where: 'key = ?', whereArgs: ['pin_code']);
    state = state.copyWith(clearPinCode: true);
  }

  Future<void> toggleBankConnection(bool connected) async {
    final db = await _dbHelper.database;
    await db.insert(
      'app_settings',
      {'key': 'bank_connected', 'value': connected ? '1' : '0'},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    state = state.copyWith(isBankConnected: connected, clearSyncError: true);
  }

  bool isTerminalIdTaken(String tid, {int? excludeMachineId}) {
    final normalized = tid.trim().toUpperCase();
    if (normalized.isEmpty) return false;
    return state.machines.any((m) =>
        m.id != excludeMachineId &&
        (m.terminalId?.trim().toUpperCase() == normalized));
  }

  Future<String?> addMachine({
    required String name,
    required String address,
    String? terminalId,
    bool isActive = true,
  }) async {
    final tid = terminalId?.trim().isEmpty == true ? null : terminalId?.trim();
    if (tid != null && isTerminalIdTaken(tid)) {
      return 'Terminal ID «$tid» уже привязан к другому аппарату';
    }
    final db = await _dbHelper.database;
    try {
      await db.insert('machines', {
        'name': name.trim(),
        'address': address.trim(),
        'terminal_id': tid,
        'is_active': isActive ? 1 : 0,
      });
      await loadAll();
      return null;
    } catch (_) {
      return 'Не удалось сохранить аппарат (возможно, TID уже используется)';
    }
  }

  Future<String?> updateMachine(Machine machine) async {
    final tid = machine.terminalId?.trim().isEmpty == true
        ? null
        : machine.terminalId?.trim();
    if (tid != null && isTerminalIdTaken(tid, excludeMachineId: machine.id)) {
      return 'Terminal ID «$tid» уже привязан к другому аппарату';
    }
    final db = await _dbHelper.database;
    try {
      await db.update(
        'machines',
        {
          'name': machine.name.trim(),
          'address': machine.address.trim(),
          'terminal_id': tid,
          'is_active': machine.isActive ? 1 : 0,
        },
        where: 'id = ?',
        whereArgs: [machine.id],
      );
      await loadAll();
      return null;
    } catch (_) {
      return 'Ошибка обновления аппарата';
    }
  }

  Future<void> setMachineActive(int machineId, bool active) async {
    final db = await _dbHelper.database;
    await db.update(
      'machines',
      {'is_active': active ? 1 : 0},
      where: 'id = ?',
      whereArgs: [machineId],
    );
    await loadAll();
  }

  Future<String?> addExpense({
    required int categoryId,
    required int amountKopeks,
    required DateTime date,
    int? machineId,
    String? note,
  }) async {
    if (amountKopeks <= 0) {
      return 'Сумма расхода должна быть больше 0';
    }
    final db = await _dbHelper.database;
    await db.insert('operations', {
      'type': 'expense',
      'amount': amountKopeks,
      'operation_date': date.toIso8601String(),
      'machine_id': machineId,
      'category_id': categoryId,
      'note': note?.trim().isEmpty == true ? null : note?.trim(),
      'source': 'manual',
      'external_id': null,
    });
    await runBackup(silent: true);
    await loadAll();
    return null;
  }

  Future<String?> updateExpense({
    required OperationRecord original,
    required int categoryId,
    required int amountKopeks,
    required DateTime date,
    int? machineId,
    String? note,
  }) async {
    if (original.source == OperationSource.bank ||
        original.type == OperationType.income) {
      return 'Редактирование банковских операций дохода запрещено';
    }
    if (amountKopeks <= 0) {
      return 'Сумма расхода должна быть больше 0';
    }
    final db = await _dbHelper.database;
    await db.update(
      'operations',
      {
        'amount': amountKopeks,
        'operation_date': date.toIso8601String(),
        'machine_id': machineId,
        'category_id': categoryId,
        'note': note?.trim().isEmpty == true ? null : note?.trim(),
      },
      where: 'id = ?',
      whereArgs: [original.id],
    );
    await runBackup(silent: true);
    await loadAll();
    return null;
  }

  Future<String?> deleteOperation(OperationRecord op) async {
    if (op.source == OperationSource.bank || op.type == OperationType.income) {
      return 'Удаление банковских операций дохода запрещено';
    }
    final db = await _dbHelper.database;
    await db.delete('operations', where: 'id = ?', whereArgs: [op.id]);
    await loadAll();
    return null;
  }

  Future<String?> addCategory(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'Введите название категории';
    final db = await _dbHelper.database;
    try {
      await db.insert('categories', {'name': trimmed});
      await loadAll();
      return null;
    } catch (_) {
      return 'Такая категория уже существует';
    }
  }

  Future<String?> deleteCategory(int categoryId) async {
    final db = await _dbHelper.database;
    final used = await db.query(
      'operations',
      where: 'category_id = ?',
      whereArgs: [categoryId],
      limit: 1,
    );
    if (used.isNotEmpty) {
      return 'Нельзя удалить категорию, по которой уже есть операции';
    }
    await db.delete('categories', where: 'id = ?', whereArgs: [categoryId]);
    await loadAll();
    return null;
  }

  Future<String> syncWithMockBank() async {
    if (!state.isBankConnected) {
      state = state.copyWith(syncError: 'Банковский счёт не подключён');
      return 'Банковский счёт не подключён';
    }

    final tidToMachineId = <String, int>{};
    for (final m in state.machines) {
      if (m.terminalId != null && m.terminalId!.trim().isNotEmpty) {
        tidToMachineId[m.terminalId!.trim().toUpperCase()] = m.id;
      }
    }

    if (tidToMachineId.isEmpty) {
      return 'Привяжите хотя бы один Terminal ID к аппарату';
    }

    state = state.copyWith(isSyncing: true, clearSyncError: true);

    try {
      final bankTxList = await _bankService.fetchAcquiringTransactions(
        activeTerminalIds: tidToMachineId.keys.toList(),
      );

      final db = await _dbHelper.database;
      int insertedCount = 0;

      await db.transaction((txn) async {
        for (final tx in bankTxList) {
          final machineId = tidToMachineId[tx.terminalId.toUpperCase()];
          if (machineId == null) continue;

          final insertedId = await txn.insert(
            'operations',
            {
              'type': 'income',
              'amount': tx.amountKopeks,
              'operation_date': tx.occurredAt.toIso8601String(),
              'machine_id': machineId,
              'category_id': null,
              'note': tx.description,
              'source': 'bank',
              'external_id': tx.externalId,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          if (insertedId != 0) {
            insertedCount++;
          }
        }
      });

      await loadAll();
      state = state.copyWith(
        isSyncing: false,
        lastSyncAt: DateTime.now(),
        clearSyncError: true,
      );
      return 'Синхронизация завершена. Новых операций: $insertedCount';
    } catch (e) {
      state = state.copyWith(
        isSyncing: false,
        syncError: 'Ошибка синхронизации: $e',
      );
      return 'Ошибка синхронизации';
    }
  }

  Future<String> runBackup({bool silent = false}) async {
    final path = await _dbHelper.createBackup();
    state = state.copyWith(lastBackupAt: DateTime.now());
    return 'Резервная копия сохранена:\n$path';
  }

  Future<String> restoreFromBackup() async {
    final ok = await _dbHelper.restoreBackup();
    if (!ok) return 'Файл резервной копии пока не создан';
    await loadAll();
    return 'База данных успешно восстановлена из резервной копии';
  }

  Future<String> exportReportCsv(List<OperationRecord> ops) async {
    final docsDir = await getApplicationDocumentsDirectory();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final filePath = p.join(docsDir.path, 'vending_report_$ts.csv');

    final machineMap = {for (final m in state.machines) m.id: m.name};
    final categoryMap = {for (final c in state.categories) c.id: c.name};

    final sb = StringBuffer();
    sb.writeln('Дата;Тип;Источник;Аппарат;Категория;Сумма_руб;Примечание');
    for (final op in ops) {
      final dateStr = formatDateRu(op.operationDate);
      final typeStr = op.type == OperationType.income ? 'Доход' : 'Расход';
      final sourceStr = op.source == OperationSource.bank ? 'Банк' : 'Вручную';
      final machineStr =
          op.machineId != null ? (machineMap[op.machineId] ?? '') : 'Общий';
      final catStr =
          op.categoryId != null ? (categoryMap[op.categoryId] ?? '') : '';
      final rubStr = (op.amountKopeks / 100).toStringAsFixed(2);
      final noteStr = (op.note ?? '').replaceAll(';', ',');
      sb.writeln(
          '$dateStr;$typeStr;$sourceStr;$machineStr;$catStr;$rubStr;$noteStr');
    }

    // UTF-8 BOM, чтобы Excel на Windows корректно открывал кириллицу
    final bytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(sb.toString())];
    await File(filePath).writeAsBytes(bytes, flush: true);
    return filePath;
  }
}

final localDbProvider = Provider((_) => LocalDatabase());
final mockBankProvider = Provider((_) => MockBankAcquiringService());
final appStateProvider = StateNotifierProvider<AppNotifier, AppState>((ref) {
  return AppNotifier(ref.read(localDbProvider), ref.read(mockBankProvider));
});

// --- ВСПОМОГАТЕЛЬНЫЕ ФОРМАТЫ ---

String formatRubFromKopeks(int kopeks) {
  final isNeg = kopeks < 0;
  final rub = (kopeks.abs() / 100).round().toString();
  final rev = rub.split('').reversed.toList();
  final buf = StringBuffer();
  for (var i = 0; i < rev.length; i++) {
    if (i > 0 && i % 3 == 0) buf.write(' ');
    buf.write(rev[i]);
  }
  return '${isNeg ? '-' : ''}${buf.toString().split('').reversed.join()} ₽';
}

String formatDateRu(DateTime dt) {
  final d = dt.day.toString().padLeft(2, '0');
  final m = dt.month.toString().padLeft(2, '0');
  return '$d.$m.${dt.year}';
}

// --- ЭКРАН PIN-КОДА (СОХРАНЕНИЕ В SQLITE И СТРОГАЯ ПРОВЕРКА) ---

class PinGateScreen extends ConsumerStatefulWidget {
  const PinGateScreen({super.key});

  @override
  ConsumerState<PinGateScreen> createState() => _PinGateScreenState();
}

class _PinGateScreenState extends ConsumerState<PinGateScreen> {
  final _controller = TextEditingController();
  final _confirmController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appStateProvider);
    if (!state.isInitialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final savedPin = state.pinCode;
    final isSetup = savedPin == null;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.coffee_maker,
                      size: 56, color: Color(0xFF4E342E)),
                  const SizedBox(height: 16),
                  Text(
                    isSetup ? 'Создание PIN-кода' : 'Вход в ВендингФинанс',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 22, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isSetup
                        ? 'Задайте PIN из 4–6 цифр (он сохранится в БД)'
                        : 'Введите ваш PIN-код для доступа к учёту',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.black54),
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _controller,
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    onChanged: (_) {
                      if (_error != null) setState(() => _error = null);
                    },
                    decoration: InputDecoration(
                      labelText: isSetup ? 'Новый PIN-код' : 'PIN-код',
                      errorText: _error,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (isSetup) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _confirmController,
                      keyboardType: TextInputType.number,
                      obscureText: true,
                      maxLength: 6,
                      textAlign: TextAlign.center,
                      onChanged: (_) {
                        if (_error != null) setState(() => _error = null);
                      },
                      decoration: const InputDecoration(
                        labelText: 'Повторите PIN-код',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () async {
                      final pin = _controller.text.trim();
                      final isDigits = RegExp(r'^\d{4,6}$').hasMatch(pin);

                      if (isSetup) {
                        if (!isDigits) {
                          setState(() => _error = 'Введите от 4 до 6 цифр');
                          return;
                        }
                        if (pin != _confirmController.text.trim()) {
                          setState(() => _error = 'PIN-коды не совпадают');
                          return;
                        }
                        await ref.read(appStateProvider.notifier).savePin(pin);
                        if (!mounted) return;
                        _openMain();
                      } else {
                        if (pin == savedPin) {
                          _openMain();
                        } else {
                          setState(() => _error = 'Неверный PIN-код');
                        }
                      }
                    },
                    child: Text(isSetup ? 'Сохранить и войти' : 'Войти'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openMain() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const MainShellScreen()),
    );
  }
}

// --- ОСНОВНАЯ ОБОЛОЧКА С 4 ВКЛАДКАМИ ---

class MainShellScreen extends ConsumerStatefulWidget {
  const MainShellScreen({super.key});

  @override
  ConsumerState<MainShellScreen> createState() => _MainShellScreenState();
}

class _MainShellScreenState extends ConsumerState<MainShellScreen> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appStateProvider);

    final titles = ['Аппараты', 'Операции', 'Отчёты', 'Настройки'];
    final pages = [
      const MachinesTab(),
      const OperationsTab(),
      const ReportsTab(),
      const SettingsTab(),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(titles[_tabIndex]),
        actions: [
          IconButton(
            tooltip: 'Синхронизировать с банком (mock)',
            onPressed: state.isSyncing
                ? null
                : () async {
                    final msg = await ref
                        .read(appStateProvider.notifier)
                        .syncWithMockBank();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(msg)));
                  },
            icon: state.isSyncing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
          ),
        ],
      ),
      body: pages[_tabIndex],
      floatingActionButton: _tabIndex == 1
          ? FloatingActionButton.extended(
              onPressed: () => _showExpenseFormSheet(context),
              icon: const Icon(Icons.remove_circle_outline),
              label: const Text('Расход'),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.coffee_outlined),
            selectedIcon: Icon(Icons.coffee),
            label: 'Аппараты',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: 'Операции',
          ),
          NavigationDestination(
            icon: Icon(Icons.analytics_outlined),
            selectedIcon: Icon(Icons.analytics),
            label: 'Отчёты',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Настройки',
          ),
        ],
      ),
    );
  }
}

// --- ВКЛАДКА 1: АППАРАТЫ + КАРТОЧКА И ОТЧЁТ ПО АППАРАТУ ---

class MachinesTab extends ConsumerWidget {
  const MachinesTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appStateProvider);

    return Column(
      children: [
        _SyncStatusBanner(state: state),
        Expanded(
          child: state.machines.isEmpty
              ? const Center(child: Text('Добавьте первый кофейный аппарат'))
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: state.machines.length,
                  itemBuilder: (ctx, i) {
                    final m = state.machines[i];
                    return Card(
                      child: ListTile(
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) =>
                                  MachineDetailsScreen(machineId: m.id),
                            ),
                          );
                        },
                        leading: Icon(
                          Icons.coffee,
                          color: m.isActive ? Colors.brown : Colors.grey,
                        ),
                        title: Text(
                          '${m.name} ${m.isActive ? '' : '(Неактивен)'}',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: m.isActive ? null : Colors.grey,
                          ),
                        ),
                        subtitle: Text(
                          '${m.address}\nTID: ${m.terminalId ?? 'не привязан'}',
                        ),
                        isThreeLine: true,
                        trailing: const Icon(Icons.chevron_right),
                      ),
                    );
                  },
                ),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => _showMachineDialog(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Добавить аппарат'),
            ),
          ),
        ),
      ],
    );
  }
}

class MachineDetailsScreen extends ConsumerWidget {
  final int machineId;

  const MachineDetailsScreen({super.key, required this.machineId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appStateProvider);
    final machine = state.machines.firstWhere((m) => m.id == machineId);
    final machineOps =
        state.operations.where((o) => o.machineId == machineId).toList();

    int incomeKopeks = 0;
    int expenseKopeks = 0;
    for (final op in machineOps) {
      if (op.type == OperationType.income) {
        incomeKopeks += op.amountKopeks;
      } else {
        expenseKopeks += op.amountKopeks;
      }
    }
    final profit = incomeKopeks - expenseKopeks;

    return Scaffold(
      appBar: AppBar(
        title: Text(machine.name),
        actions: [
          IconButton(
            tooltip: 'Редактировать',
            icon: const Icon(Icons.edit),
            onPressed: () =>
                _showMachineDialog(context, ref, existing: machine),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Адрес: ${machine.address}'),
                  const SizedBox(height: 6),
                  Text(
                      'Статус: ${machine.isActive ? 'Активен' : 'Деактивирован'}'),
                  const SizedBox(height: 6),
                  Text(
                    'Привязанный терминал: ${machine.terminalId ?? 'не привязан'}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => ref
                        .read(appStateProvider.notifier)
                        .setMachineActive(machine.id, !machine.isActive),
                    icon: Icon(
                        machine.isActive ? Icons.pause_circle : Icons.play_arrow),
                    label: Text(machine.isActive
                        ? 'Деактивировать аппарат'
                        : 'Активировать аппарат'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Отчёт по аппарату (всего)',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Text('Безналичный доход: ${formatRubFromKopeks(incomeKopeks)}'),
                  Text(
                      'Привязанные расходы: ${formatRubFromKopeks(expenseKopeks)}'),
                  const Divider(),
                  Text(
                    'Рентабельность: ${formatRubFromKopeks(profit)}',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: profit >= 0 ? Colors.green : Colors.red,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text('Операции по аппарату',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          if (machineOps.isEmpty)
            const Text('По этому аппарату операций пока нет')
          else
            ...machineOps.map((op) {
              final isInc = op.type == OperationType.income;
              return ListTile(
                dense: true,
                leading: Icon(
                  isInc ? Icons.account_balance : Icons.receipt,
                  color: isInc ? Colors.green : Colors.red,
                ),
                title: Text(op.note ?? (isInc ? 'Доход (банк)' : 'Расход')),
                subtitle: Text(formatDateRu(op.operationDate)),
                trailing: Text(
                  '${isInc ? '+' : '-'}${formatRubFromKopeks(op.amountKopeks)}',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isInc ? Colors.green : Colors.red,
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}

class _SyncStatusBanner extends ConsumerWidget {
  final AppState state;

  const _SyncStatusBanner({required this.state});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lastStr = state.lastSyncAt == null
        ? 'ещё не выполнялась'
        : '${formatDateRu(state.lastSyncAt!)} ${state.lastSyncAt!.hour.toString().padLeft(2, '0')}:${state.lastSyncAt!.minute.toString().padLeft(2, '0')}';

    return Container(
      width: double.infinity,
      color: state.syncError != null
          ? Colors.red.shade50
          : Colors.brown.withValues(alpha: 0.08),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(
            state.syncError != null ? Icons.error_outline : Icons.cloud_done,
            size: 18,
            color: state.syncError != null ? Colors.red : Colors.brown,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              state.syncError ?? 'Синхронизация (mock): $lastStr',
              style: TextStyle(
                fontSize: 12,
                color: state.syncError != null ? Colors.red.shade900 : null,
              ),
            ),
          ),
          TextButton(
            onPressed: state.isSyncing
                ? null
                : () => ref.read(appStateProvider.notifier).syncWithMockBank(),
            child: const Text('Обновить'),
          ),
        ],
      ),
    );
  }
}

void _showMachineDialog(
  BuildContext context,
  WidgetRef ref, {
  Machine? existing,
}) {
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final addrCtrl = TextEditingController(text: existing?.address ?? '');
  final tidCtrl = TextEditingController(text: existing?.terminalId ?? '');
  bool isActive = existing?.isActive ?? true;

  showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text(existing == null ? 'Новый аппарат' : 'Редактирование'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Наименование *'),
              ),
              TextField(
                controller: addrCtrl,
                decoration: const InputDecoration(labelText: 'Адрес *'),
              ),
              TextField(
                controller: tidCtrl,
                decoration: const InputDecoration(
                  labelText: 'Terminal ID (TID, например TID-1003)',
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Активен'),
                value: isActive,
                onChanged: (v) => setLocal(() => isActive = v),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty ||
                  addrCtrl.text.trim().isEmpty) {
                return;
              }
              final notifier = ref.read(appStateProvider.notifier);
              final tidTrimmed = tidCtrl.text.trim();
              final err = existing == null
                  ? await notifier.addMachine(
                      name: nameCtrl.text,
                      address: addrCtrl.text,
                      terminalId: tidTrimmed,
                      isActive: isActive,
                    )
                  : await notifier.updateMachine(
                      existing.copyWith(
                        name: nameCtrl.text,
                        address: addrCtrl.text,
                        terminalId: tidTrimmed,
                        clearTerminalId: tidTrimmed.isEmpty,
                        isActive: isActive,
                      ),
                    );
              if (!context.mounted) return;
              if (err != null) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(err)));
                return;
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    ),
  );
}

// --- ВКЛАДКА 2: ОПЕРАЦИИ ---

class OperationsTab extends ConsumerStatefulWidget {
  const OperationsTab({super.key});

  @override
  ConsumerState<OperationsTab> createState() => _OperationsTabState();
}

class _OperationsTabState extends ConsumerState<OperationsTab> {
  OperationType? _typeFilter;
  int? _machineFilter;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appStateProvider);

    final filtered = state.operations.where((op) {
      if (_typeFilter != null && op.type != _typeFilter) return false;
      if (_machineFilter != null && op.machineId != _machineFilter) return false;
      return true;
    }).toList();

    String machineTitle(int? id) {
      if (id == null) return 'Общий расход (без аппарата)';
      return state.machines
          .firstWhere(
            (m) => m.id == id,
            orElse: () => const Machine(id: -1, name: 'Аппарат', address: ''),
          )
          .name;
    }

    String categoryTitle(int? id) {
      if (id == null) return 'Безналичный доход';
      return state.categories
          .firstWhere(
            (c) => c.id == id,
            orElse: () => const ExpenseCategory(id: -1, name: 'Расход'),
          )
          .name;
    }

    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('Все'),
                selected: _typeFilter == null,
                onSelected: (_) => setState(() => _typeFilter = null),
              ),
              const SizedBox(width: 6),
              ChoiceChip(
                label: const Text('Доходы (банк)'),
                selected: _typeFilter == OperationType.income,
                onSelected: (_) =>
                    setState(() => _typeFilter = OperationType.income),
              ),
              const SizedBox(width: 6),
              ChoiceChip(
                label: const Text('Расходы'),
                selected: _typeFilter == OperationType.expense,
                onSelected: (_) =>
                    setState(() => _typeFilter = OperationType.expense),
              ),
              const SizedBox(width: 10),
              DropdownButton<int?>(
                value: _machineFilter,
                hint: const Text('Аппарат'),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Все точки'),
                  ),
                  ...state.machines.map(
                    (m) => DropdownMenuItem<int?>(
                      value: m.id,
                      child: Text(m.name),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _machineFilter = v),
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('Операций по фильтру нет'))
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: filtered.length,
                  itemBuilder: (ctx, i) {
                    final op = filtered[i];
                    final isIncome = op.type == OperationType.income;
                    return Card(
                      child: ListTile(
                        onTap: isIncome
                            ? null
                            : () => _showExpenseFormSheet(context, existing: op),
                        leading: Icon(
                          isIncome ? Icons.account_balance : Icons.edit_note,
                          color: isIncome ? Colors.green : Colors.red,
                        ),
                        title: Text(
                          isIncome
                              ? (op.note ?? 'Поступление по эквайрингу')
                              : categoryTitle(op.categoryId),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${machineTitle(op.machineId)} · ${formatDateRu(op.operationDate)}'
                          '${!isIncome && op.note != null ? '\n${op.note}' : ''}',
                        ),
                        isThreeLine: !isIncome && op.note != null,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${isIncome ? '+' : '-'}${formatRubFromKopeks(op.amountKopeks)}',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: isIncome ? Colors.green : Colors.red,
                              ),
                            ),
                            if (!isIncome)
                              IconButton(
                                tooltip: 'Удалить расход',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () async {
                                  final err = await ref
                                      .read(appStateProvider.notifier)
                                      .deleteOperation(op);
                                  if (err != null && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text(err)));
                                  }
                                },
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

void _showExpenseFormSheet(BuildContext context, {OperationRecord? existing}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => Consumer(
      builder: (ctx, ref, _) {
        final state = ref.watch(appStateProvider);
        final activeMachines =
            state.machines.where((m) => m.isActive).toList();

        int? selectedCategoryId = existing?.categoryId ??
            (state.categories.isNotEmpty ? state.categories.first.id : null);
        int? selectedMachineId = existing?.machineId;
        DateTime selectedDate = existing?.operationDate ?? DateTime.now();
        final amountCtrl = TextEditingController(
          text: existing != null
              ? (existing.amountKopeks / 100).toStringAsFixed(0)
              : '',
        );
        final noteCtrl = TextEditingController(text: existing?.note ?? '');

        return StatefulBuilder(
          builder: (ctx, setModal) => Padding(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 16,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  existing == null
                      ? 'Новый расход (ручной ввод)'
                      : 'Редактирование расхода',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  value: selectedCategoryId,
                  decoration: const InputDecoration(
                    labelText: 'Категория *',
                    border: OutlineInputBorder(),
                  ),
                  items: state.categories
                      .map(
                        (c) =>
                            DropdownMenuItem(value: c.id, child: Text(c.name)),
                      )
                      .toList(),
                  onChanged: (v) => setModal(() => selectedCategoryId = v),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int?>(
                  value: selectedMachineId,
                  decoration: const InputDecoration(
                    labelText: 'Аппарат (опционально)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Без привязки к аппарату'),
                    ),
                    ...activeMachines.map(
                      (m) => DropdownMenuItem<int?>(
                        value: m.id,
                        child: Text(m.name),
                      ),
                    ),
                  ],
                  onChanged: (v) => setModal(() => selectedMachineId = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: amountCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Сумма, ₽ *',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: noteCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Примечание',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text('Дата: ${formatDateRu(selectedDate)}'),
                    const Spacer(),
                    TextButton(
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: selectedDate,
                          firstDate: DateTime(2020),
                          lastDate: DateTime(2035),
                        );
                        if (picked != null) {
                          setModal(() => selectedDate = picked);
                        }
                      },
                      child: const Text('Выбрать дату'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: () async {
                    if (selectedCategoryId == null) return;
                    final parsed =
                        double.tryParse(amountCtrl.text.replaceAll(',', '.'));
                    if (parsed == null || parsed <= 0) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Введите сумму больше 0')),
                      );
                      return;
                    }
                    final kopeks = (parsed * 100).round();
                    final notifier = ref.read(appStateProvider.notifier);
                    final err = existing == null
                        ? await notifier.addExpense(
                            categoryId: selectedCategoryId!,
                            amountKopeks: kopeks,
                            date: selectedDate,
                            machineId: selectedMachineId,
                            note: noteCtrl.text,
                          )
                        : await notifier.updateExpense(
                            original: existing,
                            categoryId: selectedCategoryId!,
                            amountKopeks: kopeks,
                            date: selectedDate,
                            machineId: selectedMachineId,
                            note: noteCtrl.text,
                          );
                    if (err != null && context.mounted) {
                      ScaffoldMessenger.of(context)
                          .showSnackBar(SnackBar(content: Text(err)));
                      return;
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                  child: const Text('Сохранить'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

// --- ВКЛАДКА 3: ОТЧЁТЫ (ПЕРИОДЫ, КРУГОВАЯ ДИАГРАММА, ЭКСПОРТ) ---

class ReportsTab extends ConsumerStatefulWidget {
  const ReportsTab({super.key});

  @override
  ConsumerState<ReportsTab> createState() => _ReportsTabState();
}

class _ReportsTabState extends ConsumerState<ReportsTab> {
  ReportPeriodPreset _preset = ReportPeriodPreset.currentMonth;
  DateTimeRange? _customRange;

  DateTimeRange _resolveRange() {
    final now = DateTime.now();
    if (_preset == ReportPeriodPreset.currentMonth) {
      return DateTimeRange(
        start: DateTime(now.year, now.month, 1),
        end: DateTime(now.year, now.month + 1, 0, 23, 59, 59),
      );
    }
    if (_preset == ReportPeriodPreset.previousMonth) {
      return DateTimeRange(
        start: DateTime(now.year, now.month - 1, 1),
        end: DateTime(now.year, now.month, 0, 23, 59, 59),
      );
    }
    return _customRange ??
        DateTimeRange(
          start: now.subtract(const Duration(days: 30)),
          end: now,
        );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appStateProvider);
    final range = _resolveRange();

    final periodOps = state.operations.where((op) {
      return !op.operationDate.isBefore(range.start) &&
          !op.operationDate.isAfter(range.end);
    }).toList();

    int totalIncomeKopeks = 0;
    int totalExpenseKopeks = 0;

    final incomeByMachine = <int, int>{};
    final expenseByMachine = <int, int>{};
    final expenseByCategory = <int, int>{};

    for (final op in periodOps) {
      final int amount = op.amountKopeks;
      if (op.type == OperationType.income) {
        totalIncomeKopeks += amount;
        if (op.machineId != null) {
          final int mId = op.machineId!;
          incomeByMachine[mId] = (incomeByMachine[mId] ?? 0) + amount;
        }
      } else {
        totalExpenseKopeks += amount;
        if (op.machineId != null) {
          final int mId = op.machineId!;
          expenseByMachine[mId] = (expenseByMachine[mId] ?? 0) + amount;
        }
        if (op.categoryId != null) {
          final int cId = op.categoryId!;
          expenseByCategory[cId] = (expenseByCategory[cId] ?? 0) + amount;
        }
      }
    }

    final profitKopeks = totalIncomeKopeks - totalExpenseKopeks;
    final palette = [
      Colors.brown,
      Colors.teal,
      Colors.orange,
      Colors.indigo,
      Colors.pink,
      Colors.green,
    ];

    final pieSlices = <_PieSlice>[];
    for (var i = 0; i < state.categories.length; i++) {
      final c = state.categories[i];
      final val = expenseByCategory[c.id] ?? 0;
      if (val > 0) {
        pieSlices.add(_PieSlice(
          label: c.name,
          value: val.toDouble(),
          color: palette[i % palette.length],
        ));
      }
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Текущий месяц'),
              selected: _preset == ReportPeriodPreset.currentMonth,
              onSelected: (_) =>
                  setState(() => _preset = ReportPeriodPreset.currentMonth),
            ),
            ChoiceChip(
              label: const Text('Прошлый месяц'),
              selected: _preset == ReportPeriodPreset.previousMonth,
              onSelected: (_) =>
                  setState(() => _preset = ReportPeriodPreset.previousMonth),
            ),
            ChoiceChip(
              label: const Text('Свой период'),
              selected: _preset == ReportPeriodPreset.custom,
              onSelected: (_) async {
                final picked = await showDateRangePicker(
                  context: context,
                  firstDate: DateTime(2020),
                  lastDate: DateTime(2035),
                  initialDateRange: range,
                );
                if (picked != null) {
                  setState(() {
                    _customRange = DateTimeRange(
                      start: picked.start,
                      end: DateTime(picked.end.year, picked.end.month,
                          picked.end.day, 23, 59, 59),
                    );
                    _preset = ReportPeriodPreset.custom;
                  });
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Период: ${formatDateRu(range.start)} — ${formatDateRu(range.end)}',
          style: const TextStyle(color: Colors.black54, fontSize: 13),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Сводный отчёт (безнал)',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                Text('Доходы (банк): ${formatRubFromKopeks(totalIncomeKopeks)}'),
                Text('Расходы: ${formatRubFromKopeks(totalExpenseKopeks)}'),
                const Divider(),
                Text(
                  'Итого: ${formatRubFromKopeks(profitKopeks)}',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: profitKopeks >= 0 ? Colors.green : Colors.red,
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final path = await ref
                        .read(appStateProvider.notifier)
                        .exportReportCsv(periodOps);
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                          content:
                              Text('Отчёт выгружен (Excel CSV):\n$path')),
                    );
                  },
                  icon: const Icon(Icons.download),
                  label: const Text('Экспорт в Excel (CSV с кириллицей)'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        const Text('Структура расходов (круговая диаграмма)',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        if (pieSlices.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('За выбранный период расходов нет'),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  SizedBox(
                    width: 130,
                    height: 130,
                    child: CustomPaint(
                      painter: _ExpensePiePainter(slices: pieSlices),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: pieSlices
                          .map(
                            (s) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(
                                children: [
                                  Container(
                                    width: 12,
                                    height: 12,
                                    color: s.color,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '${s.label}: ${formatRubFromKopeks(s.value.round())}',
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 14),
        const Text('Рентабельность по аппаратам',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        ...state.machines.map((m) {
          final inc = incomeByMachine[m.id] ?? 0;
          final exp = expenseByMachine[m.id] ?? 0;
          final margin = inc - exp;
          return Card(
            child: ListTile(
              title: Text(m.name),
              subtitle: Text(
                  'Доход: ${formatRubFromKopeks(inc)} · Расход: ${formatRubFromKopeks(exp)}'),
              trailing: Text(
                formatRubFromKopeks(margin),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: margin >= 0 ? Colors.green : Colors.red,
                ),
              ),
            ),
          );
        }),
      ],
    );
  }
}

class _PieSlice {
  final String label;
  final double value;
  final Color color;

  const _PieSlice({
    required this.label,
    required this.value,
    required this.color,
  });
}

class _ExpensePiePainter extends CustomPainter {
  final List<_PieSlice> slices;

  const _ExpensePiePainter({required this.slices});

  @override
  void paint(Canvas canvas, Size size) {
    final total = slices.fold<double>(0, (sum, s) => sum + s.value);
    if (total <= 0) return;

    final rect = Rect.fromLTWH(0, 0, size.width, size.height);
    var startAngle = -math.pi / 2;

    for (final s in slices) {
      final sweep = (s.value / total) * 2 * math.pi;
      final paint = Paint()
        ..color = s.color
        ..style = PaintingStyle.fill;
      canvas.drawArc(rect, startAngle, sweep, true, paint);
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _ExpensePiePainter oldDelegate) => true;
}

// --- ВКЛАДКА 4: НАСТРОЙКИ, БЭКАП, PIN И КАТЕГОРИИ ---

class SettingsTab extends ConsumerStatefulWidget {
  const SettingsTab({super.key});

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends ConsumerState<SettingsTab> {
  final _catCtrl = TextEditingController();

  @override
  void dispose() {
    _catCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appStateProvider);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SwitchListTile(
          title: const Text('Подключение к банку (mock)'),
          subtitle: const Text('Имитация авторизованного эквайринга'),
          value: state.isBankConnected,
          onChanged: (v) =>
              ref.read(appStateProvider.notifier).toggleBankConnection(v),
        ),
        const Divider(height: 24),
        const Text('Резервное копирование БД',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: () async {
                  final msg =
                      await ref.read(appStateProvider.notifier).runBackup();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(msg)));
                },
                icon: const Icon(Icons.backup),
                label: const Text('Создать бэкап'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final msg = await ref
                      .read(appStateProvider.notifier)
                      .restoreFromBackup();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(msg)));
                },
                icon: const Icon(Icons.restore),
                label: const Text('Восстановить'),
              ),
            ),
          ],
        ),
        const Divider(height: 24),
        const Text('Безопасность (PIN-код)',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () async {
            await ref.read(appStateProvider.notifier).resetPin();
            if (!context.mounted) return;
            Navigator.of(context).pushReplacement(
              MaterialPageRoute(builder: (_) => const PinGateScreen()),
            );
          },
          icon: const Icon(Icons.lock_reset),
          label: const Text('Сменить PIN-код'),
        ),
        const Divider(height: 24),
        const Text('Категории расходов',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _catCtrl,
                decoration: const InputDecoration(
                  hintText: 'Новая категория',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () async {
                final err = await ref
                    .read(appStateProvider.notifier)
                    .addCategory(_catCtrl.text);
                if (err != null && context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(err)));
                } else {
                  _catCtrl.clear();
                }
              },
              child: const Text('Добавить'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ...state.categories.map(
          (c) => ListTile(
            dense: true,
            title: Text(c.name),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                final err = await ref
                    .read(appStateProvider.notifier)
                    .deleteCategory(c.id);
                if (err != null && context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(err)));
                }
              },
            ),
          ),
        ),
      ],
    );
  }
}