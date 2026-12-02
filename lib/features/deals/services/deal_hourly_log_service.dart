import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ShiftTimeSlot {
  final String id;
  final String label;
  final int startMinutes; // minutes from midnight
  final int endMinutes;   // minutes from midnight

  const ShiftTimeSlot({
    required this.id,
    required this.label,
    required this.startMinutes,
    required this.endMinutes,
  });

  bool containsTime(DateTime dt) {
    final total = dt.hour * 60 + dt.minute;
    return total >= startMinutes && total < endMinutes;
  }
}

/// Office working hours: 9:00 AM to 5:30 PM
/// Hourly slots with final slot 4:00 PM – 5:30 PM.
const List<ShiftTimeSlot> kOfficeShiftSlots = [
  ShiftTimeSlot(
    id: '09:00-10:00',
    label: '09:00 AM – 10:00 AM',
    startMinutes: 9 * 60,
    endMinutes: 10 * 60,
  ),
  ShiftTimeSlot(
    id: '10:00-11:00',
    label: '10:00 AM – 11:00 AM',
    startMinutes: 10 * 60,
    endMinutes: 11 * 60,
  ),
  ShiftTimeSlot(
    id: '11:00-12:00',
    label: '11:00 AM – 12:00 PM',
    startMinutes: 11 * 60,
    endMinutes: 12 * 60,
  ),
  ShiftTimeSlot(
    id: '12:00-13:00',
    label: '12:00 PM – 01:00 PM',
    startMinutes: 12 * 60,
    endMinutes: 13 * 60,
  ),
  ShiftTimeSlot(
    id: '13:00-14:00',
    label: '01:00 PM – 02:00 PM',
    startMinutes: 13 * 60,
    endMinutes: 14 * 60,
  ),
  ShiftTimeSlot(
    id: '14:00-15:00',
    label: '02:00 PM – 03:00 PM',
    startMinutes: 14 * 60,
    endMinutes: 15 * 60,
  ),
  ShiftTimeSlot(
    id: '15:00-16:00',
    label: '03:00 PM – 04:00 PM',
    startMinutes: 15 * 60,
    endMinutes: 16 * 60,
  ),
  ShiftTimeSlot(
    id: '16:00-17:30',
    label: '04:00 PM – 05:30 PM',
    startMinutes: 16 * 60,
    endMinutes: 17 * 60 + 30,
  ),
];

class ParsedShiftTask {
  final String title;
  final String? time;
  final String? details;

  const ParsedShiftTask({
    required this.title,
    this.time,
    this.details,
  });
}

class DealHourlyLogService {
  static String _settingKey(String agentId, String dateStr) =>
      'deal_hourly_log_${agentId}_$dateStr';

  static String formatTaskLine({
    required String title,
    String? time,
    String? details,
  }) {
    final t = title.trim();
    final d = details?.trim() ?? '';
    final tm = time?.trim() ?? '';
    final body = d.isNotEmpty ? '$t — $d' : t;
    return tm.isNotEmpty ? '[$tm] $body' : body;
  }

  static List<ParsedShiftTask> parseTasks(String raw) {
    if (raw.trim().isEmpty) return const [];
    final tasks = <ParsedShiftTask>[];
    for (final rawLine in raw.split('\n')) {
      var line = rawLine.trim();
      if (line.isEmpty) continue;
      String? time;
      if (line.startsWith('[')) {
        final closeIdx = line.indexOf('] ');
        if (closeIdx > 1) {
          time = line.substring(1, closeIdx).trim();
          line = line.substring(closeIdx + 2).trim();
        }
      }
      String title = line;
      String? details;
      final sepIdx = line.indexOf(' — ');
      if (sepIdx > 0) {
        title = line.substring(0, sepIdx).trim();
        final rest = line.substring(sepIdx + 3).trim();
        if (rest.isNotEmpty) details = rest;
      }
      if (title.isNotEmpty) {
        tasks.add(ParsedShiftTask(title: title, time: time, details: details));
      }
    }
    return tasks;
  }

  static String? getCurrentSlotId([DateTime? now]) {
    final dt = now ?? DateTime.now();
    for (final slot in kOfficeShiftSlots) {
      if (slot.containsTime(dt)) return slot.id;
    }
    return null;
  }

  /// Loads the map of {slotId: activityNote} for [agentId] on [dateStr] (yyyy-MM-dd).
  static Future<Map<String, String>> loadLogs(
    String agentId,
    String dateStr,
  ) async {
    final key = _settingKey(agentId, dateStr);
    final result = <String, String>{};

    // 1. Try Supabase app_settings first (cross-device source of truth)
    try {
      final res = await Supabase.instance.client
          .from('app_settings')
          .select('setting_value')
          .eq('setting_key', key)
          .maybeSingle();

      if (res != null && res['setting_value'] is Map) {
        final rawMap = res['setting_value'] as Map;
        for (final entry in rawMap.entries) {
          final val = entry.value?.toString() ?? '';
          if (val.trim().isNotEmpty) {
            result[entry.key.toString()] = val;
          }
        }
        // Cache locally
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(key, jsonEncode(result));
        } catch (_) {}
        return result;
      }
    } catch (e) {
      debugPrint('DealHourlyLogService.loadLogs remote error: $e');
    }

    // 2. Fallback to local SharedPreferences cache
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString(key);
      if (cached != null && cached.isNotEmpty) {
        final decoded = jsonDecode(cached);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final val = entry.value?.toString() ?? '';
            if (val.trim().isNotEmpty) {
              result[entry.key.toString()] = val;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('DealHourlyLogService.loadLogs cache error: $e');
    }

    return result;
  }

  /// Saves all slots for [agentId] on [dateStr]. Returns null on success or error message.
  static Future<String?> saveAllLogs({
    required String agentId,
    required String dateStr,
    required Map<String, String> logs,
  }) async {
    final key = _settingKey(agentId, dateStr);
    final cleaned = <String, String>{};
    for (final slot in kOfficeShiftSlots) {
      final val = (logs[slot.id] ?? '').trim();
      if (val.isNotEmpty) {
        cleaned[slot.id] = val;
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(cleaned));
    } catch (e) {
      debugPrint('DealHourlyLogService local save error: $e');
    }

    try {
      await Supabase.instance.client.from('app_settings').upsert(
        {
          'setting_key': key,
          'setting_value': cleaned,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        onConflict: 'setting_key',
      );
      return null;
    } catch (e) {
      debugPrint('DealHourlyLogService remote save error: $e');
      return e.toString();
    }
  }
}
