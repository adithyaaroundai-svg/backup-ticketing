import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/design_system/theme/app_colors.dart';
import '../../../../core/design_system/widgets/glass_card.dart';
import '../../../../core/error/friendly_error.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../providers/deals_provider.dart';
import '../../services/deal_hourly_log_service.dart';

class HourlyShiftLogTab extends ConsumerStatefulWidget {
  const HourlyShiftLogTab({super.key});

  @override
  ConsumerState<HourlyShiftLogTab> createState() => _HourlyShiftLogTabState();
}

class _HourlyShiftLogTabState extends ConsumerState<HourlyShiftLogTab> {
  DateTime _selectedDate = DateTime.now();
  bool _loading = true;
  String? _savingSlotId;
  Timer? _clockTimer;
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, TextEditingController> _detailControllers = {};
  final Map<String, String> _savedValues = {};

  String get _dateStr => DateFormat('yyyy-MM-dd').format(_selectedDate);
  bool get _isToday {
    final now = DateTime.now();
    return _selectedDate.year == now.year &&
        _selectedDate.month == now.month &&
        _selectedDate.day == now.day;
  }

  @override
  void initState() {
    super.initState();
    for (final slot in kOfficeShiftSlots) {
      _controllers[slot.id] = TextEditingController();
      _detailControllers[slot.id] = TextEditingController();
    }
    _clockTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && _isToday) {
        setState(() {});
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadDateLogs());
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final c in _detailControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadDateLogs() async {
    final agent = ref.read(authProvider);
    if (agent == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    setState(() => _loading = true);
    final loaded = await DealHourlyLogService.loadLogs(agent.id, _dateStr);
    if (!mounted) return;

    _savedValues
      ..clear()
      ..addAll(loaded);

    for (final slot in kOfficeShiftSlots) {
      _controllers[slot.id]?.clear();
      _detailControllers[slot.id]?.clear();
    }
    setState(() => _loading = false);
  }

  List<String> _rawTaskLinesForSlot(String slotId) {
    final raw = (_savedValues[slotId] ?? '').trim();
    if (raw.isEmpty) return const [];
    return raw
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  Future<void> _addTaskToSlot(ShiftTimeSlot slot) async {
    final agent = ref.read(authProvider);
    if (agent == null) return;

    final text = (_controllers[slot.id]?.text ?? '').trim();
    if (text.isEmpty) return;
    final detail = (_detailControllers[slot.id]?.text ?? '').trim();

    setState(() => _savingSlotId = slot.id);

    final now = DateTime.now();
    final useNow = _isToday && slot.containsTime(now);
    final hh = useNow ? now.hour : (slot.startMinutes ~/ 60);
    final mm = useNow ? now.minute : (slot.startMinutes % 60);
    final dealTimeStr =
        '${hh.toString().padLeft(2, '0')}:${mm.toString().padLeft(2, '0')}';

    final err = await ref.read(dealControllerProvider.notifier).addDeal(
          name: text,
          date: _dateStr,
          dealTime: dealTimeStr,
          remark: detail,
          phoneNumber: '',
        );

    if (!mounted) return;
    setState(() {
      _savingSlotId = null;
      if (err == null) {
        _controllers[slot.id]?.clear();
        _detailControllers[slot.id]?.clear();
      }
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          err == null
              ? 'Added to ${slot.label} & Deals Tracker'
              : friendlyErrorMessage(err, fallback: 'Could not save task.'),
        ),
        backgroundColor: err == null ? AppColors.success : AppColors.error,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _removeTaskFromSlot(ShiftTimeSlot slot, int index) async {
    final agent = ref.read(authProvider);
    if (agent == null) return;

    final tasks = List<String>.from(_rawTaskLinesForSlot(slot.id));
    if (index < 0 || index >= tasks.length) return;
    tasks.removeAt(index);

    setState(() => _savingSlotId = slot.id);

    final nextLogs = Map<String, String>.from(_savedValues);
    if (tasks.isEmpty) {
      nextLogs.remove(slot.id);
    } else {
      nextLogs[slot.id] = tasks.join('\n');
    }

    final err = await DealHourlyLogService.saveAllLogs(
      agentId: agent.id,
      dateStr: _dateStr,
      logs: nextLogs,
    );

    if (!mounted) return;
    setState(() {
      _savingSlotId = null;
      if (err == null) {
        _savedValues
          ..clear()
          ..addAll(nextLogs);
      }
    });
  }

  void _changeDate(int deltaDays) {
    setState(() {
      _selectedDate = _selectedDate.add(Duration(days: deltaDays));
    });
    _loadDateLogs();
  }

  @override
  Widget build(BuildContext context) {
    final gc = GlassColors.of(context, ref);
    final isMobile = MediaQuery.of(context).size.width < 700;
    final now = DateTime.now();
    final nowMinutes = now.hour * 60 + now.minute;
    final currentSlotId = _isToday ? DealHourlyLogService.getCurrentSlotId(now) : null;

    // For today, only show shifts that have already started (up to current shift),
    // and order newest shift at the top.
    final visibleSlots = (_isToday
            ? kOfficeShiftSlots.where((s) => nowMinutes >= s.startMinutes)
            : kOfficeShiftSlots)
        .toList()
        .reversed
        .toList();

    final allDeals = ref.watch(dealsProvider).value ?? const <Deal>[];
    final dateDeals = allDeals.where((d) => d.date == _dateStr).toList();

    final filledCount = visibleSlots.where((s) {
      if ((_savedValues[s.id] ?? '').trim().isNotEmpty) return true;
      return dateDeals.any((d) {
        final dt = d.effectiveLocalDateTime;
        return dt != null && s.containsTime(dt);
      });
    }).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header + Date Controls
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Hourly Shift Log',
                  style: TextStyle(
                    fontSize: isMobile ? 20 : 24,
                    fontWeight: FontWeight.w700,
                    color: gc.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Log what you worked on during each shift slot (9:00 AM – 5:30 PM).',
                  style: TextStyle(
                    fontSize: 13,
                    color: gc.onSurfaceMuted,
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: const Color(0xFF10B981).withValues(alpha: 0.3),
                    ),
                  ),
                  child: Text(
                    '$filledCount / ${visibleSlots.length} logged',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF10B981),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  decoration: BoxDecoration(
                    color: gc.isGlass
                        ? Colors.white.withValues(alpha: 0.08)
                        : gc.surface,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: gc.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Previous day',
                        icon: Icon(LucideIcons.chevronLeft, size: 16, color: gc.onSurface),
                        onPressed: () => _changeDate(-1),
                        visualDensity: VisualDensity.compact,
                      ),
                      InkWell(
                        onTap: _isToday
                            ? null
                            : () {
                                setState(() => _selectedDate = DateTime.now());
                                _loadDateLogs();
                              },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(LucideIcons.calendar, size: 14, color: gc.onSurfaceMuted),
                              const SizedBox(width: 6),
                              Text(
                                _isToday
                                    ? 'Today (${DateFormat('dd MMM').format(_selectedDate)})'
                                    : DateFormat('dd MMM yyyy').format(_selectedDate),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: gc.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Next day',
                        icon: Icon(
                          LucideIcons.chevronRight,
                          size: 16,
                          color: _isToday ? gc.onSurfaceMuted.withValues(alpha: 0.4) : gc.onSurface,
                        ),
                        onPressed: _isToday ? null : () => _changeDate(1),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),

        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (visibleSlots.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
            decoration: BoxDecoration(
              color: gc.isGlass
                  ? Colors.white.withValues(alpha: 0.06)
                  : gc.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: gc.border),
            ),
            child: Column(
              children: [
                Icon(LucideIcons.clock, size: 28, color: gc.onSurfaceMuted),
                const SizedBox(height: 10),
                Text(
                  'First shift starts at 09:00 AM',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: gc.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Your 09:00 AM – 10:00 AM shift card will appear here at 9:00 AM.',
                  style: TextStyle(fontSize: 12.5, color: gc.onSurfaceMuted),
                ),
              ],
            ),
          )
        else
          Column(
            children: visibleSlots.map((slot) {
              final ctrl = _controllers[slot.id]!;
              final detailCtrl = _detailControllers[slot.id]!;
              final isCurrent = currentSlotId == slot.id;
              final savedTasks = DealHourlyLogService.parseTasks(_savedValues[slot.id] ?? '');
              final isSaving = _savingSlotId == slot.id;
              final slotDeals = dateDeals.where((d) {
                final dt = d.effectiveLocalDateTime;
                return dt != null && slot.containsTime(dt);
              }).toList();
              final isLogged = savedTasks.isNotEmpty || slotDeals.isNotEmpty;

              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: EdgeInsets.all(isMobile ? 12 : 16),
                decoration: BoxDecoration(
                  color: gc.isGlass
                      ? Colors.white.withValues(alpha: isCurrent ? 0.11 : 0.06)
                      : gc.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isCurrent
                        ? AppColors.primary.withValues(alpha: 0.65)
                        : isLogged
                            ? const Color(0xFF10B981).withValues(alpha: 0.35)
                            : gc.border,
                    width: isCurrent ? 1.5 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: isCurrent
                                ? AppColors.primary.withValues(alpha: 0.14)
                                : gc.isGlass
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : gc.surfaceHeader,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.clock,
                                size: 13.5,
                                color: isCurrent ? AppColors.primary : gc.onSurfaceMuted,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                slot.label,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: isCurrent ? AppColors.primary : gc.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (isCurrent) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'Current Shift',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (isLogged)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                LucideIcons.checkCircle2,
                                size: 14,
                                color: Color(0xFF10B981),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Logged',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: const Color(0xFF10B981),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: ctrl,
                            minLines: 1,
                            maxLines: 2,
                            textInputAction: TextInputAction.next,
                            onSubmitted: (_) {
                              if (!isSaving) _addTaskToSlot(slot);
                            },
                            style: TextStyle(fontSize: 13.5, color: gc.onSurface),
                            decoration: InputDecoration(
                              hintText: 'Task title for ${slot.label}...',
                              hintStyle: TextStyle(
                                fontSize: 13,
                                color: gc.onSurfaceMuted.withValues(alpha: 0.7),
                              ),
                              filled: true,
                              fillColor: gc.isGlass
                                  ? Colors.white.withValues(alpha: 0.05)
                                  : gc.surfaceHeader,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(color: gc.border),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(color: gc.border),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
                              ),
                            ),
                          ),
                        ),
                        if (!isMobile) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: detailCtrl,
                              minLines: 1,
                              maxLines: 2,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) {
                                if (!isSaving) _addTaskToSlot(slot);
                              },
                              style: TextStyle(fontSize: 13.5, color: gc.onSurface),
                              decoration: InputDecoration(
                                hintText: 'Details / remark (optional)...',
                                hintStyle: TextStyle(
                                  fontSize: 13,
                                  color: gc.onSurfaceMuted.withValues(alpha: 0.7),
                                ),
                                filled: true,
                                fillColor: gc.isGlass
                                    ? Colors.white.withValues(alpha: 0.05)
                                    : gc.surfaceHeader,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide(color: gc.border),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide(color: gc.border),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
                                ),
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 10),
                        ElevatedButton.icon(
                          onPressed: isSaving ? null : () => _addTaskToSlot(slot),
                          icon: isSaving
                              ? const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(LucideIcons.plus, size: 14),
                          label: const Text('Add'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (isMobile) ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: detailCtrl,
                        minLines: 1,
                        maxLines: 2,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) {
                          if (!isSaving) _addTaskToSlot(slot);
                        },
                        style: TextStyle(fontSize: 13.5, color: gc.onSurface),
                        decoration: InputDecoration(
                          hintText: 'Details / remark (optional)...',
                          hintStyle: TextStyle(
                            fontSize: 13,
                            color: gc.onSurfaceMuted.withValues(alpha: 0.7),
                          ),
                          filled: true,
                          fillColor: gc.isGlass
                              ? Colors.white.withValues(alpha: 0.05)
                              : gc.surfaceHeader,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide(color: gc.border),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide(color: gc.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
                          ),
                        ),
                      ),
                    ],
                    if (savedTasks.isNotEmpty || slotDeals.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ...savedTasks.asMap().entries.map((entry) {
                            final task = entry.value;
                            final titleText = task.time != null
                                ? '${task.title} (${task.time})'
                                : task.title;
                            final subtitleText =
                                task.details ?? 'Hourly Shift Task';
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primary.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: AppColors.primary.withValues(alpha: 0.25),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Padding(
                                    padding: EdgeInsets.only(top: 2),
                                    child: Icon(
                                      LucideIcons.checkCircle2,
                                      size: 13,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          titleText,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: gc.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          subtitleText,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: gc.onSurfaceMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  InkWell(
                                    onTap: isSaving
                                        ? null
                                        : () => _removeTaskFromSlot(
                                            slot, entry.key),
                                    borderRadius: BorderRadius.circular(10),
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Icon(
                                        LucideIcons.x,
                                        size: 13,
                                        color: gc.onSurfaceMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                          ...slotDeals.map((d) {
                            final dt = d.effectiveLocalDateTime;
                            final tStr = dt != null
                                ? DateFormat('hh:mm a').format(dt)
                                : '';
                            final remark = d.remark.trim();
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primary.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: AppColors.primary.withValues(alpha: 0.25),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Padding(
                                    padding: EdgeInsets.only(top: 2),
                                    child: Icon(
                                      LucideIcons.briefcase,
                                      size: 13,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          tStr.isNotEmpty
                                              ? '${d.name} ($tStr)'
                                              : d.name,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: gc.onSurface,
                                          ),
                                        ),
                                        if (remark.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            remark,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: gc.onSurfaceMuted,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            }).toList(),
          ),
      ],
    );
  }
}
