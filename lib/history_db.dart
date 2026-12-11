// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/history_db.dart
//
// PURPOSE:
//   Local SQLite storage (sqflite) for saved food-label scans.
//   Always stores raw OCR text alongside parsed nutrition values.
// ─────────────────────────────────────────────────────────────────────────────

import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'label_parser.dart';

/// One saved scan record stored in local SQLite.
class ScanRecord {
  final int? id;
  final String productName;
  final DateTime createdAt;
  final String rawOcrText;
  final String? imagePath;
  final ParsedLabel parsed;

  const ScanRecord({
    this.id,
    required this.productName,
    required this.createdAt,
    required this.rawOcrText,
    this.imagePath,
    required this.parsed,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'product_name': productName,
        'created_at': createdAt.toIso8601String(),
        'raw_ocr_text': rawOcrText,
        'image_path': imagePath,
        'parsed_json': jsonEncode(parsed.toJson()),
      };

  factory ScanRecord.fromMap(Map<String, dynamic> map) {
    final decoded =
        jsonDecode(map['parsed_json'] as String) as Map<String, dynamic>;
    return ScanRecord(
      id: map['id'] as int?,
      productName: map['product_name'] as String? ?? 'Scanned Label',
      createdAt: DateTime.tryParse(map['created_at'] as String? ?? '') ??
          DateTime.now(),
      rawOcrText: map['raw_ocr_text'] as String? ?? '',
      imagePath: map['image_path'] as String?,
      parsed: ParsedLabel.fromJson(decoded),
    );
  }
}

/// Thin SQLite helper for saving, listing, updating, and deleting scans.
class HistoryDb {
  HistoryDb._();

  static final HistoryDb instance = HistoryDb._();
  static const String _table = 'scans';
  static const String _settingsTable = 'settings';
  static const String _usersTable = 'users';
  Database? _db;

  Future<Database> _database() async {
    if (_db != null) return _db!;
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, 'food_labels.db');
    _db = await openDatabase(
      dbPath,
      version: 3,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_table (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            product_name TEXT NOT NULL,
            created_at TEXT NOT NULL,
            raw_ocr_text TEXT NOT NULL,
            image_path TEXT,
            parsed_json TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE $_settingsTable (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE $_usersTable (
            username TEXT PRIMARY KEY,
            password_hash TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_settingsTable (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
          ''');
        }
        if (oldVersion < 3) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_usersTable (
              username TEXT PRIMARY KEY,
              password_hash TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
        }
      },
    );
    return _db!;
  }

  /// Inserts a new scan and returns its generated row id.
  Future<int> insertScan(ScanRecord record) async {
    final db = await _database();
    return db.insert(_table, record.toMap());
  }

  /// Updates an existing saved scan (matched by [ScanRecord.id]).
  Future<void> updateScan(ScanRecord record) async {
    if (record.id == null) return;
    final db = await _database();
    await db.update(
      _table,
      record.toMap(),
      where: 'id = ?',
      whereArgs: [record.id],
    );
  }

  /// Returns all saved scans ordered newest first.
  Future<List<ScanRecord>> getAllScans() async {
    final db = await _database();
    final rows = await db.query(_table, orderBy: 'created_at DESC');
    return rows.map(ScanRecord.fromMap).toList();
  }

  /// Deletes a saved scan by its [id].
  Future<void> deleteScan(int id) async {
    final db = await _database();
    await db.delete(_table, where: 'id = ?', whereArgs: [id]);
  }

  /// Reads the user-supplied Gemini API key from local SQLite, if set.
  Future<String?> getGeminiApiKey() async {
    final db = await _database();
    final rows = await db.query(
      _settingsTable,
      where: 'key = ?',
      whereArgs: ['gemini_api_key'],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final val = (rows.first['value'] as String? ?? '').trim();
    return val.isEmpty ? null : val;
  }

  /// Saves or clears the user-supplied Gemini API key locally on-device.
  Future<void> setGeminiApiKey(String? apiKey) async {
    final db = await _database();
    final trimmed = apiKey?.trim() ?? '';
    if (trimmed.isEmpty) {
      await db.delete(
        _settingsTable,
        where: 'key = ?',
        whereArgs: ['gemini_api_key'],
      );
      return;
    }
    await db.insert(
      _settingsTable,
      {'key': 'gemini_api_key', 'value': trimmed},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Lightweight deterministic hash for local-only demo accounts (not production auth).
  String _demoHash(String username, String password) {
    final bytes = utf8.encode('${username.toLowerCase()}::$password');
    int h1 = 0x811c9dc5;
    int h2 = 0x9e3779b9;
    for (final b in bytes) {
      h1 = ((h1 ^ b) * 0x01000193) & 0xffffffff;
      h2 = ((h2 + b) * 0x85ebca6b) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  /// Registers a new local demo account. Returns null on success, or error message.
  Future<String?> registerDemoUser(String username, String password) async {
    final cleanUser = username.trim();
    if (cleanUser.length < 3) return 'Username must be at least 3 characters.';
    if (password.length < 4) return 'Password must be at least 4 characters.';

    final db = await _database();
    final existing = await db.query(
      _usersTable,
      where: 'LOWER(username) = ?',
      whereArgs: [cleanUser.toLowerCase()],
      limit: 1,
    );
    if (existing.isNotEmpty) return 'Account "$cleanUser" already exists.';

    await db.insert(_usersTable, {
      'username': cleanUser,
      'password_hash': _demoHash(cleanUser, password),
      'created_at': DateTime.now().toIso8601String(),
    });
    await setActiveDemoUser(cleanUser);
    return null;
  }

  /// Signs in to a local demo account. Returns null on success, or error message.
  Future<String?> loginDemoUser(String username, String password) async {
    final cleanUser = username.trim();
    if (cleanUser.isEmpty || password.isEmpty) {
      return 'Enter both username and password.';
    }
    final db = await _database();
    final rows = await db.query(
      _usersTable,
      where: 'LOWER(username) = ?',
      whereArgs: [cleanUser.toLowerCase()],
      limit: 1,
    );
    if (rows.isEmpty) return 'No local account found for "$cleanUser".';
    final storedUser = rows.first['username'] as String;
    final storedHash = rows.first['password_hash'] as String;
    if (storedHash != _demoHash(storedUser, password)) {
      return 'Incorrect password.';
    }
    await setActiveDemoUser(storedUser);
    return null;
  }

  /// Reads the currently signed-in local demo username, or null if signed out.
  Future<String?> getActiveDemoUser() async {
    final db = await _database();
    final rows = await db.query(
      _settingsTable,
      where: 'key = ?',
      whereArgs: ['active_demo_user'],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final val = (rows.first['value'] as String? ?? '').trim();
    return val.isEmpty ? null : val;
  }

  /// Sets or clears the active local demo username.
  Future<void> setActiveDemoUser(String? username) async {
    final db = await _database();
    final clean = username?.trim() ?? '';
    if (clean.isEmpty) {
      await db.delete(
        _settingsTable,
        where: 'key = ?',
        whereArgs: ['active_demo_user'],
      );
      return;
    }
    await db.insert(
      _settingsTable,
      {'key': 'active_demo_user', 'value': clean},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
