import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/design_system/theme/app_colors.dart';
import '../../../../core/error/friendly_error.dart';
import '../providers/deals_provider.dart';
import '../../services/deal_hourly_log_service.dart';

enum DealRegisterViewMode { byAgents, byTime }

class _AgentSummaryRow {
  final String id;
  final String fullName;
  final String role;
  const _AgentSummaryRow({
    required this.id,
    required this.fullName,
    required this.role,
  });
}

class DealRegisterViewer extends ConsumerStatefulWidget {
  final DealRegisterViewMode mode;
  const DealRegisterViewer({super.key, required this.mode});

  @override
  ConsumerState<DealRegisterViewer> createState() => _DealRegisterViewerState();
}

class _DealRegisterViewerState extends ConsumerState<DealRegisterViewer> {
  DateTime _selectedDate = DateTime.now();
  bool _loading = true;
  bool _onlyActiveInTimeView = false;
  String? _error;

  List<_AgentSummaryRow> _agents = [];
  Map<String, Map<String, String>> _hourlyLogsByAgent = {};
  Map<String, List<Deal>> _dealsByAgent = {};
  Map<String, DateTime> _dealCreatedAtById = {};

  String? _selectedAgentId;
  String _selectedSlotId =
      DealHourlyLogService.getCurrentSlotId() ?? kOfficeShiftSlots.first.id;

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
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadData());
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final client = Supabase.instance.client;

      final agentsRaw = await client
          .from('agents')
          .select('id, full_name, role')
          .order('full_name', ascending: true);

      const hiddenAgentNames = {
        'abhirami',
        'jishnu',
        'maneesh',
        'support',
        'support 2',
        'marketing ai',
        'vishnu',
      };

      final agents = <_AgentSummaryRow>[];
      for (final row in (agentsRaw as List)) {
        final role = (row['role']?.toString() ?? '').trim();
        if (role == 'Admin' || role == 'Software Developer') continue;
        final fullName = row['full_name']?.toString() ?? 'Agent';
        if (hiddenAgentNames.contains(fullName.trim().toLowerCase())) continue;
        agents.add(_AgentSummaryRow(
          id: row['id'].toString(),
          fullName: fullName,
          role: role,
        ));
      }

      final dayStartUtc =
          DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day)
              .toUtc()
              .toIso8601String();
      final dayEndUtc = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day + 1,
      ).toUtc().toIso8601String();

      final dealsRaw = await client
          .from('deals')
          .select()
          .or('date.eq.$_dateStr,and(created_at.gte.$dayStartUtc,created_at.lt.$dayEndUtc)')
          .order('created_at', ascending: true);

      final dealsMap = <String, List<Deal>>{};
      final createdAtMap = <String, DateTime>{};
      for (final d in (dealsRaw as List)) {
        final deal = Deal.fromJson(d);
        final uid = deal.createdBy?.trim() ?? '';
        if (uid.isEmpty) continue;
        dealsMap.putIfAbsent(uid, () => []).add(deal);
        final effectiveDt = deal.effectiveLocalDateTime;
        if (effectiveDt != null) {
          createdAtMap[deal.id] = effectiveDt;
        }
      }

      final settingsRaw = await client
          .from('app_settings')
          .select('setting_key, setting_value')
          .like('setting_key', 'deal_hourly_log_%_$_dateStr');

      final logsMap = <String, Map<String, String>>{};
      const prefix = 'deal_hourly_log_';
      final suffix = '_$_dateStr';
      for (final row in (settingsRaw as List)) {
        final key = row['setting_key']?.toString() ?? '';
        if (!key.startsWith(prefix) || !key.endsWith(suffix)) continue;
        final agentId =
            key.substring(prefix.length, key.length - suffix.length);
        final val = row['setting_value'];
        if (val is Map) {
          final slotMap = <String, String>{};
          for (final entry in val.entries) {
            final note = entry.value?.toString().trim() ?? '';
            if (note.isNotEmpty) {
              slotMap[entry.key.toString()] = note;
            }
          }
          if (slotMap.isNotEmpty) {
            logsMap[agentId] = slotMap;
          }
        }
      }

      // Sort agents so those with shifts/deals today appear first
      agents.sort((a, b) {
        final aScore =
            ((logsMap[a.id]?.length ?? 0) * 10) + (dealsMap[a.id]?.length ?? 0);
        final bScore =
            ((logsMap[b.id]?.length ?? 0) * 10) + (dealsMap[b.id]?.length ?? 0);
        if (aScore > 0 && bScore == 0) return -1;
        if (bScore > 0 && aScore == 0) return 1;
        return a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase());
      });

      if (!mounted) return;
      setState(() {
        _agents = agents;
        _dealsByAgent = dealsMap;
        _dealCreatedAtById = createdAtMap;
        _hourlyLogsByAgent = logsMap;
        if (_selectedAgentId == null ||
            !agents.any((a) => a.id == _selectedAgentId)) {
          _selectedAgentId = agents.isNotEmpty ? agents.first.id : null;
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyErrorMessage(
          e,
          fallback: 'Unable to load Deal Register records.',
        );
        _loading = false;
      });
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2025, 1, 1),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() => _selectedDate = picked);
      _loadData();
    }
  }

  void _changeDate(int deltaDays) {
    final next = _selectedDate.add(Duration(days: deltaDays));
    final today = DateTime.now();
    final nextDay = DateTime(next.year, next.month, next.day);
    final todayDay = DateTime(today.year, today.month, today.day);
    if (nextDay.isAfter(todayDay)) return;
    setState(() => _selectedDate = next);
    _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final cardBg = isDark ? context.adaptiveCard : Colors.white;
    final borderColor =
        isDark ? Colors.white.withValues(alpha: 0.1) : AppColors.slate200;
    final isDesktop = MediaQuery.of(context).size.width >= 850;

    final activeAgentsCount = _agents
        .where((a) =>
            (_hourlyLogsByAgent[a.id]?.isNotEmpty ?? false) ||
            (_dealsByAgent[a.id]?.isNotEmpty ?? false))
        .length;
    final totalShiftEntries = _agents.fold<int>(
      0,
      (sum, a) => sum + (_hourlyLogsByAgent[a.id]?.length ?? 0),
    );
    final totalDealsCount = _agents.fold<int>(
      0,
      (sum, a) => sum + (_dealsByAgent[a.id]?.length ?? 0),
    );

    return Column(
      children: [
        // Top Summary & Date Bar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          decoration: BoxDecoration(
            color: cardBg,
            border: Border(bottom: BorderSide(color: borderColor)),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _kpiBadge(
                    icon: LucideIcons.users,
                    label: 'Active Agents',
                    value: '$activeAgentsCount / ${_agents.length}',
                    color: AppColors.primary,
                    isDark: isDark,
                  ),
                  _kpiBadge(
                    icon: LucideIcons.clock,
                    label: 'Shift Logs',
                    value: '$totalShiftEntries',
                    color: const Color(0xFF10B981),
                    isDark: isDark,
                  ),
                  _kpiBadge(
                    icon: LucideIcons.briefcase,
                    label: 'Deals Logged',
                    value: '$totalDealsCount',
                    color: const Color(0xFFF59E0B),
                    isDark: isDark,
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : AppColors.slate50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: borderColor),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Previous day',
                          icon: Icon(
                            LucideIcons.chevronLeft,
                            size: 16,
                            color: context.adaptiveSlate700,
                          ),
                          onPressed: () => _changeDate(-1),
                          visualDensity: VisualDensity.compact,
                        ),
                        InkWell(
                          onTap: _pickDate,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.calendar,
                                  size: 14,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _isToday
                                      ? 'Today (${DateFormat('dd MMM').format(_selectedDate)})'
                                      : DateFormat('dd MMM yyyy')
                                          .format(_selectedDate),
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: context.adaptiveSlate900,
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
                            color: _isToday
                                ? context.adaptiveSlate400.withValues(alpha: 0.4)
                                : context.adaptiveSlate700,
                          ),
                          onPressed: _isToday ? null : () => _changeDate(1),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.outlined(
                    tooltip: 'Refresh',
                    icon: Icon(
                      LucideIcons.refreshCw,
                      size: 15,
                      color: context.adaptiveSlate700,
                    ),
                    onPressed: _loading ? null : _loadData,
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ],
          ),
        ),

        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _error!,
                              style: const TextStyle(color: AppColors.error),
                            ),
                            const SizedBox(height: 12),
                            ElevatedButton(
                              onPressed: _loadData,
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : widget.mode == DealRegisterViewMode.byAgents
                      ? _buildByAgentsView(cardBg, borderColor, isDark, isDesktop)
                      : _buildByTimeView(cardBg, borderColor, isDark, isDesktop),
        ),
      ],
    );
  }

  Widget _kpiBadge({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.16 : 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: 12,
              color: context.adaptiveSlate600,
              fontWeight: FontWeight.w500,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildByAgentsView(
    Color cardBg,
    Color borderColor,
    bool isDark,
    bool isDesktop,
  ) {
    if (_agents.isEmpty) {
      return const Center(child: Text('No agents found.'));
    }

    final selectedAgent = _agents.firstWhere(
      (a) => a.id == _selectedAgentId,
      orElse: () => _agents.first,
    );
    final agentLogs =
        _hourlyLogsByAgent[selectedAgent.id] ?? const <String, String>{};
    final agentDeals = _dealsByAgent[selectedAgent.id] ?? const <Deal>[];

    final agentDetailContent = SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Agent Profile Summary Card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: AppColors.primary,
                  child: Text(
                    selectedAgent.fullName.isNotEmpty
                        ? selectedAgent.fullName[0].toUpperCase()
                        : '?',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        selectedAgent.fullName,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: context.adaptiveSlate900,
                        ),
                      ),
                      Text(
                        '${selectedAgent.role} · ${DateFormat('dd MMM yyyy').format(_selectedDate)}',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: context.adaptiveSlate500,
                        ),
                      ),
                    ],
                  ),
                ),
                _miniStatPill(
                  '${agentLogs.length}/${kOfficeShiftSlots.length} Shifts',
                  const Color(0xFF10B981),
                ),
                const SizedBox(width: 8),
                _miniStatPill(
                  '${agentDeals.length} Deals',
                  AppColors.primary,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // Hourly Shift Log
          Text(
            'Hourly Shift Log',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: context.adaptiveSlate900,
            ),
          ),
          const SizedBox(height: 10),
          ...kOfficeShiftSlots.map((slot) {
            final note = agentLogs[slot.id] ?? '';
            final hasNote = note.trim().isNotEmpty;
            final slotDeals = agentDeals.where((d) {
              final dt = _dealCreatedAtById[d.id];
              return dt != null && slot.containsTime(dt);
            }).toList();
            final hasActivity = hasNote || slotDeals.isNotEmpty;
            return Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: hasActivity
                      ? const Color(0xFF10B981).withValues(alpha: 0.45)
                      : borderColor,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 158,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: hasActivity
                          ? const Color(0xFF10B981).withValues(alpha: 0.12)
                          : (isDark
                              ? Colors.white.withValues(alpha: 0.06)
                              : AppColors.slate100),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      slot.label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: hasActivity
                            ? const Color(0xFF059669)
                            : context.adaptiveSlate500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: !hasActivity
                          ? Text(
                              'No shift update logged',
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.35,
                                fontStyle: FontStyle.italic,
                                color: context.adaptiveSlate400,
                              ),
                            )
                          : Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                ...DealHourlyLogService.parseTasks(note)
                                    .map(_buildSlotTaskChip),
                                ...slotDeals.map((d) => _buildSlotDealChip(d)),
                              ],
                            ),
                    ),
                  ),
                ],
              ),
            );
          }),

          const SizedBox(height: 18),
          Text(
            'Deals Logged (${agentDeals.length})',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: context.adaptiveSlate900,
            ),
          ),
          const SizedBox(height: 10),
          if (agentDeals.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderColor),
              ),
              child: Text(
                'No deals logged by ${selectedAgent.fullName} on ${DateFormat('dd MMM yyyy').format(_selectedDate)}.',
                style: TextStyle(fontSize: 13, color: context.adaptiveSlate500),
              ),
            )
          else
            ...agentDeals.map((d) => _buildDealCard(d, cardBg, borderColor)),
        ],
      ),
    );

    if (!isDesktop) {
      return Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: BoxDecoration(
              color: cardBg,
              border: Border(bottom: BorderSide(color: borderColor)),
            ),
            child: DropdownButtonFormField<String>(
              initialValue: selectedAgent.id,
              decoration: const InputDecoration(
                labelText: 'Select Agent',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: _agents.map((a) {
                final s = _hourlyLogsByAgent[a.id]?.length ?? 0;
                final d = _dealsByAgent[a.id]?.length ?? 0;
                return DropdownMenuItem(
                  value: a.id,
                  child: Text('${a.fullName} ($s shifts · $d deals)'),
                );
              }).toList(),
              onChanged: (v) {
                if (v != null) setState(() => _selectedAgentId = v);
              },
            ),
          ),
          Expanded(child: agentDetailContent),
        ],
      );
    }

    // Desktop Split Master-Detail
    return Row(
      children: [
        Container(
          width: 270,
          decoration: BoxDecoration(
            color: cardBg,
            border: Border(right: BorderSide(color: borderColor)),
          ),
          child: ListView.separated(
            padding: const EdgeInsets.all(10),
            itemCount: _agents.length,
            separatorBuilder: (_, __) => const SizedBox(height: 4),
            itemBuilder: (context, idx) {
              final agent = _agents[idx];
              final isSelected = agent.id == selectedAgent.id;
              final shiftCount = _hourlyLogsByAgent[agent.id]?.length ?? 0;
              final dealCount = _dealsByAgent[agent.id]?.length ?? 0;
              final hasAny = shiftCount > 0 || dealCount > 0;

              return Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => setState(() => _selectedAgentId = agent.id),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.primary.withValues(alpha: 0.1)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? AppColors.primary.withValues(alpha: 0.45)
                            : Colors.transparent,
                      ),
                    ),
                    child: Row(
                      children: [
                        Stack(
                          children: [
                            CircleAvatar(
                              radius: 15,
                              backgroundColor: isSelected
                                  ? AppColors.primary
                                  : hasAny
                                      ? const Color(0xFF10B981)
                                          .withValues(alpha: 0.15)
                                      : AppColors.slate100,
                              child: Text(
                                agent.fullName.isNotEmpty
                                    ? agent.fullName[0].toUpperCase()
                                    : '?',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: isSelected
                                      ? Colors.white
                                      : hasAny
                                          ? const Color(0xFF059669)
                                          : AppColors.slate500,
                                ),
                              ),
                            ),
                            if (hasAny)
                              Positioned(
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF10B981),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: cardBg,
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                agent.fullName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: isSelected
                                      ? AppColors.primary
                                      : context.adaptiveSlate900,
                                ),
                              ),
                              Text(
                                hasAny
                                    ? '$shiftCount shifts · $dealCount deals'
                                    : agent.role,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: hasAny
                                      ? const Color(0xFF059669)
                                      : context.adaptiveSlate500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Expanded(child: agentDetailContent),
      ],
    );
  }

  Widget _buildByTimeView(
    Color cardBg,
    Color borderColor,
    bool isDark,
    bool isDesktop,
  ) {
    final selectedSlot = kOfficeShiftSlots.firstWhere(
      (s) => s.id == _selectedSlotId,
      orElse: () => kOfficeShiftSlots.first,
    );
    final currentSlotId =
        _isToday ? DealHourlyLogService.getCurrentSlotId() : null;

    // Sort agents with activity in this slot to the top
    final sortedAgents = List<_AgentSummaryRow>.from(_agents)
      ..sort((a, b) {
        final aHas = _agentHasSlotActivity(a.id, selectedSlot) ? 1 : 0;
        final bHas = _agentHasSlotActivity(b.id, selectedSlot) ? 1 : 0;
        if (aHas != bHas) return bHas.compareTo(aHas);
        return a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase());
      });

    final displayAgents = _onlyActiveInTimeView
        ? sortedAgents
            .where((a) => _agentHasSlotActivity(a.id, selectedSlot))
            .toList()
        : sortedAgents;

    final timeDetailContent = SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      selectedSlot.label,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: context.adaptiveSlate900,
                      ),
                    ),
                    Text(
                      'All agents activity during this shift slot',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: context.adaptiveSlate500,
                      ),
                    ),
                  ],
                ),
              ),
              FilterChip(
                selected: _onlyActiveInTimeView,
                showCheckmark: false,
                label: Text(
                  'Active only',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _onlyActiveInTimeView
                        ? Colors.white
                        : context.adaptiveSlate700,
                  ),
                ),
                selectedColor: AppColors.primary,
                onSelected: (v) => setState(() => _onlyActiveInTimeView = v),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (displayAgents.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: borderColor),
              ),
              child: Text(
                'No agents logged activity during ${selectedSlot.label}.',
                style: TextStyle(fontSize: 13, color: context.adaptiveSlate500),
              ),
            )
          else
            ...displayAgents.map((agent) {
              final note =
                  (_hourlyLogsByAgent[agent.id]?[selectedSlot.id] ?? '').trim();
              final slotDeals =
                  (_dealsByAgent[agent.id] ?? const <Deal>[]).where((d) {
                final dt = _dealCreatedAtById[d.id];
                return dt != null && selectedSlot.containsTime(dt);
              }).toList();
              final hasActivity = note.isNotEmpty || slotDeals.isNotEmpty;

              return Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: hasActivity
                        ? const Color(0xFF10B981).withValues(alpha: 0.45)
                        : borderColor,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 14,
                          backgroundColor: hasActivity
                              ? AppColors.primary
                              : AppColors.slate200,
                          child: Text(
                            agent.fullName.isNotEmpty
                                ? agent.fullName[0].toUpperCase()
                                : '?',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: hasActivity
                                  ? Colors.white
                                  : AppColors.slate600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          agent.fullName,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: context.adaptiveSlate900,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '(${agent.role})',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.adaptiveSlate500,
                          ),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: hasActivity
                                ? const Color(0xFF10B981).withValues(alpha: 0.12)
                                : (isDark
                                    ? Colors.white.withValues(alpha: 0.06)
                                    : AppColors.slate100),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            hasActivity ? 'Active' : 'No update',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: hasActivity
                                  ? const Color(0xFF059669)
                                  : context.adaptiveSlate500,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (!hasActivity)
                      Text(
                        'No activity logged for this slot.',
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.35,
                          fontStyle: FontStyle.italic,
                          color: context.adaptiveSlate400,
                        ),
                      )
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ...DealHourlyLogService.parseTasks(note)
                              .map(_buildSlotTaskChip),
                          ...slotDeals.map(
                            (d) => _buildSlotDealChip(d, includeCompany: true),
                          ),
                        ],
                      ),
                  ],
                ),
              );
            }),
        ],
      ),
    );

    if (!isDesktop) {
      return Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: BoxDecoration(
              color: cardBg,
              border: Border(bottom: BorderSide(color: borderColor)),
            ),
            child: DropdownButtonFormField<String>(
              initialValue: selectedSlot.id,
              decoration: const InputDecoration(
                labelText: 'Select Time Slot',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: kOfficeShiftSlots.map((slot) {
                final count = _agents
                    .where((a) => _agentHasSlotActivity(a.id, slot))
                    .length;
                return DropdownMenuItem(
                  value: slot.id,
                  child: Text('${slot.label} ($count active)'),
                );
              }).toList(),
              onChanged: (v) {
                if (v != null) setState(() => _selectedSlotId = v);
              },
            ),
          ),
          Expanded(child: timeDetailContent),
        ],
      );
    }

    // Desktop Split Master-Detail
    return Row(
      children: [
        Container(
          width: 260,
          decoration: BoxDecoration(
            color: cardBg,
            border: Border(right: BorderSide(color: borderColor)),
          ),
          child: ListView.separated(
            padding: const EdgeInsets.all(10),
            itemCount: kOfficeShiftSlots.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (context, idx) {
              final slot = kOfficeShiftSlots[idx];
              final isSelected = slot.id == selectedSlot.id;
              final isCurrent = currentSlotId == slot.id;
              final activeCount = _agents
                  .where((a) => _agentHasSlotActivity(a.id, slot))
                  .length;

              return Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => setState(() => _selectedSlotId = slot.id),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.primary.withValues(alpha: 0.1)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? AppColors.primary.withValues(alpha: 0.45)
                            : Colors.transparent,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              LucideIcons.clock,
                              size: 13.5,
                              color: isSelected
                                  ? AppColors.primary
                                  : context.adaptiveSlate500,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                slot.label,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: isSelected
                                      ? AppColors.primary
                                      : context.adaptiveSlate900,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Row(
                          children: [
                            Text(
                              '$activeCount active',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: activeCount > 0
                                    ? const Color(0xFF059669)
                                    : context.adaptiveSlate400,
                              ),
                            ),
                            if (isCurrent) ...[
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.primary,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Text(
                                  'Now',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Expanded(child: timeDetailContent),
      ],
    );
  }

  bool _agentHasSlotActivity(String agentId, ShiftTimeSlot slot) {
    final note = (_hourlyLogsByAgent[agentId]?[slot.id] ?? '').trim();
    if (note.isNotEmpty) return true;
    final deals = _dealsByAgent[agentId] ?? const <Deal>[];
    return deals.any((d) {
      final dt = _dealCreatedAtById[d.id];
      return dt != null && slot.containsTime(dt);
    });
  }

  Widget _buildSlotTaskChip(ParsedShiftTask task) {
    final titleText =
        task.time != null ? '${task.title} (${task.time})' : task.title;
    final subtitleText = task.details ?? 'Hourly Shift Task';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  titleText,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.adaptiveSlate900,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitleText,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: context.adaptiveSlate600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSlotDealChip(Deal d, {bool includeCompany = false}) {
    final dt = _dealCreatedAtById[d.id];
    final timeStr = dt != null ? DateFormat('hh:mm a').format(dt) : '';
    final remark = d.remark.trim();
    final title = includeCompany &&
            d.companyName != null &&
            d.companyName!.isNotEmpty
        ? '${d.name} (${d.companyName})'
        : d.name;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  timeStr.isNotEmpty ? '$title ($timeStr)' : title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: context.adaptiveSlate900,
                  ),
                ),
                if (remark.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    remark,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: context.adaptiveSlate600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniStatPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _buildDealCard(Deal d, Color cardBg, Color borderColor) {
    final dt = _dealCreatedAtById[d.id];
    final timeStr = dt != null ? DateFormat('hh:mm a').format(dt) : null;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(LucideIcons.briefcase, size: 14, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  d.name,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: context.adaptiveSlate900,
                  ),
                ),
              ),
              if (timeStr != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(LucideIcons.clock, size: 11, color: AppColors.primary),
                      const SizedBox(width: 4),
                      Text(
                        timeStr,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (d.companyName != null && d.companyName!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Company: ${d.companyName}',
              style: TextStyle(fontSize: 12.5, color: context.adaptiveSlate600),
            ),
          ],
          if (d.phoneNumber.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              'Contact: ${d.phoneNumber}',
              style: TextStyle(fontSize: 12.5, color: context.adaptiveSlate600),
            ),
          ],
          if (d.remark.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Remark: ${d.remark}',
              style: TextStyle(fontSize: 12.5, color: context.adaptiveSlate700),
            ),
          ],
        ],
      ),
    );
  }
}
