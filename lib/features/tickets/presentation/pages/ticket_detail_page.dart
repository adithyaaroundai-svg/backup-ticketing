import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/design_system/design_system.dart';
import '../../../../core/error/friendly_error.dart';
import '../../../chat/data/repositories/chat_repository.dart';
import '../../../chat/domain/entities/chat_message.dart';
import '../../../chat/presentation/providers/chat_provider.dart';
import '../../../chat/presentation/providers/custom_channel_provider.dart';
import '../../../customers/presentation/widgets/customer_info_card.dart';
import '../../../customers/presentation/providers/customer_activities_provider.dart';
import '../../../customers/presentation/providers/customer_provider.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../dashboard/presentation/providers/app_settings_provider.dart';
import '../../../tickets/domain/entities/ticket.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../providers/ticket_provider.dart';
import '../widgets/comments_section.dart';
import '../widgets/ticket_remarks_section.dart';
import '../widgets/resolve_bill_dialog.dart';
import '../../../chat/presentation/widgets/video_message_widget.dart';
import '../../../../core/utils/download_helper.dart';

class TicketDetailPage extends ConsumerStatefulWidget {
  final String ticketId;
  const TicketDetailPage({
    super.key,
    required this.ticketId,
  });

  @override
  ConsumerState<TicketDetailPage> createState() => _TicketDetailPageState();
}

class _AgentLoadDot extends StatelessWidget {
  final Color color;

  const _AgentLoadDot({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.3),
            blurRadius: 6,
            spreadRadius: 1,
          ),
        ],
      ),
    );
  }
}

Color _agentLoadColor(int count) {
  if (count == 0) return AppColors.success;
  if (count == 1) return AppColors.warning;
  return AppColors.error;
}

String _agentLoadLabel(int count) {
  if (count == 0) return 'Free';
  if (count == 1) return 'Handling 1 ticket';
  return 'Handling $count tickets';
}

class _TicketDetailPageState extends ConsumerState<TicketDetailPage> {
  Future<void> _updateStatus(String newStatus) async {
    await ref
        .read(ticketStatusUpdaterProvider.notifier)
        .updateStatus(widget.ticketId, newStatus);
  }

  Future<void> _claimTicket(Ticket ticket) async {
    final currentUser = ref.read(authProvider);
    if (currentUser == null) return;

    final success = await ref
        .read(ticketAssignerProvider.notifier)
        .assignTicket(
          ticket.ticketId,
          currentUser.id,
          changeStatusToInProgress: true,
        );

    if (!mounted) return;

    if (success) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Ticket claimed and moved to In Progress'),
          backgroundColor: AppColors.success,
        ),
      );
      ref.invalidate(singleTicketStreamProvider(ticket.ticketId));
    }
  }


  Future<void> _openScreenshot(String url) async {
    final lower = url.toLowerCase();
    final isVideo = lower.contains('.mp4') || lower.contains('.mov') || lower.contains('.webm') || lower.contains('.mkv') || lower.contains('.avi');

    if (isVideo) {
      FullScreenVideoDialog.show(
        context,
        videoUrl: url,
        fileName: 'Ticket Video',
        onDownload: () => downloadFileDirectly(url, 'ticket_video.mp4'),
      );
      return;
    }

    final uri = Uri.tryParse(url);
    if (uri == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Invalid media URL'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);

    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Unable to open media'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _showAssignDialog() async {
    final agentsAsync = ref.read(agentsListProvider);
    final currentUser = ref.read(authProvider);
    final isAdmin = currentUser?.isAdmin == true;
    final Map<String, int> agentLoadCounts = {};
    const completedStatuses = {'Resolved', 'Closed', 'BillProcessed'};

    // Read the raw stream to count agent load
    ref.read(rawAllTicketsStreamProvider).whenData((tickets) {
      for (final ticket in tickets) {
        final assignee = ticket.assignedTo;
        if (assignee == null || assignee.isEmpty) continue;
        if (completedStatuses.contains(ticket.status)) continue;
        agentLoadCounts[assignee] = (agentLoadCounts[assignee] ?? 0) + 1;
      }
    });

    agentsAsync.when(skipLoadingOnReload: true, skipLoadingOnRefresh: true, 
      data: (agents) {
        final visibleAgents = agents.where((a) {
          final role = (a['role'] as String?)?.toLowerCase();
          if (role == null) return false;
          if (role == 'support') return true;
          if (role == 'support head') return true;
          if (isAdmin && role == 'accountant') return true;
          return false;
        }).toList();

        showDialog(
          context: context,
          builder: (dialogContext) {
            return Dialog(
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Assign Ticket',
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                    color: context.adaptiveSlate900,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Choose an agent to hand off this ticket',
                                  style: TextStyle(
                                    color: context.adaptiveSlate500,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Close',
                            icon: Icon(LucideIcons.x),
                            onPressed: () => Navigator.of(dialogContext).pop(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      if (visibleAgents.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: context.adaptiveSlate50,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: context.adaptiveSlate200),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.info,
                                color: context.adaptiveSlate500,
                              ),
                              SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'No eligible agents found',
                                  style: TextStyle(
                                    color: context.adaptiveSlate600,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 400),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: visibleAgents.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 12),
                            itemBuilder: (context, index) {
                              final agent = visibleAgents[index];
                              final agentId = agent['id'] as String?;
                              final loadCount =
                                  agentId == null ? 0 : (agentLoadCounts[agentId] ?? 0);
                              final loadColor = _agentLoadColor(loadCount);
                              final loadLabel = _agentLoadLabel(loadCount);
                              final displayName =
                                  agent['full_name'] ?? agent['username'] ?? 'Agent';
                              final roleLabel =
                                  (agent['role'] as String? ?? '').toUpperCase();

                              return InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap: () async {
                                  Navigator.of(dialogContext).pop();
                                  final success = await ref
                                      .read(ticketAssignerProvider.notifier)
                                      .assignTicket(widget.ticketId, agent['id']);

                                  if (!mounted) return;

                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        success
                                            ? 'Assigned to $displayName'
                                            : 'Failed to assign',
                                      ),
                                      backgroundColor: success
                                          ? AppColors.success
                                          : AppColors.error,
                                    ),
                                  );
                                },
                                child: Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(color: context.adaptiveSlate200),
                                    color: context.adaptiveCard,
                                  ),
                                  child: Row(
                                    children: [
                                      _AgentLoadDot(color: loadColor),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              displayName,
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                                color: context.adaptiveSlate900,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              '$roleLabel • $loadLabel',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: context.adaptiveSlate500,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Icon(
                                        LucideIcons.arrowRight,
                                        size: 18,
                                        color: context.adaptiveSlate400,
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
      loading: () {},
      error: (_, __) {},
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = ref.watch(authProvider);
    final isAdmin = currentUser?.isAdmin == true;
    final canManageAssignment = isAdmin ||
        currentUser?.isSupportHead == true ||
        currentUser?.isAgent == true;
    final roleLower = currentUser?.role.trim().toLowerCase() ?? '';
    final canClaimTicket = isAdmin ||
        currentUser?.isSupport == true ||
        currentUser?.isSupportHead == true ||
        currentUser?.isAgent == true ||
        roleLower.contains('support');
    final ticketsAsync = ref.watch(
      singleTicketStreamProvider(widget.ticketId),
    );
    final appSettings = ref
        .watch(appSettingsProvider)
        .maybeWhen(data: (value) => value, orElse: () => null);
    final enableSupportHeadForceResolve = appSettings == null
        ? true
        : (appSettings['enable_support_head_force_resolve'] ?? true);
    final advancedSettings = ref
        .watch(advancedSettingsProvider)
        .maybeWhen(data: (value) => value, orElse: () => null);

    return MainLayout(
      currentPath: '/ticket/${widget.ticketId}',
      child: Scaffold(
        backgroundColor: context.adaptiveSlate50,
        appBar: AppBar(
          backgroundColor: context.adaptiveCard,
          elevation: 0,
          leading: IconButton(
            onPressed: () {
              if (context.canPop()) {
                context.pop();
              } else {
                context.go('/tickets');
              }
            },
            icon: Icon(Icons.arrow_back),
            tooltip: 'Back',
            style: IconButton.styleFrom(
              foregroundColor: context.adaptiveSlate700,
            ),
          ),
          centerTitle: false,
          titleSpacing: 20,
          toolbarHeight: 60,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ticketsAsync.value?.ticketNumber != null ? 'Ticket #${ticketsAsync.value!.ticketNumber}' : 'Ticket Details',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: context.adaptiveSlate900,
                ),
              ),
              Text(
                'Conversation & history',
                style: TextStyle(fontSize: 11, color: context.adaptiveSlate500),
              ),
            ],
          ),
          actions: [
            if (ticketsAsync.value != null)
              IconButton(
                icon: Icon(LucideIcons.send, size: 18),
                tooltip: 'Share Ticket to Chat',
                onPressed: () => _showShareTicketDialog(ticketsAsync.value!),
                constraints: const BoxConstraints(),
                padding: const EdgeInsets.all(8),
              ),
            if (canManageAssignment)
              IconButton(
                icon: Icon(LucideIcons.userPlus, size: 18),
                tooltip: 'Assign Support Head',
                onPressed: _showAssignDialog,
                constraints: const BoxConstraints(),
                padding: const EdgeInsets.all(8),
              ),
            if (isAdmin || currentUser?.isSupportHead == true)
              PopupMenuButton<String>(
                icon: Icon(LucideIcons.moreVertical, size: 18),
                tooltip: 'Change Status',
                onSelected: _updateStatus,
                padding: EdgeInsets.zero,
                itemBuilder: (context) {
                  const allStatuses = [
                    'New',
                    'Open',
                    'In Progress',
                    'On Hold',
                    'Waiting for Customer',
                    'Resolved',
                    'Closed',
                  ];

                  final visibleStatuses =
                      advancedSettings?.visibleStatuses ?? allStatuses;

                  final options = allStatuses
                      .where((status) => visibleStatuses.contains(status))
                      .toList();

                  return options
                      .map(
                        (status) =>
                            PopupMenuItem(value: status, child: Text(status)),
                      )
                      .toList();
                },
              ),
            const SizedBox(width: 8),
          ],
        ),
        body: ticketsAsync.when(
          skipLoadingOnReload: true,
          data: (rawTicket) {
            if (rawTicket == null) {
              return const Center(child: Text('Ticket not found'));
            }
            final statusOverrides = ref.watch(
              ticketOptimisticStatusOverridesProvider,
            );
            final assigneeOverrides = ref.watch(
              ticketOptimisticAssigneeOverridesProvider,
            );
            final ticket = rawTicket.copyWith(
              status: statusOverrides[rawTicket.ticketId] ?? rawTicket.status,
              assignedTo:
                  assigneeOverrides[rawTicket.ticketId] ?? rawTicket.assignedTo,
            );
            final agentsAsync = ref.watch(agentsListProvider);
            final customerAsync = ref.watch(
              customerProvider(ticket.customerId),
            );
            final customerCompanyName = customerAsync.maybeWhen(
              data: (customer) {
                if (customer == null) return null;
                final trimmed = customer.companyName.trim();
                return trimmed.isEmpty ? null : trimmed;
              },
              orElse: () => null,
            );

            final activitiesAsync = ref.watch(
              customerActivitiesProvider(ticket.customerId),
            );

            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Ticket Header Card
                  AppCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Text(
                                      ticket.ticketNumber != null ? '#${ticket.ticketNumber} · ${ticket.title}' : ticket.title,
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w600,
                                        color: context.adaptiveSlate900,
                                        height: 1.3,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  _buildStatusBadge(ticket.status),
                                ],
                              ),
                              const SizedBox(height: 12),
                              if ((ticket.screenshotUrl ?? '').isNotEmpty) ...[
                                _buildScreenshotSection(ticket.screenshotUrl!),
                                const SizedBox(height: 12),
                              ],
                              Row(
                                children: [
                                  // Created by
                                  Icon(
                                    LucideIcons.user,
                                    size: 14,
                                    color: context.adaptiveSlate400,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: agentsAsync.when(skipLoadingOnReload: true, skipLoadingOnRefresh: true, 
                                      data: (agents) {
                                        final idToName = <String, String>{};
                                        final usernameToName = <String, String>{};
                                        for (final a in agents) {
                                          final id = a['id'] as String?;
                                          final username = a['username'] as String?;
                                          final name =
                                              (a['full_name'] ?? a['username'] ?? id)
                                                  as String?;
                                          if (id != null && name != null) {
                                            idToName[id] = name;
                                          }
                                          if (username != null && name != null) {
                                            usernameToName[username] = name;
                                          }
                                        }

                                        final isSupportHeadCreator =
                                            idToName.containsKey(ticket.createdBy) ||
                                            usernameToName.containsKey(
                                              ticket.createdBy,
                                            );

                                        if (isSupportHeadCreator) {
                                          final createdByDisplay =
                                              idToName[ticket.createdBy] ??
                                              usernameToName[ticket.createdBy] ??
                                              ticket.createdBy;
                                          return Text(
                                            createdByDisplay,
                                            style: TextStyle(color: context.adaptiveSlate600, fontSize: 13),
                                            overflow: TextOverflow.ellipsis,
                                          );
                                        }

                                        // If not an agent, show Company Name
                                        return Text(
                                          customerCompanyName ?? ticket.createdBy,
                                          style: TextStyle(
                                            color: context.adaptiveSlate900,
                                            fontWeight: FontWeight.w500,
                                            fontSize: 13,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        );
                                      },
                                      loading: () => Text(
                                        ticket.createdBy,
                                        style: TextStyle(color: context.adaptiveSlate600, fontSize: 13),
                                      ),
                                      error: (_, __) => Text(
                                        ticket.createdBy,
                                        style: TextStyle(color: context.adaptiveSlate600, fontSize: 13),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  // Created time
                                  Icon(
                                    LucideIcons.clock,
                                    size: 14,
                                    color: context.adaptiveSlate400,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    ticket.createdAt != null
                                        ? timeago.format(ticket.createdAt!.toLocal())
                                        : 'Unknown',
                                    style: TextStyle(color: context.adaptiveSlate500, fontSize: 13),
                                  ),
                                ],
                              ),
                              if ((ticket.contactPhone ?? '').isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Icon(
                                      LucideIcons.phone,
                                      size: 14,
                                      color: context.adaptiveSlate400,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Caller:',
                                      style: TextStyle(
                                        color: context.adaptiveSlate500,
                                        fontSize: 13,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Flexible(
                                      child: SelectableText(
                                        ticket.contactPhone!,
                                        style: TextStyle(
                                          color: context.adaptiveSlate900,
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 8),
                              // Assignee row
                              agentsAsync.when(skipLoadingOnReload: true, skipLoadingOnRefresh: true, 
                                data: (agents) {
                                  final idToName = <String, String>{};
                                  for (final a in agents) {
                                    final id = a['id'] as String?;
                                    if (id == null) continue;
                                    idToName[id] =
                                        (a['full_name'] ?? a['username'] ?? id)
                                            as String;
                                  }

                                  final assigneeName =
                                      (ticket.assignedTo == null ||
                                          ticket.assignedTo!.isEmpty)
                                      ? 'Unassigned'
                                      : (idToName[ticket.assignedTo!] ??
                                            ticket.assignedTo!);

                                  return Row(
                                    children: [
                                      Icon(
                                        LucideIcons.userCheck,
                                        size: 14,
                                        color: context.adaptiveSlate400,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        'Assigned to: ',
                                        style: TextStyle(color: context.adaptiveSlate500, fontSize: 13),
                                      ),
                                      Text(
                                        assigneeName,
                                        style: TextStyle(
                                          color: context.adaptiveSlate700,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      if (canManageAssignment) ...[
                                        const SizedBox(width: 4),
                                        InkWell(
                                          onTap: _showAssignDialog,
                                          borderRadius: BorderRadius.circular(4),
                                          child: Padding(
                                            padding: const EdgeInsets.all(4),
                                            child: Text(
                                              assigneeName == 'Unassigned'
                                                  ? 'Assign'
                                                  : 'Change',
                                              style: TextStyle(
                                                color: AppColors.primary,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                      if (assigneeName == 'Unassigned') ...[
                                        const SizedBox(width: 12),
                                        ElevatedButton.icon(
                                          onPressed: () async {
                                            if (currentUser?.id == null) return;
                                            final success = await ref
                                                .read(ticketAssignerProvider.notifier)
                                                .assignTicket(
                                                  widget.ticketId,
                                                  currentUser!.id,
                                                  changeStatusToInProgress: true,
                                                );

                                            if (!mounted) return;

                                            ScaffoldMessenger.of(context).showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  success
                                                      ? 'Ticket claimed successfully'
                                                      : 'Failed to claim ticket',
                                                ),
                                                backgroundColor: success
                                                    ? AppColors.success
                                                    : AppColors.error,
                                              ),
                                            );
                                          },
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: AppColors.primary,
                                            foregroundColor: Colors.white,
                                            elevation: 0,
                                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
                                            minimumSize: const Size(0, 36),
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(8),
                                            ),
                                          ),
                                          icon: Icon(LucideIcons.hand, size: 16),
                                          label: Text(
                                            'Claim Ticket',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  );
                                },
                                loading: () => const SizedBox.shrink(),
                                error: (_, __) => const SizedBox.shrink(),
                              ),
                              
                              if ([
                                'BillRaised',
                                'BillProcessed',
                                'Resolved',
                                'Closed',
                              ].contains(ticket.status)) ...[
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: context.adaptiveSlate100,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: context.adaptiveSlate200),
                                  ),
                                  child: Text(
                                    'Bill Amount: ₹${ticket.billAmount ?? 0}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: context.adaptiveSlate700,
                                    ),
                                  ),
                                ),
                              ],

                              const SizedBox(height: 12),
                              Divider(height: 1),
                              const SizedBox(height: 12),
                              
                              // Description
                              if ((ticket.description ?? '').trim().isEmpty)
                                Text(
                                  'No description provided',
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: context.adaptiveSlate500,
                                    fontStyle: FontStyle.italic,
                                  ),
                                )
                              else
                                MarkdownBody(
                                  data: ticket.description!,
                                  styleSheet:
                                      MarkdownStyleSheet.fromTheme(
                                        Theme.of(context),
                                      ).copyWith(
                                        p: TextStyle(
                                          fontSize: 14,
                                          height: 1.5,
                                          color: context.adaptiveSlate700,
                                        ),
                                      ),
                                ),
                              
                              const SizedBox(height: 16),
                              
                              // Tags row
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  _buildInfoChip(
                                    icon: LucideIcons.flag,
                                    label: 'Priority',
                                    value: ticket.priority ?? 'Normal',
                                    color: _getPriorityColor(ticket.priority),
                                    compact: true,
                                  ),
                                  if (ticket.category != null)
                                    _buildInfoChip(
                                      icon: LucideIcons.tag,
                                      label: 'Category',
                                      value: ticket.category!,
                                      color: AppColors.info,
                                      compact: true,
                                    ),
                                  const SizedBox(width: 12),
                                  if (advancedSettings != null)
                                    _buildInfoChip(
                                      icon: LucideIcons.clock,
                                      label: 'Response time',
                                      value: _formatResponseTimeTarget(
                                        advancedSettings.slaMinutesForPriority(
                                          ticket.priority,
                                        ),
                                      ),
                                      color: context.adaptiveSlate500,
                                      compact: true,
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  if ((ticket.assignedTo == null ||
                          ticket.assignedTo!.isEmpty) &&
                      (currentUser?.isSupport == true ||
                          currentUser?.isHR == true ||
                          currentUser?.isProjectCoordinator == true ||
                          currentUser?.isSupportHead == true ||
                          currentUser?.isAgent == true))
                    AppButton(
                      label: 'Claim Ticket',
                      icon: LucideIcons.userCheck,
                      onPressed: () => _claimTicket(ticket),
                    ),
                  if (ticket.assignedTo == currentUser?.id &&
                      ![
                        'BillRaised',
                        'BillProcessed',
                        'Closed',
                        'Resolved',
                      ].contains(ticket.status))
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        // Resolve Actions
                        AppButton.secondary(
                          label: 'Resolve',
                          icon: LucideIcons.check,
                          onPressed: () async {
                            final confirmed = await showDialog<bool>(
                              context: context,
                              builder: (dialogContext) => AlertDialog(
                                title: Text('Resolve Ticket'),
                                content: Text(
                                  'Are you sure you want to resolve this ticket? This will mark it as completed.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dialogContext, false),
                                    child: Text('Cancel'),
                                  ),
                                  ElevatedButton(
                                    onPressed: () =>
                                        Navigator.pop(dialogContext, true),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.success,
                                    ),
                                    child: Text('Resolve'),
                                  ),
                                ],
                              ),
                            );

                            if (confirmed == true) {
                              _updateStatus('Resolved');
                            }
                          },
                        ),
                        const SizedBox(width: 12),
                        AppButton(
                          label: 'Resolve & Raise Bill',
                          icon: LucideIcons.fileCheck,
                          onPressed: () async {
                            await showDialog<bool>(
                              context: context,
                              builder: (context) => ResolveBillDialog(
                                ticketId: ticket.ticketId,
                                onResolve: (ticketId, amount) async {
                                  return ref
                                      .read(
                                        ticketStatusUpdaterProvider.notifier,
                                      )
                                      .resolveAndBill(ticketId, amount);
                                },
                              ),
                            );

                            if (!mounted) return;
                          },
                        ),
                        // Sub-statuses: available while ticket is In Progress
                        _SubStatusButton(
                          label: 'Paused',
                          icon: LucideIcons.pauseCircle,
                          color: const Color(0xFFD97706),
                          active: ticket.status == 'Paused',
                          onTap: () async {
                            final newStatus =
                                ticket.status == 'Paused' ? 'In Progress' : 'Paused';
                            final error = await ref
                                .read(ticketStatusUpdaterProvider.notifier)
                                .updateStatus(ticket.ticketId, newStatus);
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(error == null
                                    ? (newStatus == 'Paused'
                                        ? 'Ticket paused'
                                        : 'Ticket resumed')
                                    : 'Failed: $error'),
                                backgroundColor: error == null
                                    ? AppColors.success
                                    : AppColors.error,
                              ),
                            );
                          },
                        ),
                        _SubStatusButton(
                          label: 'Call Back',
                          icon: LucideIcons.phoneCall,
                          color: const Color(0xFFEA580C),
                          active: ticket.status == 'CallBack',
                          onTap: () async {
                            final newStatus =
                                ticket.status == 'CallBack' ? 'In Progress' : 'CallBack';
                            final error = await ref
                                .read(ticketStatusUpdaterProvider.notifier)
                                .updateStatus(ticket.ticketId, newStatus);
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(error == null
                                    ? (newStatus == 'CallBack'
                                        ? 'Marked as Call Back'
                                        : 'Resumed from Call Back')
                                    : 'Failed: $error'),
                                backgroundColor: error == null
                                    ? AppColors.success
                                    : AppColors.error,
                              ),
                            );
                          },
                        ),
                        _SubStatusButton(
                          label: "Won't Pay",
                          icon: LucideIcons.banknote,
                          color: const Color(0xFFEA580C),
                          active: ticket.status == 'WontPay',
                          onTap: () async {
                            final newStatus =
                                ticket.status == 'WontPay' ? 'In Progress' : 'WontPay';
                            final error = await ref
                                .read(ticketStatusUpdaterProvider.notifier)
                                .updateStatus(ticket.ticketId, newStatus);
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(error == null
                                    ? (newStatus == 'WontPay'
                                        ? "Marked as Won't Pay"
                                        : "Cleared Won't Pay")
                                    : 'Failed: $error'),
                                backgroundColor: error == null
                                    ? AppColors.success
                                    : AppColors.error,
                              ),
                            );
                          },
                        ),
                        _SubStatusButton(
                          label: "Call Not Attended",
                          icon: LucideIcons.phoneOff,
                          color: const Color(0xFFEA580C),
                          active: ticket.status == 'CallNotAttended',
                          onTap: () async {
                            final newStatus =
                                ticket.status == 'CallNotAttended' ? 'In Progress' : 'CallNotAttended';
                            final error = await ref
                                .read(ticketStatusUpdaterProvider.notifier)
                                .updateStatus(ticket.ticketId, newStatus);
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(error == null
                                    ? (newStatus == 'CallNotAttended'
                                        ? "Marked as Call Not Attended"
                                        : "Cleared Call Not Attended")
                                    : 'Failed: $error'),
                                backgroundColor: error == null
                                    ? AppColors.success
                                    : AppColors.error,
                              ),
                            );
                          },
                        ),
                      ],
                    ),

                  const SizedBox(height: 24),

                  // Charge History
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'In-Charge History',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 12),
                        ref
                            .watch(
                              ticketAssignmentHistoryProvider(ticket.ticketId),
                            )
                            .when(
                              data: (events) {
                                final agentsAsync = ref.watch(
                                  agentsListProvider,
                                );

                                return agentsAsync.when(skipLoadingOnReload: true, skipLoadingOnRefresh: true, 
                                  data: (agents) {
                                    final agentNames = <String, String>{};
                                    final usernameToName = <String, String>{};
                                    for (final a in agents) {
                                      final id = a['id'] as String?;
                                      final username = a['username'] as String?;
                                      final name =
                                          (a['full_name'] ??
                                                  a['username'] ??
                                                  id)
                                              as String?;
                                      if (id == null) continue;
                                      agentNames[id] = name ?? id;
                                      if (username != null && name != null) {
                                        usernameToName[username] = name;
                                      }
                                    }

                                    String resolveDisplayName(String value) {
                                      return agentNames[value] ??
                                          usernameToName[value] ??
                                          (value == ticket.createdBy &&
                                                  customerCompanyName != null
                                              ? customerCompanyName
                                              : value);
                                    }

                                    final currentHandlerName =
                                        (ticket.assignedTo == null ||
                                            ticket.assignedTo!.isEmpty)
                                        ? null
                                        : resolveDisplayName(
                                            ticket.assignedTo!,
                                          );

                                    final headerRows = <Widget>[
                                      Row(
                                        children: [
                                          Icon(
                                            LucideIcons.user,
                                            size: 13,
                                            color: context.adaptiveSlate600,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              'Ticket raised by: ${resolveDisplayName(ticket.createdBy)}',
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: context.adaptiveSlate700,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      ref
                                          .watch(
                                            ticketFirstAssignedToProvider(
                                              ticket.ticketId,
                                            ),
                                          )
                                          .when(
                                            data: (firstAssignedId) {
                                              if (firstAssignedId == null ||
                                                  firstAssignedId.isEmpty) {
                                                return const SizedBox.shrink();
                                              }
                                              return Row(
                                                children: [
                                                  Icon(
                                                    LucideIcons.userCheck,
                                                    size: 13,
                                                    color: context.adaptiveSlate600,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      'First assigned to: ${resolveDisplayName(firstAssignedId)}',
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        color:
                                                            context.adaptiveSlate700,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              );
                                            },
                                            loading: () =>
                                                const SizedBox.shrink(),
                                            error: (_, __) =>
                                                const SizedBox.shrink(),
                                          ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          Icon(
                                            LucideIcons.userCheck,
                                            size: 13,
                                            color: context.adaptiveSlate600,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              'Handled by now: ${currentHandlerName ?? 'Unassigned'}',
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: context.adaptiveSlate700,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ];

                                    if (events.isEmpty) {
                                      return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [...headerRows],
                                      );
                                    }

                                    final sortedEvents =
                                        List<Map<String, dynamic>>.from(events);
                                    sortedEvents.sort((a, b) {
                                      DateTime? parse(dynamic v) {
                                        if (v is DateTime) return v;
                                        if (v is String) {
                                          return DateTime.tryParse(v);
                                        }
                                        return null;
                                      }

                                      final atA = parse(a['assigned_at']);
                                      final atB = parse(b['assigned_at']);
                                      if (atA == null && atB == null) return 0;
                                      if (atA == null) return -1;
                                      if (atB == null) return 1;
                                      return atA.compareTo(atB);
                                    });

                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        ...headerRows,
                                        const SizedBox(height: 12),
                                        Divider(height: 1),
                                        const SizedBox(height: 12),
                                        ...sortedEvents.map((e) {
                                          DateTime? parse(dynamic v) {
                                            if (v is DateTime) return v;
                                            if (v is String) {
                                              return DateTime.tryParse(v);
                                            }
                                            return null;
                                          }

                                          final fromId = e['from'] as String?;
                                          final toId = e['to'] as String?;
                                          final assignedById =
                                              e['assigned_by'] as String?;
                                          // unused note variable removed

                                          final completed =
                                              (e['completed'] as bool?) == true;
                                          final assignedAt = parse(
                                            e['assigned_at'],
                                          );
                                          final completedAt = parse(
                                            e['completed_at'],
                                          );

                                          // unused names removed

                                          final timeLabel = completed
                                              ? (completedAt == null
                                                    ? null
                                                    : 'Completed ${timeago.format(completedAt.toLocal())}')
                                              : (assignedAt == null
                                                    ? null
                                                    : timeago.format(
                                                        assignedAt.toLocal(),
                                                      ));

                                          return Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 8,
                                            ),
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 8,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: context.adaptiveSlate50,
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Row(
                                                    children: [
                                                      Expanded(
                                                        child: Wrap(
                                                          crossAxisAlignment:
                                                              WrapCrossAlignment
                                                                  .center,
                                                          children: [
                                                            Text(
                                                              resolveDisplayName(
                                                                fromId ?? 'Unknown',
                                                              ),
                                                              style:
                                                                  TextStyle(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w500,
                                                                fontSize: 13,
                                                                color: AppColors
                                                                    .slate700,
                                                              ),
                                                            ),
                                                            const Padding(
                                                              padding:
                                                                  EdgeInsets
                                                                      .symmetric(
                                                                horizontal: 6,
                                                              ),
                                                              child: Icon(
                                                                LucideIcons
                                                                    .arrowRight,
                                                                size: 12,
                                                                color: AppColors
                                                                    .slate400,
                                                              ),
                                                            ),
                                                            Text(
                                                              resolveDisplayName(
                                                                toId ?? 'Unknown',
                                                              ),
                                                              style:
                                                                  TextStyle(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w500,
                                                                fontSize: 13,
                                                                color: AppColors
                                                                    .slate700,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                      if (timeLabel != null)
                                                        Text(
                                                          timeLabel,
                                                          style:
                                                              TextStyle(
                                                            fontSize: 11,
                                                            color: AppColors
                                                                .slate500,
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    'By ${resolveDisplayName(assignedById ?? 'Unknown')}',
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      color: context.adaptiveSlate500,
                                                      fontStyle:
                                                          FontStyle.italic,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          );
                                        }),
                                      ],
                                    );
                                  },
                                  loading: () => const SizedBox.shrink(),
                                  error: (_, __) => const SizedBox.shrink(),
                                );
                              },
                              loading: () => const SizedBox.shrink(),
                              error: (_, __) => const SizedBox.shrink(),
                            ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Customer Info
                  if (customerAsync.hasValue && customerAsync.value != null)
                    CustomerInfoCard(
                      customer: customerAsync.value!,
                    ),

                  const SizedBox(height: 16),

                  // Customer Activity
                  if (activitiesAsync.hasValue)
                    AppCard(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Recent Activity',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: context.adaptiveSlate900,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (activitiesAsync.value!.isEmpty)
                            Text(
                              'No recent activity',
                              style: TextStyle(
                                color: context.adaptiveSlate500,
                                fontSize: 13,
                              ),
                            )
                          else
                            Column(
                              children: activitiesAsync.value!.take(3).map((a) {
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: AppColors.primary,
                                          borderRadius:
                                              BorderRadius.circular(3),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              a.subject,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: context.adaptiveSlate900,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${a.type} · ${timeago.format(a.occurredAt.toLocal())}',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: context.adaptiveSlate600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 24),

                  // Override Resolve Button (Support Head only, feature-flagged)
                  if (enableSupportHeadForceResolve &&
                      currentUser?.isSupportHead == true &&
                      ticket.status != 'BillRaised' &&
                      ticket.status != 'BillProcessed')
                    AppButton(
                      label: 'Force Resolve & Send to Billing',
                      icon: LucideIcons.zap,
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);

                        // Show confirmation dialog
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (dialogContext) => AlertDialog(
                            title: Text('Override Resolve'),
                            content: Text(
                              'This will bypass the normal workflow and send the ticket directly to billing. Are you sure?',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, false),
                                child: Text('Cancel'),
                              ),
                              ElevatedButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, true),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.warning,
                                ),
                                child: Text('Force Resolve'),
                              ),
                            ],
                          ),
                        );

                        if (confirmed != true || !mounted) return;

                        final error = await ref
                            .read(ticketStatusUpdaterProvider.notifier)
                            .updateStatus(ticket.ticketId, 'BillRaised');

                        if (!mounted) return;

                        final success = error == null;

                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(
                              success
                                  ? 'Ticket sent to billing'
                                  : 'Failed to update status: $error',
                            ),
                            backgroundColor: success
                                ? AppColors.success
                                : AppColors.error,
                          ),
                        );
                      },
                    ),
                  const SizedBox(height: 24),

                  // Remarks Section
                  TicketRemarksSection(
                    ticketId: ticket.ticketId,
                    currentStage: ticket.status,
                  ),
                  const SizedBox(height: 32),

                  // Comments Section
                  SizedBox(
                    height: 600,
                    child: CommentsSection(
                      ticketId: ticket.ticketId,
                      currentUserName:
                          ref.watch(authProvider)?.username ?? 'Unknown',
                    ),
                  ),
                ],
              ),
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, _) => Center(
            child: Text(
              'Error: $err',
              style: TextStyle(color: AppColors.error),
            ),
          ),
        ),
      ),
    );
  }

  String _formatResponseTimeTarget(int minutes) {
    if (minutes < 60) return '$minutes min';
    if (minutes < 1440) {
      final hours = minutes ~/ 60;
      final mins = minutes % 60;
      if (mins == 0) return '${hours}h';
      return '${hours}h ${mins}m';
    }
    final days = minutes ~/ 1440;
    final remainingMinutes = minutes % 1440;
    if (remainingMinutes == 0) return '${days}d';
    final hours = remainingMinutes ~/ 60;
    if (hours == 0) return '${days}d';
    return '${days}d ${hours}h';
  }

  Widget _buildStatusBadge(String status) {
    StatusVariant variant;
    if (status.contains('New') || status.contains('Open')) {
      variant = StatusVariant.info;
    } else if (status.contains('Progress')) {
      variant = StatusVariant.warning;
    } else if (status == 'Paused') {
      variant = StatusVariant.warning;
    } else if (status == 'CallBack') {
      variant = StatusVariant.warning;
    } else if (status == 'WontPay' || status == 'CallNotAttended') {
      variant = StatusVariant.warning;
    } else if (status.contains('Resolved')) {
      variant = StatusVariant.success;
    } else {
      variant = StatusVariant.neutral;
    }
    final label = status == 'CallBack' ? 'Call Back' : status == 'WontPay' ? "Won't Pay" : status == 'CallNotAttended' ? "Call Not Attended" : status;
    return StatusBadge(label: label, variant: variant);
  }

  Widget _buildInfoChip({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
    bool compact = false,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 12,
        vertical: compact ? 4 : 8,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 12 : 16, color: color),
          SizedBox(width: compact ? 4 : 6),
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              color: context.adaptiveSlate600,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Color _getPriorityColor(String? priority) {
    if (priority == null) return context.adaptiveSlate400;
    switch (priority.toLowerCase()) {
      case 'urgent':
        return AppColors.error;
      case 'high':
        return AppColors.warning;
      case 'medium':
        return AppColors.info;
      case 'low':
        return AppColors.success;
      default:
        return context.adaptiveSlate400;
    }
  }

  Widget _buildScreenshotSection(String url) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Customer Screenshot',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            color: context.adaptiveSlate900,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 280),
          decoration: BoxDecoration(
            color: context.adaptiveCard,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: context.adaptiveSlate200),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.network(
              url,
              fit: BoxFit.contain,
              loadingBuilder: (context, child, progress) {
                if (progress == null) return child;
                return SizedBox(
                  height: 180,
                  child: Center(
                    child: CircularProgressIndicator(
                      value: progress.expectedTotalBytes != null
                          ? progress.cumulativeBytesLoaded /
                                progress.expectedTotalBytes!
                          : null,
                    ),
                  ),
                );
              },
              errorBuilder: (_, __, ___) => Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Unable to load screenshot',
                  style: TextStyle(color: AppColors.error, fontSize: 13),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: InkWell(
            onTap: () => _openScreenshot(url),
            borderRadius: BorderRadius.circular(4),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.externalLink,
                    size: 14,
                    color: AppColors.primary,
                  ),
                  SizedBox(width: 6),
                  Text(
                    'Open full size',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showShareTicketDialog(Ticket ticket) async {
    final currentUser = ref.read(authProvider);
    if (currentUser == null) return;

    final customer = ref.read(customerProvider(ticket.customerId)).asData?.value;
    final customerName = customer?.companyName ?? 'Customer';

    final agents = (ref.read(agentsListProvider).asData?.value ?? [])
        .where((a) => a['id']?.toString() != currentUser.id)
        .toList();
    final customChannels =
        ref.read(customChannelsProvider).asData?.value ?? [];

    String targetType = 'support-chat'; // support-chat | all-aroundtally | custom | dm
    String? selectedChannelId =
        customChannels.isNotEmpty ? customChannels.first.id : null;
    String? selectedAgentId =
        agents.isNotEmpty ? agents.first['id']?.toString() : null;
    final noteCtrl = TextEditingController();
    bool sending = false;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          return AlertDialog(
            backgroundColor: context.adaptiveCard,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            title: Row(
              children: [
                const Icon(LucideIcons.send, size: 18, color: AppColors.primary),
                const SizedBox(width: 8),
                Text(
                  'Share Ticket to Chat',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: context.adaptiveSlate900,
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.2),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Company: $customerName',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: context.adaptiveSlate900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Issue: ${ticket.title}',
                            style: TextStyle(
                              fontSize: 12,
                              color: context.adaptiveSlate600,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Destination',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: context.adaptiveSlate700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('#support-chat'),
                          selected: targetType == 'support-chat',
                          onSelected: (_) =>
                              setDialogState(() => targetType = 'support-chat'),
                        ),
                        ChoiceChip(
                          label: const Text('#all-aroundtally'),
                          selected: targetType == 'all-aroundtally',
                          onSelected: (_) => setDialogState(
                              () => targetType = 'all-aroundtally'),
                        ),
                        if (customChannels.isNotEmpty)
                          ChoiceChip(
                            label: const Text('Custom Channel'),
                            selected: targetType == 'custom',
                            onSelected: (_) =>
                                setDialogState(() => targetType = 'custom'),
                          ),
                        if (agents.isNotEmpty)
                          ChoiceChip(
                            label: const Text('Direct Message'),
                            selected: targetType == 'dm',
                            onSelected: (_) =>
                                setDialogState(() => targetType = 'dm'),
                          ),
                      ],
                    ),
                    if (targetType == 'custom' && customChannels.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedChannelId,
                        decoration: const InputDecoration(
                          labelText: 'Select Channel',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: customChannels
                            .map((ch) => DropdownMenuItem(
                                  value: ch.id,
                                  child: Text('#${ch.name}'),
                                ))
                            .toList(),
                        onChanged: (v) =>
                            setDialogState(() => selectedChannelId = v),
                      ),
                    ],
                    if (targetType == 'dm' && agents.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedAgentId,
                        decoration: const InputDecoration(
                          labelText: 'Select Agent',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: agents
                            .map((a) => DropdownMenuItem(
                                  value: a['id'].toString(),
                                  child: Text(
                                    a['full_name']?.toString() ?? 'Unknown',
                                  ),
                                ))
                            .toList(),
                        onChanged: (v) =>
                            setDialogState(() => selectedAgentId = v),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: noteCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Optional note',
                        hintText: 'Add a quick message for context...',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed:
                    sending ? null : () => Navigator.of(dialogCtx).pop(),
                child: const Text('Cancel'),
              ),
              ElevatedButton.icon(
                onPressed: sending
                    ? null
                    : () async {
                        setDialogState(() => sending = true);
                        try {
                          final note = noteCtrl.text.trim();
                          final cardText =
                              'Company: $customerName\nIssue: ${ticket.title}\nTicketID: ${ticket.ticketId}';
                          final content =
                              note.isEmpty ? cardText : '$note\n\n$cardText';

                          final String channel;
                          String? receiverId;
                          String targetRoute;
                          if (targetType == 'all-aroundtally') {
                            channel = kAllAroundTallyChannel;
                            targetRoute = '/channel/all-aroundtally';
                          } else if (targetType == 'custom' &&
                              selectedChannelId != null) {
                            channel = selectedChannelId!;
                            targetRoute = '/c/$selectedChannelId';
                          } else if (targetType == 'dm' &&
                              selectedAgentId != null) {
                            channel = 'dm';
                            receiverId = selectedAgentId;
                            targetRoute = '/chat/dm/$selectedAgentId';
                          } else {
                            channel = 'support-chat';
                            targetRoute = '/chat';
                          }

                          final msgId = const Uuid().v4();
                          await ref.read(chatRepositoryProvider).sendMessage(
                                id: msgId,
                                senderId: currentUser.id,
                                senderName: currentUser.fullName,
                                senderRole: currentUser.role,
                                senderAvatarUrl: currentUser.avatarUrl,
                                receiverId: receiverId,
                                content: content,
                                channel: channel,
                              );

                          if (channel == 'dm' && receiverId != null) {
                            ref
                                .read(dmConversationsProvider.notifier)
                                .onOptimisticMessageSent(
                                  ChatMessage(
                                    id: msgId,
                                    senderId: currentUser.id,
                                    receiverId: receiverId,
                                    senderName: currentUser.fullName,
                                    senderRole: currentUser.role,
                                    senderAvatarUrl: currentUser.avatarUrl,
                                    content: content,
                                    createdAt: DateTime.now().toUtc(),
                                    channel: 'dm',
                                  ),
                                );
                          }

                          if (dialogCtx.mounted) {
                            Navigator.of(dialogCtx).pop();
                          }
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: const Text('Ticket shared to chat'),
                                action: SnackBarAction(
                                  label: 'Open Chat',
                                  onPressed: () {
                                    if (mounted) context.go(targetRoute);
                                  },
                                ),
                              ),
                            );
                          }
                        } catch (e) {
                          setDialogState(() => sending = false);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  friendlyErrorMessage(
                                    e,
                                    fallback: 'Could not share ticket. Please try again.',
                                  ),
                                ),
                                backgroundColor: AppColors.error,
                              ),
                            );
                          }
                        }
                      },
                icon: sending
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(LucideIcons.send, size: 15),
                label: const Text('Send Ticket Card'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          );
        },
      ),
    );
    Future.delayed(const Duration(milliseconds: 300), noteCtrl.dispose);
  }
}








/// A toggleable sub-status pill button shown alongside Resolve actions.
/// Tapping it sets the given status; tapping again while active reverts to
/// 'In Progress'.
class _SubStatusButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool active;
  final VoidCallback onTap;

  const _SubStatusButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: active ? color.withValues(alpha: 0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? color : color.withValues(alpha: 0.45),
            width: active ? 1.8 : 1.2,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: color,
              ),
            ),
            if (active) ...[
              const SizedBox(width: 5),
              Icon(Icons.check_circle_rounded, size: 14, color: color),
            ],
          ],
        ),
      ),
    );
  }
}
