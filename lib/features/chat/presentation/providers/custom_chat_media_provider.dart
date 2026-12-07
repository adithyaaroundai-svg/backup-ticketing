import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/chat_media_zip.dart';
import '../../data/repositories/custom_chat_media_repository.dart';
import '../../domain/entities/custom_chat_media.dart';

final customChatMediaRepositoryProvider = Provider<CustomChatMediaRepository>((ref) {
  return CustomChatMediaRepository(Supabase.instance.client);
});

class CustomChatMediaLibrary {
  final List<CustomChatMedia> gifs;
  final List<CustomChatMedia> stickers;
  final bool loading;
  final String? error;

  const CustomChatMediaLibrary({
    this.gifs = const [],
    this.stickers = const [],
    this.loading = false,
    this.error,
  });

  CustomChatMediaLibrary copyWith({
    List<CustomChatMedia>? gifs,
    List<CustomChatMedia>? stickers,
    bool? loading,
    String? error,
  }) {
    return CustomChatMediaLibrary(
      gifs: gifs ?? this.gifs,
      stickers: stickers ?? this.stickers,
      loading: loading ?? this.loading,
      error: error,
    );
  }
}

class CustomChatMediaController extends Notifier<CustomChatMediaLibrary> {
  @override
  CustomChatMediaLibrary build() {
    Future.microtask(refresh);
    return const CustomChatMediaLibrary(loading: true);
  }

  CustomChatMediaRepository get _repo => ref.read(customChatMediaRepositoryProvider);

  Future<void> refresh() async {
    state = state.copyWith(loading: true, error: null);
    try {
      final items = await _repo.list();
      state = CustomChatMediaLibrary(
        gifs: items.where((e) => e.kind == CustomChatMediaKind.gif).toList(),
        stickers: items.where((e) => e.kind == CustomChatMediaKind.sticker).toList(),
      );
    } catch (e) {
      state = state.copyWith(loading: false, error: e.toString());
    }
  }

  Future<CustomChatMedia?> upload({
    required CustomChatMediaKind kind,
    required String name,
    required Uint8List bytes,
    required String extension,
    String? createdBy,
    String? createdByName,
  }) async {
    try {
      final item = await _repo.upload(
        kind: kind,
        name: name,
        bytes: bytes,
        extension: extension,
        createdBy: createdBy,
        createdByName: createdByName,
      );
      if (kind == CustomChatMediaKind.sticker) {
        state = state.copyWith(stickers: [item, ...state.stickers], error: null);
      } else {
        state = state.copyWith(gifs: [item, ...state.gifs], error: null);
      }
      return item;
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return null;
    }
  }

  /// Uploads every image inside a ZIP into the shared library.
  Future<({int uploaded, int skipped, String? error})> uploadZipPack({
    required CustomChatMediaKind kind,
    required Uint8List zipBytes,
    String? createdBy,
    String? createdByName,
  }) async {
    try {
      final entries = ChatMediaZip.extract(zipBytes, kind: kind);
      if (entries.isEmpty) {
        return (
          uploaded: 0,
          skipped: 0,
          error: 'No sticker/GIF images found in that ZIP.',
        );
      }

      final existingNames = {
        for (final item in kind == CustomChatMediaKind.sticker ? state.stickers : state.gifs)
          item.name.toLowerCase(),
      };

      var uploaded = 0;
      var skipped = 0;
      final added = <CustomChatMedia>[];

      for (final entry in entries) {
        if (existingNames.contains(entry.name.toLowerCase())) {
          skipped++;
          continue;
        }
        try {
          final item = await _repo.upload(
            kind: kind,
            name: entry.name,
            bytes: entry.bytes,
            extension: entry.extension,
            createdBy: createdBy,
            createdByName: createdByName,
          );
          added.add(item);
          existingNames.add(entry.name.toLowerCase());
          uploaded++;
        } catch (_) {
          skipped++;
        }
      }

      if (added.isNotEmpty) {
        if (kind == CustomChatMediaKind.sticker) {
          state = state.copyWith(stickers: [...added, ...state.stickers], error: null);
        } else {
          state = state.copyWith(gifs: [...added, ...state.gifs], error: null);
        }
      }

      return (uploaded: uploaded, skipped: skipped, error: null);
    } catch (e) {
      return (uploaded: 0, skipped: 0, error: e.toString());
    }
  }

  Future<bool> delete(CustomChatMedia item) async {
    try {
      await _repo.delete(item.id, url: item.url);
      if (item.kind == CustomChatMediaKind.sticker) {
        state = state.copyWith(
          stickers: state.stickers.where((e) => e.id != item.id).toList(),
          error: null,
        );
      } else {
        state = state.copyWith(
          gifs: state.gifs.where((e) => e.id != item.id).toList(),
          error: null,
        );
      }
      return true;
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return false;
    }
  }
}

final customChatMediaProvider =
    NotifierProvider<CustomChatMediaController, CustomChatMediaLibrary>(
  CustomChatMediaController.new,
);
