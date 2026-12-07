enum CustomChatMediaKind { gif, sticker }

class CustomChatMedia {
  final String id;
  final CustomChatMediaKind kind;
  final String name;
  final String url;
  final String? thumbUrl;
  final String? fileType;
  final String? createdBy;
  final String? createdByName;
  final DateTime createdAt;

  const CustomChatMedia({
    required this.id,
    required this.kind,
    required this.name,
    required this.url,
    this.thumbUrl,
    this.fileType,
    this.createdBy,
    this.createdByName,
    required this.createdAt,
  });

  factory CustomChatMedia.fromJson(Map<String, dynamic> json) {
    final kindRaw = (json['kind'] as String? ?? 'gif').toLowerCase();
    return CustomChatMedia(
      id: json['id'] as String,
      kind: kindRaw == 'sticker' ? CustomChatMediaKind.sticker : CustomChatMediaKind.gif,
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : (kindRaw == 'sticker' ? 'Sticker' : 'GIF'),
      url: json['url'] as String,
      thumbUrl: json['thumb_url'] as String?,
      fileType: json['file_type'] as String?,
      createdBy: json['created_by'] as String?,
      createdByName: json['created_by_name'] as String?,
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toInsertJson() => {
        'kind': kind == CustomChatMediaKind.sticker ? 'sticker' : 'gif',
        'name': name,
        'url': url,
        if (thumbUrl != null) 'thumb_url': thumbUrl,
        if (fileType != null) 'file_type': fileType,
        if (createdBy != null) 'created_by': createdBy,
        if (createdByName != null) 'created_by_name': createdByName,
      };
}
