import 'dart:io';
import 'package:flutter/services.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../core/classifier.dart';
import '../data/models.dart';

class PaymentReceipt {
  const PaymentReceipt(this.id, this.time, this.channel, this.cents, this.merchant);
  final String id, channel, merchant;
  final int time, cents;
  String get note => merchant.isEmpty ? '$channel支付' : merchant;
  static PaymentReceipt parse(String line) {
    final fields = line.split('|');
    if (fields.length != 5 ||
        !RegExp(r'^payment:[a-f0-9]{64}$').hasMatch(fields.first) ||
        !const {'微信', '支付宝'}.contains(fields[2]) ||
        fields.last.length > 72) {
      throw const FormatException('无效支付记录');
    }
    final cents = int.parse(fields[3]), time = int.parse(fields[1]);
    if (cents <= 0 || cents > 99999999999 || time <= 0 || time > 8640000000000000) {
      throw const FormatException('金额或日期无效');
    }
    return PaymentReceipt(fields.first, time, fields[2], cents, fields.last);
  }
}

enum CaptureResult { saved, repeated, review }

class PaymentInbox {
  PaymentInbox(this.db);
  final Database db;
  static const channel = MethodChannel('finny/payments');
  static Future<List<PaymentReceipt>> pending() async {
    if (!Platform.isAndroid) return [];
    final lines = await channel.invokeListMethod<String>('pending') ?? [];
    return lines.map(PaymentReceipt.parse).toList()..sort((a, b) => a.time.compareTo(b.time));
  }

  // 先提交数据库，再通知原生端移除。中间退出时用同一 sync_id 重放。
  Future<CaptureResult> post(PaymentReceipt receipt, {bool confirmed = false}) => db.transaction((tx) async {
    final known = await tx.query('transactions', where: 'sync_id=?', whereArgs: [receipt.id], limit: 1);
    if (known.isNotEmpty) return CaptureResult.repeated;
    if (!confirmed) {
      final near = await tx.query(
        'transactions',
        columns: ['id'],
        where: 'occurred_at BETWEEN ? AND ? AND amount=?',
        whereArgs: [receipt.time - 120000, receipt.time + 120000, receipt.cents],
        limit: 1,
      );
      if (near.isNotEmpty) return CaptureResult.review;
    }
    final categories = (await tx.query('categories')).map(Category.fromRow).toList();
    final local = LocalClassifier(
      categories: categories,
      learned: {for (final r in await tx.query('learned')) r['key'] as String: r['category_id'] as int},
    );
    final history = local.byHistory(receipt.merchant);
    final keyword = local.byKeyword(receipt.merchant).firstOrNull;
    final source = history != null
        ? ClassSource.history
        : keyword != null
        ? ClassSource.keyword
        : ClassSource.fallback;
    await tx.insert('transactions', {
      'sync_id': receipt.id,
      'origin': EntryOrigin.notification.name,
      'amount': receipt.cents,
      'occurred_at': receipt.time,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'note': receipt.note,
      'class_source': source.name,
      'category_id': history?.categoryId ?? keyword?.categoryId ?? local.fallback.id,
    });
    return CaptureResult.saved;
  });

  static Future<void> ack(PaymentReceipt receipt) => channel.invokeMethod<void>('ack', receipt.id);

  Future<int> drain(List<PaymentReceipt> batch) async {
    var review = 0;
    for (final item in batch) {
      if (await post(item) == CaptureResult.review) {
        review++;
      } else {
        await ack(item);
      }
    }
    return review;
  }
}
