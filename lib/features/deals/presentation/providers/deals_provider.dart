import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../auth/presentation/providers/auth_provider.dart';

class Deal {
  final String id;
  final String name;
  final String? companyName;
  final String date;
  final String? dealTime; // HH:mm (24h local time)
  final String createdAt;
  final String? createdAtRaw;
  final String remark;
  final String phoneNumber;
  final String? followUpDate;
  final String? createdBy;

  Deal({
    required this.id,
    required this.name,
    this.companyName,
    required this.date,
    this.dealTime,
    required this.createdAt,
    this.createdAtRaw,
    required this.remark,
    required this.phoneNumber,
    this.followUpDate,
    this.createdBy,
  });

  /// Resolves the deal's local [DateTime] using [date] + [dealTime] when present,
  /// falling back to [createdAtRaw] in local time.
  DateTime? get effectiveLocalDateTime {
    final t = dealTime?.trim() ?? '';
    if (t.isNotEmpty) {
      final timeParts = t.split(':');
      final dateParts = date.trim().split('-');
      if (timeParts.length >= 2 && dateParts.length == 3) {
        final y = int.tryParse(dateParts[0]);
        final m = int.tryParse(dateParts[1]);
        final d = int.tryParse(dateParts[2]);
        final hh = int.tryParse(timeParts[0]);
        final mm = int.tryParse(timeParts[1]);
        if (y != null && m != null && d != null && hh != null && mm != null) {
          return DateTime(y, m, d, hh, mm);
        }
      }
    }
    if (createdAtRaw != null && createdAtRaw!.isNotEmpty) {
      return DateTime.tryParse(createdAtRaw!)?.toLocal();
    }
    return null;
  }

  factory Deal.fromJson(Map<String, dynamic> json) {
    final rawCreated = json['created_at']?.toString();
    return Deal(
      id: json['id']?.toString() ?? '',
      name: json['name'] as String? ?? '',
      companyName: json['company_name'] as String?,
      date: json['date'] as String? ?? '',
      dealTime: json['deal_time'] as String?,
      createdAt: rawCreated != null && rawCreated.length >= 10
          ? rawCreated.substring(0, 10)
          : (rawCreated ?? ''),
      createdAtRaw: rawCreated,
      remark: json['remark'] as String? ?? '',
      phoneNumber: json['phone_number'] as String? ?? '',
      followUpDate: json['follow_up_date'] != null
          ? (json['follow_up_date'].toString().length >= 10
              ? json['follow_up_date'].toString().substring(0, 10)
              : json['follow_up_date'].toString())
          : null,
      createdBy: json['created_by'] as String?,
    );
  }
}

final dealsProvider = FutureProvider<List<Deal>>((ref) async {
  final currentAgent = ref.watch(authProvider);
  if (currentAgent == null) return [];

  final data = await Supabase.instance.client
      .from('deals')
      .select()
      .eq('created_by', currentAgent.id)
      .order('created_at', ascending: false);
  return (data as List).map((json) => Deal.fromJson(json)).toList();
});

final dealControllerProvider = AsyncNotifierProvider<DealController, void>(() {
  return DealController();
});

class DealController extends AsyncNotifier<void> {
  @override
  FutureOr<void> build() {}

  Future<String?> addDeal({
    required String name,
    String? companyName,
    required String date,
    String? dealTime,
    required String remark,
    required String phoneNumber,
    String? followUpDate,
  }) async {
    state = const AsyncLoading();
    try {
      final currentAgent = ref.read(authProvider);
      if (currentAgent == null) {
        throw Exception('User is not authenticated');
      }

      final sanitizedDate = date.trim().isNotEmpty
          ? date.trim()
          : DateTime.now().toIso8601String().substring(0, 10);

      final payload = <String, dynamic>{
        'name': name.trim(),
        'date': sanitizedDate,
        'remark': remark.trim(),
        'phone_number': phoneNumber.trim(),
        'created_by': currentAgent.id,
      };

      if (dealTime != null && dealTime.trim().isNotEmpty) {
        payload['deal_time'] = dealTime.trim();
      }

      if (companyName != null && companyName.trim().isNotEmpty) {
        payload['company_name'] = companyName.trim();
      }

      if (followUpDate != null && followUpDate.trim().isNotEmpty) {
        payload['follow_up_date'] = followUpDate.trim();
      }

      print('DEBUG: Inserting deal payload: $payload');
      try {
        await Supabase.instance.client.from('deals').insert(payload);
      } on PostgrestException catch (e) {
        if (payload.containsKey('deal_time') &&
            e.message.toLowerCase().contains('deal_time')) {
          payload.remove('deal_time');
          await Supabase.instance.client.from('deals').insert(payload);
        } else {
          rethrow;
        }
      }
      state = const AsyncData(null);
      ref.invalidate(dealsProvider);
      return null;
    } catch (e, st) {
      print('DEBUG: addDeal error: $e');
      if (e is PostgrestException) {
        print('DEBUG: PostgrestException: code=${e.code}, message=${e.message}, details=${e.details}, hint=${e.hint}');
      }
      state = AsyncError(e, st);
      return e is PostgrestException ? e.message : e.toString();
    }
  }

  Future<String?> updateDeal({
    required String id,
    required String name,
    String? companyName,
    required String date,
    String? dealTime,
    required String remark,
    required String phoneNumber,
    String? followUpDate,
  }) async {
    state = const AsyncLoading();
    try {
      final sanitizedDate = date.trim().isNotEmpty
          ? date.trim()
          : DateTime.now().toIso8601String().substring(0, 10);

      final updates = <String, dynamic>{
        'name': name.trim(),
        'date': sanitizedDate,
        'remark': remark.trim(),
        'phone_number': phoneNumber.trim(),
      };
      if (dealTime != null && dealTime.trim().isNotEmpty) {
        updates['deal_time'] = dealTime.trim();
      }
      if (companyName != null) {
        updates['company_name'] = companyName.trim().isEmpty ? null : companyName.trim();
      }
      if (followUpDate != null) {
        updates['follow_up_date'] = followUpDate.trim().isEmpty ? null : followUpDate.trim();
      }
      
      print('DEBUG: Updating deal $id: $updates');
      try {
        await Supabase.instance.client.from('deals').update(updates).eq('id', id);
      } on PostgrestException catch (e) {
        if (updates.containsKey('deal_time') &&
            e.message.toLowerCase().contains('deal_time')) {
          updates.remove('deal_time');
          await Supabase.instance.client.from('deals').update(updates).eq('id', id);
        } else {
          rethrow;
        }
      }
      state = const AsyncData(null);
      ref.invalidate(dealsProvider);
      return null;
    } catch (e, st) {
      print('DEBUG: updateDeal error: $e');
      if (e is PostgrestException) {
        print('DEBUG: PostgrestException: code=${e.code}, message=${e.message}, details=${e.details}, hint=${e.hint}');
      }
      state = AsyncError(e, st);
      return e is PostgrestException ? e.message : e.toString();
    }
  }

  Future<String?> deleteDeal(String id) async {
    state = const AsyncLoading();
    try {
      await Supabase.instance.client.from('deals').delete().eq('id', id);
      state = const AsyncData(null);
      ref.invalidate(dealsProvider);
      return null;
    } catch (e, st) {
      print('DEBUG: deleteDeal error: $e');
      state = AsyncError(e, st);
      return e is PostgrestException ? e.message : e.toString();
    }
  }
}
