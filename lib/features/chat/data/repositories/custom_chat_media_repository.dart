import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/entities/custom_chat_media.dart';

class CustomChatMediaRepository {
  CustomChatMediaRepository(this._client);

  final SupabaseClient _client;
  static const _table = 'chat_custom_media';
  static const _bucket = 'chat_attachments';

  Future<List<CustomChatMedia>> list({CustomChatMediaKind? kind}) async {
    var query = _client.from(_table).select();
    if (kind != null) {
      query = query.eq('kind', kind == CustomChatMediaKind.sticker ? 'sticker' : 'gif');
    }
    final rows = await query.order('created_at', ascending: false);
    return (rows as List)
        .map((row) => CustomChatMedia.fromJson(Map<String, dynamic>.from(row as Map)))
        .toList();
  }

  Future<CustomChatMedia> upload({
    required CustomChatMediaKind kind,
    required String name,
    required Uint8List bytes,
    required String extension,
    String? createdBy,
    String? createdByName,
  }) async {
    final ext = extension.toLowerCase().replaceAll('.', '');
    final safeExt = ext.isEmpty ? (kind == CustomChatMediaKind.sticker ? 'png' : 'gif') : ext;
    final folder = kind == CustomChatMediaKind.sticker ? 'custom_stickers' : 'custom_gifs';
    final path =
        '$folder/${DateTime.now().millisecondsSinceEpoch}_${_sanitize(name)}.$safeExt';

    await _client.storage.from(_bucket).uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(
            contentType: _contentType(safeExt),
            upsert: false,
          ),
        );

    final url = _client.storage.from(_bucket).getPublicUrl(path);
    final inserted = await _client
        .from(_table)
        .insert({
          'kind': kind == CustomChatMediaKind.sticker ? 'sticker' : 'gif',
          'name': name.trim().isEmpty
              ? (kind == CustomChatMediaKind.sticker ? 'Sticker' : 'GIF')
              : name.trim(),
          'url': url,
          'thumb_url': url,
          'file_type': safeExt,
          if (createdBy != null) 'created_by': createdBy,
          if (createdByName != null) 'created_by_name': createdByName,
        })
        .select()
        .single();

    return CustomChatMedia.fromJson(Map<String, dynamic>.from(inserted));
  }

  Future<void> delete(String id, {String? url}) async {
    await _client.from(_table).delete().eq('id', id);
    if (url == null || url.isEmpty) return;
    try {
      final uri = Uri.parse(url);
      final marker = '/object/public/$_bucket/';
      final full = uri.path;
      final idx = full.indexOf(marker);
      if (idx >= 0) {
        final storagePath = full.substring(idx + marker.length);
        await _client.storage.from(_bucket).remove([storagePath]);
      }
    } catch (e) {
      debugPrint('custom media storage delete skipped: $e');
    }
  }

  String _sanitize(String name) {
    final base = name.trim().isEmpty ? 'media' : name.trim();
    return base
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
  }

  String _contentType(String ext) {
    switch (ext) {
      case 'gif':
        return 'image/gif';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      default:
        return 'application/octet-stream';
    }
  }
}
