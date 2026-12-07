import 'package:archive/archive.dart';
import 'package:flutter/services.dart';

import '../domain/entities/custom_chat_media.dart';
import 'chat_media_zip.dart';

/// Drop sticker/GIF files into these folders, then hot-restart / rebuild.
/// Prefer individual image files for smooth scrolling. ZIP packs still work,
/// but loose assets are listed first and render much faster.
class BundledChatMedia {
  static const stickersFolder = 'assets/chat_stickers/';
  static const gifsFolder = 'assets/chat_gifs/';

  static final Map<String, Archive> _archiveCache = {};
  static final Map<String, Uint8List> _bytesCache = {};

  static Future<List<BundledChatMediaItem>> listStickers() =>
      _list(stickersFolder, CustomChatMediaKind.sticker);

  static Future<List<BundledChatMediaItem>> listGifs() =>
      _list(gifsFolder, CustomChatMediaKind.gif);

  static Future<List<BundledChatMediaItem>> _list(
    String folder,
    CustomChatMediaKind kind,
  ) async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final paths = manifest
        .listAssets()
        .where((path) => path.startsWith(folder))
        .toList()
      ..sort();

    final items = <BundledChatMediaItem>[];
    final seenNames = <String>{};
    final zipPaths = <String>[];

    // Prefer individual image assets — these paint smoothly with Image.asset.
    for (final path in paths) {
      final name = path.split('/').last;
      final lower = name.toLowerCase();
      if (name.startsWith('.')) continue;
      if (lower.endsWith('.zip')) {
        zipPaths.add(path);
        continue;
      }

      final ext = lower.contains('.') ? lower.split('.').last : '';
      if (!ChatMediaZip.imageExtensions.contains(ext)) continue;
      if (!seenNames.add(lower)) continue;
      items.add(
        BundledChatMediaItem(
          assetPath: path,
          name: name,
          kind: kind,
          extension: ext,
        ),
      );
    }

    // Only unpack ZIP packs when there are no (or few) loose sticker files.
    if (items.length < 8) {
      for (final path in zipPaths) {
        try {
          final archive = await _loadArchive(path);
          if (archive == null) continue;
          final zipName = path.split('/').last;
          for (final entry in ChatMediaZip.index(archive)) {
            final key = entry.name.toLowerCase();
            if (!seenNames.add(key)) continue;
            items.add(
              BundledChatMediaItem(
                name: entry.name,
                kind: kind,
                extension: entry.extension,
                zipAssetPath: path,
                zipEntryPath: entry.entryPath,
                sourceLabel: zipName,
              ),
            );
          }
        } catch (_) {
          // Skip unreadable zip assets.
        }
      }
    }

    return items;
  }

  static Future<Archive?> _loadArchive(String assetPath) async {
    final cached = _archiveCache[assetPath];
    if (cached != null) return cached;
    final data = await rootBundle.load(assetPath);
    final zipBytes = data.buffer.asUint8List();
    if (zipBytes.lengthInBytes > ChatMediaZip.maxZipBytes) return null;
    // Let the loading spinner paint before unzipping on the UI isolate.
    await Future<void>.delayed(Duration.zero);
    final archive = ZipDecoder().decodeBytes(zipBytes, verify: false);
    _archiveCache[assetPath] = archive;
    return archive;
  }

  static Future<Uint8List> loadItemBytes(BundledChatMediaItem item) async {
    if (item.assetPath != null) {
      final cacheKey = 'asset:${item.assetPath}';
      final cached = _bytesCache[cacheKey];
      if (cached != null) return cached;
      final data = await rootBundle.load(item.assetPath!);
      final bytes = data.buffer.asUint8List();
      _bytesCache[cacheKey] = bytes;
      return bytes;
    }

    final zipPath = item.zipAssetPath!;
    final entryPath = item.zipEntryPath!;
    final cacheKey = 'zip:$zipPath::$entryPath';
    final cached = _bytesCache[cacheKey];
    if (cached != null) return cached;

    final archive = await _loadArchive(zipPath);
    if (archive == null) {
      throw StateError('Could not open sticker pack');
    }
    final bytes = ChatMediaZip.readEntry(archive, entryPath);
    if (bytes == null) {
      throw StateError('Missing sticker in pack: ${item.name}');
    }
    _bytesCache[cacheKey] = bytes;
    return bytes;
  }
}

class BundledChatMediaItem {
  const BundledChatMediaItem({
    this.assetPath,
    this.zipAssetPath,
    this.zipEntryPath,
    required this.name,
    required this.kind,
    required this.extension,
    this.sourceLabel,
  }) : assert(
          assetPath != null || (zipAssetPath != null && zipEntryPath != null),
        );

  final String? assetPath;
  final String? zipAssetPath;
  final String? zipEntryPath;
  final String name;
  final CustomChatMediaKind kind;
  final String extension;
  /// ZIP file name when this item came from a pack asset.
  final String? sourceLabel;

  String get cacheKey =>
      assetPath ?? 'zip:$zipAssetPath::$zipEntryPath';

  Future<Uint8List> loadBytes() => BundledChatMedia.loadItemBytes(this);
}
