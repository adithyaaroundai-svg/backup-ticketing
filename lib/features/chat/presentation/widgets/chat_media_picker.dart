import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../../../core/design_system/theme/app_colors.dart';
import '../../../../core/utils/storage_utils.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../data/bundled_chat_media.dart';
import '../../data/chat_media_zip.dart';
import '../../domain/entities/custom_chat_media.dart';
import '../providers/custom_chat_media_provider.dart';

enum ChatMediaPickerTab { stickers, customGifs, searchGifs }

class ChatMediaPickResult {
  final String url;
  final String fileName;
  final String fileType;
  final bool isSticker;

  const ChatMediaPickResult({
    required this.url,
    required this.fileName,
    required this.fileType,
    this.isSticker = false,
  });
}

Future<ChatMediaPickResult?> showChatMediaPicker(BuildContext context) {
  return showDialog<ChatMediaPickResult>(
    context: context,
    builder: (_) => const _ChatMediaPickerDialog(),
  );
}

class _ChatMediaPickerDialog extends ConsumerStatefulWidget {
  const _ChatMediaPickerDialog();

  @override
  ConsumerState<_ChatMediaPickerDialog> createState() => _ChatMediaPickerDialogState();
}

class _ChatMediaPickerDialogState extends ConsumerState<_ChatMediaPickerDialog> {
  ChatMediaPickerTab _tab = ChatMediaPickerTab.stickers;
  final _searchCtrl = TextEditingController();
  final List<Map<String, String>> _searchResults = [];
  bool _searchLoading = false;
  bool _uploading = false;
  bool _bundledLoading = true;
  List<BundledChatMediaItem> _bundledStickers = const [];
  List<BundledChatMediaItem> _bundledGifs = const [];

  static const _defaultGifs = [
    'https://media.giphy.com/media/ZqlvCTNHpqrio/giphy.gif',
    'https://media.giphy.com/media/du3J3cXyzhj75IOgvA/giphy.gif',
    'https://media.giphy.com/media/3oEjI6SIIHBdRxXI40/giphy.gif',
    'https://media.giphy.com/media/l0MYt5jPR6QX5pnqM/giphy.gif',
    'https://media.giphy.com/media/26ufdipQqU2lhNA4g/giphy.gif',
    'https://media.giphy.com/media/xT9IgG50Lg7rusyOqY/giphy.gif',
    'https://media.giphy.com/media/5GoVLqeAOo6PK/giphy.gif',
    'https://media.giphy.com/media/l3q2K5jinAlChoCLS/giphy.gif',
  ];

  @override
  void initState() {
    super.initState();
    _searchResults.addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
    _loadBundled();
  }

  Future<void> _loadBundled() async {
    setState(() => _bundledLoading = true);
    try {
      final stickers = await BundledChatMedia.listStickers();
      final gifs = await BundledChatMedia.listGifs();
      if (!mounted) return;
      setState(() {
        _bundledStickers = stickers;
        _bundledGifs = gifs;
        _bundledLoading = false;
      });
      _warmAndSyncPack(stickers);
    } catch (_) {
      if (!mounted) return;
      setState(() => _bundledLoading = false);
    }
  }

  void _warmAndSyncPack(List<BundledChatMediaItem> stickers) {
    final agent = ref.read(authProvider);

    // Precache first screens of asset stickers for smooth scrolling.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      for (final item in stickers.take(40)) {
        final path = item.assetPath;
        if (path == null) continue;
        try {
          await precacheImage(AssetImage(path), context);
        } catch (_) {}
        if (!mounted) return;
      }
    });

    // Upload missing pack stickers in background so chat sends stay fast.
    ref.read(customChatMediaProvider.notifier).syncBundledPack(
          items: stickers,
          createdBy: agent?.id,
          createdByName: agent?.fullName,
        );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _searchGifs(String query) async {
    if (query.trim().isEmpty) {
      setState(() {
        _searchResults
          ..clear()
          ..addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
        _searchLoading = false;
      });
      return;
    }
    setState(() => _searchLoading = true);
    try {
      final uri = Uri.parse(
        'https://tenor.googleapis.com/v2/search?q=${Uri.encodeComponent(query)}&key=AIzaSyAyimkuYQYF_FXVql9aozqBPHzMKADCQNQ&limit=18&media_filter=gif',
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
            _searchResults
              ..clear()
              ..addAll(results);
            _searchLoading = false;
          });
          return;
        }
      }
    } catch (_) {}
    setState(() {
      _searchResults
        ..clear()
        ..addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
      _searchLoading = false;
    });
  }

  Future<void> _upload(CustomChatMediaKind kind) async {
    final agent = ref.read(authProvider);
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['gif', 'png', 'webp', 'jpg', 'jpeg', 'zip'],
      withData: true,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not read that file. Try again.')),
      );
      return;
    }

    final ext = (file.extension ?? '').toLowerCase();
    final isZip = ext == 'zip' || file.name.toLowerCase().endsWith('.zip');

    setState(() => _uploading = true);
    try {
      if (isZip) {
        if (bytes.lengthInBytes > ChatMediaZip.maxZipBytes) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Keep ZIP packs under 40 MB.')),
          );
          return;
        }
        final pack = await ref.read(customChatMediaProvider.notifier).uploadZipPack(
              kind: kind,
              zipBytes: bytes,
              createdBy: agent?.id,
              createdByName: agent?.fullName,
            );
        if (!mounted) return;
        if (pack.error != null && pack.uploaded == 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(pack.error!), backgroundColor: AppColors.error),
          );
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              pack.skipped > 0
                  ? 'Added ${pack.uploaded} from ZIP (${pack.skipped} skipped).'
                  : 'Added ${pack.uploaded} from ZIP.',
            ),
          ),
        );
      } else {
        if (bytes.lengthInBytes > ChatMediaZip.maxEntryBytes) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Keep GIF/sticker files under 8 MB.')),
          );
          return;
        }
        final item = await ref.read(customChatMediaProvider.notifier).upload(
              kind: kind,
              name: file.name,
              bytes: bytes,
              extension: ext.isEmpty
                  ? (kind == CustomChatMediaKind.sticker ? 'png' : 'gif')
                  : ext,
              createdBy: agent?.id,
              createdByName: agent?.fullName,
            );
        if (!mounted) return;
        if (item == null) {
          final err = ref.read(customChatMediaProvider).error ?? 'Upload failed';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(err), backgroundColor: AppColors.error),
          );
          return;
        }
      }

      setState(() {
        _tab = kind == CustomChatMediaKind.sticker
            ? ChatMediaPickerTab.stickers
            : ChatMediaPickerTab.customGifs;
      });
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _pickCustom(CustomChatMedia item) {
    Navigator.of(context).pop(
      ChatMediaPickResult(
        url: item.url,
        fileName: item.name.isEmpty
            ? (item.kind == CustomChatMediaKind.sticker ? 'sticker' : 'gif')
            : item.name,
        fileType: item.kind == CustomChatMediaKind.sticker ? 'sticker' : 'gif',
        isSticker: item.kind == CustomChatMediaKind.sticker,
      ),
    );
  }

  void _pickSearch(String url) {
    Navigator.of(context).pop(
      ChatMediaPickResult(
        url: url,
        fileName: 'giphy.gif',
        fileType: 'gif',
      ),
    );
  }

  Future<void> _pickBundled(BundledChatMediaItem item) async {
    if (_uploading) return;
    final library = ref.read(customChatMediaProvider);
    final pool = item.kind == CustomChatMediaKind.sticker ? library.stickers : library.gifs;
    CustomChatMedia? existing;
    for (final e in pool) {
      if (e.name == item.name) {
        existing = e;
        break;
      }
    }
    if (existing != null) {
      _pickCustom(existing);
      return;
    }

    setState(() => _uploading = true);
    try {
      final bytes = await item.loadBytes();
      final agent = ref.read(authProvider);
      final uploaded = await ref.read(customChatMediaProvider.notifier).upload(
            kind: item.kind,
            name: item.name,
            bytes: bytes,
            extension: item.extension,
            createdBy: agent?.id,
            createdByName: agent?.fullName,
          );
      if (!mounted) return;
      if (uploaded == null) {
        final err = ref.read(customChatMediaProvider).error ?? 'Could not send sticker';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(err), backgroundColor: AppColors.error),
        );
        return;
      }
      ChatImageMemoryCache.put(uploaded.url, bytes);
      _pickCustom(uploaded);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(customChatMediaProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: 460,
        height: 520,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'GIFs & Stickers',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (_uploading)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  _TabChip(
                    label: 'Stickers',
                    selected: _tab == ChatMediaPickerTab.stickers,
                    onTap: () => setState(() => _tab = ChatMediaPickerTab.stickers),
                  ),
                  const SizedBox(width: 8),
                  _TabChip(
                    label: 'Custom GIFs',
                    selected: _tab == ChatMediaPickerTab.customGifs,
                    onTap: () => setState(() => _tab = ChatMediaPickerTab.customGifs),
                  ),
                  const SizedBox(width: 8),
                  _TabChip(
                    label: 'Search',
                    selected: _tab == ChatMediaPickerTab.searchGifs,
                    onTap: () => setState(() => _tab = ChatMediaPickerTab.searchGifs),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (_tab == ChatMediaPickerTab.searchGifs)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextField(
                  controller: _searchCtrl,
                  decoration: InputDecoration(
                    hintText: 'Search GIFs',
                    isDense: true,
                    filled: true,
                    fillColor: isDark ? Colors.white10 : AppColors.slate50,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.search, size: 18),
                      onPressed: () => _searchGifs(_searchCtrl.text),
                    ),
                  ),
                  onSubmitted: _searchGifs,
                ),
              ),
            if (_tab != ChatMediaPickerTab.searchGifs)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _tab == ChatMediaPickerTab.stickers
                            ? 'Drop images/ZIP in assets/chat_stickers/ or upload here.'
                            : 'Drop images/ZIP in assets/chat_gifs/ or upload here.',
                        style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _uploading
                          ? null
                          : () => _upload(
                                _tab == ChatMediaPickerTab.stickers
                                    ? CustomChatMediaKind.sticker
                                    : CustomChatMediaKind.gif,
                              ),
                      icon: const Icon(Icons.add, size: 16),
                      label: Text(
                        _tab == ChatMediaPickerTab.stickers
                            ? 'Add sticker/ZIP'
                            : 'Add GIF/ZIP',
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            Expanded(child: _buildBody(library, isDark)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(CustomChatMediaLibrary library, bool isDark) {
    if (_tab == ChatMediaPickerTab.searchGifs) {
      if (_searchLoading) {
        return const Center(child: CircularProgressIndicator(strokeWidth: 2));
      }
      return GridView.builder(
        padding: const EdgeInsets.all(12),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 1.2,
        ),
        itemCount: _searchResults.length,
        itemBuilder: (_, i) {
          final item = _searchResults[i];
          return _MediaTile(
            url: item['preview']!,
            onTap: () => _pickSearch(item['url']!),
          );
        },
      );
    }

    final bundled =
        _tab == ChatMediaPickerTab.stickers ? _bundledStickers : _bundledGifs;
    final items = _tab == ChatMediaPickerTab.stickers ? library.stickers : library.gifs;
    final isStickerTab = _tab == ChatMediaPickerTab.stickers;
    final libraryByName = <String, CustomChatMedia>{
      for (final item in items) item.name.toLowerCase(): item,
    };

    if (_bundledLoading && bundled.isEmpty && items.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }

    if (!_bundledLoading && bundled.isEmpty && items.isEmpty) {
      if (library.error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isStickerTab
                      ? 'Add stickers to assets/chat_stickers/ or upload here.'
                      : 'Add GIFs to assets/chat_gifs/ or upload here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: () => ref.read(customChatMediaProvider.notifier).refresh(),
                  child: const Text('Retry library'),
                ),
              ],
            ),
          ),
        );
      }
      return Center(
        child: Text(
          isStickerTab
              ? 'No stickers yet.\nAdd files to assets/chat_stickers/'
              : 'No custom GIFs yet.\nAdd files to assets/chat_gifs/',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey.shade600),
        ),
      );
    }

    final gridDelegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: isStickerTab ? 4 : 3,
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: isStickerTab ? 1 : 1.15,
    );

    return CustomScrollView(
      slivers: [
        if (_bundledLoading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          ),
        if (bundled.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              child: Text(
                isStickerTab ? 'Project pack' : 'Project GIFs',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverGrid(
              gridDelegate: gridDelegate,
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final item = bundled[i];
                  final synced = libraryByName[item.name.toLowerCase()];
                  final syncedUrl = synced?.thumbUrl ?? synced?.url;
                  return _MediaTile(
                    url: syncedUrl,
                    bundled: syncedUrl == null ? item : null,
                    fit: isStickerTab ? BoxFit.contain : BoxFit.cover,
                    onTap: () {
                      if (synced != null) {
                        _pickCustom(synced);
                        return;
                      }
                      _pickBundled(item);
                    },
                  );
                },
                childCount: bundled.length,
                addAutomaticKeepAlives: false,
              ),
            ),
          ),
        ],
        if (items.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, bundled.isNotEmpty ? 16 : 12, 12, 8),
              child: Text(
                bundled.isNotEmpty ? 'Uploaded' : (isStickerTab ? 'Stickers' : 'GIFs'),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverGrid(
              gridDelegate: gridDelegate,
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final item = items[i];
                  return _MediaTile(
                    url: item.thumbUrl ?? item.url,
                    fit: isStickerTab ? BoxFit.contain : BoxFit.cover,
                    onTap: () => _pickCustom(item),
                    onLongPress: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Remove from library?'),
                          content: Text('Remove "${item.name}" for the whole team?'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('Cancel'),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text(
                                'Remove',
                                style: TextStyle(color: AppColors.error),
                              ),
                            ),
                          ],
                        ),
                      );
                      if (ok == true) {
                        await ref.read(customChatMediaProvider.notifier).delete(item);
                      }
                    },
                  );
                },
                childCount: items.length,
                addAutomaticKeepAlives: false,
              ),
            ),
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 12)),
      ],
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.primary : AppColors.slate100,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : AppColors.slate700,
            ),
          ),
        ),
      ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    this.url,
    this.assetPath,
    this.bundled,
    required this.onTap,
    this.onLongPress,
    this.fit = BoxFit.cover,
  }) : assert(url != null || assetPath != null || bundled != null);

  final String? url;
  final String? assetPath;
  final BundledChatMediaItem? bundled;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final BoxFit fit;

  static const _thumbCacheWidth = 128;

  @override
  Widget build(BuildContext context) {
    final Widget image;
    final bundledAsset = bundled?.assetPath;
    // Loose asset stickers (and CDN URLs) paint immediately — no zip inflate.
    if (url != null && url!.isNotEmpty) {
      image = Image.network(
        url!,
        fit: fit,
        cacheWidth: _thumbCacheWidth,
        filterQuality: FilterQuality.low,
        gaplessPlayback: false,
        errorBuilder: (_, __, ___) => const Center(
          child: Icon(Icons.broken_image_outlined, color: AppColors.slate400),
        ),
      );
    } else if (bundledAsset != null) {
      image = Image.asset(
        bundledAsset,
        fit: fit,
        cacheWidth: _thumbCacheWidth,
        filterQuality: FilterQuality.low,
        gaplessPlayback: false,
        errorBuilder: (_, __, ___) => const Center(
          child: Icon(Icons.broken_image_outlined, color: AppColors.slate400),
        ),
      );
    } else if (assetPath != null) {
      image = Image.asset(
        assetPath!,
        fit: fit,
        cacheWidth: _thumbCacheWidth,
        filterQuality: FilterQuality.low,
        gaplessPlayback: false,
        errorBuilder: (_, __, ___) => const Center(
          child: Icon(Icons.broken_image_outlined, color: AppColors.slate400),
        ),
      );
    } else if (bundled != null) {
      image = _LazyBundledThumb(item: bundled!, fit: fit);
    } else {
      image = const Center(
        child: Icon(Icons.broken_image_outlined, color: AppColors.slate400),
      );
    }

    return RepaintBoundary(
      child: Material(
        color: AppColors.slate50,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(10),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: image,
          ),
        ),
      ),
    );
  }
}

class _LazyBundledThumb extends StatefulWidget {
  const _LazyBundledThumb({required this.item, required this.fit});

  final BundledChatMediaItem item;
  final BoxFit fit;

  @override
  State<_LazyBundledThumb> createState() => _LazyBundledThumbState();
}

class _LazyBundledThumbState extends State<_LazyBundledThumb> {
  static final Map<String, Future<Uint8List>> _futures = {};

  late final Future<Uint8List> _future = _futures.putIfAbsent(
    widget.item.cacheKey,
    () => widget.item.loadBytes(),
  );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Center(
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        return Image.memory(
          snap.data!,
          fit: widget.fit,
          cacheWidth: _MediaTile._thumbCacheWidth,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) => const Center(
            child: Icon(Icons.broken_image_outlined, color: AppColors.slate400),
          ),
        );
      },
    );
  }
}

/// Compact inline panel used by channel chats that already embed a GIF tray.
class ChatMediaInlinePanel extends ConsumerStatefulWidget {
  const ChatMediaInlinePanel({
    super.key,
    required this.onPicked,
    this.height = 280,
  });

  final ValueChanged<ChatMediaPickResult> onPicked;
  final double height;

  @override
  ConsumerState<ChatMediaInlinePanel> createState() => _ChatMediaInlinePanelState();
}

class _ChatMediaInlinePanelState extends ConsumerState<ChatMediaInlinePanel> {
  ChatMediaPickerTab _tab = ChatMediaPickerTab.stickers;
  final _searchCtrl = TextEditingController();
  final List<Map<String, String>> _searchResults = [];
  bool _searchLoading = false;
  bool _uploading = false;
  bool _bundledLoading = true;
  List<BundledChatMediaItem> _bundledStickers = const [];
  List<BundledChatMediaItem> _bundledGifs = const [];

  static const _defaultGifs = [
    'https://media.giphy.com/media/ZqlvCTNHpqrio/giphy.gif',
    'https://media.giphy.com/media/du3J3cXyzhj75IOgvA/giphy.gif',
    'https://media.giphy.com/media/3oEjI6SIIHBdRxXI40/giphy.gif',
    'https://media.giphy.com/media/l0MYt5jPR6QX5pnqM/giphy.gif',
    'https://media.giphy.com/media/5GoVLqeAOo6PK/giphy.gif',
    'https://media.giphy.com/media/l3q2K5jinAlChoCLS/giphy.gif',
  ];

  @override
  void initState() {
    super.initState();
    _searchResults.addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
    _loadBundled();
  }

  Future<void> _loadBundled() async {
    setState(() => _bundledLoading = true);
    try {
      final stickers = await BundledChatMedia.listStickers();
      final gifs = await BundledChatMedia.listGifs();
      if (!mounted) return;
      setState(() {
        _bundledStickers = stickers;
        _bundledGifs = gifs;
        _bundledLoading = false;
      });
      final agent = ref.read(authProvider);
      ref.read(customChatMediaProvider.notifier).syncBundledPack(
            items: stickers,
            createdBy: agent?.id,
            createdByName: agent?.fullName,
          );
    } catch (_) {
      if (!mounted) return;
      setState(() => _bundledLoading = false);
    }
  }

  Future<void> _pickBundled(BundledChatMediaItem item) async {
    if (_uploading) return;
    final library = ref.read(customChatMediaProvider);
    final pool = item.kind == CustomChatMediaKind.sticker ? library.stickers : library.gifs;
    CustomChatMedia? existing;
    for (final e in pool) {
      if (e.name == item.name) {
        existing = e;
        break;
      }
    }
    if (existing != null) {
      widget.onPicked(
        ChatMediaPickResult(
          url: existing.url,
          fileName: existing.name,
          fileType: existing.kind == CustomChatMediaKind.sticker ? 'sticker' : 'gif',
          isSticker: existing.kind == CustomChatMediaKind.sticker,
        ),
      );
      return;
    }

    setState(() => _uploading = true);
    try {
      final bytes = await item.loadBytes();
      final agent = ref.read(authProvider);
      final uploaded = await ref.read(customChatMediaProvider.notifier).upload(
            kind: item.kind,
            name: item.name,
            bytes: bytes,
            extension: item.extension,
            createdBy: agent?.id,
            createdByName: agent?.fullName,
          );
      if (!mounted || uploaded == null) return;
      ChatImageMemoryCache.put(uploaded.url, bytes);
      widget.onPicked(
        ChatMediaPickResult(
          url: uploaded.url,
          fileName: uploaded.name,
          fileType: uploaded.kind == CustomChatMediaKind.sticker ? 'sticker' : 'gif',
          isSticker: uploaded.kind == CustomChatMediaKind.sticker,
        ),
      );
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _searchGifs(String query) async {
    if (query.trim().isEmpty) {
      setState(() {
        _searchResults
          ..clear()
          ..addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
        _searchLoading = false;
      });
      return;
    }
    setState(() => _searchLoading = true);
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
            _searchResults
              ..clear()
              ..addAll(results);
            _searchLoading = false;
          });
          return;
        }
      }
    } catch (_) {}
    setState(() {
      _searchResults
        ..clear()
        ..addAll(_defaultGifs.map((url) => {'url': url, 'preview': url}));
      _searchLoading = false;
    });
  }

  Future<void> _upload(CustomChatMediaKind kind) async {
    final agent = ref.read(authProvider);
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['gif', 'png', 'webp', 'jpg', 'jpeg', 'zip'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) return;

    final ext = (file.extension ?? '').toLowerCase();
    final isZip = ext == 'zip' || file.name.toLowerCase().endsWith('.zip');

    setState(() => _uploading = true);
    try {
      if (isZip) {
        if (bytes.lengthInBytes > ChatMediaZip.maxZipBytes) return;
        await ref.read(customChatMediaProvider.notifier).uploadZipPack(
              kind: kind,
              zipBytes: bytes,
              createdBy: agent?.id,
              createdByName: agent?.fullName,
            );
      } else {
        if (bytes.lengthInBytes > ChatMediaZip.maxEntryBytes) return;
        await ref.read(customChatMediaProvider.notifier).upload(
              kind: kind,
              name: file.name,
              bytes: bytes,
              extension: ext.isEmpty ? 'gif' : ext,
              createdBy: agent?.id,
              createdByName: agent?.fullName,
            );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(customChatMediaProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      height: widget.height,
      color: isDark ? const Color(0xFF111827) : Colors.white,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Row(
              children: [
                _TabChip(
                  label: 'Stickers',
                  selected: _tab == ChatMediaPickerTab.stickers,
                  onTap: () => setState(() => _tab = ChatMediaPickerTab.stickers),
                ),
                const SizedBox(width: 6),
                _TabChip(
                  label: 'Custom',
                  selected: _tab == ChatMediaPickerTab.customGifs,
                  onTap: () => setState(() => _tab = ChatMediaPickerTab.customGifs),
                ),
                const SizedBox(width: 6),
                _TabChip(
                  label: 'Search',
                  selected: _tab == ChatMediaPickerTab.searchGifs,
                  onTap: () => setState(() => _tab = ChatMediaPickerTab.searchGifs),
                ),
                const Spacer(),
                if (_tab != ChatMediaPickerTab.searchGifs)
                  IconButton(
                    tooltip: _tab == ChatMediaPickerTab.stickers
                        ? 'Add sticker or ZIP'
                        : 'Add GIF or ZIP',
                    onPressed: _uploading
                        ? null
                        : () => _upload(
                              _tab == ChatMediaPickerTab.stickers
                                  ? CustomChatMediaKind.sticker
                                  : CustomChatMediaKind.gif,
                            ),
                    icon: _uploading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.add_circle_outline, size: 20),
                  ),
              ],
            ),
          ),
          if (_tab == ChatMediaPickerTab.searchGifs)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: TextField(
                controller: _searchCtrl,
                decoration: InputDecoration(
                  hintText: 'Search GIFs...',
                  isDense: true,
                  filled: true,
                  fillColor: isDark ? Colors.white10 : Colors.grey.shade100,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.search, size: 18),
                    onPressed: () => _searchGifs(_searchCtrl.text),
                  ),
                ),
                onSubmitted: _searchGifs,
              ),
            ),
          Expanded(
            child: _tab == ChatMediaPickerTab.searchGifs
                ? (_searchLoading
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                    : GridView.builder(
                        padding: const EdgeInsets.all(8),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 4,
                          mainAxisSpacing: 4,
                          childAspectRatio: 1.5,
                        ),
                        itemCount: _searchResults.length,
                        itemBuilder: (_, i) => GestureDetector(
                          onTap: () => widget.onPicked(
                            ChatMediaPickResult(
                              url: _searchResults[i]['url']!,
                              fileName: 'gif',
                              fileType: 'gif',
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Image.network(
                              _searchResults[i]['preview']!,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(color: Colors.grey.shade200),
                            ),
                          ),
                        ),
                      ))
                : _buildLibraryGrid(library),
          ),
        ],
      ),
    );
  }

  Widget _buildLibraryGrid(CustomChatMediaLibrary library) {
    final bundled =
        _tab == ChatMediaPickerTab.stickers ? _bundledStickers : _bundledGifs;
    final items = _tab == ChatMediaPickerTab.stickers ? library.stickers : library.gifs;
    final isStickerTab = _tab == ChatMediaPickerTab.stickers;
    final libraryByName = <String, CustomChatMedia>{
      for (final item in items) item.name.toLowerCase(): item,
    };

    if (_bundledLoading && bundled.isEmpty && items.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (!_bundledLoading && bundled.isEmpty && items.isEmpty) {
      return Center(
        child: Text(
          isStickerTab
              ? 'Add files to assets/chat_stickers/'
              : 'Add files to assets/chat_gifs/',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.slate400, fontSize: 12),
        ),
      );
    }

    final gridDelegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: isStickerTab ? 4 : 3,
      crossAxisSpacing: 4,
      mainAxisSpacing: 4,
      childAspectRatio: isStickerTab ? 1 : 1.4,
    );

    return CustomScrollView(
      slivers: [
        if (_bundledLoading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          ),
        if (bundled.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.all(8),
            sliver: SliverGrid(
              gridDelegate: gridDelegate,
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final item = bundled[i];
                  final synced = libraryByName[item.name.toLowerCase()];
                  final syncedUrl = synced?.thumbUrl ?? synced?.url;
                  return _MediaTile(
                    url: syncedUrl,
                    bundled: syncedUrl == null ? item : null,
                    fit: isStickerTab ? BoxFit.contain : BoxFit.cover,
                    onTap: () {
                      if (synced != null) {
                        widget.onPicked(
                          ChatMediaPickResult(
                            url: synced.url,
                            fileName: synced.name,
                            fileType: synced.kind == CustomChatMediaKind.sticker
                                ? 'sticker'
                                : 'gif',
                            isSticker: synced.kind == CustomChatMediaKind.sticker,
                          ),
                        );
                        return;
                      }
                      _pickBundled(item);
                    },
                  );
                },
                childCount: bundled.length,
                addAutomaticKeepAlives: false,
              ),
            ),
          ),
        if (items.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.all(8),
            sliver: SliverGrid(
              gridDelegate: gridDelegate,
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final item = items[i];
                  return _MediaTile(
                    url: item.thumbUrl ?? item.url,
                    fit: item.kind == CustomChatMediaKind.sticker
                        ? BoxFit.contain
                        : BoxFit.cover,
                    onTap: () => widget.onPicked(
                      ChatMediaPickResult(
                        url: item.url,
                        fileName: item.name,
                        fileType: item.kind == CustomChatMediaKind.sticker
                            ? 'sticker'
                            : 'gif',
                        isSticker: item.kind == CustomChatMediaKind.sticker,
                      ),
                    ),
                  );
                },
                childCount: items.length,
                addAutomaticKeepAlives: false,
              ),
            ),
          ),
      ],
    );
  }
}
