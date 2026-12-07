import 'dart:async';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'package:uuid/uuid.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../domain/entities/chat_message.dart';
import '../../data/repositories/chat_repository.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../tickets/presentation/providers/ticket_provider.dart';
import '../../data/local/chat_cache_service.dart';
import '../../../../core/services/chat_sound_service.dart';
import 'custom_channel_provider.dart';

import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';
import '../../../../core/utils/storage_utils.dart';
part 'chat_provider.g.dart';

@riverpod
Future<List<ChatMessage>> globalMessageSearch(Ref ref, String query) async {
  if (query.isEmpty) return [];

  // Debounce for 300ms
  await Future.delayed(const Duration(milliseconds: 300));

  
  // We can just rely on Riverpod's built-in FutureProvider behavior which throws on unmount, or just let it query.
  
  final currentUserId = ref.read(authProvider)?.id;
  final client = Supabase.instance.client;
  
  // Escape query for ILIKE if needed, or just use %query%
  final q = query.replaceAll('%', '\\%').replaceAll('_', '\\_');
  
  var dbQuery = client.from('chat_messages').select()
      .or('content.ilike.%$q%,sender_name.ilike.%$q%');
      
  if (currentUserId != null) {
    // Only return messages where the user is allowed
    // E.g., public channels or DMs involving the user
    // We assume any message with receiver_id == null is public, or we explicitly allow sender/receiver matches.
    dbQuery = dbQuery.or('receiver_id.is.null,sender_id.eq.$currentUserId,receiver_id.eq.$currentUserId');
  }

  final response = await dbQuery.order('created_at', ascending: false).limit(10);
  
  return response.map((json) => ChatMessage.fromJson(json)).toList();
}

enum AttachmentUploadStatus { idle, uploading, sent, failed }

class AttachmentUploadState {
  final AttachmentUploadStatus status;
  final String? localPath;
  final String? error;
  final double progress;
  final VoidCallback? onRetry;

  const AttachmentUploadState({
    required this.status,
    this.localPath,
    this.error,
    this.progress = 0.0,
    this.onRetry,
  });
}

class AttachmentUploadStateNotifier extends Notifier<Map<String, AttachmentUploadState>> {
  @override
  Map<String, AttachmentUploadState> build() => {};

  void setUploadState(String messageId, AttachmentUploadState uploadState) {
    state = {...state, messageId: uploadState};
  }

  void removeUploadState(String messageId) {
    final newMap = Map<String, AttachmentUploadState>.from(state);
    newMap.remove(messageId);
    state = newMap;
  }
}

final attachmentUploadStateProvider = NotifierProvider<AttachmentUploadStateNotifier, Map<String, AttachmentUploadState>>(() {
  return AttachmentUploadStateNotifier();
});

final _chatCache = <String, List<ChatMessage>>{};
final _chatHasMoreCache = <String, bool>{};

class CurrentOpenChannelNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  @override
  set state(String? value) => super.state = value;
  void setChannel(String? channel) => state = channel;
}

final currentOpenChannelProvider =
    NotifierProvider<CurrentOpenChannelNotifier, String?>(() {
  return CurrentOpenChannelNotifier();
});

// ── Chat stream — keepAlive so it never resets on navigation ─────────────────
@Riverpod(keepAlive: true)
class ChatStream extends _$ChatStream {
  RealtimeChannel? _channelSub;
  RealtimeChannel? _receiptsSub;
  bool _hasMore = true;
  bool _isLoadingMore = false;
  bool _alive = true;
  bool _catchingUp = false;
  bool _isRealtimeConnected = false;
  Timer? _pollTimer;
  Timer? _resubscribeTimer;
  
  bool get isLoadingMore => _isLoadingMore;
  bool get hasMore => _hasMore;
  bool get isRealtimeConnected => _isRealtimeConnected;

  bool get _isThisChannelOpen {
    final open = ref.read(currentOpenChannelProvider);
    return open != null && open.trim().toLowerCase() == channel.trim().toLowerCase();
  }

  void _bindLifecycle() {
    _alive = true;
    _pollTimer?.cancel();
    _resubscribeTimer?.cancel();
    ref.onDispose(() {
      _alive = false;
      _pollTimer?.cancel();
      _resubscribeTimer?.cancel();
      _channelSub?.unsubscribe();
      _receiptsSub?.unsubscribe();
    });
  }

  void _listen(ChatRepository repository) {
    _channelSub?.unsubscribe();
    _receiptsSub?.unsubscribe();

    _channelSub = repository.subscribeToMessages(
      channelName: channel,
      onEvent: _handlePostgresEvent,
      onStatus: _onChannelStatus,
    );

    _receiptsSub = repository.subscribeToReadReceipts(
      channelName: channel,
      onEvent: _handleReadReceiptEvent,
    );
  }

  void _onChannelStatus(RealtimeSubscribeStatus status, Object? error) {
    if (!_alive) return;
    _isRealtimeConnected = (status == RealtimeSubscribeStatus.subscribed);
    if (status == RealtimeSubscribeStatus.subscribed) {
      _resubscribeTimer?.cancel();
      _resubscribeTimer = null;
      if (_isThisChannelOpen) {
        _catchUp();
      }
      return;
    }
    if (status == RealtimeSubscribeStatus.channelError ||
        status == RealtimeSubscribeStatus.timedOut ||
        status == RealtimeSubscribeStatus.closed) {
      _scheduleResubscribe();
    }
  }

  void _scheduleResubscribe() {
    if (!_alive || _resubscribeTimer != null) return;
    _resubscribeTimer = Timer(const Duration(seconds: 2), () {
      _resubscribeTimer = null;
      if (!_alive) return;
      _listen(ref.read(chatRepositoryProvider));
    });
  }

  void _startPolling() {
    _pollTimer?.cancel();
    // Poll continuously while this channel is actively open.
    // Realtime delivers with zero delay; this 3-second catch-up acts as an essential guarantee
    // against dropped WebSocket frames, sleeping background tabs, or Supabase RLS blips.
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!_alive || !_isThisChannelOpen) return;
      _catchUp();
    });
  }

  Future<void> _catchUp() async {
    if (!_alive || _catchingUp) return;
    _catchingUp = true;
    try {
      final repository = ref.read(chatRepositoryProvider);
      final myId = ref.read(authProvider)?.id;
      final latestMessages = await repository.getPaginatedMessages(
        currentUserId: myId,
        channelName: channel,
        limit: 25,
      );
      if (!_alive) return;
      if (latestMessages.isNotEmpty) {
        _mergeRemote(latestMessages);
      }
    } catch (e) {
      debugPrint('ChatStream catch-up error: $e');
    } finally {
      _catchingUp = false;
    }
  }

  void _mergeRemote(List<ChatMessage> incoming) {
    if (!_alive) return;
    final currentList = List<ChatMessage>.from(state.value ?? const <ChatMessage>[]);
    var changed = false;
    final newlyAdded = <ChatMessage>[];

    for (final message in incoming) {
      if (message.channel != channel) continue;
      // Keep DMs out of group rooms. Mis-tagged media (receiver set, channel left
      // as support-chat) used to show stickers/GIFs outside the intended DM.
      if (!isDmChannel(channel) &&
          message.receiverId != null &&
          message.receiverId!.trim().isNotEmpty) {
        continue;
      }
      if (message.content.contains('[MentionID:') ||
          message.content.toLowerCase().contains('you were mentioned in the support chat')) {
        continue;
      }
      final currentUserId = ref.read(authProvider)?.id;
      if (message.receiverId != null &&
          message.receiverId != currentUserId &&
          message.senderId != currentUserId) {
        continue;
      }

      final index = currentList.indexWhere((m) => m.id == message.id);
      if (index == -1) {
        currentList.add(message);
        newlyAdded.add(message);
        changed = true;
      } else if (currentList[index] != message) {
        currentList[index] = message;
        changed = true;
      }
    }

    if (changed) {
      currentList.sort((a, b) {
        final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
        return t != 0 ? t : a.id.compareTo(b.id);
      });
      _updateState(currentList);

      final newIds = newlyAdded.map((m) => m.id).toList();
      if (newIds.isNotEmpty) {
        ref.read(chatRepositoryProvider).fetchReceiptsForMessages(newIds).then((receipts) {
          if (_alive) ReadReceiptsTracker.injectReceipts(receipts);
        });
      }
    }
  }
  
  @override
  FutureOr<List<ChatMessage>> build(String channel) async {
    _bindLifecycle();
    final repository = ref.watch(chatRepositoryProvider);
    final myId = ref.watch(authProvider)?.id;
    
    // When the user opens or switches to this channel, catch up immediately
    ref.listen<String?>(currentOpenChannelProvider, (prev, next) {
      if (!_alive) return;
      if (next != null && next.trim().toLowerCase() == channel.trim().toLowerCase()) {
        _catchUp();
      }
    });

    // Subscribe to Realtime before/during fetch so new events are caught
    _listen(repository);
    
    final messages = await repository.getPaginatedMessages(
      currentUserId: myId,
      channelName: channel,
      limit: 30,
    );
    if (!_alive) return messages;
    _hasMore = messages.length == 30;
    
    final currentCache = _chatCache[channel] ?? [];
    final optimisticMessages = currentCache.where((c) => !messages.any((m) => m.id == c.id)).toList();
    final finalMessages = [...messages, ...optimisticMessages];
    finalMessages.sort((a, b) {
      final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
      return t != 0 ? t : a.id.compareTo(b.id);
    });
    
    final messageIds = finalMessages.map((m) => m.id).toList();
    if (messageIds.isNotEmpty) {
      final receipts = await repository.fetchReceiptsForMessages(messageIds);
      ReadReceiptsTracker.injectReceipts(receipts);
    }
    
    _updateState(finalMessages);
    _chatHasMoreCache[channel] = _hasMore;
    
    // Start fast polling fallback
    _startPolling();
    
    return finalMessages;
  }

  void _updateState(List<ChatMessage> newList) {
    state = AsyncData(newList);
    _chatCache[channel] = newList;
  }

  Future<void> loadMoreMessages({int limit = 10}) async {
    if (!_hasMore || _isLoadingMore) return;
    
    final currentList = state.value ?? [];
    if (currentList.isEmpty) return;

    final oldestMessageDate = currentList.first.createdAt;

    _isLoadingMore = true;
    state = AsyncData([...currentList]); // Force rebuild to show loading spinner

    try {
      final repository = ref.read(chatRepositoryProvider);
      final myId = ref.read(authProvider)?.id;
      final newMessages = await repository.getPaginatedMessages(
        currentUserId: myId,
        channelName: channel,
        limit: limit,
        before: oldestMessageDate,
      );

      _hasMore = newMessages.length == limit;
      _chatHasMoreCache[channel] = _hasMore;
      
      if (newMessages.isNotEmpty) {
        final updatedList = [...newMessages, ...currentList];
        
        final messageIds = newMessages.map((m) => m.id).toList();
        final receipts = await repository.fetchReceiptsForMessages(messageIds);
        ReadReceiptsTracker.injectReceipts(receipts);
        
        _isLoadingMore = false;
        _updateState(updatedList);
        return;
      }
    } catch (e) {
      debugPrint('Error loading more messages: $e');
    }
    
    _isLoadingMore = false;
    state = AsyncData([...currentList]); // Force rebuild to hide loading spinner
  }

  void _handleReadReceiptEvent(PostgresChangePayload payload) {
    if (payload.eventType == PostgresChangeEvent.insert || payload.eventType == PostgresChangeEvent.update) {
      final record = payload.newRecord;
      final msgId = record['message_id']?.toString();
      final userId = record['user_id']?.toString();
      if (msgId != null && userId != null) {
        ReadReceiptsTracker.injectReceipt(msgId, userId);
      }
    }
  }

  void _handlePostgresEvent(PostgresChangePayload payload) {
    if (payload.eventType == PostgresChangeEvent.insert) {
      final newMsg = ChatMessage.tryParseRecord(payload.newRecord);
      if (newMsg == null) return;
      if (newMsg.channel != channel) return;
      if (!isDmChannel(channel) &&
          newMsg.receiverId != null &&
          newMsg.receiverId!.trim().isNotEmpty) {
        return;
      }
      if (newMsg.content.contains('[MentionID:') ||
          newMsg.content.toLowerCase().contains('you were mentioned in the support chat')) {
        return;
      }

      final currentUserId = ref.read(authProvider)?.id;
      // If targeted to a specific recipient, only show if current user is the recipient or sender
      if (newMsg.receiverId != null &&
          newMsg.receiverId != currentUserId &&
          newMsg.senderId != currentUserId) {
        return;
      }

      final currentList = List<ChatMessage>.from(state.value ?? const <ChatMessage>[]);
      final index = currentList.indexWhere((m) => m.id == newMsg.id);
      if (index == -1) {
        currentList.add(newMsg);
        currentList.sort((a, b) {
          final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
          return t != 0 ? t : a.id.compareTo(b.id);
        });
        _updateState(currentList);
        
        // Fire notification for custom channels (not support-chat or all-aroundtally)
        final isFromCurrentUser = currentUserId != null && 
            newMsg.senderId.trim().toLowerCase() == currentUserId.trim().toLowerCase();
        
        if (!isFromCurrentUser && 
            channel != 'support-chat' && 
            channel != 'all-aroundtally') {
          const allowedSalesChannelIds = {
            '14db36db-0cb9-44ef-8032-d9610b3bc797',
            'b77b3738-4dfc-4515-a1fd-d6fb170423f4',
            'd8aa6435-9e02-4bab-9acc-ae1f5f3d6a1c',
            '5a06a8df-97f1-4dbf-bc13-9724a3c779c1',
            'd9572a84-762b-4c8b-8ef5-7da0345e3ea8',
            '0a5aeeb8-9544-4dc8-920f-e26c192b0dd3',
            'f3b54de6-0372-4648-ad87-3e98089efc2d',
          };
          const allowedAroundTallyChannelIds = {
            'd7a9e726-9520-4cc8-95a6-b38a4afd1d7b',
            'dedce60a-56bd-49fd-bbe2-f88534b8e36f',
          };
          final isRestricted = allowedAroundTallyChannelIds.contains(currentUserId);

          if (channel == 'sales-channel' || channel == 'sales-team') {
            final isSalesMember = currentUserId != null &&
                allowedSalesChannelIds.contains(currentUserId) &&
                !isRestricted;
            if (isSalesMember) {
              ref.read(customChannelNewMessageEventProvider.notifier).notify(newMsg);
              ChatSoundService.playPing();
            }
          } else if (channel == 'mobile-app-sales') {
            final currentUser = ref.read(authProvider);
            final fullName = currentUser?.fullName.toLowerCase() ?? '';
            final username = currentUser?.username.toLowerCase() ?? '';
            final isMobileAppSalesMember = currentUser?.isMarketingAI == true ||
                fullName.contains('parvathy') || username.contains('parvathy') ||
                fullName.contains('parvathi') || username.contains('parvathi') ||
                fullName.contains('anjali') || username.contains('anjali') ||
                fullName.contains('sidharth') || username.contains('sidharth') ||
                fullName.contains('rinsiya') || username.contains('rinsiya') ||
                fullName.contains('athira') || username.contains('athira') ||
                fullName.contains('vismaya') || username.contains('vismaya');
            if (isMobileAppSalesMember) {
              ref.read(customChannelNewMessageEventProvider.notifier).notify(newMsg);
              ChatSoundService.playPing();
            }
          } else {
            // This is a custom channel message from someone else
            // Only notify if current user is actually a member of this channel
            final channels = ref.read(customChannelsProvider).value ?? [];
            final currentChannel = channels.where((c) => c.id == channel).firstOrNull;

            bool isSalesRestricted = false;
            if (currentChannel != null && currentChannel.name.toLowerCase().contains('sales')) {
              if (currentUserId == null || !allowedSalesChannelIds.contains(currentUserId) || isRestricted) {
                isSalesRestricted = true;
              }
            }

            final isMember = !isSalesRestricted &&
                currentChannel != null && 
                (currentChannel.memberIds.contains(currentUserId) || currentChannel.createdBy == currentUserId);
            if (isMember) {
              ref.read(customChannelNewMessageEventProvider.notifier).notify(newMsg);
              ChatSoundService.playPing();
            }
          }
        }
      } else if (currentList[index] != newMsg) {
        currentList[index] = newMsg;
        _updateState(currentList);
      }
    } else if (payload.eventType == PostgresChangeEvent.update) {
      final updatedMsg = ChatMessage.tryParseRecord(payload.newRecord);
      if (updatedMsg == null || updatedMsg.channel != channel) return;
      if (!isDmChannel(channel) &&
          updatedMsg.receiverId != null &&
          updatedMsg.receiverId!.trim().isNotEmpty) {
        return;
      }

      final currentUserId = ref.read(authProvider)?.id;
      if (updatedMsg.receiverId != null &&
          updatedMsg.receiverId != currentUserId &&
          updatedMsg.senderId != currentUserId) {
        return;
      }

      final currentList = state.value ?? [];
      final index = currentList.indexWhere((m) => m.id == updatedMsg.id);
      if (index != -1) {
        final newList = List<ChatMessage>.from(currentList);
        newList[index] = updatedMsg;
        _updateState(newList);
      }
    } else if (payload.eventType == PostgresChangeEvent.delete) {
      final deletedId = payload.oldRecord['id'] as String?;
      if (deletedId != null) {
        ref.read(chatCacheServiceProvider).removeMessage(channel, deletedId);
        final currentList = state.value ?? [];
        if (currentList.any((m) => m.id == deletedId)) {
          _updateState(currentList.where((m) => m.id != deletedId).toList());
        }
      }
    }
  }

  void injectOptimisticMessage(ChatMessage message) {
    ref.read(chatCacheServiceProvider).upsertMessage(channel, message);
    final currentList = List<ChatMessage>.from(state.value ?? const <ChatMessage>[]);
    final index = currentList.indexWhere((m) => m.id == message.id);
    if (index == -1) {
      currentList.add(message);
      currentList.sort((a, b) {
        final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
        return t != 0 ? t : a.id.compareTo(b.id);
      });
      _updateState(currentList);
    } else {
      currentList[index] = message;
      _updateState(currentList);
    }
  }

  void updateMessageFileUrl(String messageId, String newFileUrl, [String? newFileName, String? newFileType]) {
    final currentList = state.value ?? [];
    final index = currentList.indexWhere((m) => m.id == messageId);
    if (index != -1) {
      final newList = List<ChatMessage>.from(currentList);
      final oldMsg = newList[index];
      newList[index] = oldMsg.copyWith(
        fileUrl: newFileUrl,
        fileName: newFileName ?? oldMsg.fileName,
        fileType: newFileType ?? oldMsg.fileType,
      );
      _updateState(newList);
    }
  }

  void removeMessageImmediately(String messageId) {
    ref.read(chatCacheServiceProvider).removeMessage(channel, messageId);
    final currentList = state.value ?? [];
    if (currentList.any((m) => m.id == messageId)) {
      _updateState(currentList.where((m) => m.id != messageId).toList());
    }
  }

  void optimisticEdit(String messageId, String newContent) {
    final currentList = state.value ?? [];
    final index = currentList.indexWhere((m) => m.id == messageId);
    if (index != -1) {
      final newList = List<ChatMessage>.from(currentList);
      final oldMsg = newList[index];
      newList[index] = oldMsg.copyWith(
        content: newContent,
        isEdited: true,
        editedAt: DateTime.now().toUtc(),
      );
      _updateState(newList);
    }
  }

  void optimisticDelete(String messageId) {
    final currentList = state.value ?? [];
    final index = currentList.indexWhere((m) => m.id == messageId);
    if (index != -1) {
      final newList = List<ChatMessage>.from(currentList);
      final oldMsg = newList[index];
      newList[index] = oldMsg.copyWith(isDeleted: true, content: '');
      _updateState(newList);
    }
  }

  Future<void> loadMore() async {
    if (!_hasMore || _isLoadingMore) return;
    _isLoadingMore = true;
    try {
      final currentList = state.value ?? [];
      if (currentList.isEmpty) return;

      final oldestMsg = currentList.first;
      final repository = ref.read(chatRepositoryProvider);
      final olderMessages = await repository.getPaginatedMessages(
        channelName: channel,
        before: oldestMsg.createdAt,
        limit: 30,
      );

      if (olderMessages.length < 30) {
        _hasMore = false;
        _chatHasMoreCache[channel] = false;
      }
      
      final messageIds = olderMessages.map((m) => m.id).toList();
      if (messageIds.isNotEmpty) {
        final receipts = await repository.fetchReceiptsForMessages(messageIds);
        ReadReceiptsTracker.injectReceipts(receipts);
      }
      
      _updateState([...olderMessages, ...currentList]);
    } finally {
      _isLoadingMore = false;
    }
  }

  void refresh() {
    ref.invalidateSelf();
  }

  Future<void> softRefresh() async {
    _listen(ref.read(chatRepositoryProvider));
    await _catchUp();
  }
}

final _dmCache = <String, List<ChatMessage>>{};
final _dmHasMoreCache = <String, bool>{};

// ── DM Chat stream — keepAlive so it never resets on navigation ──────────────
@Riverpod(keepAlive: true)
class DmStream extends _$DmStream {
  RealtimeChannel? _channelSub;
  RealtimeChannel? _receiptsSub;
  bool _hasMore = true;
  bool _isLoadingMore = false;
  bool _alive = true;
  bool _acceptEvents = false;
  bool _catchingUp = false;
  bool _syncingReceipts = false;
  Timer? _pollTimer;
  Timer? _receiptTimer;
  Timer? _resubscribeTimer;
  final List<PostgresChangePayload> _eventBuffer = [];
  
  bool get isLoadingMore => _isLoadingMore;
  bool get hasMore => _hasMore;

  void _bindLifecycle() {
    _alive = true;
    _acceptEvents = false;
    _eventBuffer.clear();
    _pollTimer?.cancel();
    _receiptTimer?.cancel();
    _resubscribeTimer?.cancel();
    ref.onDispose(() {
      _alive = false;
      _acceptEvents = false;
      _pollTimer?.cancel();
      _receiptTimer?.cancel();
      _resubscribeTimer?.cancel();
      _channelSub?.unsubscribe();
      _receiptsSub?.unsubscribe();
    });
  }

  void _listen(ChatRepository repository, String myId) {
    _channelSub?.unsubscribe();
    _receiptsSub?.unsubscribe();
    _channelSub = repository.subscribeToMessages(
      channelName: 'dm',
      currentUserId: myId,
      chatPartnerId: chatPartnerId,
      onEvent: _handlePostgresEvent,
      onStatus: _onChannelStatus,
    );
    _receiptsSub = repository.subscribeToReadReceipts(
      channelName: 'dm',
      currentUserId: myId,
      chatPartnerId: chatPartnerId,
      onEvent: _handleReadReceiptEvent,
    );
  }

  void _onChannelStatus(RealtimeSubscribeStatus status, Object? error) {
    if (!_alive) return;
    if (status == RealtimeSubscribeStatus.subscribed) {
      _resubscribeTimer?.cancel();
      _resubscribeTimer = null;
      _catchUp();
      return;
    }
    if (status == RealtimeSubscribeStatus.channelError ||
        status == RealtimeSubscribeStatus.timedOut ||
        status == RealtimeSubscribeStatus.closed) {
      _scheduleResubscribe();
    }
  }

  void _scheduleResubscribe() {
    if (!_alive || _resubscribeTimer != null) return;
    _resubscribeTimer = Timer(const Duration(seconds: 2), () {
      _resubscribeTimer = null;
      if (!_alive) return;
      final myId = ref.read(authProvider)?.id;
      if (myId == null) return;
      _listen(ref.read(chatRepositoryProvider), myId);
    });
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!_alive) return;
      final open = ref.read(currentOpenConversationProvider)?.trim().toLowerCase();
      if (open == null || open != chatPartnerId.trim().toLowerCase()) return;
      _catchUp();
    });
  }

  bool get _isThisConversationOpen {
    final open = ref.read(currentOpenConversationProvider)?.trim().toLowerCase();
    return open != null && open == chatPartnerId.trim().toLowerCase();
  }

  void _startReceiptPolling() {
    _receiptTimer?.cancel();
    _receiptTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (!_alive || !_acceptEvents || !_isThisConversationOpen) return;
      final myId = ref.read(authProvider)?.id;
      if (myId == null) return;
      try {
        await _syncReadReceipts(myId);
      } catch (e) {
        debugPrint('DM read-receipt sync failed: $e');
      }
    });
  }

  bool _belongsToConversation(ChatMessage message, String myId) {
    if (!isDmChannel(message.channel)) return false;
    final normalizedMyId = myId.trim().toLowerCase();
    final normalizedPartnerId = chatPartnerId.trim().toLowerCase();
    final normalizedSenderId = message.senderId.trim().toLowerCase();
    final normalizedReceiverId = message.receiverId?.trim().toLowerCase();
    return (normalizedSenderId == normalizedMyId && normalizedReceiverId == normalizedPartnerId) ||
        (normalizedSenderId == normalizedPartnerId && normalizedReceiverId == normalizedMyId);
  }

  void _rememberAndNotifyEngine(ChatMessage message) {
    ref.read(dmConversationsProvider.notifier).observeRemoteMessage(message);
  }
  
  @override
  FutureOr<List<ChatMessage>> build(String chatPartnerId) async {
    _bindLifecycle();
    final repository = ref.watch(chatRepositoryProvider);
    final myId = ref.watch(authProvider)?.id;
    if (myId == null) return [];

    // When the user opens or switches to this conversation, catch up immediately
    ref.listen<String?>(currentOpenConversationProvider, (prev, next) {
      if (!_alive) return;
      if (next != null && next.trim().toLowerCase() == chatPartnerId.trim().toLowerCase()) {
        _catchUp();
      }
    });

    final cacheKey = '${myId}_$chatPartnerId';
    final currentCache = _dmCache[cacheKey] ?? [];

    // Subscribe before the fetch so inserts that land during the query are buffered.
    _listen(repository, myId);
    
    final messages = await repository.getPaginatedMessages(
      currentUserId: myId,
      chatPartnerId: chatPartnerId,
      limit: 30,
    );
    if (!_alive) return messages;

    _hasMore = messages.length == 30;

    final optimisticMessages = currentCache.where((c) => !messages.any((m) => m.id == c.id)).toList();
    final finalMessages = [...messages, ...optimisticMessages];
    finalMessages.sort((a, b) {
      final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
      return t != 0 ? t : a.id.compareTo(b.id);
    });

    final messageIds = finalMessages.map((m) => m.id).toList();
    if (messageIds.isNotEmpty) {
      final receipts = await repository.fetchReceiptsForMessages(messageIds);
      ReadReceiptsTracker.injectReceipts(receipts);
    }
    
    _dmCache[cacheKey] = finalMessages;
    _dmHasMoreCache[cacheKey] = _hasMore;

    // Riverpod commits the returned list after this future completes. Accept
    // live events on the next event-loop turn so that commit cannot wipe them.
    Future(() {
      if (!_alive) return;
      _acceptEvents = true;
      final pending = List<PostgresChangePayload>.from(_eventBuffer);
      _eventBuffer.clear();
      for (final payload in pending) {
        _handlePostgresEvent(payload);
      }
      _startPolling();
      _startReceiptPolling();
      _catchUp();
    });
    
    return finalMessages;
  }

  void refresh() {
    ref.invalidateSelf();
  }

  Future<void> softRefresh({bool force = true}) async {
    await _catchUp(reconnect: true, force: force);
  }

  Future<void> _catchUp({bool reconnect = false, bool force = false}) async {
    if (!_alive) return;
    if (!force && (_catchingUp || !_acceptEvents)) return;
    final myId = ref.read(authProvider)?.id;
    if (myId == null) return;
    _acceptEvents = true; // Ensure events are accepted once user is authenticated
    final repository = ref.read(chatRepositoryProvider);
    _catchingUp = true;
    try {
      if (reconnect || _channelSub == null) {
        _listen(repository, myId);
      }
      final messages = await repository.getPaginatedMessages(
        currentUserId: myId,
        chatPartnerId: chatPartnerId,
        limit: 50,
      );
      if (!_alive) return;
      _mergeRemote(messages, myId);
      await _syncReadReceipts(myId);
    } catch (e) {
      debugPrint('DM stream catch-up failed: $e');
    } finally {
      _catchingUp = false;
    }
  }

  /// Pulls the other person's read receipts for messages that still show a
  /// single tick, so the blue double tick updates without a full refresh.
  Future<void> _syncReadReceipts(String myId) async {
    if (!_alive || _syncingReceipts) return;
    final messages = state.value ?? const <ChatMessage>[];
    final myNorm = myId.trim().toLowerCase();
    final partnerNorm = chatPartnerId.trim().toLowerCase();
    final pendingIds = messages
        .where((m) =>
            !m.id.startsWith('temp_') &&
            m.senderId.trim().toLowerCase() == myNorm &&
            !ReadReceiptsTracker.getReadBy(m.id).contains(partnerNorm))
        .map((m) => m.id)
        .toList();
    if (pendingIds.isEmpty) return;
    _syncingReceipts = true;
    try {
      final receipts = await ref.read(chatRepositoryProvider).fetchReceiptsForMessages(pendingIds);
      if (_alive) ReadReceiptsTracker.injectReceipts(receipts);
    } finally {
      _syncingReceipts = false;
    }
  }

  void _mergeRemote(List<ChatMessage> incoming, String myId) {
    if (!_alive) return;
    final currentList = List<ChatMessage>.from(state.value ?? const <ChatMessage>[]);
    var changed = false;
    for (final message in incoming) {
      if (!_belongsToConversation(message, myId)) continue;
      final index = currentList.indexWhere((m) => m.id == message.id);
      if (index == -1) {
        currentList.add(message);
        changed = true;
        _rememberAndNotifyEngine(message);
      } else if (currentList[index] != message) {
        currentList[index] = message;
        changed = true;
      }
    }
    if (!changed) return;
    currentList.sort((a, b) {
      final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
      return t != 0 ? t : a.id.compareTo(b.id);
    });
    _updateState(currentList);
  }

  void _updateState(List<ChatMessage> newList) {
    state = AsyncData(newList);
    final myId = ref.read(authProvider)?.id;
    if (myId != null) {
      final cacheKey = '${myId}_$chatPartnerId';
      _dmCache[cacheKey] = newList;
    }
  }

  void _handleReadReceiptEvent(PostgresChangePayload payload) {
    if (payload.eventType == PostgresChangeEvent.insert || payload.eventType == PostgresChangeEvent.update) {
      final record = payload.newRecord;
      final msgId = record['message_id']?.toString();
      final userId = record['user_id']?.toString();
      if (msgId != null && userId != null) {
        ReadReceiptsTracker.injectReceipt(msgId, userId);
      }
    }
  }

  void _handlePostgresEvent(PostgresChangePayload payload) {
    if (!_acceptEvents) {
      _eventBuffer.add(payload);
      return;
    }
    final myId = ref.read(authProvider)?.id;
    if (myId == null) return;

    if (payload.eventType == PostgresChangeEvent.insert ||
        payload.eventType == PostgresChangeEvent.update) {
      print('Postgres ${payload.eventType} received for DM!');
      final newMsg = ChatMessage.tryParseRecord(payload.newRecord);
      if (newMsg == null || !_belongsToConversation(newMsg, myId)) return;

      final currentList = List<ChatMessage>.from(state.value ?? const <ChatMessage>[]);
      final index = currentList.indexWhere((m) => m.id == newMsg.id);
      if (index == -1) {
        currentList.add(newMsg);
        currentList.sort((a, b) {
          final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
          return t != 0 ? t : a.id.compareTo(b.id);
        });
        _updateState(currentList);
        _rememberAndNotifyEngine(newMsg);
      } else if (currentList[index] != newMsg) {
        currentList[index] = newMsg;
        _updateState(currentList);
      }
    } else if (payload.eventType == PostgresChangeEvent.delete) {
      final deletedId = payload.oldRecord['id'] as String?;
      if (deletedId != null) {
        final myId = ref.read(authProvider)?.id;
        if (myId != null) {
          final cacheKey = '${myId}_$chatPartnerId';
          ref.read(chatCacheServiceProvider).removeMessage(cacheKey, deletedId);
        }
        final currentList = state.value ?? [];
        if (currentList.any((m) => m.id == deletedId)) {
          _updateState(currentList.where((m) => m.id != deletedId).toList());
        }
      }
    }
  }

  void injectOptimisticMessage(ChatMessage message) {
    final myId = ref.read(authProvider)?.id;
    if (myId != null) {
      final cacheKey = '${myId}_$chatPartnerId';
      ref.read(chatCacheServiceProvider).upsertMessage(cacheKey, message);
    }
    final currentList = List<ChatMessage>.from(state.value ?? const <ChatMessage>[]);
    final index = currentList.indexWhere((m) => m.id == message.id);
    if (index == -1) {
      currentList.add(message);
      currentList.sort((a, b) {
        final t = a.createdAt.toUtc().compareTo(b.createdAt.toUtc());
        return t != 0 ? t : a.id.compareTo(b.id);
      });
      _updateState(currentList);
    } else {
      currentList[index] = message;
      _updateState(currentList);
    }
    ref.read(dmConversationsProvider.notifier).onOptimisticMessageSent(message);
  }

  void updateMessageFileUrl(String messageId, String newFileUrl, [String? newFileName, String? newFileType]) {
    final currentList = state.value ?? [];
    final index = currentList.indexWhere((m) => m.id == messageId);
    if (index != -1) {
      final newList = List<ChatMessage>.from(currentList);
      final oldMsg = newList[index];
      newList[index] = oldMsg.copyWith(
        fileUrl: newFileUrl,
        fileName: newFileName ?? oldMsg.fileName,
        fileType: newFileType ?? oldMsg.fileType,
      );
      _updateState(newList);
    }
  }

  void removeMessageImmediately(String messageId) {
    final myId = ref.read(authProvider)?.id;
    if (myId != null) {
      final cacheKey = '${myId}_$chatPartnerId';
      ref.read(chatCacheServiceProvider).removeMessage(cacheKey, messageId);
    }
    final currentList = state.value ?? [];
    if (currentList.any((m) => m.id == messageId)) {
      _updateState(currentList.where((m) => m.id != messageId).toList());
    }
  }

  void optimisticEdit(String messageId, String newContent) {
    final currentList = state.value ?? [];
    final index = currentList.indexWhere((m) => m.id == messageId);
    if (index != -1) {
      final newList = List<ChatMessage>.from(currentList);
      final oldMsg = newList[index];
      newList[index] = oldMsg.copyWith(
        content: newContent,
        isEdited: true,
        editedAt: DateTime.now().toUtc(),
      );
      _updateState(newList);
    }
  }

  void optimisticDelete(String messageId) {
    final currentList = state.value ?? [];
    final index = currentList.indexWhere((m) => m.id == messageId);
    if (index != -1) {
      final newList = List<ChatMessage>.from(currentList);
      final oldMsg = newList[index];
      newList[index] = oldMsg.copyWith(isDeleted: true, content: '');
      _updateState(newList);
    }
  }

  Future<void> loadMore() async {
    if (!_hasMore || _isLoadingMore) return;
    _isLoadingMore = true;
    try {
      final currentList = state.value ?? [];
      if (currentList.isEmpty) return;

      final oldestMsg = currentList.first;
      final repository = ref.read(chatRepositoryProvider);
      final myId = ref.read(authProvider)?.id;
    
    final olderMessages = await repository.getPaginatedMessages(
      currentUserId: myId,
      chatPartnerId: chatPartnerId,
      before: oldestMsg.createdAt,
      limit: 30,
    );

    if (olderMessages.length < 30) {
      _hasMore = false;
      if (myId != null) {
        final cacheKey = '${myId}_$chatPartnerId';
        _dmHasMoreCache[cacheKey] = false;
      }
    }
    
    final messageIds = olderMessages.map((m) => m.id).toList();
    if (messageIds.isNotEmpty) {
      final receipts = await repository.fetchReceiptsForMessages(messageIds);
      ReadReceiptsTracker.injectReceipts(receipts);
    }
    
    _updateState([...olderMessages, ...currentList]);
    } finally {
      _isLoadingMore = false;
    }
  }
}

// ── Last-seen timestamp per user, persisted in SharedPreferences ─────────────
@Riverpod(keepAlive: true)
class ChatLastSeen extends _$ChatLastSeen {
  static const _lastViewedKey = 'chat_last_viewed_at';

  @override
  Future<DateTime> build() async {
    final myId = ref.watch(authProvider)?.id;
    if (myId == null) return DateTime.now().toUtc();

    final prefs = await SharedPreferences.getInstance();
    final key = '${_lastViewedKey}_$myId';
    final lastViewedStr = prefs.getString(key);

    if (lastViewedStr != null) {
      return DateTime.parse(lastViewedStr).toUtc();
    }

    // First login — treat everything currently in the DB as already read
    // by setting lastSeen to the latest message timestamp (or now if no
    // messages). This prevents the badge and toasts from firing for all
    // First login — treat everything currently in the DB as already read so
    // the badge and toasts don't fire for all historical messages.
    var messages = ref.read(chatStreamProvider('support-chat')).asData?.value;
    if (messages == null) {
      try {
        messages = await ref.read(chatStreamProvider('support-chat').future);
      } catch (_) {
        messages = [];
      }
    }

    final DateTime baseline;
    if (messages != null && messages.isNotEmpty) {
      baseline = messages.last.createdAt.toUtc().add(
        const Duration(milliseconds: 500),
      );
    } else {
      baseline = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    }
    await prefs.setString(key, baseline.toIso8601String());
    return baseline;
  }

  Future<void> updateLastSeen(DateTime timestamp, {String? userId}) async {
    final activeUserId = ref.read(authProvider)?.id;
    final targetUserId = userId ?? activeUserId;
    if (targetUserId == null) return;

    final next = timestamp.toUtc();

    // Update in-memory state for the active user (only move forward)
    if (targetUserId == activeUserId) {
      final current =
          state.value ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      if (next.isAfter(current)) {
        state = AsyncData(next);
      }
    }

    // Persist — only write if newer than what's stored
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '${_lastViewedKey}_$targetUserId';
      final existing = prefs.getString(key);
      if (existing == null || next.isAfter(DateTime.parse(existing).toUtc())) {
        await prefs.setString(key, next.toIso8601String());
      }
    } catch (_) {}
  }
}

// ── Unread count — keepAlive so badge stays correct across navigation ─────────
@Riverpod(keepAlive: true)
class ChatUnreadCount extends _$ChatUnreadCount {
  @override
  int build() {
    final myId = ref.watch(authProvider)?.id;
    if (myId == null) return 0;

    final messagesAsync = ref.watch(chatStreamProvider('support-chat'));
    final lastSeenAsync = ref.watch(chatLastSeenProvider);

    // Set up callback to invalidate when tracker changes
    void listener() {
      ref.invalidateSelf();
    }
    ReadReceiptsTracker.addListener(listener);
    ref.onDispose(() {
      ReadReceiptsTracker.removeListener(listener);
    });

    // Don't calculate unread count until lastSeen has loaded.
    // Otherwise every message appears unread on app restart.
    if (lastSeenAsync.isLoading) return 0;

    return messagesAsync.maybeWhen(
      data: (messages) {
        if (messages.isEmpty) return 0;
        final normalizedMyId = myId.toString().trim().toLowerCase();
        final lastSeen = lastSeenAsync.value;

        final unreadCount = messages.where((m) {
          if (m.senderId.trim().toLowerCase() == normalizedMyId) return false;

          // Primary: messages older than or equal to lastSeen are read
          if (lastSeen != null && !m.createdAt.toUtc().isAfter(lastSeen)) {
            return false;
          }

          // Secondary: explicit per-message read receipt
          final readBy = ReadReceiptsTracker.getReadBy(m.id);
          if (readBy.contains(normalizedMyId)) return false;

          return true;
        }).length;

        return unreadCount;
      },
      orElse: () => 0,
    );
  }

  /// Call this when the user opens the chat page.
  Future<void> markAsRead({DateTime? timestamp}) async {
    final myId = ref.read(authProvider)?.id;
    if (myId == null) return;

    DateTime effectiveTimestamp;

    if (timestamp != null) {
      effectiveTimestamp = timestamp;
    } else {
      final messages = ref.read(chatStreamProvider('support-chat')).asData?.value;
      if (messages != null && messages.isNotEmpty) {
        effectiveTimestamp = messages.last.createdAt;
      } else {
        effectiveTimestamp = DateTime.now().toUtc();
      }
    }

    // Add a small buffer so messages at the exact same millisecond are covered
    final safeTimestamp = effectiveTimestamp.toUtc().add(
      const Duration(milliseconds: 500),
    );

    await ref
        .read(chatLastSeenProvider.notifier)
        .updateLastSeen(safeTimestamp, userId: myId);

    // Also update in ReadReceiptsTracker for per-user tracking
    await ReadReceiptsTracker.updateUserLastSeen(myId, safeTimestamp);

    // Mark all visible messages as read in the read receipts tracker
    final messages = ref.read(chatStreamProvider('support-chat')).asData?.value ?? [];
    for (final message in messages) {
      if (message.senderId != myId) {
        // Only mark messages from others as read
        await ReadReceiptsTracker.markAsRead(message.id, myId);
      }
    }
  }
}

// ── New-message event for toast notifications ─────────────────────────────────
@Riverpod(keepAlive: true)
class ChatNewMessageEvent extends _$ChatNewMessageEvent {
  // Track IDs we've already notified so re-registering listeners never
  // re-fires for the same message (happens on every navigation rebuild or
  // provider re-creation within the same session).
  static final Set<String> _notifiedIds = {};

  @override
  ChatMessage? build() => null;

  /// Only fires if this message hasn't been notified before in this session
  /// AND the message is newer than the user's last-seen timestamp.
  void notify(ChatMessage message) {
    if (_notifiedIds.contains(message.id)) return;

    // Extra guard: never toast a message the user has already "seen"
    // (i.e. it was present before they logged in this session).
    final lastSeenAsync = ref.read(chatLastSeenProvider);
    final lastSeen = lastSeenAsync.value;
    if (lastSeen != null && !message.createdAt.toUtc().isAfter(lastSeen)) {
      _notifiedIds.add(message.id);
      return;
    }

    _notifiedIds.add(message.id);
    Future(() => state = message);
  }

  void clear() => state = null;

  /// Call on logout to reset the notified-IDs set for the next user.
  static void resetSession() => _notifiedIds.clear();
}

// ── DM new-message event — fires a toast for incoming direct messages ─────────
@Riverpod(keepAlive: true)
class DmNewMessageEvent extends _$DmNewMessageEvent {
  static final Set<String> _notifiedIds = {};

  @override
  ChatMessage? build() => null;

  void notify(ChatMessage message) {
    if (_notifiedIds.contains(message.id)) return;
    _notifiedIds.add(message.id);
    Future(() => state = message);
  }

  void clear() => state = null;

  static void resetSession() => _notifiedIds.clear();
}

// ── Custom channel new-message event — fires a toast for custom channel messages
@Riverpod(keepAlive: true)
class CustomChannelNewMessageEvent extends _$CustomChannelNewMessageEvent {
  static final Set<String> _notifiedIds = {};

  @override
  ChatMessage? build() => null;

  void notify(ChatMessage message) {
    if (_notifiedIds.contains(message.id)) return;
    _notifiedIds.add(message.id);
    Future(() => state = message);
  }

  void clear() => state = null;

  static void resetSession() => _notifiedIds.clear();
}

// ════════════════════════════════════════════════════════════════════════════
// All-AroundTally channel — read state & notifications (mirrors support chat)
// ════════════════════════════════════════════════════════════════════════════
const String kAllAroundTallyChannel = 'all-aroundtally';

// ── Last-seen timestamp for all-aroundtally, persisted in SharedPreferences ──
@Riverpod(keepAlive: true)
class AllAroundTallyLastSeen extends _$AllAroundTallyLastSeen {
  static const _lastViewedKey = 'aroundtally_last_viewed_at';

  @override
  Future<DateTime> build() async {
    final myId = ref.watch(authProvider)?.id;
    if (myId == null) return DateTime.now().toUtc();

    final prefs = await SharedPreferences.getInstance();
    final key = '${_lastViewedKey}_$myId';
    final lastViewedStr = prefs.getString(key);

    if (lastViewedStr != null) {
      return DateTime.parse(lastViewedStr).toUtc();
    }

    // First login — treat everything currently in the DB as already read so
    // the badge and toasts don't fire for all historical messages.
    var messages =
        ref.read(chatStreamProvider(kAllAroundTallyChannel)).asData?.value;
    if (messages == null) {
      try {
        messages = await ref.read(chatStreamProvider(kAllAroundTallyChannel).future);
      } catch (_) {
        messages = [];
      }
    }

    final DateTime baseline;
    if (messages != null && messages.isNotEmpty) {
      baseline = messages.last.createdAt.toUtc().add(
        const Duration(milliseconds: 500),
      );
    } else {
      baseline = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    }
    await prefs.setString(key, baseline.toIso8601String());
    return baseline;
  }

  Future<void> updateLastSeen(DateTime timestamp, {String? userId}) async {
    final activeUserId = ref.read(authProvider)?.id;
    final targetUserId = userId ?? activeUserId;
    if (targetUserId == null) return;

    final next = timestamp.toUtc();

    if (targetUserId == activeUserId) {
      final current =
          state.value ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      if (next.isAfter(current)) {
        state = AsyncData(next);
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '${_lastViewedKey}_$targetUserId';
      final existing = prefs.getString(key);
      if (existing == null || next.isAfter(DateTime.parse(existing).toUtc())) {
        await prefs.setString(key, next.toIso8601String());
      }
    } catch (_) {}
  }
}

// ── Unread count for all-aroundtally — keepAlive so badge stays correct ──────
@Riverpod(keepAlive: true)
class AllAroundTallyUnreadCount extends _$AllAroundTallyUnreadCount {
  @override
  int build() {
    final myId = ref.watch(authProvider)?.id;
    if (myId == null) return 0;

    final messagesAsync = ref.watch(chatStreamProvider(kAllAroundTallyChannel));
    final lastSeenAsync = ref.watch(allAroundTallyLastSeenProvider);

    if (lastSeenAsync.isLoading) return 0;

    return messagesAsync.maybeWhen(
      data: (messages) {
        if (messages.isEmpty) return 0;
        final normalizedMyId = myId.toString().trim().toLowerCase();
        final lastSeen = lastSeenAsync.value;

        return messages.where((m) {
          if (m.senderId.trim().toLowerCase() == normalizedMyId) return false;
          if (m.isDeleted) return false;

          // Primary: messages older than or equal to lastSeen are read
          if (lastSeen != null && !m.createdAt.toUtc().isAfter(lastSeen)) {
            return false;
          }

          // Secondary: explicit per-message read receipt
          final readBy = ReadReceiptsTracker.getReadBy(m.id);
          if (readBy.contains(normalizedMyId)) return false;

          return true;
        }).length;
      },
      orElse: () => 0,
    );
  }

  /// Call this when the user opens the all-aroundtally channel page.
  Future<void> markAsRead({DateTime? timestamp}) async {
    final myId = ref.read(authProvider)?.id;
    if (myId == null) return;

    DateTime effectiveTimestamp;
    if (timestamp != null) {
      effectiveTimestamp = timestamp;
    } else {
      final messages =
          ref.read(chatStreamProvider(kAllAroundTallyChannel)).asData?.value;
      if (messages != null && messages.isNotEmpty) {
        effectiveTimestamp = messages.last.createdAt;
      } else {
        effectiveTimestamp = DateTime.now().toUtc();
      }
    }

    final safeTimestamp = effectiveTimestamp.toUtc().add(
      const Duration(milliseconds: 500),
    );

    await ref
        .read(allAroundTallyLastSeenProvider.notifier)
        .updateLastSeen(safeTimestamp, userId: myId);

    // Mark visible messages from others as read in the (channel-agnostic,
    // message-id keyed) read receipts tracker.
    final messages =
        ref.read(chatStreamProvider(kAllAroundTallyChannel)).asData?.value ?? [];
    for (final message in messages) {
      if (message.senderId != myId) {
        await ReadReceiptsTracker.markAsRead(message.id, myId);
      }
    }
  }
}

// ── New-message event for all-aroundtally toast notifications ────────────────
@Riverpod(keepAlive: true)
class AllAroundTallyNewMessageEvent extends _$AllAroundTallyNewMessageEvent {
  static final Set<String> _notifiedIds = {};

  @override
  ChatMessage? build() => null;

  void notify(ChatMessage message) {
    if (_notifiedIds.contains(message.id)) return;

    final lastSeenAsync = ref.read(allAroundTallyLastSeenProvider);
    final lastSeen = lastSeenAsync.value;
    if (lastSeen != null && !message.createdAt.toUtc().isAfter(lastSeen)) {
      _notifiedIds.add(message.id);
      return;
    }

    _notifiedIds.add(message.id);
    Future(() => state = message);
  }

  void clear() => state = null;

  /// Call on logout to reset the notified-IDs set for the next user.
  static void resetSession() => _notifiedIds.clear();
}

// ════════════════════════════════════════════════════════════════════════════
// Custom Channels — per-channel unread tracking (mirrors AllAroundTally pattern)
// ════════════════════════════════════════════════════════════════════════════

// ════════════════════════════════════════════════════════════════════════════
// Custom Channels — per-channel unread tracking
// Uses StateNotifier + Provider.family to avoid code-gen requirement
// ════════════════════════════════════════════════════════════════════════════

// ════════════════════════════════════════════════════════════════════════════
// Custom Channels — per-channel unread tracking
// ════════════════════════════════════════════════════════════════════════════

/// Holds last-seen timestamps for all custom channels (keyed by channelId).
class _CustomChannelLastSeenNotifier extends Notifier<Map<String, DateTime>> {
  static const _keyPrefix = 'custom_channel_last_seen';

  @override
  Map<String, DateTime> build() => {};

  /// Returns the last-seen time for [channelId], loading from prefs on first call.
  Future<DateTime> getOrLoad(String channelId) async {
    if (state.containsKey(channelId)) return state[channelId]!;

    final myId = ref.read(authProvider)?.id;
    if (myId == null) return DateTime.now().toUtc();

    final prefs = await SharedPreferences.getInstance();
    final key = '${_keyPrefix}_${channelId}_$myId';
    final stored = prefs.getString(key);

    if (stored != null) {
      final dt = DateTime.parse(stored).toUtc();
      state = {...state, channelId: dt};
      return dt;
    }

    // First time — wait for initial messages to load to set an accurate baseline
    var messages = ref.read(chatStreamProvider(channelId)).asData?.value;
    if (messages == null) {
      try {
        messages = await ref.read(chatStreamProvider(channelId).future);
      } catch (_) {
        messages = [];
      }
    }

    final DateTime baseline;
    if (messages != null && messages.isNotEmpty) {
      baseline = messages.last.createdAt.toUtc().add(const Duration(milliseconds: 500));
    } else {
      // Channel is empty. Use epoch so the first incoming message is correctly marked unread.
      baseline = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    }
    
    await prefs.setString(key, baseline.toIso8601String());
    state = {...state, channelId: baseline};
    return baseline;
  }

  Future<void> markAsRead(String channelId, {DateTime? timestamp}) async {
    final myId = ref.read(authProvider)?.id;
    if (myId == null) return;
    final normalizedMyId = myId.trim().toLowerCase();

    final messages = ref.read(chatStreamProvider(channelId)).asData?.value ?? [];
    
    DateTime effectiveTimestamp;
    if (timestamp != null) {
      effectiveTimestamp = timestamp;
    } else if (messages.isNotEmpty) {
      effectiveTimestamp = messages.last.createdAt.toUtc();
    } else {
      effectiveTimestamp = DateTime.now().toUtc();
    }

    final safeTimestamp = effectiveTimestamp.toUtc().add(const Duration(milliseconds: 500));

    state = {...state, channelId: safeTimestamp};

    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '${_keyPrefix}_${channelId}_$myId';
      await prefs.setString(key, safeTimestamp.toIso8601String());
    } catch (_) {}

    // Mark messages as read in ReadReceiptsTracker & Supabase
    if (messages.isNotEmpty) {
      final unreadIds = <String>[];
      for (final message in messages) {
        if (message.senderId.trim().toLowerCase() != normalizedMyId) {
          final readBy = ReadReceiptsTracker.getReadBy(message.id);
          if (!readBy.contains(normalizedMyId)) {
            unreadIds.add(message.id);
          }
        }
      }
      if (unreadIds.isNotEmpty) {
        await ReadReceiptsTracker.markMultipleAsRead(unreadIds, myId);
      }
    }
  }
}

final customChannelLastSeenNotifierProvider =
    NotifierProvider<_CustomChannelLastSeenNotifier, Map<String, DateTime>>(
  _CustomChannelLastSeenNotifier.new,
);

/// Per-channel unread count. Watches the global last-seen map + messages.
final customChannelUnreadCountProvider =
    Provider.family<int, String>((ref, channelId) {
  final myId = ref.watch(authProvider)?.id;
  if (myId == null) return 0;

  final messagesAsync = ref.watch(chatStreamProvider(channelId));
  // Watch the whole map so we rebuild when any channel's lastSeen changes
  final lastSeenMap = ref.watch(customChannelLastSeenNotifierProvider);

  // Re-run whenever ReadReceiptsTracker changes
  void listener() {
    ref.invalidateSelf();
  }
  ReadReceiptsTracker.addListener(listener);
  ref.onDispose(() {
    ReadReceiptsTracker.removeListener(listener);
  });

  // If this channel's last-seen hasn't been loaded yet, trigger load and return 0
  if (!lastSeenMap.containsKey(channelId)) {
    // Fire-and-forget load — will update state and trigger a rebuild
    Future.microtask(() =>
        ref.read(customChannelLastSeenNotifierProvider.notifier).getOrLoad(channelId));
    return 0;
  }

  final lastSeen = lastSeenMap[channelId];
  final normalizedMyId = myId.trim().toLowerCase();

  return messagesAsync.maybeWhen(
    data: (messages) {
      if (messages.isEmpty) return 0;
      return messages.where((m) {
        if (m.senderId.trim().toLowerCase() == normalizedMyId) return false;
        if (m.isDeleted) return false;
        // Primary: messages older than or equal to lastSeen are read
        if (lastSeen != null && !m.createdAt.toUtc().isAfter(lastSeen)) return false;
        // Secondary: explicit per-message read receipt
        final readBy = ReadReceiptsTracker.getReadBy(m.id);
        if (readBy.contains(normalizedMyId)) return false;
        return true;
      }).length;
    },
    orElse: () => 0,
  );
});

/// Aggregates unread counts across a list of custom channel IDs.
final totalCustomChannelUnreadProvider =
    Provider.family<int, List<String>>((ref, channelIds) {
  return channelIds.fold<int>(
      0, (sum, id) => sum + ref.watch(customChannelUnreadCountProvider(id)));
});

/// Call this when the user opens a custom channel page to reset its badge.
Future<void> markCustomChannelAsRead(WidgetRef ref, String channelId, {DateTime? timestamp}) async {
  await ref.read(customChannelLastSeenNotifierProvider.notifier).markAsRead(channelId, timestamp: timestamp);
}

/// A provider that notifies listeners whenever ReadReceiptsTracker updates.
/// UI widgets should watch this to rebuild when read receipts change.
class ReadReceiptsUpdateNotifier extends Notifier<int> {
  @override
  int build() {
    void listener() {
      state++;
    }
    ReadReceiptsTracker.addListener(listener);
    ref.onDispose(() {
      ReadReceiptsTracker.removeListener(listener);
    });
    return 0;
  }
}
final readReceiptsUpdateProvider = NotifierProvider<ReadReceiptsUpdateNotifier, int>(ReadReceiptsUpdateNotifier.new);

class ReadReceiptsTracker {
  static const _readReceiptsKey = 'chat_read_receipts';
  static const _userLastSeenKey = 'chat_user_last_seen_';

  // In-memory cache for synchronous access
  static Map<String, Set<String>> _cache = {};
  static Map<String, DateTime> _userLastSeenCache = {};
  static bool _initialized = false;
  static bool _isInitializing = false; // Prevent concurrent initialization

  // Callback to notify when tracker changes
  static final Set<VoidCallback> _listeners = {};

  static void addListener(VoidCallback callback) {
    _listeners.add(callback);
  }

  static void removeListener(VoidCallback callback) {
    _listeners.remove(callback);
  }

  static void _notifyListeners() {
    for (final listener in _listeners.toList()) {
      listener();
    }
  }

  static Future<void> _initialize() async {
    if (_initialized || _isInitializing) return;

    _isInitializing = true;

    try {
      final prefs = await SharedPreferences.getInstance();

      // Load read receipts
      final data = prefs.getString(_readReceiptsKey);
      if (data != null) {
        final Map<String, dynamic> decoded = jsonDecode(data);
        _cache = decoded.map(
          (key, value) => MapEntry(
            key,
            (value as List)
                .map((e) => e.toString().trim().toLowerCase())
                .toSet(),
          ),
        );
      }

      // Load user last seen timestamps
      final keys = prefs.getKeys();
      for (final key in keys) {
        if (key.startsWith(_userLastSeenKey)) {
          final userId = key.substring(_userLastSeenKey.length);
          final timestampStr = prefs.getString(key);
          if (timestampStr != null) {
            _userLastSeenCache[userId] = DateTime.parse(timestampStr);
          }
        }
      }

      _initialized = true;
      // Notify listeners that tracker is now initialized
      _notifyListeners();
    } catch (e) {
      // If loading fails, continue with empty cache
      debugPrint('Error loading ReadReceiptsTracker: $e');
    } finally {
      _isInitializing = false;
    }
  }

  static Future<void> _saveReadReceipts() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(
      _cache.map((key, value) => MapEntry(key, value.toList())),
    );
    await prefs.setString(_readReceiptsKey, encoded);
  }

  static Future<void> _saveUserLastSeen(
    String userId,
    DateTime timestamp,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '$_userLastSeenKey$userId',
      timestamp.toIso8601String(),
    );
    _userLastSeenCache[userId] = timestamp;
  }

  static Future<void> markAsRead(String messageId, String userId) async {
    await _initialize();
    if (!_cache.containsKey(messageId)) {
      _cache[messageId] = {};
    }
    _cache[messageId]!.add(userId.trim().toLowerCase());
    await _saveReadReceipts();
    await _saveRemoteReadReceipt(messageId, userId);
    // Notify listeners that tracker changed
    _notifyListeners();
  }

  static Future<void> markMultipleAsRead(List<String> messageIds, String userId) async {
    if (messageIds.isEmpty) return;
    await _initialize();
    
    for (final messageId in messageIds) {
      if (!_cache.containsKey(messageId)) {
        _cache[messageId] = {};
      }
      _cache[messageId]!.add(userId.trim().toLowerCase());
    }
    
    await _saveReadReceipts();
    
    try {
      final payload = messageIds.map((id) => {
        'message_id': id,
        'user_id': userId,
        'read_at': DateTime.now().toUtc().toIso8601String(),
      }).toList();
      await Supabase.instance.client.from('chat_read_receipts').upsert(payload, onConflict: 'message_id,user_id');
    } catch (e) {
      debugPrint('Unable to save multiple remote chat read receipts: $e');
    }
    
    _notifyListeners();
  }

  static Future<void> updateUserLastSeen(
    String userId,
    DateTime timestamp,
  ) async {
    await _initialize();
    await _saveUserLastSeen(userId, timestamp);
  }

  static DateTime? getUserLastSeen(String userId) {
    // Return cached value even if not fully initialized
    return _userLastSeenCache[userId];
  }

  static Set<String> getReadBy(String messageId) {
    // Return cached value even if not fully initialized
    // The initialization happens asynchronously in preload()
    return _cache[messageId] ?? {};
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_readReceiptsKey);
    final keys = prefs.getKeys();
    for (final key in keys) {
      if (key.startsWith(_userLastSeenKey)) {
        await prefs.remove(key);
      }
    }
    _cache = {};
    _userLastSeenCache = {};
    _initialized = false;
  }

  static Future<void> preload() async {
    await _initialize();
  }

  static void injectReceipts(Map<String, Set<String>> receipts) {
    bool changed = false;
    for (final entry in receipts.entries) {
      if (!_cache.containsKey(entry.key)) {
        _cache[entry.key] = {};
      }
      final beforeCount = _cache[entry.key]!.length;
      _cache[entry.key]!.addAll(entry.value);
      if (_cache[entry.key]!.length != beforeCount) {
        changed = true;
      }
    }
    if (changed) {
      _saveReadReceipts();
      _notifyListeners();
    }
  }

  static void injectReceipt(String messageId, String userId) {
    if (!_cache.containsKey(messageId)) {
      _cache[messageId] = {};
    }
    final normalizedUser = userId.trim().toLowerCase();
    if (!_cache[messageId]!.contains(normalizedUser)) {
      _cache[messageId]!.add(normalizedUser);
      _saveReadReceipts();
      _notifyListeners();
    }
  }

  static Future<void> _saveRemoteReadReceipt(
    String messageId,
    String userId,
  ) async {
    try {
      await Supabase.instance.client.from('chat_read_receipts').upsert({
        'message_id': messageId,
        'user_id': userId,
        'read_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'message_id,user_id');
    } catch (e) {
      debugPrint('Unable to save remote chat read receipt: $e');
    }
  }
}

// ── Chat controller ───────────────────────────────────────────────────────────
@Riverpod(keepAlive: true)
class ChatController extends _$ChatController {
  @override
  FutureOr<void> build() {}

  Future<String> sendMessage({
    required String senderId,
    required String senderName,
    required String senderRole,
    required String content,
    String? receiverId,
    String? senderAvatarUrl,
    String? replyToMessageId,
    String? replyToSenderName,
    String? replyToContent,
    String? fileUrl,
    String? fileName,
    String? fileType,
    String channel = 'support-chat',
    bool isForwarded = false,
    List<dynamic>? richTextDelta,
  }) async {
    // Do NOT set state = AsyncLoading() — that blocks the UI.
    // The optimistic message is injected synchronously; DB write happens in background.
    final messageId = const Uuid().v4();

    // Any send with a receiver is a DM. Never persist those under a group channel
    // (e.g. default support-chat), or stickers/GIFs leak into other chats.
    final effectiveChannel =
        (receiverId != null && receiverId.trim().isNotEmpty && !isDmChannel(channel))
            ? 'dm'
            : channel;

    // Create optimistic message
    final optimisticMessage = ChatMessage(
      id: messageId,
      senderId: senderId,
      senderName: senderName,
      senderRole: senderRole,
      content: content,
      receiverId: receiverId,
      senderAvatarUrl: senderAvatarUrl,
      createdAt: DateTime.now().toUtc(),
      replyToMessageId: replyToMessageId,
      replyToSenderName: replyToSenderName,
      replyToContent: replyToContent,
      fileUrl: fileUrl,
      fileName: fileName,
      fileType: fileType,
      channel: effectiveChannel,
      isForwarded: isForwarded,
      richTextDelta: richTextDelta,
    );

    // Inject optimistic message — appears in chat at 0ms latency
    if (receiverId != null && receiverId.trim().isNotEmpty) {
      ref.read(dmStreamProvider(receiverId).notifier).injectOptimisticMessage(optimisticMessage);
    } else {
      ref.read(chatStreamProvider(effectiveChannel).notifier).injectOptimisticMessage(optimisticMessage);
    }

    // Fire-and-forget DB insert; Realtime will echo it back and
    // the stream handler deduplicates by ID, so no double message appears.
    unawaited(
      ref.read(chatRepositoryProvider).sendMessage(
        id: messageId,
        senderId: senderId,
        senderName: senderName,
        senderRole: senderRole,
        content: content,
        receiverId: receiverId,
        senderAvatarUrl: senderAvatarUrl,
        replyToMessageId: replyToMessageId,
        replyToSenderName: replyToSenderName,
        richTextDelta: richTextDelta,
        replyToContent: replyToContent,
        fileUrl: fileUrl,
        fileName: fileName,
        fileType: fileType,
        channel: effectiveChannel,
        isForwarded: isForwarded,
      ).catchError((e, st) {
        debugPrint('sendMessage DB error: $e');
        return '';
      }),
    );

    return messageId;
  }

  Future<void> editMessage(String messageId, String newContent, {String? receiverId, String channel = 'support-chat'}) async {
    state = const AsyncLoading();

    // Optimistic edit
    if (receiverId != null) {
      ref.read(dmStreamProvider(receiverId).notifier).optimisticEdit(messageId, newContent);
    } else {
      ref.read(chatStreamProvider(channel).notifier).optimisticEdit(messageId, newContent);
    }

    state = await AsyncValue.guard(
      () => ref.read(chatRepositoryProvider).editMessage(messageId, newContent),
    );
  }

  Future<void> deleteMessage(String messageId, {String? receiverId, String channel = 'support-chat'}) async {
    state = const AsyncLoading();

    final hasUpload = ref.read(attachmentUploadStateProvider).containsKey(messageId);
    if (hasUpload) {
      ref.read(attachmentUploadStateProvider.notifier).removeUploadState(messageId);
      if (receiverId != null) {
        ref.read(dmStreamProvider(receiverId).notifier).removeMessageImmediately(messageId);
      } else {
        ref.read(chatStreamProvider(channel).notifier).removeMessageImmediately(messageId);
      }
    } else {
      // Optimistic delete
      if (receiverId != null) {
        ref.read(dmStreamProvider(receiverId).notifier).optimisticDelete(messageId);
      } else {
        ref.read(chatStreamProvider(channel).notifier).optimisticDelete(messageId);
      }
    }

    state = await AsyncValue.guard(
      () => ref.read(chatRepositoryProvider).deleteMessage(messageId),
    );
  }

  Future<void> toggleReaction({
    required String messageId,
    required String userId,
    required String emoji,
  }) async {
    await ref.read(chatRepositoryProvider).toggleReaction(
      messageId: messageId,
      userId: userId,
      emoji: emoji,
    );
  }

  Future<String> sendVoiceMessage({
    required String senderId,
    required String senderName,
    required String senderRole,
    required String localAudioPath,
    required int durationSeconds,
    String? receiverId,
    String? senderAvatarUrl,
    String? replyToMessageId,
    String? replyToSenderName,
    String? replyToContent,
    String channel = 'support-chat',
  }) async {
    final messageId = const Uuid().v4();
    final fileName = 'voice_${durationSeconds}_${DateTime.now().millisecondsSinceEpoch}.webm';
    
    // Create optimistic message (using localPath as temporary fileUrl, no text content as requested)
    final optimisticMessage = ChatMessage(
      id: messageId,
      senderId: senderId,
      senderName: senderName,
      senderRole: senderRole,
      content: '',
      receiverId: receiverId,
      senderAvatarUrl: senderAvatarUrl,
      createdAt: DateTime.now().toUtc(),
      replyToMessageId: replyToMessageId,
      replyToSenderName: replyToSenderName,
      replyToContent: replyToContent,
      fileUrl: localAudioPath,
      fileName: fileName,
      fileType: 'voice',
      channel: channel,
    );

    // Inject optimistic message immediately
    if (receiverId != null) {
      ref.read(dmStreamProvider(receiverId).notifier).injectOptimisticMessage(optimisticMessage);
    } else {
      ref.read(chatStreamProvider(channel).notifier).injectOptimisticMessage(optimisticMessage);
    }

    // Set initial uploading status
    ref.read(attachmentUploadStateProvider.notifier).setUploadState(
      messageId,
      AttachmentUploadState(
        status: AttachmentUploadStatus.uploading,
        localPath: localAudioPath,
        onRetry: () => _retryVoiceUpload(
          messageId: messageId,
          optimisticMessage: optimisticMessage,
          localAudioPath: localAudioPath,
          fileName: fileName,
          senderId: senderId,
          senderName: senderName,
          senderRole: senderRole,
          receiverId: receiverId,
          senderAvatarUrl: senderAvatarUrl,
          replyToMessageId: replyToMessageId,
          replyToSenderName: replyToSenderName,
          replyToContent: replyToContent,
          channel: channel,
        ),
      ),
    );

    _performVoiceUpload(
      messageId: messageId,
      localAudioPath: localAudioPath,
      fileName: fileName,
      senderId: senderId,
      senderName: senderName,
      senderRole: senderRole,
      receiverId: receiverId,
      senderAvatarUrl: senderAvatarUrl,
      replyToMessageId: replyToMessageId,
      replyToSenderName: replyToSenderName,
      replyToContent: replyToContent,
      channel: channel,
      optimisticMessage: optimisticMessage,
    );

    return messageId;
  }

  Future<void> _performVoiceUpload({
    required String messageId,
    required String localAudioPath,
    required String fileName,
    required String senderId,
    required String senderName,
    required String senderRole,
    required String? receiverId,
    required String? senderAvatarUrl,
    required String? replyToMessageId,
    required String? replyToSenderName,
    required String? replyToContent,
    required String channel,
    required ChatMessage optimisticMessage,
  }) async {
    try {
      final supabase = Supabase.instance.client;
      if (kIsWeb) {
        final response = await http.get(Uri.parse(localAudioPath));
        final bytes = response.bodyBytes;
        await supabase.storage.from('chat_attachments').uploadBinary(
          fileName,
          bytes,
          fileOptions: const FileOptions(contentType: 'audio/webm', upsert: true),
        );
      } else {
        final file = File(localAudioPath);
        await supabase.storage.from('chat_attachments').upload(
          fileName,
          file,
          fileOptions: const FileOptions(contentType: 'audio/webm', upsert: true),
        );
      }

      final publicUrl = supabase.storage.from('chat_attachments').getPublicUrl(fileName);
      if (publicUrl.isEmpty) throw Exception('Empty URL returned from storage');

      await ref.read(chatRepositoryProvider).sendMessage(
        id: messageId,
        senderId: senderId,
        senderName: senderName,
        senderRole: senderRole,
        content: '',
        receiverId: receiverId,
        senderAvatarUrl: senderAvatarUrl,
        replyToMessageId: replyToMessageId,
        replyToSenderName: replyToSenderName,
        replyToContent: replyToContent,
        fileUrl: publicUrl,
        fileName: fileName,
        fileType: 'voice',
        channel: channel,
      );

      ref.read(attachmentUploadStateProvider.notifier).removeUploadState(messageId);

      if (!kIsWeb) {
        try {
          await File(localAudioPath).delete();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Voice message background upload failed: $e');
      final state = ref.read(attachmentUploadStateProvider)[messageId];
      if (state != null) {
        ref.read(attachmentUploadStateProvider.notifier).setUploadState(
          messageId,
          AttachmentUploadState(
            status: AttachmentUploadStatus.failed,
            localPath: localAudioPath,
            error: e.toString(),
            onRetry: state.onRetry,
          ),
        );
      }
    }
  }

  void _retryVoiceUpload({
    required String messageId,
    required ChatMessage optimisticMessage,
    required String localAudioPath,
    required String fileName,
    required String senderId,
    required String senderName,
    required String senderRole,
    required String? receiverId,
    required String? senderAvatarUrl,
    required String? replyToMessageId,
    required String? replyToSenderName,
    required String? replyToContent,
    required String channel,
  }) {
    final state = ref.read(attachmentUploadStateProvider)[messageId];
    if (state != null) {
      ref.read(attachmentUploadStateProvider.notifier).setUploadState(
        messageId,
        AttachmentUploadState(
          status: AttachmentUploadStatus.uploading,
          localPath: localAudioPath,
          onRetry: state.onRetry,
        ),
      );
    }
    _performVoiceUpload(
      messageId: messageId,
      localAudioPath: localAudioPath,
      fileName: fileName,
      senderId: senderId,
      senderName: senderName,
      senderRole: senderRole,
      receiverId: receiverId,
      senderAvatarUrl: senderAvatarUrl,
      replyToMessageId: replyToMessageId,
      replyToSenderName: replyToSenderName,
      replyToContent: replyToContent,
      channel: channel,
      optimisticMessage: optimisticMessage,
    );
  }

  /// Sends one or more file attachments with 0ms instantaneous optimistic display in the chat,
  /// background non-blocking compression and upload, and automatic persistence.
  /// If an upload fails, the message is retained with a Retry/Delete button rather than being lost.
  Future<List<String>> sendFileMessages({
    required String senderId,
    required String senderName,
    required String senderRole,
    required List<PlatformFile> files,
    String? content,
    String? receiverId,
    String? senderAvatarUrl,
    String? replyToMessageId,
    String? replyToSenderName,
    String? replyToContent,
    String channel = 'support-chat',
    bool isForwarded = false,
    String? prefix,
  }) async {
    final messageIds = <String>[];

    for (int i = 0; i < files.length; i++) {
      final file = files[i];
      final messageId = const Uuid().v4();
      messageIds.add(messageId);

      final isFirst = (i == 0);
      final msgContent = isFirst ? (content?.trim() ?? '') : '';
      final replyId = isFirst ? replyToMessageId : null;
      final replyName = isFirst ? replyToSenderName : null;
      final replyText = isFirst ? replyToContent : null;

      final fileExt = file.extension ??
          (file.name.contains('.') ? file.name.split('.').last : 'file');

      // Temporary local URL identifier for 0ms optimistic display
      final tempFileUrl = 'temp://$messageId/${file.name}';

      // Prime memory cache with local bytes immediately if available for images
      if (file.bytes != null && file.bytes!.isNotEmpty) {
        ChatImageMemoryCache.put(tempFileUrl, file.bytes!);
      } else if (!kIsWeb && file.path != null && file.path!.isNotEmpty) {
        final extLower = fileExt.toLowerCase();
        final isRaster = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'].contains(extLower);
        if (isRaster) {
          try {
            final fileObj = File(file.path!);
            if (fileObj.existsSync() && fileObj.lengthSync() < 20 * 1024 * 1024) {
              final bytes = fileObj.readAsBytesSync();
              if (bytes.isNotEmpty) {
                ChatImageMemoryCache.put(tempFileUrl, bytes);
              }
            }
          } catch (_) {}
        }
      }

      final optimisticMessage = ChatMessage(
        id: messageId,
        senderId: senderId,
        senderName: senderName,
        senderRole: senderRole,
        content: msgContent,
        receiverId: receiverId,
        senderAvatarUrl: senderAvatarUrl,
        createdAt: DateTime.now().toUtc(),
        replyToMessageId: replyId,
        replyToSenderName: replyName,
        replyToContent: replyText,
        fileUrl: tempFileUrl,
        fileName: file.name,
        fileType: fileExt,
        channel: channel,
        isForwarded: isForwarded,
      );

      // 0ms instant display in chat
      if (receiverId != null) {
        ref.read(dmStreamProvider(receiverId).notifier).injectOptimisticMessage(optimisticMessage);
      } else {
        ref.read(chatStreamProvider(channel).notifier).injectOptimisticMessage(optimisticMessage);
      }

      // Mark upload state as uploading
      ref.read(attachmentUploadStateProvider.notifier).setUploadState(
        messageId,
        AttachmentUploadState(
          status: AttachmentUploadStatus.uploading,
          localPath: file.path,
          onRetry: () => _retryFileUpload(
            messageId: messageId,
            file: file,
            senderId: senderId,
            senderName: senderName,
            senderRole: senderRole,
            content: msgContent,
            receiverId: receiverId,
            senderAvatarUrl: senderAvatarUrl,
            replyToMessageId: replyId,
            replyToSenderName: replyName,
            replyToContent: replyText,
            channel: channel,
            isForwarded: isForwarded,
            prefix: prefix,
            optimisticMessage: optimisticMessage,
          ),
        ),
      );

      // Perform background upload and database insertion
      _performFileUpload(
        messageId: messageId,
        file: file,
        senderId: senderId,
        senderName: senderName,
        senderRole: senderRole,
        content: msgContent,
        receiverId: receiverId,
        senderAvatarUrl: senderAvatarUrl,
        replyToMessageId: replyId,
        replyToSenderName: replyName,
        replyToContent: replyText,
        channel: channel,
        isForwarded: isForwarded,
        prefix: prefix,
        optimisticMessage: optimisticMessage,
      );
    }

    return messageIds;
  }

  Future<void> _performFileUpload({
    required String messageId,
    required PlatformFile file,
    required String senderId,
    required String senderName,
    required String senderRole,
    required String content,
    required String? receiverId,
    required String? senderAvatarUrl,
    required String? replyToMessageId,
    required String? replyToSenderName,
    required String? replyToContent,
    required String channel,
    required bool isForwarded,
    required String? prefix,
    required ChatMessage optimisticMessage,
  }) async {
    try {
      final uploadResult = await uploadChatAttachment(
        file,
        prefix: prefix ?? (receiverId != null ? 'dm_$senderId' : channel),
        onProgress: (progress) {
          final current = ref.read(attachmentUploadStateProvider)[messageId];
          if (current != null) {
            ref.read(attachmentUploadStateProvider.notifier).setUploadState(
              messageId,
              AttachmentUploadState(
                status: AttachmentUploadStatus.uploading,
                localPath: file.path,
                progress: progress,
                onRetry: current.onRetry,
              ),
            );
          }
        },
      );

      // Prime cache for the persistent public URL
      if (uploadResult.bytes != null) {
        ChatImageMemoryCache.put(uploadResult.fileUrl, uploadResult.bytes!);
      }

      // Update the optimistic message's fileUrl to the permanent public URL
      if (receiverId != null) {
        ref.read(dmStreamProvider(receiverId).notifier).updateMessageFileUrl(
          messageId,
          uploadResult.fileUrl,
          uploadResult.fileName,
          uploadResult.fileType,
        );
      } else {
        ref.read(chatStreamProvider(channel).notifier).updateMessageFileUrl(
          messageId,
          uploadResult.fileUrl,
          uploadResult.fileName,
          uploadResult.fileType,
        );
      }

      // Persist to Supabase Database
      await ref.read(chatRepositoryProvider).sendMessage(
        id: messageId,
        senderId: senderId,
        senderName: senderName,
        senderRole: senderRole,
        content: content,
        receiverId: receiverId,
        senderAvatarUrl: senderAvatarUrl,
        replyToMessageId: replyToMessageId,
        replyToSenderName: replyToSenderName,
        replyToContent: replyToContent,
        fileUrl: uploadResult.fileUrl,
        fileName: uploadResult.fileName,
        fileType: uploadResult.fileType,
        channel: channel,
        isForwarded: isForwarded,
      );

      // Clean up upload state
      ref.read(attachmentUploadStateProvider.notifier).removeUploadState(messageId);
    } catch (e) {
      final cleanError = e.toString().replaceFirst('Exception: ', '').trim();
      debugPrint('File upload background failed for $messageId (${file.name}): $cleanError');
      final currentUploadState = ref.read(attachmentUploadStateProvider)[messageId];
      if (currentUploadState != null) {
        ref.read(attachmentUploadStateProvider.notifier).setUploadState(
          messageId,
          AttachmentUploadState(
            status: AttachmentUploadStatus.failed,
            localPath: file.path,
            error: cleanError,
            onRetry: currentUploadState.onRetry,
          ),
        );
      }
    }
  }

  void _retryFileUpload({
    required String messageId,
    required PlatformFile file,
    required String senderId,
    required String senderName,
    required String senderRole,
    required String content,
    required String? receiverId,
    required String? senderAvatarUrl,
    required String? replyToMessageId,
    required String? replyToSenderName,
    required String? replyToContent,
    required String channel,
    required bool isForwarded,
    required String? prefix,
    required ChatMessage optimisticMessage,
  }) {
    final currentUploadState = ref.read(attachmentUploadStateProvider)[messageId];
    if (currentUploadState != null) {
      ref.read(attachmentUploadStateProvider.notifier).setUploadState(
        messageId,
        AttachmentUploadState(
          status: AttachmentUploadStatus.uploading,
          localPath: file.path,
          onRetry: currentUploadState.onRetry,
        ),
      );
    }

    _performFileUpload(
      messageId: messageId,
      file: file,
      senderId: senderId,
      senderName: senderName,
      senderRole: senderRole,
      content: content,
      receiverId: receiverId,
      senderAvatarUrl: senderAvatarUrl,
      replyToMessageId: replyToMessageId,
      replyToSenderName: replyToSenderName,
      replyToContent: replyToContent,
      channel: channel,
      isForwarded: isForwarded,
      prefix: prefix,
      optimisticMessage: optimisticMessage,
    );
  }
}

// ── Message status model ─────────────────────────────────────────────────────
class MessageStatus {
  final String messageId;
  final List<Map<String, dynamic>> readBy;
  final List<Map<String, dynamic>> deliveredTo;

  const MessageStatus({
    required this.messageId,
    required this.readBy,
    required this.deliveredTo,
  });
}

// ── Message status provider (manual implementation) ───────────────────────
final messageStatusProvider =
    Provider.family<MessageStatus, Map<String, dynamic>>((ref, args) {
      final currentUser = ref.watch(authProvider);
      if (currentUser == null) {
        return const MessageStatus(messageId: '', readBy: [], deliveredTo: []);
      }

      final agentsAsync = ref.watch(agentsListProvider);
      final agents = agentsAsync.value ?? [];

      final messageId = args['messageId'] as String;
      final messageTimestamp = args['messageTimestamp'] as DateTime?;

      // Get read receipts from in-memory cache (synchronous)
      final readByUserIds = ReadReceiptsTracker.getReadBy(messageId);

      // Track delivered and read status
      final readBy = <Map<String, dynamic>>[];
      final deliveredTo = <Map<String, dynamic>>[];

      for (final agent in agents) {
        final agentId = agent['id']?.toString() ?? '';
        if (agentId.isEmpty) continue;

        // Normalize agent ID for comparison
        final normalizedAgentId = agentId.trim().toLowerCase();

        // Skip the sender for delivery (they don't "deliver" to themselves)
        if (agentId != currentUser.id) {
          deliveredTo.add(agent);
        }

        // Skip the sender for read status (they don't "read" their own message)
        if (agentId == currentUser.id) {
          continue;
        }

        // Check if this user has read the message
        // First check read receipts, then fallback to user's lastSeen timestamp
        bool hasRead = false;
        if (readByUserIds.contains(normalizedAgentId)) {
          hasRead = true;
        } else if (messageTimestamp != null) {
          // Fallback: Check if user's lastSeen is after message timestamp
          final userLastSeen = ReadReceiptsTracker.getUserLastSeen(
            normalizedAgentId,
          );
          if (userLastSeen != null) {
            hasRead = messageTimestamp.toUtc().isBefore(userLastSeen);
          }
        }

        if (hasRead) {
          readBy.add(agent);
        }
      }

      return MessageStatus(
        messageId: messageId,
        readBy: readBy,
        deliveredTo: deliveredTo,
      );
    });


// ── Starred messages stream ─────────────────────────────────────────────────────
final starredMessagesStreamProvider = StreamProvider.family<List<ChatMessage>, String>((ref, userId) {
  ref.keepAlive();
  final repository = ref.watch(chatRepositoryProvider);
  return repository.getStarredMessages(userId);
});

// ── DM Conversation State & Engine ──────────────────────────────────────────
class DmConversationState {
  final String partnerId;
  final ChatMessage? lastMessage;
  final int unreadCount;
  final bool isOpen;
  final DateTime? lastReadAt;
  final Set<String> unreadMessageIds;
  final int totalMessageCount;

  const DmConversationState({
    required this.partnerId,
    this.lastMessage,
    required this.unreadCount,
    required this.isOpen,
    this.lastReadAt,
    required this.unreadMessageIds,
    this.totalMessageCount = 0,
  });

  DmConversationState copyWith({
    String? partnerId,
    ChatMessage? lastMessage,
    int? unreadCount,
    bool? isOpen,
    DateTime? lastReadAt,
    Set<String>? unreadMessageIds,
    int? totalMessageCount,
  }) {
    return DmConversationState(
      partnerId: partnerId ?? this.partnerId,
      lastMessage: lastMessage ?? this.lastMessage,
      unreadCount: unreadCount ?? this.unreadCount,
      isOpen: isOpen ?? this.isOpen,
      lastReadAt: lastReadAt ?? this.lastReadAt,
      unreadMessageIds: unreadMessageIds ?? this.unreadMessageIds,
      totalMessageCount: totalMessageCount ?? this.totalMessageCount,
    );
  }
}

class CurrentOpenConversationNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  @override
  set state(String? value) => super.state = value?.trim().toLowerCase();
}

final currentOpenConversationProvider = NotifierProvider<CurrentOpenConversationNotifier, String?>(() {
  return CurrentOpenConversationNotifier();
});

class DmConversationEngine extends Notifier<Map<String, DmConversationState>> {
  Ref get _ref => ref;
  RealtimeChannel? _msgSub;
  RealtimeChannel? _rcptSub;
  bool _isBootstrapping = true;
  bool _disposed = false;
  bool _syncing = false;
  Timer? _pollTimer;
  Timer? _resubscribeTimer;
  final List<PostgresChangePayload> _realtimeBuffer = [];
  final List<ChatMessage> _pendingObserved = [];
  final Set<String> _pendingConversationReads = {};
  final Set<String> _seenMessageIds = {};

  int _stateVersion = 0;
  int get stateVersion => _stateVersion;

  void _commit(Map<String, DmConversationState> nextState, [int? expectedVersion]) {
    if (expectedVersion != null && expectedVersion != _stateVersion) {
      debugPrint('DmConversationEngine warning: stale write rejected (expected revision $expectedVersion, actual $_stateVersion).');
      return;
    }
    _stateVersion++;
    state = nextState;
  }

  @override
  Map<String, DmConversationState> build() {
    // Watch authProvider so that when the user logs out/in, this engine is destroyed and recreated.
    ref.watch(authProvider);
    _disposed = false;
    _isBootstrapping = true;

    ref.onDispose(() {
      _disposed = true;
      _pollTimer?.cancel();
      _resubscribeTimer?.cancel();
      _msgSub?.unsubscribe();
      _rcptSub?.unsubscribe();
    });
    ref.listen<String?>(currentOpenConversationProvider, (previous, current) {
      onOpenConversationChanged(previous, current);
    });
    Future.microtask(() => _init());
    return const {};
  }

  Future<void> _init() async {
    final authUser = _ref.read(authProvider);
    if (authUser == null) {
      _isBootstrapping = false;
      return;
    }
    final currentUserId = authUser.id;
    final normUserId = currentUserId.trim().toLowerCase();
    final repository = _ref.read(chatRepositoryProvider);
    final cacheService = _ref.read(chatCacheServiceProvider);

    // 1. Start realtime subscriptions immediately before or in parallel with bootstrap
    _msgSub?.unsubscribe();
    _rcptSub?.unsubscribe();
    _msgSub = repository.subscribeToDmEngineMessages(
      currentUserId: currentUserId,
      onEvent: (payload) => _handleMsgEvent(payload, currentUserId),
      onStatus: (status, error) => _onEngineStatus(status, currentUserId),
    );
    _rcptSub = repository.subscribeToDmEngineReadReceipts(
      currentUserId: currentUserId,
      onEvent: (payload) => _handleRcptEvent(payload, currentUserId),
    );

    // 2. Restore Hive cache for instant offline startup
    try {
      await ReadReceiptsTracker.preload();
      final cachedMessages = await cacheService.readAllDmMessages(currentUserId);
      final cacheMap = <String, DmConversationState>{};
      for (final msg in cachedMessages) {
        final senderNorm = msg.senderId.trim().toLowerCase();
        final receiverNorm = msg.receiverId?.trim().toLowerCase();
        if (senderNorm != normUserId && receiverNorm != normUserId) continue;

        final partnerId = senderNorm == normUserId ? (receiverNorm ?? '') : senderNorm;
        if (partnerId.isEmpty || partnerId == normUserId) continue;
        _seenMessageIds.add(msg.id);

        final isOpen = (_ref.read(currentOpenConversationProvider)?.trim().toLowerCase()) == partnerId;

        final existing = cacheMap[partnerId];
        if (existing == null) {
          cacheMap[partnerId] = DmConversationState(
            partnerId: partnerId,
            lastMessage: msg,
            unreadCount: 0,
            isOpen: isOpen,
            unreadMessageIds: const {},
            totalMessageCount: 1,
          );
        } else {
          final isNewer = msg.createdAt.isAfter(existing.lastMessage!.createdAt) || msg.createdAt.isAtSameMomentAs(existing.lastMessage!.createdAt);
          cacheMap[partnerId] = existing.copyWith(
            lastMessage: isNewer ? msg : existing.lastMessage,
            unreadCount: 0,
            unreadMessageIds: const {},
            totalMessageCount: existing.totalMessageCount + 1,
          );
        }
      }
      if (cacheMap.isNotEmpty) {
        _commit(cacheMap);
      }
    } catch (e) {
      debugPrint('Error loading DM Hive cache into engine: $e');
    }

    // 3. Complete bootstrap / delta sync from Supabase
    try {
      if (_disposed) return;
      final bootstrapData = await repository.fetchDmConversationsBootstrap(currentUserId);
      if (_disposed) return;
      final nextState = Map<String, DmConversationState>.from(state);

      for (final entry in bootstrapData.entries) {
        final partnerId = entry.key.trim().toLowerCase();
        final data = entry.value;
        final lastMsg = data['last_message'] as ChatMessage?;
        final unreadIds = data['unread_message_ids'] as Set<String>? ?? {};
        final readIds = data['read_message_ids'] as Set<String>? ?? {};
        final fetchedIds = data['message_ids'] as Set<String>? ?? {};
        final totalCount = data['total_message_count'] as int? ?? 0;

        if (readIds.isNotEmpty) {
          ReadReceiptsTracker.injectReceipts({
            for (final id in readIds) id: {normUserId}
          });
        }

        for (final id in fetchedIds) {
          _seenMessageIds.add(id);
        }
        if (lastMsg != null) _seenMessageIds.add(lastMsg.id);
        for (final id in unreadIds) {
          _seenMessageIds.add(id);
        }

        final isOpen = (_ref.read(currentOpenConversationProvider)?.trim().toLowerCase()) == partnerId;
        final finalUnreadIds = isOpen ? <String>{} : unreadIds;
        
        if (isOpen && unreadIds.isNotEmpty) {
          ReadReceiptsTracker.markMultipleAsRead(unreadIds.toList(), currentUserId);
        }
        
        final existing = nextState[partnerId];
        if (existing == null) {
          nextState[partnerId] = DmConversationState(
            partnerId: partnerId,
            lastMessage: lastMsg,
            unreadCount: finalUnreadIds.length,
            isOpen: isOpen,
            unreadMessageIds: finalUnreadIds,
            totalMessageCount: totalCount,
          );
        } else {
          final isNewer = lastMsg != null && (existing.lastMessage == null || lastMsg.createdAt.isAfter(existing.lastMessage!.createdAt) || lastMsg.createdAt.isAtSameMomentAs(existing.lastMessage!.createdAt));
          nextState[partnerId] = existing.copyWith(
            lastMessage: isNewer ? lastMsg : existing.lastMessage,
            unreadCount: finalUnreadIds.length,
            unreadMessageIds: finalUnreadIds,
            totalMessageCount: totalCount > existing.totalMessageCount ? totalCount : existing.totalMessageCount,
            isOpen: isOpen,
          );
        }
      }

      // Any conversation present in nextState that is NOT in bootstrapData
      // has had no recent messages, so ensure it has 0 unread messages
      for (final existingPartner in nextState.keys) {
        if (!bootstrapData.containsKey(existingPartner)) {
          final existing = nextState[existingPartner]!;
          if (existing.unreadCount > 0 || existing.unreadMessageIds.isNotEmpty) {
            nextState[existingPartner] = existing.copyWith(
              unreadCount: 0,
              unreadMessageIds: const {},
            );
          }
        }
      }

      _commit(nextState);
    } catch (e) {
      debugPrint('Error running DM bootstrap from Supabase: $e');
    }

    // 4. Replay buffered events in order and continue normal realtime operation
    _isBootstrapping = false;
    print('DmConversationEngine: _init finished. Replaying ${_realtimeBuffer.length} buffered events.');
    if (_realtimeBuffer.isNotEmpty) {
      final toReplay = List<PostgresChangePayload>.from(_realtimeBuffer);
      _realtimeBuffer.clear();
      for (final payload in toReplay) {
        if (payload.table == 'chat_messages') {
          _processMsgPayload(payload, currentUserId);
        } else if (payload.table == 'chat_read_receipts') {
          _processRcptPayload(payload, currentUserId);
        }
      }
    }

    // 5. Process pending reads that arrived during bootstrap
    if (_pendingConversationReads.isNotEmpty) {
      for (final partnerId in _pendingConversationReads) {
        markConversationAsRead(partnerId);
      }
      _pendingConversationReads.clear();
    }

    if (_pendingObserved.isNotEmpty) {
      final pending = List<ChatMessage>.from(_pendingObserved);
      _pendingObserved.clear();
      for (final message in pending) {
        _ingest(message, currentUserId, notify: true);
      }
    }

    if (_disposed) return;
    _startPolling();
    reconcileRecent();
  }

  Future<void> refresh() async {
    final authUser = _ref.read(authProvider);
    if (authUser == null || _disposed || _isBootstrapping) return;
    var spins = 0;
    while (_syncing && spins < 20) {
      await Future.delayed(const Duration(milliseconds: 100));
      spins++;
    }
    if (_syncing || _disposed) return;
    final currentUserId = authUser.id;
    final repository = _ref.read(chatRepositoryProvider);
    _syncing = true;
    try {
      final bootstrapData = await repository.fetchDmConversationsBootstrap(currentUserId);
      if (_disposed) return;
      final nextState = Map<String, DmConversationState>.from(state);

      for (final entry in bootstrapData.entries) {
        final partnerId = entry.key.trim().toLowerCase();
        final data = entry.value;
        final lastMsg = data['last_message'] as ChatMessage?;
        final unreadIds = data['unread_message_ids'] as Set<String>? ?? {};
        final readIds = data['read_message_ids'] as Set<String>? ?? {};
        final fetchedIds = data['message_ids'] as Set<String>? ?? {};
        final totalCount = data['total_message_count'] as int? ?? 0;

        if (readIds.isNotEmpty) {
          ReadReceiptsTracker.injectReceipts({
            for (final id in readIds) id: {authUser.id.trim().toLowerCase()}
          });
        }

        for (final id in fetchedIds) {
          _seenMessageIds.add(id);
        }
        if (lastMsg != null) _seenMessageIds.add(lastMsg.id);
        for (final id in unreadIds) {
          _seenMessageIds.add(id);
        }

        final isOpen = (_ref.read(currentOpenConversationProvider)?.trim().toLowerCase()) == partnerId;
        final existing = nextState[partnerId];
        final finalUnreadIds = isOpen ? <String>{} : unreadIds;
        
        if (isOpen && unreadIds.isNotEmpty) {
          ReadReceiptsTracker.markMultipleAsRead(unreadIds.toList(), currentUserId);
        }
        
        if (existing == null) {
          nextState[partnerId] = DmConversationState(
            partnerId: partnerId,
            lastMessage: lastMsg,
            unreadCount: finalUnreadIds.length,
            isOpen: isOpen,
            unreadMessageIds: finalUnreadIds,
            totalMessageCount: totalCount,
          );
        } else {
          final isNewer = lastMsg != null && (existing.lastMessage == null || lastMsg.createdAt.isAfter(existing.lastMessage!.createdAt) || lastMsg.createdAt.isAtSameMomentAs(existing.lastMessage!.createdAt));
          nextState[partnerId] = existing.copyWith(
            lastMessage: isNewer ? lastMsg : existing.lastMessage,
            unreadCount: finalUnreadIds.length,
            unreadMessageIds: finalUnreadIds,
            totalMessageCount: totalCount > existing.totalMessageCount ? totalCount : existing.totalMessageCount,
            isOpen: isOpen,
          );
        }
      }

      // Any conversation present in nextState that is NOT in bootstrapData
      // has had no recent messages, so ensure it has 0 unread messages
      for (final existingPartner in nextState.keys) {
        if (!bootstrapData.containsKey(existingPartner)) {
          final existing = nextState[existingPartner]!;
          if (existing.unreadCount > 0 || existing.unreadMessageIds.isNotEmpty) {
            nextState[existingPartner] = existing.copyWith(
              unreadCount: 0,
              unreadMessageIds: const {},
            );
          }
        }
      }

      _commit(nextState);
    } catch (e) {
      debugPrint('Error refreshing DM conversations: $e');
    } finally {
      _syncing = false;
    }
  }

  void _handleMsgEvent(PostgresChangePayload payload, String currentUserId) {
    print('DmConversationEngine: Received Msg Event! Type: ${payload.eventType}');
    if (_isBootstrapping) {
      print('DmConversationEngine: Bootstrapping is true, buffering event.');
      _realtimeBuffer.add(payload);
      return;
    }
    _processMsgPayload(payload, currentUserId);
  }

  void _handleRcptEvent(PostgresChangePayload payload, String currentUserId) {
    if (_isBootstrapping) {
      _realtimeBuffer.add(payload);
      return;
    }
    _processRcptPayload(payload, currentUserId);
  }

  void _processMsgPayload(PostgresChangePayload payload, String currentUserId) {
    if (payload.eventType == PostgresChangeEvent.insert || payload.eventType == PostgresChangeEvent.update) {
      final msg = ChatMessage.tryParseRecord(payload.newRecord);
      if (msg == null) return;
      if (!isDmChannel(msg.channel)) return;
      _ingest(msg, currentUserId, notify: true);
    } else if (payload.eventType == PostgresChangeEvent.delete) {
      final deletedId = payload.oldRecord['id']?.toString();
      if (deletedId != null && deletedId.isNotEmpty) {
        _seenMessageIds.remove(deletedId);
        final currentMap = state;
        for (final entry in currentMap.entries) {
          if (entry.value.unreadMessageIds.contains(deletedId)) {
            final unreadIds = Set<String>.from(entry.value.unreadMessageIds)..remove(deletedId);
            final nextMap = Map<String, DmConversationState>.from(currentMap);
            nextMap[entry.key] = entry.value.copyWith(
              unreadCount: unreadIds.length,
              unreadMessageIds: unreadIds,
            );
            _commit(nextMap);
            break;
          }
        }
      }
    }
  }

  void _processRcptPayload(PostgresChangePayload payload, String currentUserId) {
    if (payload.eventType != PostgresChangeEvent.insert && payload.eventType != PostgresChangeEvent.update) return;
    final msgId = payload.newRecord['message_id']?.toString();
    final userId = payload.newRecord['user_id']?.toString();
    if (msgId == null || userId == null || userId.trim().toLowerCase() != currentUserId.trim().toLowerCase()) return;

    final currentMap = state;
    String? matchedPartnerId;
    for (final entry in currentMap.entries) {
      if (entry.value.unreadMessageIds.contains(msgId)) {
        matchedPartnerId = entry.key;
        break;
      }
    }

    if (matchedPartnerId != null) {
      final existing = currentMap[matchedPartnerId]!;
      final nextUnreadIds = Set<String>.from(existing.unreadMessageIds)..remove(msgId);
      final nextMap = Map<String, DmConversationState>.from(currentMap);
      nextMap[matchedPartnerId] = existing.copyWith(
        unreadCount: nextUnreadIds.length,
        unreadMessageIds: nextUnreadIds,
        lastReadAt: DateTime.now().toUtc(),
      );
      _commit(nextMap);
    }
  }

  void onOpenConversationChanged(String? previous, String? current) {
    final authUser = _ref.read(authProvider);
    if (authUser == null) return;
    final myId = authUser.id;

    final currentMap = state;
    final nextMap = Map<String, DmConversationState>.from(currentMap);
    bool changed = false;

    if (previous != null) {
      final p = previous.trim().toLowerCase();
      if (nextMap.containsKey(p)) {
        nextMap[p] = nextMap[p]!.copyWith(isOpen: false);
        changed = true;
      }
    }

    if (current != null) {
      final c = current.trim().toLowerCase();
      if (!nextMap.containsKey(c)) {
        nextMap[c] = DmConversationState(
          partnerId: c,
          unreadCount: 0,
          isOpen: true,
          unreadMessageIds: const {},
          lastReadAt: DateTime.now().toUtc(),
        );
        changed = true;
      } else {
        final conv = nextMap[c]!;
        if (!conv.isOpen || conv.unreadCount > 0) {
          final idsToMarkRead = Set<String>.from(conv.unreadMessageIds);
          nextMap[c] = conv.copyWith(
            isOpen: true,
            unreadCount: 0,
            unreadMessageIds: const {},
            lastReadAt: DateTime.now().toUtc(),
          );
          changed = true;
          
          if (idsToMarkRead.isNotEmpty) {
            ReadReceiptsTracker.markMultipleAsRead(idsToMarkRead.toList(), myId);
          }
        }
      }
    }

    if (changed) {
      _commit(nextMap);
    }

    if (current == null) {
      Future.microtask(() => reconcileRecent());
    }
  }

  void markConversationAsRead(String partnerId) {
    final normPartnerId = partnerId.trim().toLowerCase();
    final authUser = _ref.read(authProvider);
    final myId = authUser?.id;

    // Immediately clear in state and UI so badges don't stick or lag
    final currentMap = state;
    final conv = currentMap[normPartnerId];
    if (conv != null) {
      final idsToMarkRead = Set<String>.from(conv.unreadMessageIds);
      if (conv.unreadCount > 0 || conv.unreadMessageIds.isNotEmpty || !conv.isOpen) {
        final nextMap = Map<String, DmConversationState>.from(currentMap);
        nextMap[normPartnerId] = conv.copyWith(
          isOpen: (_ref.read(currentOpenConversationProvider)?.trim().toLowerCase()) == normPartnerId,
          unreadCount: 0,
          unreadMessageIds: const {},
          lastReadAt: DateTime.now().toUtc(),
        );
        _commit(nextMap);
      }
      if (myId != null && idsToMarkRead.isNotEmpty) {
        ReadReceiptsTracker.markMultipleAsRead(idsToMarkRead.toList(), myId);
      }
    }

    if (_isBootstrapping) {
      _pendingConversationReads.add(normPartnerId);
      return;
    }
  }

  void observeRemoteMessage(ChatMessage message) {
    final authUser = _ref.read(authProvider);
    if (authUser == null || _disposed) return;
    if (_isBootstrapping) {
      _pendingObserved.add(message);
      return;
    }
    _ingest(message, authUser.id, notify: true);
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      reconcileRecent();
    });
  }

  void _onEngineStatus(RealtimeSubscribeStatus status, String currentUserId) {
    if (_disposed) return;
    if (status == RealtimeSubscribeStatus.subscribed) {
      _resubscribeTimer?.cancel();
      _resubscribeTimer = null;
      if (!_isBootstrapping) reconcileRecent();
      return;
    }
    if (status == RealtimeSubscribeStatus.channelError ||
        status == RealtimeSubscribeStatus.timedOut) {
      if (_resubscribeTimer != null) return;
      _resubscribeTimer = Timer(const Duration(seconds: 2), () {
        _resubscribeTimer = null;
        if (_disposed) return;
        final repository = _ref.read(chatRepositoryProvider);
        _msgSub?.unsubscribe();
        _msgSub = repository.subscribeToDmEngineMessages(
          currentUserId: currentUserId,
          onEvent: (payload) => _handleMsgEvent(payload, currentUserId),
          onStatus: (nextStatus, error) => _onEngineStatus(nextStatus, currentUserId),
        );
      });
    }
  }

  Future<void> reconcileRecent() async {
    if (_disposed || _isBootstrapping || _syncing) return;
    final authUser = _ref.read(authProvider);
    if (authUser == null) return;
    _syncing = true;
    try {
      final repository = _ref.read(chatRepositoryProvider);
      final recent = await repository.fetchRecentDmMessages(authUser.id);
      if (_disposed) return;
      for (final message in recent) {
        _ingest(message, authUser.id, notify: true);
      }

      final myId = authUser.id.trim().toLowerCase();
      final incomingIds = recent
          .where((m) => m.senderId.trim().toLowerCase() != myId)
          .map((m) => m.id)
          .toList();
      if (incomingIds.isEmpty) return;
      final receipts = await repository.fetchReceiptsForMessages(incomingIds);
      if (_disposed) return;
      ReadReceiptsTracker.injectReceipts(receipts);
      _clearUnreadCoveredByReceipts(receipts, myId);
    } catch (e) {
      debugPrint('DM unread reconcile failed: $e');
    } finally {
      _syncing = false;
    }
  }

  void _clearUnreadCoveredByReceipts(Map<String, Set<String>> receipts, String myId) {
    final currentMap = state;
    final nextMap = Map<String, DmConversationState>.from(currentMap);
    var changed = false;
    for (final entry in currentMap.entries) {
      if (entry.value.unreadMessageIds.isEmpty) continue;
      final nextUnread = Set<String>.from(entry.value.unreadMessageIds);
      final before = nextUnread.length;
      nextUnread.removeWhere((id) => receipts[id]?.contains(myId) ?? false);
      if (nextUnread.length == before) continue;
      nextMap[entry.key] = entry.value.copyWith(
        unreadCount: entry.value.isOpen ? 0 : nextUnread.length,
        unreadMessageIds: entry.value.isOpen ? const {} : nextUnread,
        lastReadAt: DateTime.now().toUtc(),
      );
      changed = true;
    }
    if (changed) _commit(nextMap);
  }

  void _ingest(ChatMessage msg, String currentUserId, {required bool notify}) {
    if (!isDmChannel(msg.channel)) return;
    if (msg.receiverId == null || msg.receiverId!.isEmpty) return;

    final normalizedMyId = currentUserId.trim().toLowerCase();
    final normalizedSenderId = msg.senderId.trim().toLowerCase();
    final normalizedReceiverId = msg.receiverId!.trim().toLowerCase();

    final isRelevant = normalizedSenderId == normalizedMyId || normalizedReceiverId == normalizedMyId;
    if (!isRelevant) return;

    final partnerId = normalizedSenderId == normalizedMyId ? normalizedReceiverId : normalizedSenderId;
    if (partnerId == normalizedMyId) return;

    final isNew = _seenMessageIds.add(msg.id);
    final isOpen = (_ref.read(currentOpenConversationProvider)?.trim().toLowerCase()) == partnerId;
    final isIncoming = normalizedSenderId != normalizedMyId;
    final alreadyRead = ReadReceiptsTracker.getReadBy(msg.id).contains(normalizedMyId);

    final currentMap = state;
    final existing = currentMap[partnerId];

    if (!isNew && existing != null) {
      final last = existing.lastMessage;
      final shouldReplaceLast = last == null ||
          msg.id == last.id ||
          !msg.createdAt.isBefore(last.createdAt);

      final shouldBeUnread = isIncoming && !alreadyRead && !isOpen;
      final needsUnreadAdd = shouldBeUnread && !existing.unreadMessageIds.contains(msg.id);
      final needsUnreadClear = isOpen && (existing.unreadCount > 0 || existing.unreadMessageIds.isNotEmpty);

      if ((shouldReplaceLast && last != msg) || needsUnreadAdd || needsUnreadClear || existing.isOpen != isOpen) {
        final unreadIds = Set<String>.from(existing.unreadMessageIds);
        if (isOpen) {
          unreadIds.clear();
        } else if (shouldBeUnread) {
          unreadIds.add(msg.id);
        }
        final nextMap = Map<String, DmConversationState>.from(currentMap);
        nextMap[partnerId] = existing.copyWith(
          lastMessage: shouldReplaceLast ? msg : existing.lastMessage,
          unreadCount: unreadIds.length,
          unreadMessageIds: unreadIds,
          isOpen: isOpen,
        );
        _commit(nextMap);
      }
      return;
    }

    final age = DateTime.now().toUtc().difference(msg.createdAt.toUtc()).abs();
    final isFresh = age < const Duration(minutes: 2);
    if (notify && isNew && isIncoming && !isOpen && isFresh) {
      _ref.read(dmNewMessageEventProvider.notifier).notify(msg);
      final myFullName = _ref.read(authProvider)?.fullName ?? '';
      final hasMention = myFullName.isNotEmpty && msg.content.contains('@$myFullName');
      if (hasMention) {
        ChatSoundService.playMentionPing();
      } else {
        ChatSoundService.playDmPing();
      }
    }

    final DmConversationState updatedConv;
    if (existing == null) {
      final shouldMarkUnread = isNew && isIncoming && !isOpen && !alreadyRead;
      final unreadIds = shouldMarkUnread ? {msg.id} : <String>{};
      updatedConv = DmConversationState(
        partnerId: partnerId,
        lastMessage: msg,
        unreadCount: unreadIds.length,
        isOpen: isOpen,
        unreadMessageIds: unreadIds,
        totalMessageCount: 1,
      );
    } else {
      ChatMessage? nextLastMessage = existing.lastMessage;
      if (nextLastMessage == null ||
          !msg.createdAt.isBefore(nextLastMessage.createdAt) ||
          msg.id == nextLastMessage.id) {
        nextLastMessage = msg;
      }

      final unreadIds = Set<String>.from(existing.unreadMessageIds);
      if (isOpen) {
        unreadIds.clear();
      } else if (isNew && isIncoming && !alreadyRead) {
        unreadIds.add(msg.id);
      }

      updatedConv = existing.copyWith(
        lastMessage: nextLastMessage,
        unreadCount: unreadIds.length,
        unreadMessageIds: unreadIds,
        isOpen: isOpen,
        totalMessageCount: isNew ? existing.totalMessageCount + 1 : existing.totalMessageCount,
      );
    }

    final nextMap = Map<String, DmConversationState>.from(currentMap);
    nextMap[partnerId] = updatedConv;
    _commit(nextMap);

    // Bridge directly to active or cached DmStream so the DM view displays the message immediately
    try {
      if (_ref.exists(dmStreamProvider(partnerId))) {
        _ref.read(dmStreamProvider(partnerId).notifier).injectOptimisticMessage(msg);
      }
    } catch (_) {}

    if (isOpen && isIncoming && isNew && !alreadyRead) {
      ReadReceiptsTracker.markMultipleAsRead([msg.id], currentUserId);
    }
  }

  void onOptimisticMessageSent(ChatMessage message) {
    if (!isDmChannel(message.channel)) return;
    final authUser = _ref.read(authProvider);
    if (authUser == null || message.receiverId == null) return;
    final myId = authUser.id.trim().toLowerCase();
    final senderNorm = message.senderId.trim().toLowerCase();
    final receiverNorm = message.receiverId!.trim().toLowerCase();
    final partnerId = senderNorm == myId ? receiverNorm : senderNorm;
    if (partnerId == myId) return;

    _seenMessageIds.add(message.id);
    final currentMap = state;
    final existing = currentMap[partnerId];
    final isOpen = (_ref.read(currentOpenConversationProvider)?.trim().toLowerCase()) == partnerId;

    DmConversationState updatedConv;
    if (existing == null) {
      updatedConv = DmConversationState(
        partnerId: partnerId,
        lastMessage: message,
        unreadCount: 0,
        isOpen: isOpen,
        unreadMessageIds: const {},
        totalMessageCount: 1,
      );
    } else {
      updatedConv = existing.copyWith(
        lastMessage: message,
        isOpen: isOpen,
        totalMessageCount: existing.totalMessageCount + 1,
      );
    }
    final nextMap = Map<String, DmConversationState>.from(currentMap);
    nextMap[partnerId] = updatedConv;
    _commit(nextMap);
  }

}

final dmConversationsProvider = NotifierProvider<DmConversationEngine, Map<String, DmConversationState>>(() {
  return DmConversationEngine();
});

final sharedMediaProvider = FutureProvider.family<List<ChatMessage>, ({String channelName, String? partnerId})>((ref, arg) async {
  final repo = ref.read(chatRepositoryProvider);
  final myId = ref.read(authProvider)?.id;
  return repo.getSharedMedia(
    channelName: arg.channelName,
    currentUserId: myId,
    chatPartnerId: arg.partnerId,
  );
});

final sharedLinksProvider = FutureProvider.family<List<ChatMessage>, ({String channelName, String? partnerId})>((ref, arg) async {
  final repo = ref.read(chatRepositoryProvider);
  final myId = ref.read(authProvider)?.id;
  return repo.getSharedLinks(
    channelName: arg.channelName,
    currentUserId: myId,
    chatPartnerId: arg.partnerId,
  );
});

final dmUnreadCountProvider = Provider.family<int, String>((ref, partnerId) {
  final normalizedId = partnerId.trim().toLowerCase();
  final openPartner = ref.watch(currentOpenConversationProvider)?.trim().toLowerCase();
  if (openPartner == normalizedId) return 0;
  final count = ref.watch(dmConversationsProvider.select((map) => map[normalizedId]?.unreadCount ?? 0));
  return count;
});
