import 'aroundai_project_status_screen.dart';
import '../widgets/edit_message_dialog.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'package:url_launcher/url_launcher.dart' as url_launcher;
import 'package:flutter_linkify/flutter_linkify.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:intl/intl.dart';
import 'dart:ui';

import '../../../../core/design_system/design_system.dart';
import '../../../tickets/presentation/providers/ticket_provider.dart';
import '../../../tickets/domain/entities/ticket.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../developer_crm/presentation/dev_crm_provider_scope.dart';
import '../../../developer_crm/presentation/pages/task_edit_screen.dart';
import '../../../developer_crm/core/enums.dart';
import '../../../deals/presentation/widgets/deal_register_viewer.dart';
import '../providers/chat_provider.dart';
import '../providers/custom_channel_provider.dart';
import '../../domain/entities/chat_message.dart';
import '../../domain/entities/custom_channel.dart';
import '../../data/repositories/custom_channel_repository.dart';
import '../widgets/shared_media_view.dart';
import '../widgets/markdown_text_editing_controller.dart';
import '../widgets/add_members_page.dart';
import '../widgets/chat_voice_recorder.dart';
import '../widgets/forward_message_dialog.dart';
import '../widgets/chat_attachment_renderer.dart';
import '../widgets/chat_drop_overlay.dart';
import '../../../../core/services/chat_drag_drop_paste_helper.dart';
import '../../../../core/services/zoho_launcher.dart';
import '../../../../core/utils/storage_utils.dart';
import '../../../../core/services/google_drive/google_drive_chat_service.dart';
import '../../../../features/calls/domain/models/call_history_item.dart';
import '../../../../features/calls/presentation/providers/call_history_provider.dart';

final devTasksMapStreamProvider = StreamProvider<Map<int, Map<String, dynamic>>>((ref) {
  final supabase = Supabase.instance.client;
  final controller = StreamController<Map<int, Map<String, dynamic>>>.broadcast();

  Future<void> fetch() async {
    try {
      final data = await supabase
          .schema('aroundtally')
          .from('tasks')
          .select('id, status, description, client_id, priority');
      final map = <int, Map<String, dynamic>>{};
      for (final row in (data as List)) {
        final id = row['id'];
        if (id is int) {
          map[id] = Map<String, dynamic>.from(row);
        } else if (id != null) {
          final parsed = int.tryParse(id.toString());
          if (parsed != null) map[parsed] = Map<String, dynamic>.from(row);
        }
      }
      if (!controller.isClosed) controller.add(map);
    } catch (e) {
      if (!controller.isClosed) controller.addError(e);
    }
  }

  fetch();

  final channel = supabase
      .channel('realtime_aroundtally_tasks_chat')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'aroundtally',
        table: 'tasks',
        callback: (_) => fetch(),
      )
      .subscribe();

  controller.onCancel = () => supabase.removeChannel(channel);
  return controller.stream;
});

final softwareDevPendingTasksProvider = StreamProvider<Map<String, List<Map<String, dynamic>>>>((ref) {
  final supabase = Supabase.instance.client;
  final controller = StreamController<Map<String, List<Map<String, dynamic>>>>.broadcast();

  Future<void> fetch() async {
    try {
      final data = await supabase
          .schema('aroundtally')
          .from('tasks')
          .select('''
            id, status, description, priority,
            clients (name),
            task_assignees (
              users (name)
            )
          ''')
          .neq('status', 'completed')
          .neq('status', 'cancelled');
          
      // Parse data and group by agent
      final grouped = <String, List<Map<String, dynamic>>>{};
      for (final row in (data as List)) {
        final taskAssignees = row['task_assignees'] as List?;
        if (taskAssignees == null || taskAssignees.isEmpty) {
          grouped.putIfAbsent('Unassigned', () => []).add(row);
        } else {
          for (final a in taskAssignees) {
            final users = a['users'];
            final name = (users != null && users['name'] != null) ? users['name'] : 'Unknown Agent';
            if (name != 'Anil') {
              grouped.putIfAbsent(name, () => []).add(row);
            }
          }
        }
      }
      if (!controller.isClosed) controller.add(grouped);
    } catch (e) {
      if (!controller.isClosed) controller.addError(e);
    }
  }

  fetch();

  final channel = supabase
      .channel('realtime_aroundtally_software_dev_tasks')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'aroundtally',
        table: 'tasks',
        callback: (_) => fetch(),
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'aroundtally',
        table: 'task_assignees',
        callback: (_) => fetch(),
      )
      .subscribe();

  controller.onCancel = () => supabase.removeChannel(channel);
  return controller.stream;
});

IconData _getFileIcon(String? fileType) {
  if (fileType == null) return Icons.insert_drive_file;
  
  final type = fileType.toLowerCase();
  if (type == 'pdf') return Icons.picture_as_pdf;
  if (type == 'jpg' || type == 'jpeg' || type == 'png' || type == 'gif') return Icons.image;
  if (type == 'mp4' || type == 'mov' || type == 'avi') return Icons.videocam;
  if (type == 'mp3' || type == 'wav') return Icons.audio_file;
  if (type == 'doc' || type == 'docx') return Icons.description;
  if (type == 'xls' || type == 'xlsx') return Icons.table_chart;
  if (type == 'zip' || type == 'rar') return Icons.folder_zip;
  
  return Icons.insert_drive_file;
}

class CustomChannelChatPage extends ConsumerStatefulWidget {
  final String channelId;

  const CustomChannelChatPage({super.key, required this.channelId});

  @override
  ConsumerState<CustomChannelChatPage> createState() => _CustomChannelChatPageState();
}

class _CustomChannelChatPageState extends ConsumerState<CustomChannelChatPage> {
  final MarkdownTextEditingController _messageCtrl = MarkdownTextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final FocusNode _focusNode = FocusNode();

  bool _showScrollToBottom = false;
  String? _replyingTo;
  String? _replyToName;
  String? _replyToContent;
  int _dealRegisterTabIndex = 0; // 0 = Messages, 1 = By Agents, 2 = By Time

  // File attachment state
  List<PlatformFile> _selectedFiles = [];
  bool _isDragging = false;
  ChatDragDropPasteSubscription? _dragDropPasteSub;

  // Emoji / GIF picker state
  bool _showEmojiPicker = false;
  bool _showGifPicker = false;
  final List<Map<String, String>> _gifResults = [];
  bool _gifLoading = false;
  final _gifSearchCtrl = TextEditingController();

  // Mentions
  bool _showMentions = false;
  String _mentionQuery = '';
  int _mentionStartIndex = 0;

  bool _isRecordingVoice = false;
  bool _isTextEmpty = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(currentOpenChannelProvider.notifier).state = widget.channelId;
      }
    });
    _scrollCtrl.addListener(_onScroll);
    _focusNode.addListener(_onFocusChange);

    _messageCtrl.addListener(() {
      final text = _messageCtrl.text;
      final isEmpty = text.trim().isEmpty;
      if (isEmpty != _isTextEmpty) {
        setState(() => _isTextEmpty = isEmpty);
      }
      final selection = _messageCtrl.selection;
      
      if (!selection.isValid || selection.baseOffset == -1) return;

      final cursorPos = selection.baseOffset;
      final textBeforeCursor = text.substring(0, cursorPos);
      final lastAtSignIndex = textBeforeCursor.lastIndexOf('@');

      if (lastAtSignIndex != -1) {
        final textAfterAtSign = textBeforeCursor.substring(lastAtSignIndex + 1);
        if (!textAfterAtSign.contains(' ')) {
          setState(() {
            _showMentions = true;
            _mentionQuery = textAfterAtSign.toLowerCase();
            _mentionStartIndex = lastAtSignIndex;
          });
          return;
        }
      }
      
      if (_showMentions) {
        setState(() {
          _showMentions = false;
        });
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToBottom();
      ReadReceiptsTracker.preload();
      // Mark channel as read when first opening the page
      markCustomChannelAsRead(ref, widget.channelId);
    });

    _dragDropPasteSub = registerChatDragDropAndPaste(
      onFileReceived: (file) {
        if (!mounted) return;
        if (file != null) {
          setState(() {
            _selectedFiles.add(file);
          });
        }
        _focusNode.requestFocus();
      },
      onDragStateChanged: (isDragging) {
        if (!mounted) return;
        if (_isDragging != isDragging) {
          setState(() => _isDragging = isDragging);
        }
      },
    );
  }

  DateTime? _lastMarkedReadAt;

  void _markVisibleMessagesRead(List<ChatMessage> messages) {
    if (messages.isEmpty) return;

    final validMessages = messages.where((m) => !m.id.startsWith('temp_')).toList();
    if (validMessages.isEmpty) return;

    final newestMessageAt = validMessages.last.createdAt.toUtc();

    if (_lastMarkedReadAt != null && !newestMessageAt.isAfter(_lastMarkedReadAt!)) {
      return;
    }

    _lastMarkedReadAt = newestMessageAt;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      markCustomChannelAsRead(ref, widget.channelId, timestamp: newestMessageAt);
    });
  }

  @override
  void dispose() {
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final channelId = widget.channelId;
      Future.microtask(() {
        if (container.read(currentOpenChannelProvider) == channelId) {
          container.read(currentOpenChannelProvider.notifier).state = null;
        }
      });
    } catch (_) {}
    _dragDropPasteSub?.cancel();
    _messageCtrl.dispose();
    _scrollCtrl.dispose();
    _focusNode.dispose();
    _gifSearchCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final currentScroll = _scrollCtrl.position.pixels;
    final shouldShow = currentScroll > 100;
    if (shouldShow != _showScrollToBottom) {
      setState(() => _showScrollToBottom = shouldShow);
    }

    final maxScroll = _scrollCtrl.position.maxScrollExtent;
    if (maxScroll > 0 && currentScroll >= maxScroll - 200) {
      final notifier = ref.read(chatStreamProvider(widget.channelId).notifier);
      if (notifier.hasMore && !notifier.isLoadingMore) {
        notifier.loadMore();
      }
    }
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus) {
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted) _scrollToBottom();
      });
    }
  }

  void _scrollToBottom() {
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.animateTo(
        0.0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  void _setReply(ChatMessage message) {
    setState(() {
      _replyingTo = message.id;
      _replyToName = message.senderName;
      _replyToContent = message.content;
    });
    _focusNode.requestFocus();
  }

  void _cancelReply() {
    setState(() {
      _replyingTo = null;
      _replyToName = null;
      _replyToContent = null;
    });
  }

  // Hardcoded working GIFs from Giphy public CDN — verified working URLs
  static const _defaultGifs = [
    'https://media.giphy.com/media/ZqlvCTNHpqrio/giphy.gif',
    'https://media.giphy.com/media/du3J3cXyzhj75IOgvA/giphy.gif',
    'https://media.giphy.com/media/3oEjI6SIIHBdRxXI40/giphy.gif',
    'https://media.giphy.com/media/l0MYt5jPR6QX5pnqM/giphy.gif',
    'https://media.giphy.com/media/26ufdipQqU2lhNA4g/giphy.gif',
    'https://media.giphy.com/media/xT9IgG50Lg7rusyOqY/giphy.gif',
    'https://media.giphy.com/media/11sBLVxNs7v6WA/giphy.gif',
    'https://media.giphy.com/media/5GoVLqeAOo6PK/giphy.gif',
    'https://media.giphy.com/media/l3q2K5jinAlChoCLS/giphy.gif',
    'https://media.giphy.com/media/26BRuo6sLetdllPAQ/giphy.gif',
    'https://media.giphy.com/media/3oEdv9Y3FVGw5HKgGY/giphy.gif',
    'https://media.giphy.com/media/xT9IgDECMFdlRxetDO/giphy.gif',
  ];

  Future<void> _searchGifs(String query) async {
    if (query.trim().isEmpty || query == 'trending') {
      setState(() {
        _gifResults.clear();
        _gifResults.addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
        _gifLoading = false;
      });
      return;
    }
    setState(() => _gifLoading = true);
    try {
      final uri = Uri.parse(
        'https://tenor.googleapis.com/v2/search?q=${Uri.encodeComponent(query)}&key=AIzaSyAyimkuYQYF_FXVql9aozqBPHzMKADCQNQ&limit=12&media_filter=gif',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final results = (data['results'] as List).map<Map<String, String>>((r) {
          final url = r['media_formats']?['gif']?['url'] as String? ?? '';
          final preview = r['media_formats']?['tinygif']?['url'] as String? ?? url;
          return {'url': url, 'preview': preview};
        }).where((m) => m['url']!.isNotEmpty).toList();
        if (results.isNotEmpty) {
          setState(() {
            _gifResults.clear();
            _gifResults.addAll(results);
          });
          setState(() => _gifLoading = false);
          return;
        }
      }
    } catch (_) {}
    setState(() {
      _gifResults.clear();
      _gifResults.addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
      _gifLoading = false;
    });
  }

  Future<void> _sendGif(String gifUrl) async {
    final currentUser = ref.read(authProvider);
    if (currentUser == null) return;
    setState(() => _showGifPicker = false);
    final controller = ref.read(chatControllerProvider.notifier);
    await controller.sendMessage(
      senderId: currentUser.id,
      senderName: currentUser.fullName.isNotEmpty ? currentUser.fullName : currentUser.username,
      senderRole: currentUser.role,
      content: '',
      fileUrl: gifUrl,
      fileName: 'gif',
      fileType: 'gif',
      channel: widget.channelId,
    );
    _scrollToBottom();
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: true,
        withData: kIsWeb,
      );
      
      if (result != null && result.files.isNotEmpty) {
        final isDriveConnected = await GoogleDriveChatService.isConfigured();
        final maxAllowed = isDriveConnected ? kMaxDriveAttachmentSize : kMaxChatAttachmentSize;

        final validFiles = <PlatformFile>[];
        final oversizedNames = <String>[];

        for (final file in result.files) {
          if (file.size > maxAllowed) {
            oversizedNames.add('${file.name} (${formatChatFileSize(file.size)})');
          } else {
            validFiles.add(file);
          }
        }

        if (oversizedNames.isNotEmpty && mounted) {
          final helpText = isDriveConnected
              ? 'File(s) exceed maximum limit of 5 GB: ${oversizedNames.join(', ')}.'
              : 'File(s) exceed 50 MB limit: ${oversizedNames.join(', ')}. Connect Company Google Drive in Settings to enable large uploads.';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(helpText),
              backgroundColor: AppColors.error,
              duration: const Duration(seconds: 5),
            ),
          );
        }

        if (validFiles.isNotEmpty) {
          setState(() {
            _selectedFiles.addAll(validFiles);
          });
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to pick file: $e')),
        );
      }
    }
  }

  void _cancelFileSelection() {
    setState(() {
      _selectedFiles.clear();
    });
  }

  Color _userColor(String name) {
    final colors = [
      AppColors.primary,
      AppColors.success,
      AppColors.warning,
      AppColors.error,
      AppColors.info,
    ];
    return colors[name.hashCode % colors.length];
  }

  Widget _buildMentionsList() {
    final agentsAsync = ref.watch(agentsListProvider);
    final channelsAsync = ref.watch(customChannelsProvider);

    return agentsAsync.when(skipLoadingOnReload: true, skipLoadingOnRefresh: true, 
      data: (agents) {
        CustomChannel? channel;
        if (channelsAsync.hasValue) {
          try {
            channel = channelsAsync.value!.firstWhere((c) => c.id == widget.channelId);
          } catch (_) {}
        }

        if (channel == null) return const SizedBox.shrink();

        final memberIds = {
          ...channel.memberIds,
          if (channel.createdBy.isNotEmpty) channel.createdBy,
        };

        final channelAgents = agents.where((a) {
          final id = a['id']?.toString();
          return id != null && memberIds.contains(id);
        }).toList();

        final filteredAgents = channelAgents.where((a) {
          final name = (a['full_name'] ?? a['username'] ?? '').toString().toLowerCase();
          final role = (a['role'] ?? '').toString().toLowerCase();
          return name.contains(_mentionQuery) || role.contains(_mentionQuery);
        }).toList()
          ..sort((a, b) {
            final nameA = (a['full_name'] ?? a['username'] ?? '').toString().toLowerCase();
            final nameB = (b['full_name'] ?? b['username'] ?? '').toString().toLowerCase();
            return nameA.compareTo(nameB);
          });

        if (filteredAgents.isEmpty) return const SizedBox.shrink();

        return Container(
          constraints: const BoxConstraints(maxHeight: 200),
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.1),
                blurRadius: 4,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: ListView.builder(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            itemCount: filteredAgents.length,
            itemBuilder: (context, index) {
              final agent = filteredAgents[index];
              final name = (agent['full_name'] ?? agent['username'] ?? '').toString();
              return ListTile(
                dense: true,
                leading: CircleAvatar(
                  radius: 12,
                  backgroundColor: _userColor(name).withValues(alpha: 0.15),
                  child: Text(
                    name.isNotEmpty ? name[0].toUpperCase() : '?',
                    style: TextStyle(
                      fontSize: 10,
                      color: _userColor(name),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                title: Text(
                  name,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _userColor(name),
                  ),
                ),
                subtitle: Text(
                  (agent['role'] ?? '').toString(),
                  style: const TextStyle(fontSize: 11),
                ),
                onTap: () => _insertMention(name),
              );
            },
          ),
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }

  void _insertMention(String name) {
    final text = _messageCtrl.text;
    final newText = text.replaceRange(
      _mentionStartIndex,
      _messageCtrl.selection.baseOffset,
      '@$name ',
    );

    _messageCtrl.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(
        offset: _mentionStartIndex + name.length + 2,
      ),
    );

    setState(() {
      _showMentions = false;
    });

    _focusNode.requestFocus();
  }

  void _triggerMention() {
    final text = _messageCtrl.text;
    final selection = _messageCtrl.selection;
    
    int insertOffset = selection.baseOffset;
    if (insertOffset == -1) {
      insertOffset = text.length;
    }
    
    String prefix = '@';
    if (insertOffset > 0 && text[insertOffset - 1] != ' ') {
      prefix = ' @';
    }
    
    final newText = text.replaceRange(insertOffset, insertOffset, prefix);
    
    _messageCtrl.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: insertOffset + prefix.length),
    );
    
    setState(() {
      _showMentions = true;
      _mentionQuery = '';
      _mentionStartIndex = insertOffset + (prefix.length - 1);
    });
    
    _focusNode.requestFocus();
  }

  Future<void> _sendVoiceNote(String localPath, int durationSeconds) async {
    final currentUser = ref.read(authProvider);
    if (currentUser == null) return;

    final controller = ref.read(chatControllerProvider.notifier);
    
    await controller.sendVoiceMessage(
      senderId: currentUser.id,
      senderName: currentUser.fullName.isNotEmpty ? currentUser.fullName : currentUser.username,
      senderRole: currentUser.role,
      localAudioPath: localPath,
      durationSeconds: durationSeconds,
      channel: widget.channelId,
      replyToMessageId: _replyingTo,
      replyToSenderName: _replyToName,
      replyToContent: _replyToContent,
    );
    _scrollToBottom();
    _cancelReply();
  }

  Future<void> _sendMessage() async {
    final text = _messageCtrl.text.trim();
    if (text.isEmpty && _selectedFiles.isEmpty) return;

    final currentUser = ref.read(authProvider);
    if (currentUser == null) return;

    _messageCtrl.clear();
    _focusNode.requestFocus();

    final filesToSend = List<PlatformFile>.from(_selectedFiles);
    setState(() {
      _selectedFiles.clear();
    });

    final controller = ref.read(chatControllerProvider.notifier);

    if (filesToSend.isEmpty) {
      await controller.sendMessage(
        senderId: currentUser.id,
        senderName: currentUser.fullName.isNotEmpty ? currentUser.fullName : currentUser.username,
        senderRole: currentUser.role,
        content: text,
        replyToMessageId: _replyingTo,
        replyToSenderName: _replyToName,
        replyToContent: _replyToContent,
        channel: widget.channelId,
      );
    } else {
      await controller.sendFileMessages(
        senderId: currentUser.id,
        senderName: currentUser.fullName.isNotEmpty ? currentUser.fullName : currentUser.username,
        senderRole: currentUser.role,
        files: filesToSend,
        content: text,
        replyToMessageId: _replyingTo,
        replyToSenderName: _replyToName,
        replyToContent: _replyToContent,
        channel: widget.channelId,
      );
    }

    setState(() {
      _replyingTo = null;
      _replyToName = null;
      _replyToContent = null;
    });

    _scrollToBottom();
  }


  Future<void> _launchGroupCall(CustomChannel channel, {required bool video}) async {
    final agentsAsync = ref.read(agentsListProvider);
    final agents = agentsAsync.maybeWhen(
      data: (list) => list,
      orElse: () => <Map<String, dynamic>>[],
    );
    final currentUser = ref.read(authProvider);

    final List<String> teamsIds = [];
    final List<String> zohoIds = [];

    for (final memberId in channel.memberIds) {
      if (memberId == currentUser?.id) continue;
      final agentData = agents.firstWhere(
        (a) => a['id']?.toString() == memberId,
        orElse: () => <String, dynamic>{},
      );
      final teamsId = agentData['teams_user_id'] as String?;
      if (teamsId != null && teamsId.trim().isNotEmpty) teamsIds.add(teamsId.trim());
      final zohoId = agentData['zoho_mail_id'] as String?;
      if (zohoId != null && zohoId.trim().isNotEmpty) zohoIds.add(zohoId.trim());
    }

    if (zohoIds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('None of the channel members have a Zoho Cliq ID set.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    await _launchGroupZohoCall(channel, zohoIds, video: video);

    /* KEEPING FOR FUTURE REFERENCE:
    if (!mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose Call Platform'),
        content: const Text('How would you like to call this channel?'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.videocam_outlined),
            label: const Text('Microsoft Teams'),
            onPressed: () => Navigator.of(ctx).pop('teams'),
          ),
          TextButton.icon(
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('Zoho Cliq'),
            onPressed: () => Navigator.of(ctx).pop('zoho'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (choice == null) return;

    if (choice == 'teams') {
      if (teamsIds.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('None of the channel members have a Microsoft Teams ID set.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }
      await _launchGroupTeamsCall(teamsIds, video: video);
    } else {
      if (zohoIds.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('None of the channel members have a Zoho Cliq ID set.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }
      await _launchGroupZohoCall(zohoIds, video: video);
    }
    */
  }

  Future<void> _launchGroupTeamsCall(List<String> teamsIds, {required bool video}) async {
    final encoded = Uri.encodeComponent(teamsIds.join(','));
    final url = video
        ? 'https://teams.microsoft.com/l/call/0/0?users=$encoded&withVideo=true'
        : 'https://teams.microsoft.com/l/call/0/0?users=$encoded';
    final uri = Uri.parse(url);
    try {
      await url_launcher.launchUrl(uri, mode: url_launcher.LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open Microsoft Teams. Please make sure it is installed.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _launchGroupZohoCall(CustomChannel channel, List<String> zohoIds, {required bool video}) async {
    if (zohoIds.isEmpty) return;
    
    try {
      final currentUser = ref.read(authProvider);
      if (currentUser != null) {
        final repo = ref.read(callHistoryRepositoryProvider);
        
        final participants = channel.memberIds.toList();
        final receiverId = participants.firstWhere(
          (id) => id != currentUser.id,
          orElse: () => currentUser.id,
        );

        await repo.logCall(
          callerId: currentUser.id,
          receiverId: receiverId,
          type: video ? CallType.video : CallType.audio,
          direction: CallDirection.outgoing,
          participantIds: participants,
        );
      }
    } catch (e, st) {
      debugPrint('Failed to log call history: $e');
    }

    // Temporarily simply launch Zoho Cliq Home for group calls
    // until the Supabase Edge Function migration is completed.
    launchZohoCliqHome();
  }

  Future<void> _confirmAndDeleteChannel(
    BuildContext pageContext,
    BuildContext? dialogContext,
    CustomChannel channel,
  ) async {
    final currentUserId = ref.read(authProvider)?.id ?? '';
    if (currentUserId != channel.createdBy) {
      ScaffoldMessenger.of(pageContext).showSnackBar(
        const SnackBar(
          content: Text('Only the creator of this channel can delete it.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final confirm = await showDialog<bool>(
      context: dialogContext ?? pageContext,
      builder: (dlgCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Row(
          children: [
            Icon(LucideIcons.trash2, color: Colors.red, size: 22),
            SizedBox(width: 8),
            Text('Delete Channel'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Are you sure you want to permanently delete "#${channel.name}"?',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 10),
            const Text(
              'This will permanently delete this channel, its membership, and all message history for every member. This action cannot be undone.',
              style: TextStyle(color: AppColors.slate600, fontSize: 13, height: 1.4),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx, false),
            child: const Text('Cancel', style: TextStyle(color: AppColors.slate600)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dlgCtx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              elevation: 0,
            ),
            child: const Text('Delete Channel', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await ref.read(customChannelsProvider.notifier).deleteChannel(channel.id, currentUserId);
      ref.invalidate(customChannelsProvider);

      if (dialogContext != null && dialogContext.mounted && Navigator.canPop(dialogContext)) {
        Navigator.pop(dialogContext); // Close details dialog if open
      }

      if (pageContext.mounted) {
        pageContext.go('/chat'); // Navigate away to global chat
        ScaffoldMessenger.of(pageContext).showSnackBar(
          SnackBar(
            content: Text('Channel "#${channel.name}" was deleted successfully.'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (pageContext.mounted) {
        ScaffoldMessenger.of(pageContext).showSnackBar(
          SnackBar(
            content: Text('Failed to delete channel: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void _showChannelDetailsDialog(CustomChannel channel, List<ChatMessage>? messages) {
    final agentsAsync = ref.read(agentsListProvider);
    final agents = agentsAsync.maybeWhen(
      data: (list) => list,
      orElse: () => <Map<String, dynamic>>[],
    );

    final members = channel.memberIds.map((id) {
      final agent = agents.firstWhere(
        (a) => a['id']?.toString() == id,
        orElse: () => <String, dynamic>{},
      );
      final name = agent['full_name'] as String? ?? agent['username'] as String? ?? 'Unknown User';
      final role = agent['role'] as String? ?? '';
      return {'id': id, 'name': name, 'role': role};
    }).toList();

    final mediaMessages = messages?.where((m) => m.fileUrl != null && !m.isDeleted).toList() ?? [];

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) {
          return Scaffold(
            backgroundColor: const Color(0xFFF8FAFC),
            appBar: AppBar(
              backgroundColor: Colors.white,
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.arrow_back, color: AppColors.slate900),
                onPressed: () => Navigator.pop(context),
              ),
              title: const Text(
                'Channel Info',
                style: TextStyle(
                  color: AppColors.slate900,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            body: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header Section
                  Container(
                    color: Colors.white,
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
                    child: Column(
                      children: [
                        CircleAvatar(
                          radius: 50,
                          backgroundColor: AppColors.primary.withAlpha(26),
                          child: Icon(
                            channel.isPrivate ? LucideIcons.lock : LucideIcons.hash,
                            size: 40,
                            color: AppColors.primary,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          channel.name,
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                            color: AppColors.slate900,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Created on ${DateFormat('MMM d, yyyy').format(channel.createdAt.toLocal())}',
                          style: const TextStyle(
                            fontSize: 14,
                            color: AppColors.slate500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),

                  // Media Section
                  Container(
                    color: Colors.white,
                    child: ListTile(
                      title: const Text(
                        'Media, links, and docs',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.slate800,
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right, color: AppColors.slate500),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => Scaffold(
                              appBar: AppBar(
                                backgroundColor: Colors.white,
                                elevation: 1,
                                leading: IconButton(
                                  icon: const Icon(Icons.arrow_back, color: AppColors.slate900),
                                  onPressed: () => Navigator.pop(context),
                                ),
                                title: const Text(
                                  'Shared Media',
                                  style: TextStyle(
                                    color: AppColors.slate900,
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              body: SharedMediaView(
                                channelName: channel.name,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  
                  // Members Section
                  Container(
                    color: Colors.white,
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Header row: member count + Add Members button
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '${members.length} Members',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: AppColors.slate800,
                              ),
                            ),
                            TextButton.icon(
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.primary,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  side: const BorderSide(color: AppColors.primary),
                                ),
                              ),
                              icon: const Icon(Icons.person_add_outlined, size: 16),
                              label: const Text('Add Members', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                              onPressed: () async {
                                final existingIds = Set<String>.from(channel.memberIds);
                                final selected = await Navigator.push<Set<String>>(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => AddMembersPage(
                                      existingMemberIds: existingIds,
                                    ),
                                  ),
                                );
                                if (selected != null && selected.isNotEmpty) {
                                  try {
                                    await ref
                                        .read(customChannelRepositoryProvider)
                                        .addMembersToChannel(channel.id, selected.toList());
                                    ref.invalidate(customChannelsProvider);
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text('${selected.length} member${selected.length == 1 ? '' : 's'} added'),
                                          backgroundColor: Colors.green,
                                        ),
                                      );
                                      Navigator.pop(context); // close info page so it refreshes
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text('Failed to add members: $e'),
                                          backgroundColor: Colors.red,
                                        ),
                                      );
                                    }
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: members.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.border),
                          itemBuilder: (context, index) {
                            final member = members[index];
                            final memberId = member['id'] as String;
                            final memberName = member['name'] as String;
                            final memberRole = member['role'] as String;
                            final isCreator = memberId == channel.createdBy;
                            final currentUserId = ref.read(authProvider)?.id ?? '';
                            final isCurrentUserAdmin = ref.read(authProvider)?.isAdmin == true;
                            final canRemove = (isCurrentUserAdmin || currentUserId == channel.createdBy) && !isCreator;

                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: CircleAvatar(
                                backgroundColor: AppColors.primary.withAlpha(26),
                                child: Text(
                                  memberName[0].toUpperCase(),
                                  style: const TextStyle(
                                    color: AppColors.primary,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              title: Row(
                                children: [
                                  Text(
                                    memberName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w500,
                                      fontSize: 14,
                                    ),
                                  ),
                                  if (isCreator) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AppColors.primary.withAlpha(20),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Text(
                                        'Creator',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.primary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              subtitle: memberRole.isNotEmpty
                                  ? Text(
                                      memberRole,
                                      style: const TextStyle(fontSize: 12, color: AppColors.slate500),
                                    )
                                  : null,
                              trailing: canRemove
                                  ? IconButton(
                                      icon: const Icon(Icons.remove_circle_outline, color: Colors.redAccent, size: 20),
                                      tooltip: 'Remove member',
                                      onPressed: () async {
                                        final confirm = await showDialog<bool>(
                                          context: context,
                                          builder: (ctx) => AlertDialog(
                                            title: const Text('Remove Member'),
                                            content: Text('Remove $memberName from this channel?'),
                                            actions: [
                                              TextButton(
                                                onPressed: () => Navigator.pop(ctx, false),
                                                child: const Text('Cancel'),
                                              ),
                                              TextButton(
                                                onPressed: () => Navigator.pop(ctx, true),
                                                child: const Text('Remove', style: TextStyle(color: Colors.red)),
                                              ),
                                            ],
                                          ),
                                        );
                                        if (confirm == true) {
                                          try {
                                            await ref
                                                .read(customChannelRepositoryProvider)
                                                .removeMemberFromChannel(channel.id, memberId);
                                            ref.invalidate(customChannelsProvider);
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                SnackBar(
                                                  content: Text('$memberName removed'),
                                                  backgroundColor: Colors.orange,
                                                ),
                                              );
                                              Navigator.pop(context);
                                            }
                                          } catch (e) {
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                SnackBar(
                                                  content: Text('Failed to remove: $e'),
                                                  backgroundColor: Colors.red,
                                                ),
                                              );
                                            }
                                          }
                                        }
                                      },
                                    )
                                  : null,
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  // Leave or Delete Channel button
                  Builder(builder: (ctx) {
                    final currentUserId = ref.read(authProvider)?.id ?? '';
                    final isCreator = currentUserId.isNotEmpty && currentUserId == channel.createdBy;
                    if (isCreator) {
                      return Column(
                        children: [
                          const SizedBox(height: 8),
                          Container(
                            color: Colors.white,
                            width: double.infinity,
                            child: ListTile(
                              onTap: () => _confirmAndDeleteChannel(context, ctx, channel),
                              leading: const Icon(LucideIcons.trash2, color: Colors.red),
                              title: const Text(
                                'Delete Channel',
                                style: TextStyle(
                                  color: Colors.red,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 15,
                                ),
                              ),
                              subtitle: const Text(
                                'Permanently delete this channel and its messages for everyone',
                                style: TextStyle(
                                  color: AppColors.slate500,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 24),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        const SizedBox(height: 8),
                        Container(
                          color: Colors.white,
                          width: double.infinity,
                          child: ListTile(
                            onTap: () async {
                              final confirm = await showDialog<bool>(
                                context: ctx,
                                builder: (dlgCtx) => AlertDialog(
                                  title: const Text('Leave Channel'),
                                  content: Text(
                                    'Are you sure you want to leave "${channel.name}"? You will no longer receive messages from this channel.',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(dlgCtx, false),
                                      child: const Text('Cancel'),
                                    ),
                                    TextButton(
                                      onPressed: () => Navigator.pop(dlgCtx, true),
                                      child: const Text(
                                        'Leave',
                                        style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm == true) {
                                try {
                                  await ref
                                      .read(customChannelRepositoryProvider)
                                      .removeMemberFromChannel(channel.id, currentUserId);
                                  ref.invalidate(customChannelsProvider);
                                  if (ctx.mounted && Navigator.canPop(ctx)) {
                                    Navigator.pop(ctx); // close info page
                                  }
                                  if (context.mounted) {
                                    context.go('/chat'); // go to global chat
                                  }
                                } catch (e) {
                                  if (ctx.mounted) {
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      SnackBar(
                                        content: Text('Failed to leave channel: $e'),
                                        backgroundColor: Colors.red,
                                      ),
                                    );
                                  }
                                }
                              }
                            },
                            leading: const Icon(Icons.exit_to_app_rounded, color: Colors.red),
                            title: const Text(
                              'Leave Channel',
                              style: TextStyle(
                                color: Colors.red,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 24),
                      ],
                    );
                  }),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Listen to messages for THIS channel ID
    final messagesAsync = ref.watch(chatStreamProvider(widget.channelId));
    final currentUser = ref.watch(authProvider);
    final channelsAsync = ref.watch(customChannelsProvider);

    // Find channel metadata
    CustomChannel? channel;
    if (channelsAsync.hasValue) {
      try {
        channel = channelsAsync.value!.firstWhere((c) => c.id == widget.channelId);
      } catch (_) {}
    }

    ref.listen(chatStreamProvider(widget.channelId), (previous, next) {
      if (next is AsyncData<List<ChatMessage>> && next.value.isNotEmpty) {
        final previousCount = previous is AsyncData<List<ChatMessage>> ? previous.value.length : 0;
        final currentCount = next.value.length;
        final previousNewest = previous is AsyncData<List<ChatMessage>> && previous.value.isNotEmpty
            ? previous.value.last.id
            : null;
        final currentNewest = next.value.last.id;
        final isNearBottom = !_scrollCtrl.hasClients || _scrollCtrl.position.pixels < 150;

        if (previousNewest != currentNewest && isNearBottom) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scrollCtrl.hasClients) {
              _scrollCtrl.jumpTo(0.0);
            }
          });
        }
        // Mark channel as read whenever we receive new messages while viewing it
        _markVisibleMessagesRead(next.value);
      }
    });

    final isMobileLayout = MediaQuery.of(context).size.width < 700 || 
        (!kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS));
    final isDealRegisterChannel = channel != null &&
        channel.name.toLowerCase().contains('deal') &&
        channel.name.toLowerCase().contains('register');
    final useFullScreen = isDealRegisterChannel;

    final pageScaffold = Scaffold(
        backgroundColor: context.isDarkMode ? context.adaptiveBackground : const Color(0xFFF8FAFC),
        appBar: AppBar(
          leading: useFullScreen
              ? IconButton(
                  tooltip: 'Back',
                  icon: Icon(LucideIcons.arrowLeft, size: 18, color: context.adaptiveSlate900),
                  onPressed: () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go('/chat');
                    }
                  },
                )
              : null,
          title: InkWell(
            onTap: channel != null ? () => _showChannelDetailsDialog(channel!, messagesAsync.value) : null,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 2.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        channel?.isPrivate == true ? LucideIcons.lock : LucideIcons.hash,
                        size: isMobileLayout ? 15 : 18,
                        color: context.adaptiveSlate900,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          channel?.name ?? 'Loading...',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.adaptiveSlate900,
                            fontSize: isMobileLayout ? 14 : 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (channel != null)
                    Text(
                      channel.isPrivate ? 'Private Channel' : 'Public Channel',
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: TextStyle(
                        color: context.adaptiveSlate500,
                        fontSize: isMobileLayout ? 10 : 11,
                        fontWeight: FontWeight.normal,
                      ),
                    ),
                ],
              ),
            ),
          ),
          backgroundColor: context.isDarkMode ? context.adaptiveCard : Colors.white,
          elevation: 0,
          actions: [
            if (channel != null && !isDealRegisterChannel) ...[
              if (channel!.name.toLowerCase().contains('software') || 
                  channel!.name.toLowerCase().contains('development') ||
                  channel!.name.toLowerCase().contains('dev')) ...[
                Tooltip(
                  message: 'Project Tracker',
                  child: InkWell(
                    onTap: () => context.push('/developer-crm'),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                      padding: EdgeInsets.symmetric(
                        horizontal: isMobileLayout ? 8 : 12, 
                        vertical: 8
                      ),
                      decoration: BoxDecoration(
                        color: context.isDarkMode ? Colors.indigo.withAlpha(40) : AppColors.primary.withAlpha(25),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: context.isDarkMode ? Colors.indigo.withAlpha(80) : AppColors.primary.withAlpha(75)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.kanbanSquare, size: 16, color: context.isDarkMode ? Colors.indigo.shade200 : AppColors.primary),
                          if (!isMobileLayout) ...[
                            const SizedBox(width: 6),
                            Text(
                              'Project Tracker', 
                              style: TextStyle(
                                color: context.isDarkMode ? Colors.indigo.shade200 : AppColors.primary, 
                                fontWeight: FontWeight.w600, 
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              if (channel!.name.toLowerCase().contains('aroundai')) ...[
                Tooltip(
                  message: 'Project Status',
                  child: InkWell(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const AroundaiProjectStatusScreen()),
                      );
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                      padding: EdgeInsets.symmetric(
                        horizontal: isMobileLayout ? 8 : 12, 
                        vertical: 8
                      ),
                      decoration: BoxDecoration(
                        color: context.isDarkMode ? Colors.purple.withAlpha(40) : Colors.purple.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: context.isDarkMode ? Colors.purple.withAlpha(80) : Colors.purple.shade200),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.layoutList, size: 16, color: context.isDarkMode ? Colors.purple.shade200 : Colors.purple.shade700),
                          if (!isMobileLayout) ...[
                            const SizedBox(width: 6),
                            Text(
                              'Project Status', 
                              style: TextStyle(
                                color: context.isDarkMode ? Colors.purple.shade200 : Colors.purple.shade700, 
                                fontWeight: FontWeight.w600, 
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Tooltip(
                message: 'Manage Members',
                child: InkWell(
                  onTap: () => _showChannelDetailsDialog(channel!, messagesAsync.value),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.3)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(LucideIcons.users, size: 16, color: Color(0xFF10B981)),
                        SizedBox(width: 6),
                        Text(
                          'Members',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF10B981),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Tooltip(
                message: 'Group Audio Call',
                child: InkWell(
                  onTap: () => _launchGroupCall(channel!, video: false),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.green.shade200),
                    ),
                    child: Icon(LucideIcons.phone, size: 18, color: Colors.green.shade700),
                  ),
                ),
              ),
              Tooltip(
                message: 'Group Video Call',
                child: InkWell(
                  onTap: () => _launchGroupCall(channel!, video: true),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.green.shade200),
                    ),
                    child: Icon(LucideIcons.video, size: 18, color: Colors.green.shade700),
                  ),
                ),
              ),
              if (currentUser?.id != null && channel != null && currentUser!.id == channel.createdBy) ...[
                Tooltip(
                  message: 'Delete Channel',
                  child: InkWell(
                    onTap: () => _confirmAndDeleteChannel(context, null, channel!),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Icon(LucideIcons.trash2, size: 18, color: Colors.red.shade700),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              if (channel!.name.toLowerCase().contains('software') || 
                  channel!.name.toLowerCase().contains('development') ||
                  channel!.name.toLowerCase().contains('dev')) ...[
                if (isMobileLayout)
                  Tooltip(
                    message: 'Pending Tasks',
                    child: InkWell(
                      onTap: () {
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.transparent,
                          builder: (context) => ClipRRect(
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                            child: SizedBox(
                              height: MediaQuery.of(context).size.height * 0.8,
                              child: const _SoftwareDevTasksSidebar(),
                            ),
                          ),
                        );
                      },
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: context.isDarkMode ? Colors.blue.withAlpha(40) : Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: context.isDarkMode ? Colors.blue.withAlpha(80) : Colors.blue.shade200),
                        ),
                        child: Icon(LucideIcons.listTodo, size: 18, color: Colors.blue.shade700),
                      ),
                    ),
                  ),
                if (isMobileLayout)
                  const SizedBox(width: 4),
              ],
            ]
          ],
        ),
        body: (() {
          final isSoftwareDevChannel = channel != null && 
              (channel.name.toLowerCase().contains('software') || 
               channel.name.toLowerCase().contains('development') || 
               channel.name.toLowerCase().contains('dev'));
          final isDealRegisterChannel = channel != null &&
              channel.name.toLowerCase().contains('deal') &&
              channel.name.toLowerCase().contains('register');
               
          final chatContent = Stack(
            children: [
              Column(
                children: [
                  Expanded(
                  child: messagesAsync.when(skipLoadingOnReload: true, skipLoadingOnRefresh: true, 
                data: (rawMessages) {
                  final messages = rawMessages.where((m) =>
                    m.receiverId == null ||
                    m.receiverId == currentUser?.id ||
                    m.senderId == currentUser?.id
                  ).toList();
                  _markVisibleMessagesRead(messages);
                  if (messages.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.hash,
                            size: 48,
                            color: AppColors.slate300,
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'No messages yet',
                            style: TextStyle(
                              color: AppColors.slate500,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const Text(
                            'Start the conversation!',
                            style: TextStyle(
                              color: AppColors.slate400,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  final hasMore = ref.watch(chatStreamProvider(widget.channelId).notifier).hasMore;

                  return Stack(
                    children: [
                      SelectionArea(
                        child: ListView.builder(
                          controller: _scrollCtrl,
                        padding: const EdgeInsets.all(16),
                        reverse: true,
                        itemCount: messages.length + (hasMore ? 1 : 0),
                        itemBuilder: (context, rawIndex) {
                          if (hasMore && rawIndex == messages.length) {
                            final isLoadingMore = ref.read(chatStreamProvider(widget.channelId).notifier).isLoadingMore;
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 20),
                              child: Center(
                                child: isLoadingMore
                                    ? SizedBox(
                                        width: 24, height: 24,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : TextButton(
                                        onPressed: () {
                                          ref.read(chatStreamProvider(widget.channelId).notifier).loadMoreMessages(limit: 10);
                                        },
                                        child: Text('Load earlier messages'),
                                      ),
                              ),
                            );
                          }

                          final index = messages.length - 1 - rawIndex;
                          final msg = messages[index];
                          final isMe = msg.senderId == currentUser?.id;
                          final prevMsg = index > 0 ? messages[index - 1] : null;
                          final showSender = prevMsg == null || prevMsg.senderId != msg.senderId;
                          final isDeleted = msg.isDeleted;

                          final bubble = _ChatBubble(
                            message: msg,
                            isMe: isMe,
                            showSender: showSender,
                            isDeleted: isDeleted,
                            onReply: () => _setReply(msg),
                          );

                          final bool showDateHeader = prevMsg == null || 
                              msg.createdAt.year != prevMsg.createdAt.year ||
                              msg.createdAt.month != prevMsg.createdAt.month ||
                              msg.createdAt.day != prevMsg.createdAt.day;

                          if (showDateHeader) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _DateHeader(date: msg.createdAt.toLocal()),
                                bubble,
                              ],
                            );
                          }

                          return bubble;
                        },
                      ),
                      ),
                      if (_showScrollToBottom)
                        Positioned(
                          right: 16,
                          bottom: 16,
                          child: FloatingActionButton.small(
                            onPressed: _scrollToBottom,
                            backgroundColor: AppColors.primary,
                            child: const Icon(Icons.arrow_downward, color: Colors.white),
                          ),
                        ),
                    ],
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (err, stack) => Center(
                  child: Text('Error: $err'),
                ),
              ),
            ),
            // Reply preview
            if (_replyingTo != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  border: Border(top: BorderSide(color: Colors.grey.shade300)),
                ),
                child: Row(
                  children: [
                    const Icon(LucideIcons.reply, size: 16, color: AppColors.slate500),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Replying to $_replyToName',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            _replyToContent ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.grey.shade600,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: _cancelReply,
                    ),
                  ],
                ),
              ),
            // File preview
            if (_selectedFiles.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  border: Border(top: BorderSide(color: Colors.grey.shade300)),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _selectedFiles.map((file) {
                    return Container(
                      width: 200,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: Row(
                        children: [
                          Icon(_getFileIcon(file.extension), size: 20, color: AppColors.slate500),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              file.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => setState(() => _selectedFiles.remove(file)),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            // Emoji picker panel
            if (_showEmojiPicker)
              Container(
                height: 220,
                color: context.isDarkMode ? context.adaptiveCard : Colors.white,
                padding: const EdgeInsets.all(8),
                child: GridView.count(
                  crossAxisCount: 10,
                  children: [
                    '😀','😂','😍','🥰','😎','🤔','😢','😡','🎉','🔥',
                    '👍','👎','❤️','💯','✅','🙏','😊','🤣','😅','😭',
                    '🤩','😏','😒','🤗','😤','🥺','😇','🤪','😜','🫡',
                    '👋','🙌','👏','🤝','✌️','🤞','💪','🫶','🫂','👀',
                    '🚀','⭐','🌟','💡','🎯','🏆','💎','🌈','🍕','☕',
                  ].map((e) => GestureDetector(
                    onTap: () {
                      _messageCtrl.text += e;
                      _messageCtrl.selection = TextSelection.collapsed(offset: _messageCtrl.text.length);
                    },
                    child: Center(
                      child: Text(e, style: const TextStyle(fontSize: 22)),
                    ),
                  )).toList(),
                ),
              ),
            // GIF picker panel
            if (_showGifPicker)
              Container(
                height: 260,
                color: context.isDarkMode ? context.adaptiveCard : Colors.white,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: TextField(
                        controller: _gifSearchCtrl,
                        decoration: InputDecoration(
                          hintText: 'Search GIFs...',
                          filled: true,
                          fillColor: context.isDarkMode ? context.adaptiveBackground : Colors.grey.shade100,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.search, size: 18),
                            onPressed: () => _searchGifs(_gifSearchCtrl.text),
                          ),
                        ),
                        onSubmitted: _searchGifs,
                      ),
                    ),
                    Expanded(
                      child: _gifLoading
                          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                          : _gifResults.isEmpty
                              ? const Center(child: Text('Search for GIFs above', style: TextStyle(color: AppColors.slate400)))
                              : GridView.builder(
                                  padding: const EdgeInsets.symmetric(horizontal: 8),
                                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 3,
                                    crossAxisSpacing: 4,
                                    mainAxisSpacing: 4,
                                    childAspectRatio: 1.5,
                                  ),
                                  itemCount: _gifResults.length,
                                  itemBuilder: (_, i) => GestureDetector(
                                    onTap: () => _sendGif(_gifResults[i]['url']!),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: Image.network(
                                        _gifResults[i]['preview']!,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => Container(color: Colors.grey.shade200),
                                      ),
                                    ),
                                  ),
                                ),
                    ),
                  ],
                ),
              ),
            // Mentions List
            if (_showMentions) _buildMentionsList(),
            
            if (_selectedFiles.isNotEmpty)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _selectedFiles.map((file) {
                    return Container(
                      width: 200,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: context.isDarkMode ? context.adaptiveCard : Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: context.isDarkMode
                                ? context.adaptiveSlate800
                                : Colors.grey.shade300),
                      ),
                      child: Row(
                        children: [
                          if (file.bytes != null &&
                              ['png', 'jpg', 'jpeg', 'webp', 'gif']
                                  .contains((file.extension ?? '').toLowerCase()))
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.memory(
                                file.bytes!,
                                width: 32,
                                height: 32,
                                fit: BoxFit.cover,
                              ),
                            )
                          else
                            Icon(_getFileIcon(file.extension),
                                size: 24, color: AppColors.primary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  file.name,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600, fontSize: 12),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (file.size > 0)
                                  Text(
                                    '${(file.size / 1024).toStringAsFixed(1)} KB',
                                    style: TextStyle(
                                        fontSize: 10,
                                        color: context.adaptiveSlate500),
                                  ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.close,
                                color: context.adaptiveSlate500, size: 20),
                            onPressed: () =>
                                setState(() => _selectedFiles.remove(file)),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            
            // Input area
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: 8,
                vertical: MediaQuery.sizeOf(context).width < 800 ? 0 : 8,
              ),
              decoration: const BoxDecoration(
                color: Colors.transparent,
              ),
              child: SafeArea(
                child: Row(
                  children: [
                    // Attach file button
                    IconButton(
                      icon: Icon(Icons.add, color: context.adaptiveSlate500),
                      onPressed: _pickFile,
                      padding: const EdgeInsets.all(12),
                    ),
                    Expanded(
                      child: Container(
                        decoration: BoxDecoration(
                          color: context.isDarkMode ? context.adaptiveCard : Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: context.isDarkMode ? context.adaptiveSlate800 : AppColors.slate200),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.05),
                              blurRadius: 10,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Focus(
                                onKeyEvent: (node, event) {
                                  if (event is KeyDownEvent &&
                                      event.logicalKey == LogicalKeyboardKey.enter) {
                                    if (HardwareKeyboard.instance.isShiftPressed) {
                                      return KeyEventResult.ignored; // Shift+Enter = newline
                                    } else {
                                      _sendMessage();
                                      return KeyEventResult.handled; // consume — no newline inserted
                                    }
                                  }
                                  return KeyEventResult.ignored;
                                },
                                child: TextField(
                                  controller: _messageCtrl,
                                  focusNode: _focusNode,
                                  maxLines: MediaQuery.sizeOf(context).width < 800 ? 1 : 5,
                                  minLines: 1,
                                  textInputAction: TextInputAction.newline,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: context.isDarkMode ? Colors.white : AppColors.slate900,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: 'Type a message...',
                                    hintStyle: TextStyle(color: context.adaptiveSlate400, fontSize: 14),
                                    border: InputBorder.none,
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: MediaQuery.sizeOf(context).width < 800 ? 0 : 12,
                                    ),
                                    prefixIconConstraints: const BoxConstraints(),
                                    prefixIcon: Padding(
                                      padding: const EdgeInsets.only(left: 12.0, right: 4.0),
                                      child: InkWell(
                                        onTap: () => setState(() {
                                          _showEmojiPicker = !_showEmojiPicker;
                                          if (_showEmojiPicker) _showGifPicker = false;
                                        }),
                                        borderRadius: BorderRadius.circular(12),
                                        child: Padding(
                                          padding: const EdgeInsets.all(4.0),
                                          child: Icon(
                                            Icons.emoji_emotions_outlined,
                                            color: _showEmojiPicker ? AppColors.primary : context.adaptiveSlate500,
                                            size: 20,
                                          ),
                                        ),
                                      ),
                                    ),
                                    suffixIconConstraints: const BoxConstraints(),
                                    suffixIcon: Padding(
                                      padding: const EdgeInsets.only(right: 12.0, left: 4.0),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          InkWell(
                                            onTap: _triggerMention,
                                            borderRadius: BorderRadius.circular(12),
                                            child: Padding(
                                              padding: const EdgeInsets.all(4.0),
                                              child: Icon(Icons.alternate_email, color: context.adaptiveSlate500, size: 20),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          InkWell(
                                            onTap: () => setState(() {
                                              _showGifPicker = !_showGifPicker;
                                              if (_showGifPicker) {
                                                _showEmojiPicker = false;
                                                if (_gifResults.isEmpty) _searchGifs('trending');
                                              }
                                            }),
                                            borderRadius: BorderRadius.circular(12),
                                            child: Padding(
                                              padding: const EdgeInsets.all(4.0),
                                              child: Icon(
                                                Icons.movie_outlined,
                                                color: _showGifPicker ? AppColors.primary : context.adaptiveSlate500,
                                                size: 20,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  onTap: () => setState(() {
                                    _showEmojiPicker = false;
                                    _showGifPicker = false;
                                  }),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Send button
                    if (_isRecordingVoice || (_isTextEmpty && _selectedFiles.isEmpty))
                      ChatVoiceRecorder(
                        key: const ValueKey('custom_channel_chat_voice_recorder'),
                        disabled: _selectedFiles.isNotEmpty,
                        onRecordComplete: (path, duration) => _sendVoiceNote(path, duration),
                        onRecordingStateChanged: (isRecording) {
                          setState(() => _isRecordingVoice = isRecording);
                        },
                      )
                    else
                      CircleAvatar(
                        backgroundColor: AppColors.primary,
                        radius: 20,
                        child: IconButton(
                          icon: const Icon(LucideIcons.send, color: Colors.white, size: 18),
                          onPressed: _sendMessage,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
        ChatDropOverlay(isVisible: _isDragging),
      ],
    );

    if (isSoftwareDevChannel && !isMobileLayout) {
      return Row(
        children: [
          Expanded(
            flex: 6,
            child: chatContent,
          ),
          const Expanded(
            flex: 4,
            child: _SoftwareDevTasksSidebar(),
          ),
        ],
      );
    }
    
    if (isDealRegisterChannel) {
      return Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: context.isDarkMode ? context.adaptiveCard : Colors.white,
              border: Border(
                bottom: BorderSide(
                  color: context.isDarkMode
                      ? Colors.white.withValues(alpha: 0.08)
                      : AppColors.slate200,
                ),
              ),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: context.isDarkMode
                      ? Colors.white.withValues(alpha: 0.07)
                      : AppColors.slate100,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: context.isDarkMode
                        ? Colors.white.withValues(alpha: 0.1)
                        : AppColors.slate200,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildDealRegisterTab(
                      index: 0,
                      icon: LucideIcons.messagesSquare,
                      label: 'Messages',
                    ),
                    _buildDealRegisterTab(
                      index: 1,
                      icon: LucideIcons.users,
                      label: 'By Agents',
                    ),
                    _buildDealRegisterTab(
                      index: 2,
                      icon: LucideIcons.clock,
                      label: 'By Time',
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: _dealRegisterTabIndex == 0
                ? chatContent
                : _dealRegisterTabIndex == 1
                    ? const DealRegisterViewer(mode: DealRegisterViewMode.byAgents)
                    : const DealRegisterViewer(mode: DealRegisterViewMode.byTime),
          ),
        ],
      );
    }

    return chatContent;
  })(),
      );

    if (useFullScreen) {
      return pageScaffold;
    }

    return MainLayout(
      currentPath: '/c/${widget.channelId}',
      child: pageScaffold,
    );
  }

  Widget _buildDealRegisterTab({
    required int index,
    required IconData icon,
    required String label,
  }) {
    final isSelected = _dealRegisterTabIndex == index;
    return InkWell(
      borderRadius: BorderRadius.circular(7),
      onTap: () => setState(() => _dealRegisterTabIndex = index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primary
              : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: isSelected ? Colors.white : context.adaptiveSlate600,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                color: isSelected ? Colors.white : context.adaptiveSlate700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Derives a consistent, vibrant color from a sender's name string.
Color _senderColor(String name) {
  const colors = [
    Color(0xFF6366F1), // indigo
    Color(0xFF0EA5E9), // sky
    Color(0xFF10B981), // emerald
    Color(0xFFF59E0B), // amber
    Color(0xFFEF4444), // red
    Color(0xFF8B5CF6), // violet
    Color(0xFFEC4899), // pink
    Color(0xFF14B8A6), // teal
    Color(0xFFF97316), // orange
    Color(0xFF06B6D4), // cyan
    Color(0xFFA855F7), // purple
    Color(0xFF84CC16), // lime
  ];
  int hash = 0;
  for (final c in name.codeUnits) {
    hash = (hash * 31 + c) & 0x7FFFFFFF;
  }
  return colors[hash % colors.length];
}

class _ChatBubble extends ConsumerStatefulWidget {
  final ChatMessage message;
  final bool isMe;
  final bool showSender;
  final bool isDeleted;
  final VoidCallback onReply;

  const _ChatBubble({
    required this.message,
    required this.isMe,
    required this.showSender,
    required this.isDeleted,
    required this.onReply,
  });

  @override
  ConsumerState<_ChatBubble> createState() => _ChatBubbleState();
}

class _ChatBubbleState extends ConsumerState<_ChatBubble> {

  String? _extractTicketId(String content) {
    for (final line in content.split('\n')) {
      if (line.startsWith('TicketID: ')) {
        return line.substring('TicketID: '.length).trim();
      }
    }
    if (content.contains('TicketID:')) {
      final match = RegExp(r'TicketID:\s*([^\s\n]+)').firstMatch(content);
      if (match != null) return match.group(1);
    }
    final uuidMatch = RegExp(
      r'([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})',
      caseSensitive: false,
    ).firstMatch(content);
    if (uuidMatch != null) return uuidMatch.group(1);
    return null;
  }

  int? _extractDevTaskId(String content) {
    for (final line in content.split('\n')) {
      if (line.startsWith('DevTaskID: ')) {
        return int.tryParse(line.substring('DevTaskID: '.length).trim());
      }
      if (line.startsWith('TaskID: ')) {
        final val = line.substring('TaskID: '.length).trim().replaceAll('#', '');
        return int.tryParse(val);
      }
      if (line.startsWith('TicketID: dev-')) {
        return int.tryParse(line.substring('TicketID: dev-'.length).trim());
      }
      if (line.startsWith('TicketID: ')) {
        final raw = line.substring('TicketID: '.length).trim();
        final asInt = int.tryParse(raw);
        if (asInt != null) return asInt;
      }
    }
    return null;
  }

  String? _extractStatusFromContent(String content) {
    for (final line in content.split('\n')) {
      if (line.startsWith('Status: ')) {
        return line.substring('Status: '.length).trim();
      }
    }
    return null;
  }

  String? _extractNoteFromContent(String content) {
    for (final line in content.split('\n')) {
      if (line.startsWith('Note: ')) {
        return line.substring('Note: '.length).trim();
      }
    }
    return null;
  }

  String _extractIssueFromContent(String content) {
    for (final line in content.split('\n')) {
      if (line.startsWith('Issue: ')) {
        return line.substring('Issue: '.length).trim();
      }
    }
    return '';
  }

  String _extractCompanyFromContent(String content) {
    for (final line in content.split('\n')) {
      if (line.startsWith('Company: ')) {
        return line.substring('Company: '.length).trim();
      }
    }
    return '';
  }

  String _visibleTicketContent(String content) {
    return content
        .split('\n')
        .where((line) =>
            !line.startsWith('TicketID: ') &&
            !line.startsWith('DevTaskID: ') &&
            !line.startsWith('TaskID: ') &&
            !line.startsWith('Status: ') &&
            !line.startsWith('Note: '))
        .join('\n');
  }

  bool _isResolvedStatus(String? status) {
    if (status == null) return false;
    final lower = status.toLowerCase();
    return lower.contains('resolved') ||
        lower.contains('closed') ||
        lower.contains('completed') ||
        lower.contains('billraised') ||
        lower.contains('billprocessed');
  }

  Color _statusBorderColor(String? status, {bool isClaimed = false}) {
    if (status == null) return AppColors.error;
    
    String target = status;
    if (status.contains('➔')) {
      target = status.split('➔').last.trim();
    } else if (status.contains('->')) {
      target = status.split('->').last.trim();
    }

    final lower = target.toLowerCase();
    if (_isResolvedStatus(lower)) {
      return AppColors.success;
    }
    if (lower == 'working' ||
        lower == 'presently working' ||
        lower == 'inprogress' ||
        lower == 'in progress' ||
        lower == 'paused' ||
        lower == 'callback' ||
        lower == 'call back' ||
        lower == 'onhold' ||
        lower == 'on hold') {
      return const Color(0xFFF59E0B);
    }
    if (lower.contains('testing')) {
      return const Color(0xFF8B5CF6);
    }
    if (lower.contains('implementation')) {
      return const Color(0xFF06B6D4);
    }
    if (lower.contains('confirmation')) {
      return const Color(0xFF3B82F6);
    }
    if (isClaimed) {
      return AppColors.warning;
    }
    return _getStatusColor(status);
  }

  Color _getAdaptiveStatusBorderColor(
    BuildContext context,
    String? status, {
    bool isClaimed = false,
  }) {
    final color = _statusBorderColor(status, isClaimed: isClaimed);
    if (context.isDarkMode) {
      return Color.lerp(color, Colors.white, 0.3) ?? color;
    }
    return color;
  }

  Color _getAdaptiveStatusColor(BuildContext context, String? status) {
    if (context.isDarkMode) {
      final base = _getStatusColor(status);
      return Color.lerp(base, Colors.white, 0.25) ?? base;
    }
    return _getStatusColor(status);
  }

  Color _getStatusColor(String? status) {
    if (status == null || status.trim().isEmpty) return AppColors.slate500;
    
    String target = status;
    if (status.contains('➔')) {
      target = status.split('➔').last.trim();
    } else if (status.contains('->')) {
      target = status.split('->').last.trim();
    }
    
    final lower = target.toLowerCase();
    switch (lower) {
      case 'new':
      case 'open':
      case 'not_started':
      case 'yet to start':
        return AppColors.error;
      case 'working':
      case 'presently working':
      case 'inprogress':
      case 'in progress':
      case 'onhold':
      case 'on hold':
      case 'waitingforcustomer':
      case 'waiting':
      case 'paused':
      case 'callback':
      case 'call back':
        return AppColors.warning;
      case 'ready_for_testing':
      case 'ready for testing':
      case 'testing':
        return const Color(0xFF8B5CF6); // Purple
      case 'ready_for_implementation':
      case 'ready for implementation':
        return const Color(0xFF06B6D4); // Cyan
      case 'awaiting_confirmation':
      case 'awaiting confirmation':
        return const Color(0xFF3B82F6); // Blue
      case 'resolved':
      case 'closed':
      case 'completed':
      case 'reopened':
      case 'billraised':
      case 'billprocessed':
        return AppColors.success;
      case 'cancelled':
      case 'wontpay':
      case "won't pay":
        return AppColors.error;
      default:
        return AppColors.slate500;
    }
  }

  String _getAssignedAgentName(
    String? assignedTo,
    List<Map<String, dynamic>> agents,
  ) {
    if (assignedTo == null || assignedTo.isEmpty) {
      return 'Claimed';
    }
    final agent = agents.where((a) => a['id'] == assignedTo).firstOrNull;
    if (agent != null) {
      return agent['full_name'] ?? agent['username'] ?? 'Claimed';
    }
    return 'Claimed';
  }

  String _getFormattedStatus(String? status) {
    if (status == null || status.trim().isEmpty) return 'Open';
    
    if (status.contains('➔')) {
      final parts = status.split('➔');
      final from = _getFormattedStatus(parts[0].trim());
      final to = _getFormattedStatus(parts[1].trim());
      return '$from ➔ $to';
    }
    if (status.contains('->')) {
      final parts = status.split('->');
      final from = _getFormattedStatus(parts[0].trim());
      final to = _getFormattedStatus(parts[1].trim());
      return '$from ➔ $to';
    }

    final lower = status.toLowerCase().trim();
    switch (lower) {
      case 'resolved':
      case 'closed':
      case 'billraised':
      case 'billprocessed':
        return 'Resolved';
      case 'inprogress':
      case 'in progress':
        return 'In Progress';
      case 'paused':
        return 'Paused';
      case 'callback':
      case 'call back':
        return 'Call Back';
      case 'wontpay':
      case "won't pay":
        return "Won't Pay";
      case 'callnotattended':
      case 'call not attended':
        return "Call Not Attended";
      case 'waitingforcustomer':
      case 'waiting':
        return 'Waiting';
      case 'onhold':
      case 'on hold':
        return 'On Hold';
      case 'not_started':
      case 'yet to start':
        return 'Yet to start';
      case 'working':
      case 'presently working':
        return 'Presently working';
      case 'ready_for_testing':
      case 'ready for testing':
      case 'testing':
        return 'Ready for testing';
      case 'ready_for_implementation':
      case 'ready for implementation':
        return 'Ready for implementation';
      case 'awaiting_confirmation':
      case 'awaiting confirmation':
        return 'Awaiting confirmation';
      case 'completed':
        return 'Completed';
      case 'cancelled':
        return 'Cancelled';
      default:
        return taskStatusLabel(status);
    }
  }

  Widget _buildTicketCard(BuildContext context, WidgetRef ref, ChatMessage message) {
    final devTaskId = _extractDevTaskId(message.content);
    final rawTicketId = _extractTicketId(message.content);
    final isDevTask = devTaskId != null || (rawTicketId != null && int.tryParse(rawTicketId.replaceFirst('dev-', '')) != null);
    final effectiveDevTaskId = devTaskId ?? (rawTicketId != null ? int.tryParse(rawTicketId.replaceFirst('dev-', '')) : null);

    final ticketsAsync = ref.watch(allTicketsStreamProvider);
    final agentsAsync = ref.watch(agentsListProvider);
    final devTasksAsync = isDevTask ? ref.watch(devTasksMapStreamProvider) : null;
    final devTasksMap = devTasksAsync?.value;
    final devTaskData = (isDevTask && effectiveDevTaskId != null && devTasksMap != null) ? devTasksMap[effectiveDevTaskId] : null;

    return ticketsAsync.when(
      skipLoadingOnReload: true,
      skipLoadingOnRefresh: true,
      data: (tickets) {
        Ticket? ticket;
        if (!isDevTask && rawTicketId != null) {
          ticket = tickets.where((t) => t.ticketId == rawTicketId).firstOrNull;
        }
        if (ticket == null && rawTicketId == null && !isDevTask) {
          final issue = _extractIssueFromContent(message.content);
          for (final item in tickets) {
            final tIssue = item.description?.trim() ?? item.title.trim();
            if (tIssue.toLowerCase() == issue.toLowerCase()) {
              ticket = item;
              break;
            }
          }
        }

        final contentStatus = _extractStatusFromContent(message.content);
        final note = _extractNoteFromContent(message.content);

        String status;
        if (isDevTask && devTaskData != null && devTaskData['status'] != null) {
          final liveRaw = devTaskData['status'].toString();
          status = (contentStatus != null && contentStatus.contains('➔'))
              ? contentStatus
              : taskStatusLabel(liveRaw);
        } else if (contentStatus != null) {
          status = contentStatus;
        } else if (ticket?.status != null) {
          status = ticket!.status;
        } else {
          status = isDevTask ? 'Yet to start' : 'Open';
        }

        final isClaimed = ticket?.assignedTo != null && ticket!.assignedTo!.isNotEmpty;
        final targetTicketId = ticket?.ticketId ?? rawTicketId;
        final borderColor = _getAdaptiveStatusBorderColor(context, status, isClaimed: isClaimed);
        final statusColor = _getAdaptiveStatusColor(context, status);

        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              if (isDevTask && effectiveDevTaskId != null) {
                final supportAgent = ref.read(authProvider);
                final currentUserId = supportAgent?.id;

                showDialog(
                  context: context,
                  builder: (dialogCtx) => Dialog(
                    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    clipBehavior: Clip.antiAlias,
                    child: SizedBox(
                      width: 850,
                      height: 750,
                      child: DevCrmProviderScope(
                        supportIdentifier: currentUserId,
                        child: TaskEditScreen(taskId: effectiveDevTaskId),
                      ),
                    ),
                  ),
                );
              } else if (targetTicketId != null) {
                final isUuid = RegExp(
                  r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$',
                  caseSensitive: false,
                ).hasMatch(targetTicketId);

                if (isUuid) {
                  context.push('/ticket/$targetTicketId');
                } else {
                  final asInt = int.tryParse(targetTicketId.replaceFirst('dev-', ''));
                  if (asInt != null) {
                    final supportAgent = ref.read(authProvider);
                    final currentUserId = supportAgent?.id;

                    showDialog(
                      context: context,
                      builder: (dialogCtx) => Dialog(
                        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        clipBehavior: Clip.antiAlias,
                        child: SizedBox(
                          width: 850,
                          height: 750,
                          child: DevCrmProviderScope(
                            supportIdentifier: currentUserId,
                            child: TaskEditScreen(taskId: asInt),
                          ),
                        ),
                      ),
                    );
                  }
                }
              }
            },
            borderRadius: BorderRadius.circular(8),
            child: Container(
              constraints: const BoxConstraints(minWidth: 350, maxWidth: 500),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: context.adaptiveCard,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: borderColor,
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 4,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        isDevTask ? LucideIcons.code : LucideIcons.ticket,
                        size: 15,
                        color: borderColor,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _extractIssueFromContent(message.content),
                          style: TextStyle(
                            color: context.adaptiveSlate800,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isDevTask && effectiveDevTaskId != null) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: borderColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '#$effectiveDevTaskId',
                            style: TextStyle(
                              color: borderColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _extractCompanyFromContent(message.content),
                          style: TextStyle(
                            color: context.isDarkMode ? Colors.white70 : AppColors.slate600,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _getFormattedStatus(status),
                            style: TextStyle(
                              color: statusColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (note != null && note.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: context.isDarkMode
                            ? Colors.white.withValues(alpha: 0.05)
                            : AppColors.slate100.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            LucideIcons.messageSquare,
                            size: 11,
                            color: context.isDarkMode ? Colors.white54 : AppColors.slate500,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              note,
                              style: TextStyle(
                                color: context.isDarkMode ? Colors.white70 : AppColors.slate600,
                                fontSize: 11,
                                fontStyle: FontStyle.italic,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (isClaimed) ...[
                    const SizedBox(height: 4),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: 'Assigned to: ',
                            style: TextStyle(
                              color: context.isDarkMode ? Colors.white60 : AppColors.slate600,
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                          TextSpan(
                            text: _getAssignedAgentName(ticket!.assignedTo, agentsAsync.value ?? []),
                            style: TextStyle(
                              color: context.isDarkMode ? Colors.white.withValues(alpha: 0.9) : AppColors.slate800,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
      loading: () => const SizedBox(
        width: 200,
        height: 60,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      ),
      error: (_, __) => Text(
        _visibleTicketContent(message.content),
        style: TextStyle(
          color: context.isDarkMode ? Colors.white : AppColors.slate800,
          fontSize: 13,
        ),
      ),
    );
  }

  Widget _buildDealSummaryCard(BuildContext context, WidgetRef ref, ChatMessage message) {
    final rawSenderName = message.senderName.isNotEmpty ? message.senderName : 'Agent';
    final role = message.senderRole;
    final content = message.content;

    final lines = content.split('\n');
    String? headerDate;
    String? dealsCountStr;
    final dealLines = <String>[];

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('📋') || trimmed.contains('Daily Deals Summary')) {
        headerDate = trimmed;
      } else if (trimmed.startsWith('📦') || trimmed.contains('Deals Logged Today')) {
        dealsCountStr = trimmed;
      } else if (trimmed.startsWith('👤') || trimmed.contains('Agent:')) {
        // Handled in the highlighted big-size card header
      } else {
        dealLines.add(line);
      }
    }

    final bodyText = dealLines.join('\n').trim();

    final isDark = context.isDarkMode;
    final emeraldBg = const Color(0xFF10B981).withValues(alpha: isDark ? 0.18 : 0.12);
    final emeraldBorder = const Color(0xFF10B981).withValues(alpha: 0.4);
    final agentNameColor = isDark ? const Color(0xFF34D399) : const Color(0xFF047857);

    return Container(
      constraints: const BoxConstraints(minWidth: 360, maxWidth: 520),
      decoration: BoxDecoration(
        color: context.adaptiveCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: emeraldBorder, width: 1.5),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Prominent highlighted agent banner (BIG SIZE)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: emeraldBg,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10.5)),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: const Color(0xFF10B981),
                  child: Text(
                    rawSenderName.isNotEmpty ? rawSenderName[0].toUpperCase() : 'A',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              rawSenderName,
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: agentNameColor,
                                letterSpacing: 0.2,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (role.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFF10B981).withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                role,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: agentNameColor,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        headerDate ?? '📋 Daily Deals Summary',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: context.adaptiveSlate600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Deals Body
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (dealsCountStr != null) ...[
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: isDark ? Colors.white10 : AppColors.slate100,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          dealsCountStr,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: context.adaptiveSlate800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Divider(height: 1, color: isDark ? Colors.white12 : AppColors.slate200),
                  const SizedBox(height: 10),
                ],
                SelectableLinkify(
                  text: bodyText.isNotEmpty ? bodyText : 'No deals logged today.',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: isDark ? Colors.white : AppColors.slate800,
                  ),
                  linkStyle: TextStyle(
                    color: isDark ? const Color(0xFF93C5FD) : AppColors.primary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _hovered = false;

  void _edit(BuildContext context, ChatMessage message) {
    showDialog(
      context: context,
      builder: (context) => EditMessageDialog(
        initialContent: message.content,
        onSave: (newContent) async {
          await ref.read(chatControllerProvider.notifier).editMessage(
            message.id,
            newContent,
            channel: message.channel,
          );
        },
      ),
    );
  }

  void _delete(BuildContext context) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete message?'),
        content: const Text('This message will be marked as deleted for everyone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await ref.read(chatControllerProvider.notifier).deleteMessage(
        widget.message.id,
        channel: widget.message.channel,
      );
    }
  }

  void _sendReaction(String emoji) {
    setState(() => _hovered = false);
    final currentUser = ref.read(authProvider);
    if (currentUser == null) return;
    ref.read(chatControllerProvider.notifier).toggleReaction(
      messageId: widget.message.id,
      userId: currentUser.id,
      emoji: emoji,
    );
  }

  void _showAllReactions(BuildContext context) {
    setState(() => _hovered = false);
    const all = [
      '👍','👎','❤️','😂','😮','😢','','',
      '👏','🎉','🙏','💯','✅','🤔','😊','🥰',
      '😎','🤩','😭','🤣','😅','🫡','💪','🚀',
      '⭐','🌟','💡','🎯','🏆','💎','🌈','🍕',
    ];
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 60, vertical: 40),
        child: SizedBox(
          width: 320,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Add Reaction',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 18),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: all.map((e) => GestureDetector(
                    onTap: () {
                      Navigator.pop(ctx);
                      _sendReaction(e);
                    },
                    child: Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Center(
                        child: Text(e, style: const TextStyle(fontSize: 28)),
                      ),
                    ),
                  )).toList(),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text(
                    'Cancel',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    
    final agentsAsync = ref.watch(agentsListProvider);
    final agents = agentsAsync.asData?.value ?? [];
    final agentData = agents.where((a) => a['id'] == message.senderId).firstOrNull;
    final currentSenderName = (agentData?['full_name']?.toString().isNotEmpty == true 
        ? agentData!['full_name'] 
        : agentData?['username']) ?? message.senderName ?? 'User';
        
    final isMe = widget.isMe;
    final showSender = widget.showSender;
    final isDeleted = widget.isDeleted;
    final nameColor = _senderColor(currentSenderName);
    final timeStr = message.createdAt != null 
      ? "${message.createdAt.toLocal().hour}:${message.createdAt.toLocal().minute.toString().padLeft(2, '0')}"
      : "";

    // Call activity messages — rendered as centered notification cards
    if (message.content.startsWith('__CALL_') && !isDeleted) {
      return _CallActivityCard(content: message.content, createdAt: message.createdAt);
    }

    final isTicketMessage = !isDeleted &&
        message.content.startsWith('Company: ') &&
        message.content.contains('\nIssue: ');

    final isDealSummary = !isDeleted &&
        (message.content.contains('Daily Deals Summary') ||
            message.content.contains('Deals Logged Today'));

    return TapRegion(
      onTapOutside: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        onLongPress: () {
          final isMobile = MediaQuery.of(context).size.width < 900;
          if (isMobile) {
            setState(() => _hovered = true);
          }
        },
        onTap: () {
          final isMobile = MediaQuery.of(context).size.width < 900;
          if (isMobile && _hovered) {
            setState(() => _hovered = false);
          }
        },
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Container(
          margin: const EdgeInsets.only(bottom: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Stack(
            clipBehavior: Clip.none,
            children: [
            // Constrain bubble to max 75% of available width
            ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.75,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message.isForwarded)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2, left: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.forward, size: 12, color: Theme.of(context).brightness == Brightness.dark ? Colors.white54 : Colors.black54),
                            const SizedBox(width: 4),
                            Text(
                              'Forwarded',
                              style: TextStyle(
                                fontSize: 11,
                                fontStyle: FontStyle.italic,
                                color: Theme.of(context).brightness == Brightness.dark ? Colors.white54 : Colors.black54,
                              ),
                            ),
                          ],
                        ),
                      ),
                    // Always show sender name (except deal summary which has its own prominent header)
                    if (showSender && message.senderName != null && !isDealSummary)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          currentSenderName,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                            color: nameColor,
                          ),
                        ),
                      ),
                    // Bubble shrinks to content
                    IntrinsicWidth(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        decoration: BoxDecoration(
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (message.replyToMessageId != null)
                              Container(
                                margin: const EdgeInsets.only(bottom: 4),
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: isMe
                                      ? (context.isDarkMode
                                            ? Colors.white.withValues(alpha: 0.15)
                                            : Colors.white)
                                      : (context.isDarkMode
                                            ? Colors.black.withValues(alpha: 0.2)
                                            : Colors.black.withValues(alpha: 0.04)),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      message.replyToSenderName ?? 'Unknown',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 11,
                                        color: isMe
                                            ? (context.isDarkMode ? Colors.white.withValues(alpha: 0.9) : AppColors.primary)
                                            : AppColors.slate600,
                                      ),
                                    ),
                                    Text(
                                      message.replyToContent ?? '',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: isMe
                                            ? (context.isDarkMode ? Colors.white70 : AppColors.primary.withValues(alpha: 0.8))
                                            : AppColors.slate500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            // Message text row
                            if (message.content.trim().isNotEmpty || isDeleted || message.fileUrl == null)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Flexible(
                                    child: isDeleted
                                        ? Text(
                                            'This message was deleted',
                                            style: TextStyle(
                                              fontStyle: FontStyle.italic,
                                              color: AppColors.slate400,
                                            ),
                                          )
                                        : isTicketMessage
                                            ? _buildTicketCard(context, ref, message)
                                            : isDealSummary
                                                ? _buildDealSummaryCard(context, ref, message)
                                                : SelectableLinkify(
                                            text: message.content,
                                            onOpen: (link) async {
                                              final uri = Uri.parse(link.url);
                                              if (await url_launcher.canLaunchUrl(uri)) {
                                                await url_launcher.launchUrl(uri, mode: url_launcher.LaunchMode.externalApplication);
                                              }
                                            },
                                            style: TextStyle(
                                              color: isMe
                                                  ? (context.isDarkMode ? Colors.white : AppColors.primary)
                                                  : (context.isDarkMode ? Colors.white : AppColors.slate800),
                                              fontSize: 14,
                                            ),
                                            linkStyle: TextStyle(
                                              color: context.isDarkMode
                                                  ? const Color(0xFF93C5FD)   // blue-300 readable on dark
                                                  : const Color(0xFF1D4ED8),  // blue-700 readable on light
                                              decoration: TextDecoration.underline,
                                              decorationColor: context.isDarkMode
                                                  ? const Color(0xFF93C5FD)
                                                  : const Color(0xFF1D4ED8),
                                            ),
                                          ),
                                  ),
                                  // Show timestamp in text row only if there is no attachment
                                  if (message.fileUrl == null || isDeleted) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      timeStr,
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: isMe
                                            ? (context.isDarkMode ? Colors.white60 : AppColors.primary.withValues(alpha: 0.6))
                                            : (context.isDarkMode ? Colors.white54 : AppColors.slate400),
                                      ),
                                    ),
                                    if (isMe && !isDeleted) ...[
                                      const SizedBox(width: 4),
                                      Builder(
                                        builder: (context) {
                                          final readBy = ReadReceiptsTracker.getReadBy(message.id);
                                          final isRead = readBy.any((id) => id != message.senderId.trim().toLowerCase());
                                          return Icon(
                                            isRead ? LucideIcons.checkCheck : LucideIcons.check,
                                            size: 13,
                                            color: isRead
                                                ? (context.isDarkMode ? const Color(0xFF60A5FA) : const Color(0xFF2563EB))
                                                : (context.isDarkMode ? Colors.white60 : AppColors.primary.withValues(alpha: 0.6)),
                                          );
                                        },
                                      ),
                                    ],
                                  ],
                                ],
                              ),
                            if (message.fileUrl != null && !isDeleted)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: ChatAttachmentRenderer(
                                  message: message,
                                  isMe: isMe,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    // Reaction badges below bubble
                    if (widget.message.reactions.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: () {
                            final grouped = <String, int>{};
                            for (final r in widget.message.reactions) {
                              final e = r['emoji'] as String? ?? '';
                              if (e.isNotEmpty) grouped[e] = (grouped[e] ?? 0) + 1;
                            }
                            return grouped.entries.map((entry) => GestureDetector(
                              onTap: () => _sendReaction(entry.key),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  border: Border.all(color: const Color(0xFFE2E8F0)),
                                  borderRadius: BorderRadius.circular(12),
                                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 3)],
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(entry.key, style: const TextStyle(fontSize: 13)),
                                    const SizedBox(width: 3),
                                    Text('${entry.value}', style: const TextStyle(fontSize: 11, color: AppColors.slate600, fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ),
                            )).toList();
                          }(),
                        ),
                      ),
                  ],
                ),
              ),
            // Hover action bar
            if (!isDeleted)
              Positioned(
                right: -4,
                bottom: 20,
                child: IgnorePointer(
                  ignoring: !_hovered,
                  child: AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 150),
                    child: PopupMenuButton<String>(
                      position: PopupMenuPosition.under,
                      icon: Container(
                        decoration: BoxDecoration(
                          color: context.isDarkMode ? Colors.white.withValues(alpha: 0.15) : Colors.black.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Icons.keyboard_arrow_down,
                          size: 20,
                          color: context.isDarkMode ? Colors.white : Colors.black87,
                        ),
                      ),
                      splashRadius: 16,
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(color: context.isDarkMode ? Colors.grey[800]! : Colors.grey[300]!, width: 1),
                      ),
                      color: context.isDarkMode ? const Color(0xFF2C2C2C) : Colors.white,
                      surfaceTintColor: Colors.transparent,
                      elevation: 8,
                      itemBuilder: (menuCtx) => [
                        // Reactions
                        PopupMenuItem<String>(
                          value: 'reactions',
                          enabled: true,
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                          child: Wrap(
                            alignment: WrapAlignment.spaceEvenly,
                            spacing: 2,
                            runSpacing: 4,
                            children: [
                              for (final emoji in ['👍', '❤️', '😂', '😮', '😢', '🙏'])
                                Tooltip(
                                  message: emoji,
                                  child: InkWell(
                                    onTap: () {
                                      Navigator.of(menuCtx).pop();
                                      _sendReaction(emoji);
                                    },
                                    borderRadius: BorderRadius.circular(20),
                                    child: Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: Text(emoji, style: const TextStyle(fontSize: 22)),
                                    ),
                                  ),
                                ),
                              Tooltip(
                                message: 'More',
                                child: InkWell(
                                  onTap: () {
                                    Navigator.of(menuCtx).pop();
                                    _showAllReactions(context);
                                  },
                                  borderRadius: BorderRadius.circular(20),
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(Icons.add_reaction_outlined, size: 22, color: context.isDarkMode ? Colors.grey[400] : Colors.grey[700]),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const PopupMenuDivider(),
                        PopupMenuItem<String>(
                          value: 'reply',
                          onTap: widget.onReply,
                          child: Row(
                            children: [
                              Icon(Icons.reply, size: 20, color: context.isDarkMode ? Colors.white70 : Colors.black87),
                              const SizedBox(width: 12),
                              Text('Reply', style: TextStyle(color: context.isDarkMode ? Colors.white70 : Colors.black87)),
                            ],
                          ),
                        ),
                        PopupMenuItem<String>(
                          value: 'forward',
                          onTap: () {
                             Future.microtask(() {
                               if (context.mounted) {
                                 showDialog(
                                   context: context,
                                   builder: (_) => ForwardMessageDialog(message: message),
                                 );
                               }
                             });
                          },
                          child: Row(
                            children: [
                              Icon(Icons.forward, size: 20, color: context.isDarkMode ? Colors.white70 : Colors.black87),
                              const SizedBox(width: 12),
                              Text('Forward', style: TextStyle(color: context.isDarkMode ? Colors.white70 : Colors.black87)),
                            ],
                          ),
                        ),
                        PopupMenuItem<String>(
                          value: 'copy',
                          onTap: () async {
                            try {
                              await Clipboard.setData(ClipboardData(text: message.content));
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied to clipboard')));
                              }
                            } catch (e) {}
                          },
                          child: Row(
                            children: [
                              Icon(Icons.copy, size: 20, color: context.isDarkMode ? Colors.white70 : Colors.black87),
                              const SizedBox(width: 12),
                              Text('Copy', style: TextStyle(color: context.isDarkMode ? Colors.white70 : Colors.black87)),
                            ],
                          ),
                        ),
                        if (isMe && !message.isDeleted)
                          PopupMenuItem<String>(
                            value: 'edit',
                            onTap: () {
                              Future.delayed(const Duration(milliseconds: 100), () {
                                if (context.mounted) {
                                  _edit(context, message);
                                }
                              });
                            },
                            child: Row(
                              children: [
                                Icon(Icons.edit_outlined, size: 20, color: context.isDarkMode ? Colors.white70 : Colors.black87),
                                const SizedBox(width: 12),
                                Text('Edit', style: TextStyle(color: context.isDarkMode ? Colors.white70 : Colors.black87)),
                              ],
                            ),
                          ),
                        if (isMe)
                          PopupMenuItem<String>(
                            value: 'delete',
                            onTap: () {
                              Future.delayed(const Duration(milliseconds: 100), () {
                                if (context.mounted) {
                                  _delete(context);
                                }
                              });
                            },
                            child: const Row(
                              children: [
                                Icon(Icons.delete_outline, size: 20, color: Colors.red),
                                SizedBox(width: 12),
                                Text('Delete', style: TextStyle(color: Colors.red)),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        ),
        ),
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? color;

  const _ActionBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 16, color: color ?? AppColors.slate500),
        ),
      ),
    );
  }
}

// ── Call Activity Card ────────────────────────────────────────────────────────
class _CallActivityCard extends StatelessWidget {
  final String content;
  final DateTime createdAt;

  const _CallActivityCard({required this.content, required this.createdAt});

  @override
  Widget build(BuildContext context) {
    final info = _parseCallContent(content);
    final timeStr = DateFormat('h:mm a').format(createdAt.toLocal());

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: info.color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: info.color.withValues(alpha: 0.25)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(info.icon, size: 16, color: info.color),
              const SizedBox(width: 8),
              Text(
                info.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: info.color,
                ),
              ),
              if (info.duration != null) ...[
                Text(
                  ' · ${info.duration}',
                  style: TextStyle(fontSize: 12, color: info.color.withValues(alpha: 0.7)),
                ),
              ],
              const SizedBox(width: 10),
              Text(
                timeStr,
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static _CallInfo _parseCallContent(String content) {
    final isVideo = content.contains('_VIDEO_');
    String? duration;
    final colonIdx = content.lastIndexOf(':');
    if (colonIdx != -1 && colonIdx < content.length - 1 && !content.substring(colonIdx + 1).startsWith('//')) {
      duration = content.substring(colonIdx + 1).trim();
      if (duration.isEmpty) duration = null;
    }
    if (content.contains('_MISSED__')) {
      return _CallInfo(icon: isVideo ? LucideIcons.videoOff : LucideIcons.phoneOff, label: isVideo ? 'Missed Video Call' : 'Missed Audio Call', color: Colors.red.shade600, duration: duration);
    } else if (content.contains('_ENDED__')) {
      return _CallInfo(icon: isVideo ? LucideIcons.video : LucideIcons.phone, label: isVideo ? 'Video Call Ended' : 'Audio Call Ended', color: Colors.grey.shade600, duration: duration);
    } else if (content.contains('_ONGOING__')) {
      return _CallInfo(icon: isVideo ? LucideIcons.video : LucideIcons.phone, label: isVideo ? 'Video Call Ongoing' : 'Audio Call Ongoing', color: Colors.green.shade600, duration: duration);
    } else {
      return _CallInfo(icon: isVideo ? LucideIcons.video : LucideIcons.phone, label: isVideo ? 'Video Call Started' : 'You were in a huddle', color: const Color(0xFF2563EB), duration: duration);
    }
  }
}

class _CallInfo {
  final IconData icon;
  final String label;
  final Color color;
  final String? duration;
  const _CallInfo({required this.icon, required this.label, required this.color, this.duration});
}

class _DateHeader extends StatelessWidget {
  final DateTime date;

  const _DateHeader({required this.date});

  @override
  Widget build(BuildContext context) {
    String text;
    final now = DateTime.now();

    if (date.year == now.year && date.month == now.month && date.day == now.day) {
      text = 'Today';
    } else if (date.year == now.year && date.month == now.month && date.day == now.day - 1) {
      text = 'Yesterday';
    } else {
      text = DateFormat('MMMM d, y').format(date);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Row(
        children: [
          Expanded(child: Divider(color: Colors.grey.shade300)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              text,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Colors.grey.shade600,
              ),
            ),
          ),
          Expanded(child: Divider(color: Colors.grey.shade300)),
        ],
      ),
    );
  }
}

class _SoftwareDevTasksSidebar extends ConsumerWidget {
  const _SoftwareDevTasksSidebar({Key? key}) : super(key: key);

  Color _getPriorityColor(String priority) {
    switch (priority.toLowerCase()) {
      case 'high':
        return Colors.red;
      case 'medium':
        return Colors.orange;
      case 'low':
        return Colors.green;
      default:
        return Colors.grey;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasksAsync = ref.watch(softwareDevPendingTasksProvider);

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: context.isDarkMode 
              ? [const Color(0xFF0F172A), const Color(0xFF1E1B4B)]
              : [const Color(0xFFF0F9FF), const Color(0xFFEEF2FF)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border(
          left: BorderSide(
            color: Theme.of(context).dividerColor,
            width: 1,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: context.isDarkMode
                    ? [const Color(0xFF1E293B), const Color(0xFF0F172A)]
                    : [const Color(0xFFF8FAFC), const Color(0xFFF1F5F9)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              border: Border(
                bottom: BorderSide(
                  color: Theme.of(context).dividerColor,
                  width: 1,
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(LucideIcons.layoutDashboard, size: 20, color: AppColors.primary),
                ),
                const SizedBox(width: 12),
                Text(
                  'Pending Dev Tasks',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 18,
                    letterSpacing: -0.5,
                    color: context.adaptiveSlate900,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: tasksAsync.when(
              data: (groupedTasks) {
                if (groupedTasks.isEmpty) {
                  return Center(
                    child: Text(
                      'No pending tasks',
                      style: TextStyle(color: context.adaptiveSlate400),
                    ),
                  );
                }

                // Sort agents alphabetically, but put Archana first, Unassigned at the end
                final agents = groupedTasks.keys.toList()..sort((a, b) {
                  if (a == 'Archana') return -1;
                  if (b == 'Archana') return 1;
                  if (a == 'Unassigned') return 1;
                  if (b == 'Unassigned') return -1;
                  return a.compareTo(b);
                });

                return ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: agents.length,
                  itemBuilder: (context, index) {
                    final agent = agents[index];
                    final tasks = groupedTasks[agent]!;
                    
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: EdgeInsets.only(bottom: 16, top: index == 0 ? 0 : 28),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(2),
                                decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    colors: [Colors.indigo, Colors.purple],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  ),
                                ),
                                child: CircleAvatar(
                                  radius: 14,
                                  backgroundColor: context.isDarkMode ? Colors.indigo.shade900 : Colors.white,
                                  child: Text(
                                    agent.substring(0, 1).toUpperCase(),
                                    style: TextStyle(
                                      fontSize: 12, 
                                      color: context.isDarkMode ? Colors.indigo.shade300 : Colors.indigo.shade700, 
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                agent,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                  color: context.adaptiveSlate900,
                                  letterSpacing: 0.2,
                                ),
                              ),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: context.isDarkMode
                                      ? [Colors.blue.shade900.withOpacity(0.5), Colors.indigo.shade900.withOpacity(0.5)]
                                      : [Colors.blue.shade50, Colors.indigo.shade50],
                                  ),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: context.isDarkMode ? Colors.indigo.shade800 : Colors.indigo.shade100),
                                ),
                                child: Text(
                                  '${tasks.length} pending',
                                  style: TextStyle(
                                    fontSize: 11, 
                                    color: context.isDarkMode ? Colors.indigo.shade200 : Colors.indigo.shade700, 
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        ...tasks.map((task) {
                          final clientName = (task['clients'] as Map?)?['name'] ?? 'No Client';
                          final priority = task['priority']?.toString() ?? 'Normal';
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: InkWell(
                              onTap: () {
                                final taskId = task['id'];
                                if (taskId != null) {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => Scaffold(
                                        appBar: AppBar(title: const Text('Edit Task')),
                                        body: TaskEditScreen(taskId: int.parse(taskId.toString())),
                                      ),
                                    ),
                                  );
                                }
                              },
                              borderRadius: BorderRadius.circular(12),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                                  child: Container(
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: context.isDarkMode ? Colors.white.withOpacity(0.05) : Colors.white.withOpacity(0.6),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: context.isDarkMode ? Colors.white.withOpacity(0.1) : Colors.white.withOpacity(0.8)),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withOpacity(0.05),
                                          blurRadius: 10,
                                          offset: const Offset(0, 4),
                                        ),
                                      ],
                                    ),
                                    child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(LucideIcons.building2, size: 12, color: context.adaptiveSlate400),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            clientName,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: context.adaptiveSlate500,
                                              letterSpacing: 0.2,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: _getPriorityColor(priority).withOpacity(0.1),
                                            borderRadius: BorderRadius.circular(12),
                                            border: Border.all(color: _getPriorityColor(priority).withOpacity(0.2)),
                                          ),
                                          child: Text(
                                            priority.toUpperCase(),
                                            style: TextStyle(
                                              fontSize: 9,
                                              fontWeight: FontWeight.w800,
                                              color: _getPriorityColor(priority),
                                              letterSpacing: 0.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      task['description'] ?? 'No description provided.',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                        color: context.adaptiveSlate900,
                                        height: 1.4,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 12),
                                    Row(
                                      children: [
                                        Icon(LucideIcons.hash, size: 14, color: context.adaptiveSlate400),
                                        const SizedBox(width: 2),
                                        Text(
                                          '${task['id']} • ',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: context.adaptiveSlate500,
                                          ),
                                        ),
                                        Text(
                                          task['status']?.toString().toUpperCase() ?? 'UNKNOWN',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: context.adaptiveSlate500,
                                            letterSpacing: 0.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ],
                    );
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(
                child: Text('Error loading tasks: $err', style: const TextStyle(color: Colors.red)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
