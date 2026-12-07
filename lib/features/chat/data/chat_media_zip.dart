import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../domain/entities/custom_chat_media.dart';

class ChatMediaZipEntry {
  const ChatMediaZipEntry({
    required this.name,
    required this.bytes,
    required this.extension,
    required this.kind,
  });

  final String name;
  final Uint8List bytes;
  final String extension;
  final CustomChatMediaKind kind;
}

class ChatMediaZipIndexEntry {
  const ChatMediaZipIndexEntry({
    required this.entryPath,
    required this.name,
    required this.extension,
  });

  /// Full path inside the zip (for lookup).
  final String entryPath;
  final String name;
  final String extension;
}

class ChatMediaZip {
  static const imageExtensions = {'png', 'webp', 'gif', 'jpg', 'jpeg'};
  static const maxZipBytes = 40 * 1024 * 1024;
  static const maxEntryBytes = 8 * 1024 * 1024;
  static const maxEntries = 120;

  /// Lists image entries without copying every file into memory.
  static List<ChatMediaZipIndexEntry> index(Archive archive) {
    final entries = <ChatMediaZipIndexEntry>[];
    for (final file in archive) {
      if (!file.isFile) continue;
      final rawName = file.name.replaceAll('\\', '/');
      final lowerPath = rawName.toLowerCase();
      if (lowerPath.contains('__macosx/') || lowerPath.contains('/.')) continue;

      final base = rawName.split('/').last;
      if (base.isEmpty || base.startsWith('.')) continue;

      final ext = base.contains('.') ? base.split('.').last.toLowerCase() : '';
      if (!imageExtensions.contains(ext)) continue;
      if ((file.size) > maxEntryBytes) continue;

      entries.add(
        ChatMediaZipIndexEntry(
          entryPath: rawName,
          name: base,
          extension: ext,
        ),
      );
      if (entries.length >= maxEntries) break;
    }
    return entries;
  }

  static Uint8List? readEntry(Archive archive, String entryPath) {
    ArchiveFile? file;
    for (final f in archive) {
      if (f.name.replaceAll('\\', '/') == entryPath) {
        file = f;
        break;
      }
    }
    if (file == null || !file.isFile) return null;
    final bytes = Uint8List.fromList(file.content as List<int>);
    if (bytes.isEmpty || bytes.lengthInBytes > maxEntryBytes) return null;
    return bytes;
  }

  /// Extracts image stickers/GIFs from a ZIP (used for upload packs).
  static List<ChatMediaZipEntry> extract(
    Uint8List zipBytes, {
    required CustomChatMediaKind kind,
  }) {
    if (zipBytes.isEmpty) return const [];
    final archive = ZipDecoder().decodeBytes(zipBytes, verify: false);
    final indexed = index(archive);
    final entries = <ChatMediaZipEntry>[];
    for (final item in indexed) {
      final bytes = readEntry(archive, item.entryPath);
      if (bytes == null) continue;
      entries.add(
        ChatMediaZipEntry(
          name: item.name,
          bytes: bytes,
          extension: item.extension,
          kind: kind,
        ),
      );
    }
    return entries;
  }
}
